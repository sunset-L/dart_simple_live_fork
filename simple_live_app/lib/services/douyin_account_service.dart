import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

enum DouyinAuthorizationUse { stream, search, danmaku }

class DouyinAccountService extends GetxService {
  static DouyinAccountService get instance => Get.find<DouyinAccountService>();

  /// 独立同步账号时不由通用设置覆盖这些键。
  static const storageKeys = {
    LocalStorageService.kDouyinCookie,
    LocalStorageService.kDouyinAuthorization,
    LocalStorageService.kDouyinStreamAuthEnabled,
    LocalStorageService.kDouyinSearchAuthEnabled,
    LocalStorageService.kDouyinDanmakuAuthEnabled,
  };

  /// 保留已有手动 ttwid 配置，它只覆盖游客取流凭证。
  var cookie = '';
  final hasCookie = false.obs;
  final hasAuthorization = false.obs;
  final authorizationCookieCount = 0.obs;
  final authorizationRevision = 0.obs;
  final streamAuthEnabled = false.obs;
  final searchAuthEnabled = false.obs;
  final danmakuAuthEnabled = false.obs;

  /// 按请求 URL 保留原生 Cookie 快照，不能把 SSO 的 host-only Cookie 发给直播站。
  static const authorizationUrls = [
    'https://www.douyin.com/',
    'https://www.douyin.com/aweme/v1/web/discover/search/',
    'https://www.douyin.com/aweme/v1/web/live/search/',
    'https://www.douyin.com/aweme/v1/web/user/profile/other/',
    'https://live.douyin.com/',
    'https://live.douyin.com/webcast/room/web/enter/',
    'https://live.douyin.com/webcast/im/fetch/',
    'https://sso.douyin.com/',
  ];
  static const _sessionNames = {
    'sessionid',
    'sessionid_ss',
    'sid_tt',
  };
  Map<String, List<Map<String, dynamic>>> _cookies = {};
  bool _manualAuthorization = false;

  // 一个接口在本次授权期间共用同一次读取结果，分页沿用首屏的会话。
  final _webSearchCookies = <Uri, Future<List<Map<String, dynamic>>>>{};

  bool get searchAuthorizationReady =>
      hasAuthorization.value &&
      searchAuthEnabled.value &&
      _authorizationIssue(DouyinAuthorizationUse.search) == null;

  String get authorizationSummary {
    if (!hasAuthorization.value) {
      return hasCookie.value || authorizationCookieCount.value > 0
          ? '已保存 Cookie · 缺少登录凭证'
          : '未保存登录 Cookie · 游客模式';
    }
    final enabled = [
      if (streamAuthEnabled.value) '取流',
      if (searchAuthEnabled.value) '搜索',
      if (danmakuAuthEnabled.value) '弹幕',
    ];
    return enabled.isEmpty
        ? '已保存登录 Cookie · 授权开关全部关闭'
        : '已保存登录 Cookie · 已启用${enabled.join('、')}';
  }

  @override
  void onInit() {
    final storage = LocalStorageService.instance;
    cookie = storage.getValue(LocalStorageService.kDouyinCookie, '');
    hasCookie.value = cookie.isNotEmpty;
    final saved =
        storage.getValue<Map>(LocalStorageService.kDouyinAuthorization, {});
    _manualAuthorization = saved['source'] == 'manual';
    final savedCookies = saved['cookies'];
    if (savedCookies is Map) {
      for (final entry in savedCookies.entries) {
        if (!authorizationUrls.contains(entry.key) || entry.value is! List) {
          continue;
        }
        _cookies[entry.key as String] = [
          for (final value in entry.value as List)
            if (value is Map) Map<String, dynamic>.from(value),
        ];
      }
    }
    _updateAuthorizationState();
    streamAuthEnabled.value =
        storage.getValue(LocalStorageService.kDouyinStreamAuthEnabled, false);
    searchAuthEnabled.value =
        storage.getValue(LocalStorageService.kDouyinSearchAuthEnabled, false);
    danmakuAuthEnabled.value =
        storage.getValue(LocalStorageService.kDouyinDanmakuAuthEnabled, false);
    setSite();
    super.onInit();
  }

  bool get hasAccountData =>
      cookie.isNotEmpty || _cookies.values.any((cookies) => cookies.isNotEmpty);

  Map<String, dynamic> exportAccount() => {
        'version': 1,
        'cookie': cookie,
        'authorization': LocalStorageService.instance
            .getValue<Map>(LocalStorageService.kDouyinAuthorization, {}),
        'streamAuthEnabled': streamAuthEnabled.value,
        'searchAuthEnabled': searchAuthEnabled.value,
        'danmakuAuthEnabled': danmakuAuthEnabled.value,
      };

  /// 兼容此前只将账号保存在通用设置中的备份。
  static Map<String, dynamic>? accountFromSettings(Map settings) {
    if (!storageKeys.any(settings.containsKey)) return null;
    return {
      'version': 1,
      'cookie': settings[LocalStorageService.kDouyinCookie] ?? '',
      'authorization': settings[LocalStorageService.kDouyinAuthorization] ?? {},
      'streamAuthEnabled':
          settings[LocalStorageService.kDouyinStreamAuthEnabled] ?? false,
      'searchAuthEnabled':
          settings[LocalStorageService.kDouyinSearchAuthEnabled] ?? false,
      'danmakuAuthEnabled':
          settings[LocalStorageService.kDouyinDanmakuAuthEnabled] ?? false,
    };
  }

  /// 保留 Cookie 的域、路径及有效期；恢复后立即更新请求提供器和界面。
  /// 返回因凭据缺失或过期而没有恢复开启的授权用途。
  Future<List<String>> importAccount(Map<String, dynamic> data) async {
    if (data['version'] != 1) {
      throw const FormatException('不支持的抖音账号备份版本');
    }
    final manualCookie = data['cookie'];
    final authorization = data['authorization'];
    if (manualCookie is! String || authorization is! Map) {
      throw const FormatException('抖音账号备份格式不正确');
    }
    final requested = {
      DouyinAuthorizationUse.stream: data['streamAuthEnabled'],
      DouyinAuthorizationUse.search: data['searchAuthEnabled'],
      DouyinAuthorizationUse.danmaku: data['danmakuAuthEnabled'],
    };
    if (requested.values.any((value) => value is! bool)) {
      throw const FormatException('抖音账号授权开关格式不正确');
    }
    final savedCookies = authorization['cookies'] ?? const {};
    if (savedCookies is! Map ||
        (authorization['version'] != null && authorization['version'] != 1)) {
      throw const FormatException('抖音登录 Cookie 备份格式不正确');
    }
    final snapshot = <String, List<Map<String, dynamic>>>{};
    for (final entry in savedCookies.entries) {
      if (!authorizationUrls.contains(entry.key)) continue;
      if (entry.value is! List) {
        throw const FormatException('抖音登录 Cookie 列表格式不正确');
      }
      final cookies = <Map<String, dynamic>>[];
      for (final value in entry.value as List) {
        if (value is! Map ||
            value['name'] is! String ||
            value['value'] is! String ||
            (value['name'] as String).isEmpty ||
            (value['name'] as String).contains(RegExp(r'[\s=;,]')) ||
            (value['value'] as String).contains(RegExp(r'[\r\n;]')) ||
            (value['expiresDate'] != null && value['expiresDate'] is! num)) {
          throw const FormatException('抖音登录 Cookie 字段格式不正确');
        }
        cookies.add(Map<String, dynamic>.from(value));
      }
      snapshot[entry.key as String] = cookies;
    }

    final savedAuthorization = {
      ...Map<String, dynamic>.from(authorization),
      'version': 1,
      'cookies': snapshot,
    };
    // 全部校验完成后再写入；不能让旧开关在新凭据尚未就绪时生效。
    for (final use in DouyinAuthorizationUse.values) {
      await setAuthorizationEnabled(use, false);
    }
    await LocalStorageService.instance
        .setValue(LocalStorageService.kDouyinAuthorization, savedAuthorization);
    _cookies = snapshot;
    _manualAuthorization = savedAuthorization['source'] == 'manual';
    _updateAuthorizationState();
    await setCookie(manualCookie);
    final disabled = <String>[];
    for (final use in DouyinAuthorizationUse.values) {
      if (requested[use] != true) continue;
      final issue = _authorizationIssue(use);
      if (issue == null) {
        await setAuthorizationEnabled(use, true);
      } else {
        disabled.add('${_authorizationLabel(use)}（$issue）');
      }
    }
    authorizationRevision.value++;
    return disabled;
  }

  void setSite() {
    final site = Sites.allSites[Constant.kDouyin]!.liveSite as DouyinSite;
    site.cookie = cookie;
    site.searchDiagnosticLogger = debugPrint;
    site.streamCookieProvider = () async => streamAuthEnabled.value
        ? _authorizedCookie(DouyinAuthorizationUse.stream)
        : '';
    site.danmakuCookieProvider = () async => danmakuAuthEnabled.value
        ? _authorizedCookie(DouyinAuthorizationUse.danmaku)
        : '';
    site.searchCookieProvider = () async => requireSearchAuthorization();
    site.searchCookieProviderForUrl = _searchCookieForUrl;
  }

  static bool _usable(Map<String, dynamic> cookie) {
    if (cookie['name'] is! String ||
        cookie['value'] is! String ||
        (cookie['value'] as String).isEmpty) {
      return false;
    }
    final expires = cookie['expiresDate'];
    return expires is! num ||
        expires < 0 ||
        expires > DateTime.now().millisecondsSinceEpoch;
  }

  static bool _isSessionCookie(Map<String, dynamic> cookie) =>
      _sessionNames.contains(cookie['name']) && _usable(cookie);

  static bool _hasSession(Iterable<Map<String, dynamic>> cookies) =>
      cookies.any(_isSessionCookie);

  static List<(String, String)> _sessionCookies(
          Iterable<Map<String, dynamic>> cookies) =>
      [
        for (final cookie in cookies)
          if (_isSessionCookie(cookie))
            (cookie['name'] as String, cookie['value'] as String),
      ];

  void _updateAuthorizationState() {
    _webSearchCookies.clear();
    hasAuthorization.value = _hasSession([
      ...?_cookies['https://www.douyin.com/'],
      ...?_cookies['https://live.douyin.com/'],
    ]);
    authorizationCookieCount.value = {
      for (final group in _cookies.entries)
        for (final cookie in group.value)
          if (_usable(cookie))
            '${Uri.parse(group.key).host}:${cookie['name']}:${cookie['domain']}:${cookie['path']}',
    }.length;
  }

  String get manualCookieInput {
    final saved = _cookies['https://www.douyin.com/'];
    if (saved == null || saved.isEmpty) return cookie;
    return saved
        .where(_usable)
        .map((cookie) => '${cookie['name']}=${cookie['value']}')
        .join('; ');
  }

  String _authorizationLabel(DouyinAuthorizationUse use) => switch (use) {
        DouyinAuthorizationUse.stream => '取流授权',
        DouyinAuthorizationUse.search => '搜索授权',
        DouyinAuthorizationUse.danmaku => '弹幕授权',
      };

  String _authorizationUrl(DouyinAuthorizationUse use) =>
      use == DouyinAuthorizationUse.search
          ? 'https://www.douyin.com/'
          : 'https://live.douyin.com/';

  /// 与实际请求共用校验：缺字段与已过期分别提示，不要求可动态生成的 msToken/fp。
  String? _authorizationIssue(DouyinAuthorizationUse use) {
    final saved = _cookies[_authorizationUrl(use)] ?? [];
    final usable = saved.where(_usable).toList();
    final issues = <String>[];
    if (!_hasSession(usable)) {
      final hadSession = saved.any((cookie) =>
          _sessionNames.contains(cookie['name']) &&
          '${cookie['value'] ?? ''}'.isNotEmpty);
      issues.add(hadSession
          ? '登录凭证已过期（sessionid/sessionid_ss/sid_tt）'
          : '缺少登录凭证 sessionid（或 sessionid_ss、sid_tt）');
    }
    if (use != DouyinAuthorizationUse.search &&
        !usable.any((cookie) => cookie['name'] == 'ttwid')) {
      final hadTtwid = saved.any((cookie) =>
          cookie['name'] == 'ttwid' && '${cookie['value'] ?? ''}'.isNotEmpty);
      issues.add(hadTtwid ? 'ttwid 已过期' : '缺少 ttwid');
    }
    return issues.isEmpty ? null : issues.join('；');
  }

  List<Map<String, dynamic>> _authorizedCookies(DouyinAuthorizationUse use) {
    final issue = _authorizationIssue(use);
    if (issue != null) {
      throw CoreError(
          '${_authorizationLabel(use)}不可用：Cookie $issue。请到账号管理更新 Cookie');
    }
    return _cookies[_authorizationUrl(use)] ?? [];
  }

  String _authorizedCookie(DouyinAuthorizationUse use) =>
      _cookieHeader(_authorizedCookies(use));

  String _cookieHeader(Iterable<Map<String, dynamic>> cookies) => cookies
      .where(_usable)
      .map((cookie) => '${cookie['name']}=${cookie['value']}')
      .join('; ');

  String requireSearchAuthorization({Uri? url}) =>
      _cookieHeader(_savedSearchCookies(url).cookies);

  ({List<Map<String, dynamic>> cookies, String source}) _savedSearchCookies(
      Uri? url) {
    if (!searchAuthEnabled.value) {
      throw CoreError('请到账号管理的“抖音直播”完成网页登录授权，并启用搜索授权');
    }
    final endpointCookies = _cookies[url?.toString()];
    return endpointCookies != null && _hasSession(endpointCookies)
        ? (cookies: endpointCookies, source: '接口')
        : (
            cookies: _authorizedCookies(DouyinAuthorizationUse.search),
            source: '首页'
          );
  }

  Future<String> _searchCookieForUrl(Uri url) async {
    var current = const <Map<String, dynamic>>[];
    if (searchAuthEnabled.value &&
        !_manualAuthorization &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        authorizationUrls.contains(url.toString())) {
      final snapshot = _cookies;
      final cookies =
          await (_webSearchCookies[url] ??= _readWebSearchCookies(url));
      if (identical(snapshot, _cookies)) current = cookies;
    }

    final saved = _savedSearchCookies(url);
    final savedHeader = _cookieHeader(saved.cookies);
    final savedSession = _sessionCookies(saved.cookies);
    final useCurrent = savedSession.isNotEmpty &&
        listEquals(savedSession, _sessionCookies(current));
    final header = useCurrent ? _cookieHeader(current) : savedHeader;
    if (url.path.endsWith('/search/')) {
      final source = useCurrent
          ? '本机网页登录（${header == savedHeader ? '与保存一致' : '有更新'}）'
          : saved.source;
      debugPrint('[抖音搜索] 授权快照=$source');
    }
    return header;
  }

  Future<List<Map<String, dynamic>>> _readWebSearchCookies(Uri url) async {
    try {
      final cookies = await CookieManager.instance()
          .getCookies(url: WebUri(url.toString()))
          .timeout(const Duration(seconds: 2));
      return [for (final cookie in cookies) cookie.toJson()];
    } catch (_) {
      return const [];
    }
  }

  /// 保存完整 Cookie 及来源浏览器信息，保存动作不会自动打开任何用途开关。
  Future<void> saveAuthorization(Map<String, List<Cookie>> cookies) async {
    if (!_hasSession([
      for (final cookie in cookies['https://www.douyin.com/'] ?? <Cookie>[])
        cookie.toJson(),
      for (final cookie in cookies['https://live.douyin.com/'] ?? <Cookie>[])
        cookie.toJson(),
    ])) {
      throw CoreError('尚未读取到登录凭证 sessionid（或 sessionid_ss、sid_tt），请完成登录后再保存');
    }
    await _saveAuthorizationCookies(cookies);
  }

  Future<void> _saveAuthorizationCookies(
    Map<String, List<Cookie>> cookies, {
    bool manual = false,
  }) async {
    final snapshot = <String, List<Map<String, dynamic>>>{
      for (final entry in cookies.entries)
        if (authorizationUrls.contains(entry.key))
          entry.key: [for (final cookie in entry.value) cookie.toJson()],
    };
    await LocalStorageService.instance
        .setValue(LocalStorageService.kDouyinAuthorization, {
      'version': 1,
      'userAgent': DouyinSite.kDefaultUserAgent,
      'source': manual ? 'manual' : 'webview',
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'cookies': snapshot,
    });
    _cookies = snapshot;
    _manualAuthorization = manual;
    _updateAuthorizationState();
    // 更换为不完整 Cookie 时，不能留下已开启但实际无效的用途开关。
    for (final use in DouyinAuthorizationUse.values) {
      if (_authorizationIssue(use) != null) {
        await setAuthorizationEnabled(use, false);
      }
    }
    authorizationRevision.value++;
  }

  Future<bool> saveManualCookie(String input) async {
    var value = input
        .trim()
        .replaceFirst(RegExp(r'^cookie\s*:\s*', caseSensitive: false), '');
    if (value.isEmpty) throw CoreError('Cookie 不能为空');
    if (!value.contains('=') && !value.contains(';')) value = 'ttwid=$value';
    final normalized = normalizeCookie(value);
    final cookies = <Cookie>[];
    for (final part in normalized.split(';')) {
      final separator = part.indexOf('=');
      if (separator <= 0) continue;
      final name = part.substring(0, separator).trim();
      if (name.contains(RegExp(r'[\s,:]'))) {
        throw CoreError('Cookie 字段名格式不正确，请粘贴完整的 Cookie 请求头内容');
      }
      cookies.add(Cookie(
          name: name,
          value: part.substring(separator + 1),
          domain: '.douyin.com',
          path: '/',
          isSecure: true));
    }
    if (cookies.isEmpty) throw CoreError('未找到有效的 Cookie 字段，请检查输入内容');
    await _saveAuthorizationCookies(
      {for (final url in authorizationUrls) url: cookies},
      manual: true,
    );
    final ttwid = cookieValue(normalized, 'ttwid');
    await setCookie(ttwid.isEmpty ? '' : 'ttwid=$ttwid');
    return hasAuthorization.value;
  }

  Future<void> setAuthorizationEnabled(
      DouyinAuthorizationUse use, bool enabled) async {
    if (enabled) {
      final issue = _authorizationIssue(use);
      if (issue != null) {
        throw CoreError('无法开启${_authorizationLabel(use)}：Cookie $issue');
      }
    }
    final (key, state) = switch (use) {
      DouyinAuthorizationUse.stream => (
          LocalStorageService.kDouyinStreamAuthEnabled,
          streamAuthEnabled
        ),
      DouyinAuthorizationUse.search => (
          LocalStorageService.kDouyinSearchAuthEnabled,
          searchAuthEnabled
        ),
      DouyinAuthorizationUse.danmaku => (
          LocalStorageService.kDouyinDanmakuAuthEnabled,
          danmakuAuthEnabled
        ),
    };
    await LocalStorageService.instance.setValue(key, enabled);
    state.value = enabled;
  }

  Future<void> setCookie(String cookie) async {
    await LocalStorageService.instance
        .setValue(LocalStorageService.kDouyinCookie, cookie);
    this.cookie = cookie;
    hasCookie.value = cookie.isNotEmpty;
    setSite();
  }

  Future<bool> restoreDefaultTtwid() async {
    for (final use in DouyinAuthorizationUse.values) {
      await setAuthorizationEnabled(use, false);
    }
    await LocalStorageService.instance
        .removeValue(LocalStorageService.kDouyinAuthorization);
    _cookies = {};
    _manualAuthorization = false;
    _updateAuthorizationState();
    authorizationRevision.value++;
    await setCookie('');
    final site = Sites.allSites[Constant.kDouyin]!.liveSite as DouyinSite;
    return await site.refreshGuestTtwid() != null;
  }
}
