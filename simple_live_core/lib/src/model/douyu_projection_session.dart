import 'package:simple_live_core/src/common/cookie_util.dart';

/// 官方投屏接口使用的账号会话。有效期由保存浏览器 Cookie 的调用方检查。
class DouyuProjectionSession {
  static const requiredCookies = <String>[
    'acf_uid',
    'acf_biz',
    'acf_stk',
    'acf_ct',
    'acf_ltkid',
  ];

  final Map<String, String> cookies;

  DouyuProjectionSession.fromCookies(Map<String, String> values)
    : cookies = Map.unmodifiable({
        for (final name in requiredCookies)
          if (values[name] != null) name: values[name]!.trim(),
      });

  factory DouyuProjectionSession.fromCookieHeader(String value) {
    final normalized = normalizeCookie(value);
    return DouyuProjectionSession.fromCookies({
      for (final name in requiredCookies) name: cookieValue(normalized, name),
    });
  }

  factory DouyuProjectionSession.fromJson(Map<String, dynamic> value) =>
      DouyuProjectionSession.fromCookies({
        for (final name in requiredCookies)
          if (value[name] is String) name: value[name] as String,
      });

  /// 返回可直接向用户展示的错误原因，不包含任何凭据。
  String? get validationIssue {
    if (requiredCookies.any((name) => cookies[name]?.isNotEmpty != true)) {
      return '斗鱼投屏需要完整登录会话，请重新登录授权';
    }
    if (!RegExp(r'^[1-9][0-9]*$').hasMatch(uid) ||
        cookies.values.any(
          (value) => RegExp(r'[\x00-\x20\x7f-\uffff;,\\]').hasMatch(value),
        )) {
      return '斗鱼登录会话格式无效，请重新登录授权';
    }
    return null;
  }

  String get uid => cookies['acf_uid'] ?? '';

  String get token =>
      requiredCookies.map((name) => cookies[name] ?? '').join('_');

  Map<String, String> toJson() => Map.of(cookies);

  @override
  String toString() => 'DouyuProjectionSession(凭据已隐藏)';
}
