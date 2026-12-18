import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/services/douyu_web_login.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

typedef _BrowserAuthorization = ({
  Map<String, dynamic> credentials,
  List<Map<String, dynamic>> cookies,
  Set<String> tickets,
});

/// 斗鱼普通播放票据与独立直链授权。
class DouyuAccountService extends GetxService {
  static DouyuAccountService get instance => Get.find<DouyuAccountService>();

  static const storageKeys = {
    LocalStorageService.kDouyuAuth,
    LocalStorageService.kDouyuAuthorization,
    LocalStorageService.kDouyuRenewalCredentials,
  };
  static const _cookieNames = {
    'dy_auth',
    ...DouyuProjectionSession.requiredCookies,
  };
  static const _renewalCookieNames = {'LTP0', 'dy_did'};
  static const _renewalWindow = Duration(minutes: 1);
  static const _renewSuccessBackoff = Duration(minutes: 1);
  static const _renewFailureBackoff = Duration(minutes: 5);
  static final _uidPattern = RegExp(r'^[1-9][0-9]*$');
  static final _invalidCookieValue = RegExp(r'[\x00-\x20\x7f-\uffff;,\\]');

  Map<String, dynamic> _authorization = {};
  Map<String, dynamic> _renewalCredentials = {};
  Future<bool>? _renewalInFlight;
  DateTime? _renewalCooldownUntil;
  Future<void> _accountWrite = Future<void>.value();
  int _pendingAccountWrites = 0;
  final hasProjectionAuthorization = false.obs;
  int authorizationRevision = 0;

  /// 用户修改、换号或退出时递增，同一账号自动续期沿用原值。
  int accountEpoch = 0;

  /// dy_auth 票据原文
  var auth = "";

  /// 是否有可用的 dy_auth
  var hasAuth = false.obs;

  /// 票据是否已被验证失效
  ///
  /// 取流时如果发现「带了 dy_auth 却仍然被降档 / expire 不为 0」，
  /// 就把这里置 true，界面据此提示用户重新登录。
  var authInvalid = false.obs;

  @override
  void onInit() {
    auth = LocalStorageService.instance.getValue(
      LocalStorageService.kDouyuAuth,
      "",
    );
    final saved = LocalStorageService.instance
        .getValue<dynamic>(LocalStorageService.kDouyuAuthorization, null);
    if (saved is Map && saved['version'] == 1 && saved['auth'] == auth) {
      try {
        _authorization = _validatedAuthorization(saved, auth);
      } on FormatException {
        _authorization = {};
      }
    }
    final renewal = LocalStorageService.instance
        .getValue<dynamic>(LocalStorageService.kDouyuRenewalCredentials, null);
    if (renewal is Map) {
      _renewalCredentials = _validatedRenewal(renewal, auth, _authorization);
    }
    hasAuth.value = auth.isNotEmpty;
    hasProjectionAuthorization.value = projectionAuthorizationIssue == null;
    _applyToSite();
    super.onInit();
  }

  /// 把票据同步到 DouyuSite
  void _applyToSite() {
    try {
      final site = Sites.allSites[Constant.kDouyu]?.liveSite;
      if (site is DouyuSite) {
        site.dyAuth = auth;
        site.onBeforePlayback = ensureFreshAuthorization;
        site.playbackAccountEpoch = () => accountEpoch;
        site.onAuthExpired = (rejectedAuth) async {
          final epoch = accountEpoch;
          final renewed = await renewAuthorization(rejectedAuth: rejectedAuth);
          return renewed && epoch == accountEpoch ? auth : null;
        };
      }
    } catch (e) {
      Log.logPrint(e);
    }
  }

  /// 保存普通播放票据，整行 Cookie 同时保留独立直链授权字段。
  /// 纯 dy_auth 输入用于兼容旧配置，并清除此前的直链授权快照。
  Future<void> setAuth(String value) =>
      _setAuth(value, readRenewalCookies: true);

  Future<void> _setAuth(String value,
      {required bool readRenewalCookies}) async {
    final parsed = parseAuth(value);
    if (value.trim().isNotEmpty && parsed.isEmpty) {
      throw const FormatException('未识别到 dy_auth，请检查输入内容');
    }
    final records = <Map<String, dynamic>>[];
    final normalized = normalizeCookie(value
        .trim()
        .replaceFirst(RegExp(r'^cookie\s*:\s*', caseSensitive: false), ''));
    if (cookieValue(normalized, 'dy_auth').isNotEmpty) {
      for (final name in {
        ..._cookieNames,
        if (readRenewalCookies) ..._renewalCookieNames,
      }) {
        final cookie = cookieValue(normalized, name);
        if (cookie.isNotEmpty) records.add({'name': name, 'value': cookie});
      }
    }
    final saved = records.isEmpty
        ? <String, dynamic>{}
        : _validatedAuthorization({
            'version': 1,
            'auth': parsed,
            'savedAt': DateTime.now().millisecondsSinceEpoch,
            'cookies': records,
          }, parsed);
    final renewal =
        _renewalFromRecords(records, parsed, _authorizationUid(saved));
    await _saveAccount(parsed, saved,
        renewal: renewal.isNotEmpty ? renewal : null);
  }

  Future<void> clearAuth() => _saveAccount('', {});

  String get manualCookieInput {
    final values = _usableCookies(_authorization);
    if (values.isEmpty) return auth;
    return values.entries
        .map((entry) => '${entry.key}=${entry.value}')
        .join('; ');
  }

  static Map<String, String> _usableCookies(Map authorization) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return {
      for (final record in _cookieRecords(authorization))
        if (record['name'] is String &&
            record['value'] is String &&
            !_expiresBy(record['expiresDate'], now))
          record['name'] as String: record['value'] as String,
    };
  }

  static Iterable<Map> _cookieRecords(Map authorization) =>
      (authorization['cookies'] as List? ?? const []).whereType<Map>();

  static bool _expiresBy(Object? expiration, int deadline) =>
      expiration is num && expiration > 0 && expiration <= deadline;

  String? get projectionAuthorizationIssue =>
      DouyuProjectionSession.fromCookies(_usableCookies(_authorization))
          .validationIssue;

  DouyuProjectionSession requireProjectionSession() {
    if (_pendingAccountWrites > 0) {
      throw CoreError('斗鱼授权正在更新，请稍后重试');
    }
    final session =
        DouyuProjectionSession.fromCookies(_usableCookies(_authorization));
    final issue = session.validationIssue;
    hasProjectionAuthorization.value = issue == null;
    if (issue != null) {
      throw CoreError('斗鱼直链授权不可用，请到账号管理重新授权以补全直链授权信息');
    }
    return session;
  }

  Future<void> _saveAccount(
    String nextAuth,
    Map<String, dynamic> authorization, {
    Map<String, dynamic>? renewal,
    int? expectedEpoch,
    bool clearInvalid = true,
  }) {
    if (expectedEpoch == null) {
      accountEpoch++;
      _renewalInFlight = null;
      _renewalCooldownUntil = null;
    }
    authorizationRevision++;
    _pendingAccountWrites++;
    // 按调用顺序落盘，后续失败时仍保留最近一次成功保存的账号。
    final operation = _accountWrite.then((_) async {
      try {
        if (expectedEpoch != null && expectedEpoch != accountEpoch) return;
        final credentials =
            renewal ?? _retainedRenewal(nextAuth, authorization);
        await LocalStorageService.instance.settingsBox.putAll({
          LocalStorageService.kDouyuAuth: nextAuth,
          LocalStorageService.kDouyuAuthorization: authorization,
          LocalStorageService.kDouyuRenewalCredentials: credentials,
        });
        auth = nextAuth;
        _authorization = authorization;
        _renewalCredentials = credentials;
        hasAuth.value = auth.isNotEmpty;
        if (clearInvalid) authInvalid.value = false;
        hasProjectionAuthorization.value = projectionAuthorizationIssue == null;
        _applyToSite();
      } finally {
        _pendingAccountWrites--;
        authorizationRevision++;
      }
    });
    // 失败交给本次调用方，下一次保存仍可继续。
    _accountWrite = operation.then<void>((_) {},
        onError: (Object error, StackTrace stackTrace) {});
    return operation;
  }

  Future<void> saveAuthorization(List<Map<String, dynamic>> cookies) async {
    final selected = [
      for (final cookie in cookies)
        if (_cookieNames.contains(cookie['name']))
          Map<String, dynamic>.from(cookie),
    ];
    final values = _usableCookies({'cookies': selected});
    final nextAuth = values['dy_auth'];
    if (nextAuth == null || nextAuth.isEmpty) {
      throw CoreError('尚未读取到斗鱼登录票据，请完成登录后重试');
    }
    final saved = _validatedAuthorization({
      'version': 1,
      'auth': nextAuth,
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'cookies': selected,
    }, nextAuth);
    if (DouyuProjectionSession.fromCookies(_usableCookies(saved))
            .validationIssue !=
        null) {
      throw CoreError('直链授权字段尚未齐全，请完成斗鱼网页登录后重试');
    }
    final revision = authorizationRevision;
    var renewal = _renewalFromRecords(cookies, nextAuth, values['acf_uid']);
    if (renewal.isEmpty) {
      final browser = await _readBrowserAuthorization(
          accountEpoch, nextAuth, values['acf_uid']!);
      if (revision != authorizationRevision) {
        throw CoreError('斗鱼账号已更新，请重试授权');
      }
      renewal = browser.credentials;
    }
    await _saveAccount(nextAuth, saved,
        renewal: renewal.isNotEmpty ? renewal : null,
        clearInvalid: nextAuth != auth);
  }

  Map<String, dynamic> exportAccount() => {
        'version': 1,
        'auth': auth,
        'authorization': _authorization.isEmpty
            ? <String, dynamic>{}
            : _validatedAuthorization(_authorization, auth),
      };

  static Map<String, dynamic>? accountFromSettings(Map settings) {
    if (!settings.containsKey(LocalStorageService.kDouyuAuth) &&
        !settings.containsKey(LocalStorageService.kDouyuAuthorization)) {
      return null;
    }
    return {
      'version': 1,
      'auth': settings[LocalStorageService.kDouyuAuth] ?? '',
      'authorization': settings[LocalStorageService.kDouyuAuthorization] ?? {},
    };
  }

  Future<void> importAccount(Map<String, dynamic> data) async {
    if (data['version'] != null && data['version'] != 1) {
      throw const FormatException('不支持的斗鱼账号备份版本');
    }
    final nextAuth = data['auth'] ?? '';
    if (nextAuth is! String) {
      throw const FormatException('斗鱼账号票据格式不正确');
    }
    final saved = data['authorization'];
    if (saved == null) {
      await _setAuth(nextAuth, readRenewalCookies: false);
      return;
    }
    if (saved is! Map) {
      throw const FormatException('斗鱼直链授权格式不正确');
    }
    if (saved.isEmpty) {
      await _setAuth(nextAuth, readRenewalCookies: false);
      return;
    }
    final authorization = _validatedAuthorization(saved, nextAuth);
    await _saveAccount(nextAuth, authorization);
  }

  static Map<String, dynamic> _validatedAuthorization(
      Map saved, String expectedAuth) {
    if (saved['version'] != 1 ||
        saved['auth'] != expectedAuth ||
        saved['cookies'] is! List) {
      throw const FormatException('斗鱼直链授权与账号票据不匹配');
    }
    final records = <Map<String, dynamic>>[];
    for (final value in saved['cookies'] as List) {
      if (value is! Map ||
          value['name'] is! String ||
          value['value'] is! String ||
          (value['value'] as String).contains(RegExp(r'[\r\n;]')) ||
          (value['expiresDate'] != null && value['expiresDate'] is! num)) {
        throw const FormatException('斗鱼直链授权字段格式不正确');
      }
      if (!_cookieNames.contains(value['name'])) continue;
      if (records.any((record) => record['name'] == value['name'])) {
        throw const FormatException('斗鱼直链授权包含重复字段');
      }
      records.add(Map<String, dynamic>.from(value));
    }
    final dyAuth = records.where((value) => value['name'] == 'dy_auth');
    if (dyAuth.length != 1 || dyAuth.single['value'] != expectedAuth) {
      throw const FormatException('斗鱼直链授权与账号票据不匹配');
    }
    return {
      'version': 1,
      'auth': expectedAuth,
      'savedAt': saved['savedAt'],
      'cookies': records,
    };
  }

  static Map<String, dynamic> _renewalFromRecords(
      Iterable<Map> records, String expectedAuth, String? uid) {
    if (!_validCookieValue(expectedAuth) ||
        uid == null ||
        !_uidPattern.hasMatch(uid)) {
      return {};
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final selected = <String, Map<String, dynamic>>{};
    for (final record in records) {
      final name = record['name'];
      if (name is! String || !_renewalCookieNames.contains(name)) continue;
      final value = record['value'];
      final expiration = record['expiresDate'];
      if (selected.containsKey(name) ||
          value is! String ||
          !_validCookieValue(value) ||
          (expiration != null &&
              (expiration is! num || !expiration.isFinite)) ||
          _expiresBy(expiration, now)) {
        return {};
      }
      selected[name] = {
        'name': name,
        'value': value,
        if (expiration != null) 'expiresDate': expiration,
      };
    }
    if (selected.length != _renewalCookieNames.length) return {};
    return {
      'version': 1,
      'auth': expectedAuth,
      'uid': uid,
      for (final entry in selected.entries) entry.key: entry.value['value'],
      'cookies': selected.values.toList(),
    };
  }

  static bool _validCookieValue(String value) =>
      value.isNotEmpty && !_invalidCookieValue.hasMatch(value);

  // 过期的旧 UID 仍可绑定本机已有账号。取流仍使用有效期检查后的字段。
  static String? _authorizationUid(Map authorization) {
    final uid = _cookieRecords(authorization)
        .where((record) => record['name'] == 'acf_uid')
        .firstOrNull?['value'];
    return uid is String && _uidPattern.hasMatch(uid) ? uid : null;
  }

  static Map<String, dynamic> _validatedRenewal(
      Map saved, String expectedAuth, Map authorization) {
    final uid = _authorizationUid(authorization);
    if (saved['version'] != 1 ||
        saved['auth'] != expectedAuth ||
        saved['uid'] != uid ||
        saved['cookies'] is! List) {
      return {};
    }
    final credentials =
        _renewalFromRecords(_cookieRecords(saved), expectedAuth, uid);
    if (_renewalCookieNames.any((name) => credentials[name] != saved[name])) {
      return {};
    }
    return credentials;
  }

  Map<String, dynamic> _retainedRenewal(String nextAuth, Map authorization) {
    final local = _validatedRenewal(_renewalCredentials, auth, _authorization);
    return _validatedRenewal(
        {...local, 'auth': nextAuth}, nextAuth, authorization);
  }

  /// 仅长期凭据允许跨域收集。播放和直链授权必须来自同一份完整快照。
  Future<_BrowserAuthorization> _readBrowserAuthorization(
      int epoch, String expectedAuth, String expectedUid,
      {Set<String> previousTickets = const {}}) async {
    final merged = <String, Map<String, dynamic>>{};
    var accountMatched = false;
    var complete = <Map<String, dynamic>>[];
    final tickets = <String>{};
    for (final url in const [
      'https://passport.douyu.com/lapi/passport/iframe/safeAuth',
      'https://passport.douyu.com/',
      'https://www.douyu.com/',
      'https://m.douyu.com/',
      'https://douyu.com/',
    ]) {
      if (epoch != accountEpoch) break;
      List<Cookie> cookies;
      try {
        cookies = await CookieManager.instance().getCookies(url: WebUri(url));
      } catch (_) {
        continue;
      }
      if (epoch != accountEpoch) break;
      final records = [
        for (final cookie in cookies)
          if (cookie.value is String) cookie.toJson(),
      ];
      final values = _usableCookies({'cookies': records});
      final uid = values['acf_uid'];
      final ticket = values['dy_auth'];
      if (ticket != null) tickets.add(ticket);
      // 同账号续期后网页和本机的短期票据可以不同，UID 冲突则不能使用。
      if ((uid != null && uid != expectedUid) ||
          (uid == null && ticket != null && ticket != expectedAuth)) {
        continue;
      }
      if (uid == expectedUid || ticket == expectedAuth) accountMatched = true;
      if (complete.isEmpty &&
          uid == expectedUid &&
          ticket != null &&
          _validCookieValue(ticket) &&
          ticket != expectedAuth &&
          !previousTickets.contains(ticket) &&
          DouyuProjectionSession.fromCookies(values).validationIssue == null) {
        final selected = records
            .where((record) => _cookieNames.contains(record['name']))
            .toList();
        if (selected.length == _cookieNames.length) complete = selected;
      }
      for (final record in records) {
        final name = record['name'];
        if (!_renewalCookieNames.contains(name)) continue;
        final current = merged[name];
        final expiration = record['expiresDate'];
        final usable = record['value'] is String &&
            _validCookieValue(record['value'] as String) &&
            !_expiresBy(expiration, DateTime.now().millisecondsSinceEpoch);
        if (usable && current == null) merged[name] = record;
      }
    }
    return (
      credentials: accountMatched
          ? _renewalFromRecords(merged.values, expectedAuth, expectedUid)
          : <String, dynamic>{},
      cookies: complete,
      tickets: tickets,
    );
  }

  /// 在清晰度请求前刷新已知过期授权，避免原画档位先因旧票据消失。
  Future<void> ensureFreshAuthorization() async {
    final epoch = accountEpoch;
    if (_pendingAccountWrites > 0) await _accountWrite;
    if (epoch != accountEpoch ||
        LiveRequestScope.currentCancelToken?.isCancelled == true) {
      return;
    }
    await _renewIfNeeded(forProjection: false);
  }

  Future<bool> _renewIfNeeded({required bool forProjection}) async {
    if (auth.isEmpty) return false;
    final deadline =
        DateTime.now().millisecondsSinceEpoch + _renewalWindow.inMilliseconds;
    final knownExpiry = _cookieRecords(_authorization).any((record) =>
        (forProjection || record['name'] == 'dy_auth') &&
        _expiresBy(record['expiresDate'], deadline));
    if (authInvalid.value ||
        knownExpiry ||
        (forProjection && projectionAuthorizationIssue != null)) {
      await renewAuthorization();
      return true;
    }
    return false;
  }

  Future<DouyuProjectionSession> prepareProjectionSession() async =>
      (await _prepareProjectionSession(accountEpoch)).session;

  Future<
      ({
        DouyuProjectionSession session,
        Map<String, dynamic> authorization,
        String auth,
        bool attemptedRenewal,
      })> _prepareProjectionSession(int epoch) async {
    _checkProjectionRequest(epoch);
    final attempted = await _renewIfNeeded(forProjection: true);
    _checkProjectionRequest(epoch);
    return (
      session: requireProjectionSession(),
      authorization: _authorization,
      auth: auth,
      attemptedRenewal: attempted,
    );
  }

  void _checkProjectionRequest(int epoch) {
    if (LiveRequestScope.currentCancelToken?.isCancelled == true) {
      throw CoreError('请求已取消');
    }
    if (epoch != accountEpoch) {
      throw CoreError('斗鱼账号已变化，请重新获取直链');
    }
  }

  Future<LivePlayUrl> getProjectionPlayUrls(
      {required String roomId, required LivePlayQuality quality}) async {
    final epoch = accountEpoch;
    final prepared = await _prepareProjectionSession(epoch);
    final site = DouyuSite();
    Future<LivePlayUrl> request(DouyuProjectionSession session) async {
      _checkProjectionRequest(epoch);
      final result = await site.getProjectionPlayUrlsByRoomId(
          roomId: roomId, quality: quality, session: session);
      _checkProjectionRequest(epoch);
      return result;
    }

    try {
      return await request(prepared.session);
    } on DouyuProjectionAuthorizationError {
      _checkProjectionRequest(epoch);
      if (identical(prepared.authorization, _authorization) &&
          (prepared.attemptedRenewal ||
              !await renewAuthorization(rejectedAuth: prepared.auth))) {
        rethrow;
      }
      _checkProjectionRequest(epoch);
      return request(requireProjectionSession());
    }
  }

  /// 并发取流共用一次换票，完成后短暂冷却以限制重复请求。
  Future<bool> renewAuthorization(
      {String? rejectedAuth, bool allowWebRefresh = true}) async {
    if (auth.isEmpty || (rejectedAuth != null && rejectedAuth != auth)) {
      return false;
    }
    final running = _renewalInFlight;
    if (running != null) return running;
    final cooldownUntil = _renewalCooldownUntil;
    if (_pendingAccountWrites > 0 ||
        (cooldownUntil != null && DateTime.now().isBefore(cooldownUntil))) {
      return false;
    }
    final operation = _performRenewal(accountEpoch,
        allowWebRefresh: allowWebRefresh,
        requireNewTicket: rejectedAuth != null ||
            authInvalid.value ||
            _cookieRecords(_authorization).any((record) =>
                record['name'] == 'dy_auth' &&
                _expiresBy(record['expiresDate'],
                    DateTime.now().millisecondsSinceEpoch)));
    _renewalInFlight = operation;
    try {
      return await operation;
    } finally {
      if (identical(_renewalInFlight, operation)) _renewalInFlight = null;
    }
  }

  Future<DouyuAuthRenewalResult?> _renewFromCredentials(
      Map<String, dynamic> credentials,
      String expectedUid,
      Stopwatch elapsed) async {
    if (credentials.isEmpty) {
      Log.d('斗鱼缺少可用的长期授权');
      return null;
    }
    // 直链调用方有 20 秒超时，为后续取流留出时间。
    final remaining = const Duration(seconds: 16) - elapsed.elapsed;
    if (remaining <= Duration.zero) return null;
    const timeout = Duration(seconds: 8);
    try {
      return await DouyuAuthRenewal.renew(
              ltp0: credentials['LTP0'] as String,
              dyDid: credentials['dy_did'] as String,
              expectedUid: expectedUid)
          .timeout(remaining < timeout ? remaining : timeout);
    } catch (_) {
      Log.d('斗鱼接口续期未完成');
      return null;
    }
  }

  Future<bool> _performRenewal(int epoch,
      {required bool allowWebRefresh, required bool requireNewTicket}) async {
    var renewed = false;
    final elapsed = Stopwatch()..start();
    try {
      final expectedUid = _authorizationUid(_authorization);
      if (expectedUid == null) {
        Log.d('斗鱼自动续期缺少可核对的账号信息');
        return false;
      }
      final previousAuth = auth;
      bool isCurrent() => epoch == accountEpoch && _pendingAccountWrites == 0;
      final savedCredentials =
          _validatedRenewal(_renewalCredentials, auth, _authorization);
      final browser =
          await _readBrowserAuthorization(epoch, previousAuth, expectedUid);
      if (!isCurrent()) return false;
      var credentials = browser.credentials.isNotEmpty
          ? browser.credentials
          : savedCredentials;
      var response =
          await _renewFromCredentials(credentials, expectedUid, elapsed);
      if (!isCurrent()) return false;
      var records = response?.cookies ?? <Map<String, dynamic>>[];
      if (records.isEmpty ||
          (requireNewTicket &&
              _usableCookies({'cookies': records})['dy_auth'] ==
                  previousAuth)) {
        if (!allowWebRefresh) return false;
        // 只读 Cookie 无法触发网页自己的会话刷新。沿用手动登录页，
        // 等待完整的新票据，超时或换号时不写入任何数据。
        final fresh = await DouyuWebLogin.refresh(() async {
          final snapshot = await _readBrowserAuthorization(
              epoch, previousAuth, expectedUid,
              previousTickets: browser.tickets);
          final rotated = snapshot.credentials.isNotEmpty &&
              _renewalCookieNames.any(
                  (name) => snapshot.credentials[name] != credentials[name]);
          return snapshot.cookies.isNotEmpty || rotated ? snapshot : null;
        }, isCurrent: isCurrent);
        if (!isCurrent() || fresh == null) {
          Log.d('斗鱼静默网页续期未取得同账号的新授权');
          return false;
        }
        if (fresh.credentials.isNotEmpty) credentials = fresh.credentials;
        // 网页有时只更新长期凭据，此时用新凭据再换一次播放票据。
        response = fresh.cookies.isEmpty
            ? await _renewFromCredentials(credentials, expectedUid, elapsed)
            : null;
        records = response?.cookies ?? fresh.cookies;
      }
      if (!isCurrent()) return false;
      final values = _usableCookies({'cookies': records});
      final nextAuth = values['dy_auth'];
      final session = DouyuProjectionSession.fromCookies(values);
      if (nextAuth == null ||
          (requireNewTicket && nextAuth == previousAuth) ||
          !_validCookieValue(nextAuth) ||
          session.uid != expectedUid ||
          session.validationIssue != null) {
        return false;
      }
      final saved = _validatedAuthorization({
        'version': 1,
        'auth': nextAuth,
        'savedAt': DateTime.now().millisecondsSinceEpoch,
        'cookies': [
          for (final record in records)
            if (_cookieNames.contains(record['name'])) record,
        ],
      }, nextAuth);
      final longCookies = <String, Map>{
        for (final record in _cookieRecords(credentials))
          record['name'] as String: record,
        for (final record in records)
          if (_renewalCookieNames.contains(record['name']))
            record['name'] as String: record,
      }..removeWhere(
          (name, _) => response?.revokedLongCookies.contains(name) == true);
      final renewal =
          _renewalFromRecords(longCookies.values, nextAuth, session.uid);
      await _saveAccount(nextAuth, saved,
          renewal: renewal, expectedEpoch: epoch);
      if (epoch != accountEpoch) return false;
      Log.d('斗鱼播放与直链授权已自动续期');
      renewed = true;
      return true;
    } catch (_) {
      Log.d('斗鱼自动续期未完成，保留原授权');
      return false;
    } finally {
      if (epoch == accountEpoch) {
        _renewalCooldownUntil = DateTime.now()
            .add(renewed ? _renewSuccessBackoff : _renewFailureBackoff);
      }
    }
  }

  /// 标记票据失效（取流侧发现降档时调用）
  void markInvalid() {
    if (authInvalid.value) {
      return;
    }
    authInvalid.value = true;
  }

  /// 用在播房间的 H5 播放接口检查普通播放票据。
  ///
  /// 返回：`true` 明确有效 / `false` 明确无效 / `null` 无法判断。
  Future<bool?> verify({String? anyRoomId}) async {
    if (auth.isEmpty) {
      return false;
    }
    final site = Sites.allSites[Constant.kDouyu]?.liveSite;
    if (site is! DouyuSite) {
      return null;
    }
    final revision = authorizationRevision;
    final expectedAuth = auth;
    try {
      final roomId = anyRoomId ?? await _pickLiveRoomId();
      if (roomId == null || roomId.isEmpty) {
        return null;
      }
      // 校验必须带签名：直接取房间详情拿到 detail.data
      final detail = await site.getRoomDetail(roomId: roomId);
      final result = await site.verifyAuth(
        roomId,
        args: detail.data.toString(),
      );
      if (revision != authorizationRevision || expectedAuth != auth) {
        return null;
      }
      if (result == false) {
        authInvalid.value = true;
      } else if (result == true) {
        authInvalid.value = false;
      }
      return result;
    } catch (e) {
      Log.logPrint('斗鱼普通播放票据检查未完成（${e.runtimeType}）');
      return null;
    }
  }

  /// 随便挑一个在播房间用于校验
  ///
  /// 校验需要一个真实在播的房间，否则服务端不返回 rtmp_live，
  /// 会被误判成「票据无效」。这里取推荐列表里的第一个在播房间。
  Future<String?> _pickLiveRoomId() async {
    try {
      final site = Sites.allSites[Constant.kDouyu]?.liveSite;
      if (site is! DouyuSite) {
        return null;
      }
      final result = await site.getRecommendRooms(page: 1);
      for (final item in result.items) {
        if (item.roomId.isNotEmpty) {
          return item.roomId;
        }
      }
    } catch (e) {
      Log.logPrint('斗鱼在播房间查询未完成（${e.runtimeType}）');
    }
    return null;
  }

  /// 从任意形式的输入里抽取 dy_auth 的值
  static String parseAuth(String input) {
    var text = input
        .trim()
        .replaceFirst(RegExp(r'^cookie\s*:\s*', caseSensitive: false), '');
    if (text.isEmpty) {
      return "";
    }
    final cookie = cookieValue(normalizeCookie(text), 'dy_auth');
    if (cookie.isNotEmpty) return cookie;
    // 纯值形式：去掉可能残留的引号与尾部分号
    text = text.replaceAll('"', "").replaceAll("'", "").trim();
    if (text.endsWith(";")) {
      text = text.substring(0, text.length - 1).trim();
    }
    if (text.contains(';') ||
        RegExp(r'^(?:dy_auth|acf_[A-Za-z0-9_]+)=').hasMatch(text) ||
        RegExp(r'^[A-Za-z_][A-Za-z0-9_]*=[^=]').hasMatch(text)) {
      return '';
    }
    return text;
  }
}
