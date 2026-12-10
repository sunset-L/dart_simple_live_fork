/// 登录后由快手网站签发的会话凭证。
final class KuaishouAuthorization {
  static const loginCookieNames = {
    'kuaishou.live.web_st',
    'kuaishou.server.web_st',
    'kuaishou.live.web_at',
    'passToken',
  };
  static final _cookieName = RegExp(r"""^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$""");
  static final _cookieValue = RegExp(
    r'^[\x21\x23-\x2b\x2d-\x3a\x3c-\x5b\x5d-\x7e]*$',
  );
  static final _unsafeHeaderValue = RegExp(r'[^\x20-\x7e]');
  static const _formatIssue = '快手登录凭证格式不正确，请重新导入或登录';

  final String cookie;

  /// 官方网页存储中的 kwfv1，或快手弹幕接口使用的完整 Kww 请求头。
  final String kww;

  /// Unix 时间戳（毫秒），0 表示网站未提供到期时间。
  final int cookieExpiresAt;
  final bool _malformed;

  const KuaishouAuthorization({
    this.cookie = '',
    this.kww = '',
    this.cookieExpiresAt = 0,
  }) : _malformed = false;

  const KuaishouAuthorization._invalid()
    : cookie = '',
      kww = '',
      cookieExpiresAt = 0,
      _malformed = true;

  factory KuaishouAuthorization.fromJson(Object? json) {
    if (json == null) return const KuaishouAuthorization();
    if (json is! Map) return const KuaishouAuthorization._invalid();
    final cookie = json['cookie'] ?? '';
    final kww = json['kww'] ?? '';
    final expiresAt = json['cookieExpiresAt'] ?? 0;
    if (cookie is! String || kww is! String || expiresAt is! int) {
      return const KuaishouAuthorization._invalid();
    }
    return KuaishouAuthorization(
      cookie: cookie,
      kww: kww,
      cookieExpiresAt: expiresAt,
    );
  }

  Map<String, Object> toJson() => {
    'cookie': cookie,
    'kww': kww,
    'cookieExpiresAt': cookieExpiresAt,
  };

  bool get hasData =>
      _malformed || cookie.isNotEmpty || kww.isNotEmpty || cookieExpiresAt != 0;

  bool get hasValidFormat => _parseCookie() != null;

  String? get issue {
    final cookies = _parseCookie();
    if (cookies == null) return _formatIssue;
    if (!loginCookieNames.any((name) => cookies[name]?.isNotEmpty == true)) {
      return '请先在账号设置中登录快手';
    }
    if (cookieExpiresAt != 0 &&
        cookieExpiresAt <= DateTime.now().millisecondsSinceEpoch) {
      return '快手登录已过期，请在账号设置中重新登录';
    }
    return null;
  }

  Map<String, String>? _parseCookie() {
    if (_malformed ||
        cookie.length > 16 * 1024 ||
        kww.length > 4 * 1024 ||
        _unsafeHeaderValue.hasMatch(cookie) ||
        _unsafeHeaderValue.hasMatch(kww) ||
        cookieExpiresAt < 0 ||
        cookieExpiresAt > 8640000000000000) {
      return null;
    }
    final cookies = <String, String>{};
    for (final part in cookie.split(';')) {
      if (part.trim().isEmpty) continue;
      final separator = part.indexOf('=');
      if (separator <= 0) return null;
      final name = part.substring(0, separator).trim();
      var value = part.substring(separator + 1).trim();
      if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
        value = value.substring(1, value.length - 1);
      }
      if (!_cookieName.hasMatch(name) ||
          !_cookieValue.hasMatch(value) ||
          cookies.containsKey(name)) {
        return null;
      }
      cookies[name] = value;
    }
    return cookies;
  }
}
