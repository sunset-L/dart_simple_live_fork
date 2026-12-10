import 'dart:convert';

/// 搜索授权所对应的浏览器环境，不与取流、弹幕的 UA 共用。
class DouyinSearchBrowser {
  static const allowedKeys = {
    'webid',
    'uifid',
    'msToken',
    'verifyFp',
    'fp',
    'device_platform',
    'aid',
    'channel',
    'update_version_code',
    'pc_client_type',
    'pc_libra_divert',
    'support_h265',
    'support_dash',
    'cpu_core_num',
    'version_code',
    'version_name',
    'cookie_enabled',
    'screen_width',
    'screen_height',
    'browser_language',
    'browser_platform',
    'browser_name',
    'browser_version',
    'browser_online',
    'engine_name',
    'engine_version',
    'os_name',
    'os_version',
    'device_memory',
    'platform',
    'downlink',
    'effective_type',
    'round_trip_time',
    'userAgent',
    'browserInfo',
  };

  static Map<String, String> sanitize(dynamic value) {
    if (value is! Map) return {};
    return {
      for (final entry in value.entries)
        if (allowedKeys.contains(entry.key) &&
            entry.value is String &&
            (entry.value as String).isNotEmpty &&
            (entry.value as String).length <= 4096 &&
            !(entry.value as String).contains(RegExp(r'[\x00-\x1f\x7f]')))
          entry.key as String: entry.value as String,
    };
  }

  static const defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36';

  final Map<String, String> values;

  DouyinSearchBrowser([Map<String, String> values = const {}])
    : values = Map.unmodifiable(sanitize(values));

  String get userAgent => values['userAgent'] ?? defaultUserAgent;

  String get chromeVersion =>
      RegExp(r'Chrome/([\d.]+)').firstMatch(userAgent)?.group(1) ?? '158.0.0.0';

  Map<String, String> parameters(Map<String, String> cookies) {
    final feed = _decodeMap(cookies['stream_recommend_feed_params']);
    String value(String key, String fallback, [String? cookieKey]) =>
        values[key] ??
        (cookieKey == null ? null : cookies[cookieKey]) ??
        feed[key]?.toString() ??
        fallback;
    final fingerprint =
        cookies['s_v_web_id'] ?? values['verifyFp'] ?? values['fp'] ?? '';
    final uifid =
        cookies['UIFID'] ?? values['uifid'] ?? cookies['UIFID_TEMP'] ?? '';
    final webid =
        cookies['webid'] ??
        cookies['web_id'] ??
        values['webid'] ??
        _webidFromToken(cookies['web_sign_token']);
    return {
      'update_version_code': value('update_version_code', '170400'),
      'pc_client_type': value('pc_client_type', '1'),
      'pc_libra_divert': value('pc_libra_divert', 'Windows'),
      'support_h265': value('support_h265', '1'),
      'support_dash': value('support_dash', '1'),
      'cpu_core_num': value('cpu_core_num', '16', 'device_web_cpu_core'),
      'version_code': value('version_code', '170400'),
      'version_name': value('version_name', '17.4.0'),
      'cookie_enabled': value('cookie_enabled', 'true'),
      'screen_width': value('screen_width', '2048', 'dy_swidth'),
      'screen_height': value('screen_height', '1152', 'dy_sheight'),
      'browser_language': value('browser_language', 'zh-CN'),
      'browser_platform': value('browser_platform', 'Win32'),
      'browser_name': 'Chrome',
      'browser_version': chromeVersion,
      'browser_online': value('browser_online', 'true'),
      'engine_name': 'Blink',
      'engine_version': chromeVersion,
      'os_name': value('os_name', 'Windows'),
      'os_version': value('os_version', '10'),
      'device_memory': value('device_memory', '16', 'device_web_memory_size'),
      'platform': 'PC',
      'downlink': value('downlink', '10'),
      'effective_type': value('effective_type', '4g'),
      'round_trip_time': value('round_trip_time', '50'),
      if (RegExp(r'^\d+$').hasMatch(webid)) 'webid': webid,
      if (uifid.isNotEmpty) 'uifid': uifid,
      if (fingerprint.isNotEmpty) 'verifyFp': fingerprint,
      if (fingerprint.isNotEmpty) 'fp': fingerprint,
    };
  }

  Map<String, String> headers(Map<String, String> cookies) {
    final major = chromeVersion.split('.').first;
    final uifid =
        cookies['UIFID'] ?? values['uifid'] ?? cookies['UIFID_TEMP'] ?? '';
    return {
      'User-Agent': userAgent,
      'Accept': 'application/json, text/plain, */*',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
      'sec-ch-ua':
          '"Chromium";v="$major", "Not.A/Brand";v="24", '
          '"Google Chrome";v="$major"',
      'sec-ch-ua-mobile': '?0',
      'sec-ch-ua-platform': '"Windows"',
      'sec-fetch-dest': 'empty',
      'sec-fetch-mode': 'cors',
      'sec-fetch-site': 'same-origin',
      'priority': 'u=1, i',
      // Dart 的 HTTP 客户端负责 gzip；不声明无法自动解码的 br/zstd。
      if (uifid.isNotEmpty) 'uifid': uifid,
    };
  }

  String browserInfo(Map<String, String> cookies) {
    final captured = values['browserInfo'];
    if (captured != null &&
        RegExp(r'^(\d+\|){8}[A-Za-z0-9 _-]+$').hasMatch(captured)) {
      return captured;
    }
    final params = parameters(cookies);
    final width = params['screen_width'];
    final height = params['screen_height'];
    return '$width|$height|$width|$height|$width|$height|$width|$height|Win32';
  }

  static Map<String, dynamic> _decodeMap(String? value) {
    if (value == null) return {};
    try {
      dynamic data = Uri.decodeComponent(value);
      for (var index = 0; index < 3 && data is String; index++) {
        data = jsonDecode(data);
      }
      return data is Map ? Map<String, dynamic>.from(data) : {};
    } catch (_) {
      return {};
    }
  }

  static String _webidFromToken(String? token) {
    if (token == null) return '';
    try {
      final parts = Uri.decodeComponent(token).split('.');
      if (parts.length != 3) return '';
      final payload = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      );
      // 这里只读取本地标识，不将解码视为 JWT 签名验证。
      return payload is Map ? '${payload['id'] ?? ''}' : '';
    } catch (_) {
      return '';
    }
  }
}
