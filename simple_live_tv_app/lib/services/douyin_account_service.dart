import 'package:get/get.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_tv_app/app/constant.dart';
import 'package:simple_live_tv_app/app/sites.dart';
import 'package:simple_live_tv_app/services/local_storage_service.dart';

/// 与手机端保持一致的同步授权用途。
enum DouyinAuthorizationUse { stream, search, danmaku }

/// 接收手机端同步的抖音完整账号，并将授权即时应用到共享站点。
class DouyinAccountService extends GetxService {
  static DouyinAccountService get instance => Get.find<DouyinAccountService>();

  static const authorizationUrls = {
    'https://www.douyin.com/',
    'https://www.douyin.com/aweme/v1/web/discover/search/',
    'https://www.douyin.com/aweme/v1/web/live/search/',
    'https://www.douyin.com/aweme/v1/web/user/profile/other/',
    'https://live.douyin.com/',
    'https://live.douyin.com/webcast/room/web/enter/',
    'https://live.douyin.com/webcast/im/fetch/',
    'https://sso.douyin.com/',
  };

  static const _sessionNames = {'sessionid', 'sessionid_ss', 'sid_tt'};

  String cookie = '';
  bool streamAuthEnabled = false;
  bool searchAuthEnabled = false;
  bool danmakuAuthEnabled = false;
  Map<String, List<Map<String, dynamic>>> _cookies = {};
  Map<String, String> _searchBrowser = {};

  @override
  void onInit() {
    final storage = LocalStorageService.instance;
    final rawCookie = storage.settingsBox.get(
      LocalStorageService.kDouyinCookie,
      defaultValue: '',
    );
    cookie = rawCookie is String ? rawCookie : '';

    final rawAuthorization = storage.settingsBox.get(
      LocalStorageService.kDouyinAuthorization,
      defaultValue: <String, dynamic>{},
    );
    // 恢复时也使用导入校验，旧版或损坏的快照不能意外开启授权。
    if (rawAuthorization is Map) {
      try {
        _cookies = _readCookies(rawAuthorization);
        _searchBrowser =
            DouyinSearchBrowser.sanitize(rawAuthorization['searchBrowser']);
      } on FormatException {
        _cookies = {};
      }
    }

    streamAuthEnabled = storage.settingsBox.get(
              LocalStorageService.kDouyinStreamAuthEnabled,
              defaultValue: false,
            ) ==
            true &&
        _authorizationIssue(DouyinAuthorizationUse.stream, _cookies) == null;
    searchAuthEnabled = storage.settingsBox.get(
              LocalStorageService.kDouyinSearchAuthEnabled,
              defaultValue: false,
            ) ==
            true &&
        _authorizationIssue(DouyinAuthorizationUse.search, _cookies) == null;
    danmakuAuthEnabled = storage.settingsBox.get(
              LocalStorageService.kDouyinDanmakuAuthEnabled,
              defaultValue: false,
            ) ==
            true &&
        _authorizationIssue(DouyinAuthorizationUse.danmaku, _cookies) == null;
    _setSite();
    super.onInit();
  }

  /// 导入与手机端相同的版本化账号结构。
  ///
  /// 返回凭据缺失或过期、因此没有恢复开启的授权用途；原始 Cookie 不写入日志。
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

    final snapshot = _readCookies(authorization);

    final savedAuthorization = {
      ...Map<String, dynamic>.from(authorization),
      'version': 1,
      'cookies': snapshot,
      'searchBrowser':
          DouyinSearchBrowser.sanitize(authorization['searchBrowser']),
    };
    final enabled = <DouyinAuthorizationUse, bool>{};
    final disabled = <String>[];
    for (final use in DouyinAuthorizationUse.values) {
      if (requested[use] != true) {
        enabled[use] = false;
        continue;
      }
      final issue = _authorizationIssue(use, snapshot);
      if (issue == null) {
        enabled[use] = true;
      } else {
        enabled[use] = false;
        disabled.add('${_authorizationLabel(use)}（$issue）');
      }
    }

    // 一次写入完整授权状态，避免只保存部分 Cookie 或留下旧开关。
    await LocalStorageService.instance.settingsBox.putAll({
      LocalStorageService.kDouyinCookie: manualCookie,
      LocalStorageService.kDouyinAuthorization: savedAuthorization,
      LocalStorageService.kDouyinStreamAuthEnabled:
          enabled[DouyinAuthorizationUse.stream],
      LocalStorageService.kDouyinSearchAuthEnabled:
          enabled[DouyinAuthorizationUse.search],
      LocalStorageService.kDouyinDanmakuAuthEnabled:
          enabled[DouyinAuthorizationUse.danmaku],
    });

    cookie = manualCookie;
    _cookies = snapshot;
    _searchBrowser =
        Map<String, String>.from(savedAuthorization['searchBrowser'] as Map);
    streamAuthEnabled = enabled[DouyinAuthorizationUse.stream]!;
    searchAuthEnabled = enabled[DouyinAuthorizationUse.search]!;
    danmakuAuthEnabled = enabled[DouyinAuthorizationUse.danmaku]!;
    _setSite();
    return disabled;
  }

  /// 按原 URL 保存完整快照，不合并 SSO、搜索站和直播站的 Cookie。
  static Map<String, List<Map<String, dynamic>>> _readCookies(
      Map authorization) {
    final rawCookies = authorization['cookies'] ?? const {};
    if (authorization.keys.any((key) => key is! String) ||
        rawCookies is! Map ||
        (authorization['version'] != null && authorization['version'] != 1)) {
      throw const FormatException('抖音登录 Cookie 备份格式不正确');
    }
    final snapshot = <String, List<Map<String, dynamic>>>{};
    for (final entry in rawCookies.entries) {
      if (!authorizationUrls.contains(entry.key)) continue;
      if (entry.value is! List) {
        throw const FormatException('抖音登录 Cookie 列表格式不正确');
      }
      final cookies = <Map<String, dynamic>>[];
      for (final value in entry.value as List) {
        if (value is! Map ||
            value.keys.any((key) => key is! String) ||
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
    return snapshot;
  }

  void _setSite() {
    final site = Sites.allSites[Constant.kDouyin]!.liveSite as DouyinSite;
    site.cookie = cookie;
    site.streamCookieProvider = () async => streamAuthEnabled
        ? _authorizedCookie(DouyinAuthorizationUse.stream)
        : '';
    site.searchCookieProvider = () async {
      if (!searchAuthEnabled) {
        throw CoreError('请在手机端启用抖音搜索授权后重新同步账号');
      }
      return _authorizedCookie(DouyinAuthorizationUse.search);
    };
    site.searchBrowserProvider = _searchBrowser.isEmpty
        ? null
        : () async {
            _requireSearchAuthorization();
            return Map<String, String>.from(_searchBrowser);
          };
    site.searchRequestCookieProvider = (path) async {
      _requireSearchAuthorization();
      final url = 'https://www.douyin.com$path';
      if (!authorizationUrls.contains(url) ||
          !path.startsWith('/aweme/v1/web/')) {
        throw CoreError('不支持的抖音搜索授权地址');
      }
      return (_cookies[url] ?? _cookies['https://www.douyin.com/'] ?? [])
          .where(_usable)
          .map((cookie) => '${cookie['name']}=${cookie['value']}')
          .join('; ');
    };
    site.danmakuCookieProvider = () async => danmakuAuthEnabled
        ? _authorizedCookie(DouyinAuthorizationUse.danmaku)
        : '';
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

  void _requireSearchAuthorization() {
    if (!searchAuthEnabled) {
      throw CoreError('请在手机端启用抖音搜索授权后重新同步账号');
    }
    _authorizedCookie(DouyinAuthorizationUse.search);
  }

  static bool _hasSession(Iterable<Map<String, dynamic>> cookies) =>
      cookies.any(
        (cookie) => _usable(cookie) && _sessionNames.contains(cookie['name']),
      );

  static String _authorizationUrl(DouyinAuthorizationUse use) =>
      use == DouyinAuthorizationUse.search
          ? 'https://www.douyin.com/'
          : 'https://live.douyin.com/';

  String? _authorizationIssue(
    DouyinAuthorizationUse use,
    Map<String, List<Map<String, dynamic>>> snapshot,
  ) {
    final saved = snapshot[_authorizationUrl(use)] ?? [];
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

  String _authorizedCookie(DouyinAuthorizationUse use) {
    final issue = _authorizationIssue(use, _cookies);
    if (issue != null) {
      final label = _authorizationLabel(use);
      throw CoreError('$label不可用：Cookie $issue。请在手机端更新授权并重新同步');
    }
    return (_cookies[_authorizationUrl(use)] ?? [])
        .where(_usable)
        .map((cookie) => '${cookie['name']}=${cookie['value']}')
        .join('; ');
  }

  static String _authorizationLabel(DouyinAuthorizationUse use) =>
      switch (use) {
        DouyinAuthorizationUse.stream => '取流授权',
        DouyinAuthorizationUse.search => '搜索授权',
        DouyinAuthorizationUse.danmaku => '弹幕授权',
      };
}
