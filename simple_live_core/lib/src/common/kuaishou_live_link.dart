import 'package:dio/dio.dart';

import 'custom_interceptor.dart';
import 'http_client.dart';
import 'live_request_scope.dart';

class KuaishouLiveLink {
  static const liveHost = 'live.kuaishou.com';
  static const origin = 'https://$liveHost';
  static const _shortHost = 'v.kuaishou.com';
  static const _mobileHost = 'm.chenzhongtech.com';
  static final _roomIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
  static final _controls = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]');
  static final _shareLink = RegExp(
    r"""https?://[^\s<>"'，。；！？、“”‘’《》【】（）()\[\]]+""",
    caseSensitive: false,
  );
  static final _trailingPunctuation = RegExp(r'[.,!?;]+$');

  static Uri? publicRoomUri(String roomId) {
    final id = roomId.trim();
    if (!_roomIdPattern.hasMatch(id)) return null;
    return Uri.https(liveHost, '/u/$id');
  }

  static Uri? parseHttpUrl(String value) {
    final input = value.trim();
    if (input.isEmpty || input.length > 4096 || _controls.hasMatch(input)) {
      return null;
    }
    for (final match in _shareLink.allMatches(input)) {
      final link = match.group(0)!.replaceFirst(_trailingPunctuation, '');
      final uri = _parseKnownUrl(link);
      if (uri != null && isTrustedRedirectTarget(uri)) return uri;
    }
    if (RegExp(r'\s').hasMatch(input)) return null;
    return _parseKnownUrl(input);
  }

  static Uri? _parseKnownUrl(String input) {
    final parsed = Uri.tryParse(input);
    if (parsed == null) return null;
    final uri = parsed.hasScheme
        ? parsed
        : Uri.tryParse(
            input.startsWith('//') ? 'https:$input' : 'https://$input',
          );
    if (uri == null || !isHttpUri(uri)) return null;
    final host = uri.host;
    return host == liveHost || host == _shortHost || _isMobileHost(host)
        ? uri
        : null;
  }

  static bool isHttpUri(Uri uri) =>
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      ((uri.scheme == 'https' && uri.port == 443) ||
          (uri.scheme == 'http' && uri.port == 80));

  static bool isShortLink(Uri uri) => isHttpUri(uri) && uri.host == _shortHost;

  static bool isTrustedRedirectTarget(Uri uri) =>
      isShortLink(uri) || roomIdFromUri(uri) != null;

  static bool _isMobileHost(String host) =>
      host == _mobileHost || host.endsWith('.$_mobileHost');

  static String? roomIdFromUri(Uri uri) {
    if (!isHttpUri(uri)) return null;
    final segments = uri.pathSegments.toList();
    if (segments.isNotEmpty && segments.last.isEmpty) segments.removeLast();
    final id = switch (segments) {
      ['u', final id] when uri.host == liveHost => id,
      ['fw', 'live', final id] when _isMobileHost(uri.host) => id,
      _ => '',
    };
    return _roomIdPattern.hasMatch(id) ? id : null;
  }

  /// 短链解析只向官方短链域请求，逐跳验证目标，不传登录信息。
  static Future<String?> resolveRoomId(String value) async {
    final input = parseHttpUrl(value);
    if (input == null) return null;
    final direct = roomIdFromUri(input);
    if (direct != null) return direct;
    if (!isShortLink(input)) return null;

    var current = input.replace(scheme: 'https');
    final seen = <Uri>{};
    try {
      for (var hop = 0; hop < 5 && seen.add(current); hop++) {
        final response = await HttpClient.instance.dio.getUri<ResponseBody>(
          current,
          options: Options(
            followRedirects: false,
            responseType: ResponseType.stream,
            headers: {'Cookie': null},
            receiveTimeout: const Duration(seconds: 8),
            validateStatus: (status) => status != null && status < 400,
            extra: {CustomInterceptor.sensitiveRequestKey: true},
          ),
          cancelToken: LiveRequestScope.currentCancelToken,
        );
        await response.data?.stream.listen((_) {}).cancel();
        final status = response.statusCode ?? 0;
        final location = response.headers.value('location');
        if (status < 300 || location == null || location.isEmpty) return null;
        final next = current.resolve(location);
        if (!isTrustedRedirectTarget(next)) return null;
        final id = roomIdFromUri(next);
        if (id != null) return id;
        current = next.replace(scheme: 'https');
      }
    } on DioException {
      return null;
    } on FormatException {
      return null;
    }
    return null;
  }
}
