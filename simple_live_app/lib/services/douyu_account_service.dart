import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

/// 斗鱼普通播放票据与独立直链授权。
class DouyuAccountService extends GetxService {
  static DouyuAccountService get instance => Get.find<DouyuAccountService>();

  static const storageKeys = {
    LocalStorageService.kDouyuAuth,
    LocalStorageService.kDouyuAuthorization,
  };
  static const _cookieNames = {
    'dy_auth',
    ...DouyuProjectionSession.requiredCookies,
  };
  Map<String, dynamic> _authorization = {};
  Future<void> _accountWrite = Future<void>.value();
  int _pendingAccountWrites = 0;
  final hasProjectionAuthorization = false.obs;
  int authorizationRevision = 0;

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
      }
    } catch (e) {
      Log.logPrint(e);
    }
  }

  /// 保存普通播放票据，整行 Cookie 同时保留独立直链授权字段。
  /// 纯 dy_auth 输入用于兼容旧配置，并清除此前的直链授权快照。
  Future<void> setAuth(String value) async {
    final parsed = parseAuth(value);
    if (value.trim().isNotEmpty && parsed.isEmpty) {
      throw const FormatException('未识别到 dy_auth，请检查输入内容');
    }
    final records = <Map<String, dynamic>>[];
    final normalized = normalizeCookie(value
        .trim()
        .replaceFirst(RegExp(r'^cookie\s*:\s*', caseSensitive: false), ''));
    if (cookieValue(normalized, 'dy_auth').isNotEmpty) {
      for (final name in _cookieNames) {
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
    await _saveAccount(parsed, saved);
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
      for (final record in (authorization['cookies'] as List? ?? const []))
        if (record is Map &&
            (record['expiresDate'] is! num ||
                record['expiresDate'] <= 0 ||
                record['expiresDate'] > now))
          record['name'] as String: record['value'] as String,
    };
  }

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
      String nextAuth, Map<String, dynamic> authorization) {
    authorizationRevision++;
    _pendingAccountWrites++;
    // 按调用顺序落盘，后续失败时仍保留最近一次成功保存的账号。
    final operation = _accountWrite.then((_) async {
      try {
        await LocalStorageService.instance.settingsBox.putAll({
          LocalStorageService.kDouyuAuth: nextAuth,
          LocalStorageService.kDouyuAuthorization: authorization,
        });
        auth = nextAuth;
        _authorization = authorization;
        hasAuth.value = auth.isNotEmpty;
        authInvalid.value = false;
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
    final values = {
      for (final cookie in selected) cookie['name']: cookie['value'],
    };
    final nextAuth = values['dy_auth'];
    if (nextAuth is! String || nextAuth.isEmpty) {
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
    await _saveAccount(nextAuth, saved);
  }

  Map<String, dynamic> exportAccount() => {
        'version': 1,
        'auth': auth,
        'authorization': _authorization.isEmpty
            ? <String, dynamic>{}
            : _validatedAuthorization(_authorization, auth),
      };

  static Map<String, dynamic>? accountFromSettings(Map settings) {
    if (!storageKeys.any(settings.containsKey)) return null;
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
      await setAuth(nextAuth);
      return;
    }
    if (saved is! Map) {
      throw const FormatException('斗鱼直链授权格式不正确');
    }
    if (saved.isEmpty) {
      await setAuth(nextAuth);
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
