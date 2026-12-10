import 'dart:convert';

import 'package:simple_live_core/simple_live_core.dart';

import '../accounts/douyin_authorization.dart';

const _maxAccountBytes = 256 * 1024;
const _maxTimestamp = 8640000000000000;
const _accountFields = {
  'version',
  'cookie',
  'authorization',
  'streamAuthEnabled',
  'searchAuthEnabled',
  'danmakuAuthEnabled',
};
const _authorizationFields = {
  'version',
  'updatedAt',
  'savedAt',
  'browser',
  'userAgent',
  'cookies',
  'searchBrowser',
};
// flutter_inappwebview Cookie.toJson(), including nullable platform metadata.
const _cookieFields = {
  'domain',
  'expiresDate',
  'isHttpOnly',
  'isSecure',
  'isSessionOnly',
  'name',
  'path',
  'sameSite',
  'value',
};
final _cookieName = RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$");
final _headerControl = RegExp(r'[\x00-\x1f\x7f]');
final _cookieDomain = RegExp(
  r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)*douyin\.com$',
);

/// Validates a legacy ttwid or complete App account without reading or writing.
/// Complete accounts are persisted atomically by AccountService in accounts.json.
Map<String, dynamic> normalizeDouyinAccount(Object? input) {
  _checkSize(input);
  if (input is String) {
    return {
      'version': 1,
      'cookie': _normalizeManualCookie(input),
      'authorization': {'version': 1, 'cookies': <String, dynamic>{}},
      'streamAuthEnabled': false,
      'searchAuthEnabled': false,
      'danmakuAuthEnabled': false,
    };
  }
  if (input is! Map || input.keys.any((key) => !_accountFields.contains(key))) {
    throw const FormatException('抖音账号数据格式无效');
  }
  final account = Map<String, dynamic>.from(input);
  if (account['version'] != 1 ||
      account['cookie'] is! String ||
      account['authorization'] is! Map) {
    throw const FormatException('抖音账号数据格式无效');
  }
  final cookie = _normalizeManualCookie(account['cookie'] as String);
  final rawAuthorization = account['authorization'] as Map;
  if (rawAuthorization.keys.any((key) => !_authorizationFields.contains(key))) {
    throw const FormatException('抖音登录授权字段无效');
  }
  final authorization = Map<String, dynamic>.from(rawAuthorization);
  if ((authorization['version'] != null && authorization['version'] != 1) ||
      ['updatedAt', 'savedAt'].any(
        (key) => authorization[key] != null && !_timestamp(authorization[key]),
      ) ||
      ['browser', 'userAgent'].any(
        (key) =>
            authorization[key] != null &&
            (authorization[key] is! String ||
                _headerControl.hasMatch(authorization[key] as String)),
      )) {
    throw const FormatException('抖音登录授权数据格式无效');
  }
  final rawCookies = authorization['cookies'] ?? const <String, dynamic>{};
  final browser = _normalizeSearchBrowser(authorization['searchBrowser']);
  if (rawCookies is! Map || rawCookies.keys.any((key) => key is! String)) {
    throw const FormatException('抖音授权 Cookie URL 格式无效');
  }
  final cookies = <String, List<Map<String, dynamic>>>{};
  for (final entry in rawCookies.entries) {
    // App snapshots may contain extra URL groups from a newer version.
    if (!DouyinAuthorization.urls.contains(entry.key)) continue;
    if (entry.value is! List) {
      throw const FormatException('抖音授权 Cookie 列表格式无效');
    }
    final url = Uri.parse(entry.key as String);
    cookies[entry.key as String] = [
      for (final raw in entry.value as List) _normalizeCookie(raw, url),
    ];
  }
  final normalized = <String, dynamic>{
    'version': 1,
    'cookie': cookie,
    'authorization': {
      ...authorization,
      'version': 1,
      'cookies': cookies,
      'searchBrowser': browser,
    },
  };
  final authorizationState = DouyinAuthorization(normalized);
  for (final use in DouyinAuthorization.uses) {
    final key = DouyinAuthorization.key(use);
    final enabled = account[key];
    if (enabled is! bool) {
      throw const FormatException('抖音授权开关格式无效');
    }
    normalized[key] = enabled && authorizationState.issue(use) == null;
  }
  _checkSize(normalized);
  return normalized;
}

Map<String, String> _normalizeSearchBrowser(Object? input) {
  if (input == null) return {};
  if (input is! Map ||
      input.keys.any((key) => !DouyinSearchBrowser.allowedKeys.contains(key))) {
    throw const FormatException('抖音搜索浏览器字段无效');
  }
  final browser = DouyinSearchBrowser.sanitize(input);
  if (browser.length != input.length) {
    throw const FormatException('抖音搜索浏览器参数格式无效');
  }
  return browser;
}

void _checkSize(Object? input) {
  try {
    if (utf8.encode(jsonEncode(input)).length > _maxAccountBytes) {
      throw const FormatException('抖音账号数据不能超过 256 KiB');
    }
  } on JsonUnsupportedObjectError {
    throw const FormatException('抖音账号必须是有效的 JSON 数据');
  }
}

bool _timestamp(Object? value, {bool sessionExpiry = false}) =>
    value is num &&
    value.isFinite &&
    value >= (sessionExpiry ? -1 : 0) &&
    value <= _maxTimestamp &&
    value == value.truncateToDouble();

bool _validCookieValue(Object? value) =>
    value is String && !_headerControl.hasMatch(value) && !value.contains(';');

Map<String, dynamic> _normalizeCookie(Object? input, Uri url) {
  if (input is! Map || input.keys.any((key) => !_cookieFields.contains(key))) {
    throw const FormatException('抖音授权 Cookie 字段无效');
  }
  final cookie = Map<String, dynamic>.from(input);
  if (cookie['name'] is! String ||
      !_cookieName.hasMatch(cookie['name'] as String) ||
      !_validCookieValue(cookie['value']) ||
      (cookie['expiresDate'] != null &&
          !_timestamp(cookie['expiresDate'], sessionExpiry: true)) ||
      (cookie['sameSite'] != null &&
          !const {'Lax', 'Strict', 'None'}.contains(cookie['sameSite'])) ||
      [
        'isHttpOnly',
        'isSecure',
        'isSessionOnly',
      ].any((key) => cookie[key] != null && cookie[key] is! bool)) {
    throw const FormatException('抖音授权 Cookie 内容格式无效');
  }
  final domain = cookie['domain'];
  if (domain != null) {
    if (domain is! String) {
      throw const FormatException('抖音授权 Cookie 域名格式无效');
    }
    final host = domain.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
    if (!_cookieDomain.hasMatch(host) ||
        !(url.host == host || url.host.endsWith('.$host'))) {
      throw const FormatException('抖音授权 Cookie 域名与保存 URL 不匹配');
    }
  }
  final path = cookie['path'];
  if (path != null &&
      (path is! String ||
          !path.startsWith('/') ||
          _headerControl.hasMatch(path) ||
          path.contains(';') ||
          !(url.path == path ||
              (url.path.startsWith(path) &&
                  (path.endsWith('/') || url.path[path.length] == '/'))))) {
    throw const FormatException('抖音授权 Cookie 路径与保存 URL 不匹配');
  }
  // Preserve every supported field verbatim, including expired cookies and nulls.
  return cookie;
}

String _normalizeManualCookie(String input) {
  if (_headerControl.hasMatch(input)) {
    throw const FormatException('ttwid 不能包含控制字符');
  }
  var text = input.trim();
  if (text.isEmpty) return '';
  if (text.length >= 2 &&
      ((text.startsWith('"') && text.endsWith('"')) ||
          (text.startsWith("'") && text.endsWith("'")))) {
    text = text.substring(1, text.length - 1).trim();
  }
  if (text.startsWith('ttwid=') || text.contains(';')) {
    String? ttwid;
    for (final part in text.split(';')) {
      final item = part.trim();
      if (item.isEmpty) continue;
      final separator = item.indexOf('=');
      if (separator <= 0 ||
          !_cookieName.hasMatch(item.substring(0, separator)) ||
          !_validCookieValue(item.substring(separator + 1))) {
        throw const FormatException('Cookie 请求头格式无效');
      }
      if (item.substring(0, separator) == 'ttwid') {
        if (ttwid != null) throw const FormatException('Cookie 包含重复 ttwid');
        ttwid = item.substring(separator + 1);
      }
    }
    if (ttwid == null) throw const FormatException('未识别到 ttwid');
    text = ttwid;
  }
  if (text.isEmpty || RegExp(r'''[\s\x00-\x1f\x7f;,"'\\]''').hasMatch(text)) {
    throw const FormatException('ttwid 格式无效');
  }
  return 'ttwid=$text';
}
