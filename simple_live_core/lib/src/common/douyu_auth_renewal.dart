import 'dart:io';

import 'package:dio/dio.dart';
import 'package:simple_live_core/src/common/core_error.dart';
import 'package:simple_live_core/src/model/douyu_projection_session.dart';

class DouyuAuthRenewalResult {
  /// 本次续期返回的完整播放授权，以及已下发且仍有效的长期 Cookie。
  final List<Map<String, dynamic>> cookies;

  /// 服务端明确撤销或本次已下发但已过期的长期 Cookie。
  final Set<String> revokedLongCookies;

  DouyuAuthRenewalResult._(this.cookies, this.revokedLongCookies);
}

/// 独立换票会话，保留同一次授权流程下发的 Cookie 及其有效期。
class DouyuAuthRenewal {
  static const _hosts = {
    'passport.douyu.com',
    'www.douyu.com',
    'm.douyu.com',
    'douyu.com',
  };
  static const _redirects = {301, 302, 303, 307, 308};
  static const _longCookieNames = {'LTP0', 'dy_did'};
  static const _cookieNames = {
    'dy_auth',
    ...DouyuProjectionSession.requiredCookies,
    ..._longCookieNames,
  };
  static final _invalidCookieValue = RegExp(r'[\x00-\x20\x7f-\uffff",;\\]');

  static Future<DouyuAuthRenewalResult> renew({
    required String ltp0,
    required String dyDid,
    required String expectedUid,
  }) async {
    final initialCookies = {'LTP0': ltp0, 'dy_did': dyDid};
    if (!RegExp(r'^[1-9][0-9]*$').hasMatch(expectedUid) ||
        initialCookies.values.any(
          (value) => value.isEmpty || _invalidCookieValue.hasMatch(value),
        )) {
      throw CoreError('斗鱼长期授权不可用，请重新打开网页登录授权');
    }
    final client = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
        sendTimeout: const Duration(seconds: 8),
        followRedirects: false,
        receiveDataWhenStatusError: false,
        responseType: ResponseType.plain,
        validateStatus: (status) =>
            status != null &&
            ((status >= 200 && status < 300) || _redirects.contains(status)),
      ),
    );
    try {
      return await _request(
        client,
        initialCookies,
        expectedUid,
      ).timeout(const Duration(seconds: 20));
    } on CoreError {
      rethrow;
    } catch (_) {
      // 原始异常可能包含带票据的跳转地址、请求头或响应。
      throw CoreError('斗鱼自动续期未完成，请检查网络或重新打开网页登录授权');
    } finally {
      client.close(force: true);
    }
  }

  static Future<DouyuAuthRenewalResult> _request(
    Dio client,
    Map<String, String> initialCookies,
    String expectedUid,
  ) async {
    final timestamp = '${DateTime.now().millisecondsSinceEpoch}';
    var uri =
        Uri.https('passport.douyu.com', '/lapi/passport/iframe/safeAuth', {
          'client_id': '1',
          't': timestamp,
          '_': timestamp,
          'callback': 'axiosJsonpCallback',
        });
    final issued = <String, _IssuedCookie>{};
    final revoked = <String>{};
    for (var hop = 0; hop < 6; hop++) {
      if (uri.scheme != 'https' ||
          !_hosts.contains(uri.host) ||
          uri.authority.contains('@') ||
          uri.port != 443) {
        throw CoreError('斗鱼自动续期返回了无效跳转');
      }
      final now = DateTime.now();
      final cookieHeader = <String>[];
      for (final name in _longCookieNames) {
        if (revoked.contains(name)) continue;
        final replacement = issued[name];
        if (replacement == null) {
          cookieHeader.add('$name=${initialCookies[name]}');
        } else if (replacement.matches(uri, now)) {
          cookieHeader.add('$name=${replacement.cookie.value}');
        }
      }
      final response = await client.getUri<String>(
        uri,
        options: Options(
          headers: {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36',
            'Accept': '*/*',
            'Origin': 'https://www.douyu.com',
            'Referer': 'https://www.douyu.com/',
            if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader.join('; '),
          },
        ),
      );
      final receivedAt = DateTime.now();
      for (final raw in response.headers['set-cookie'] ?? const <String>[]) {
        final equals = raw.indexOf('=');
        if (equals < 1) continue;
        final name = raw.substring(0, equals).trim();
        if (!_cookieNames.contains(name)) continue;
        final cookie = equals == raw.length - 1
            ? Cookie(name, '')
            : Cookie.fromSetCookieValue(raw);
        final domain = cookie.domain?.toLowerCase().replaceFirst(
          RegExp(r'^\.'),
          '',
        );
        if (domain != null &&
            (domain != 'douyu.com' && !domain.endsWith('.douyu.com') ||
                uri.host != domain && !uri.host.endsWith('.$domain'))) {
          continue;
        }
        final expires = cookie.maxAge == null
            ? cookie.expires
            : receivedAt.add(Duration(seconds: cookie.maxAge!));
        if (cookie.value.isEmpty ||
            cookie.value == '""' ||
            expires?.isAfter(receivedAt) == false) {
          issued.remove(cookie.name);
          revoked.add(cookie.name);
          continue;
        }
        if (_invalidCookieValue.hasMatch(cookie.value)) {
          throw CoreError('斗鱼自动续期返回了无效授权');
        }
        final path = uri.path;
        final lastSlash = path.lastIndexOf('/');
        issued[cookie.name] = _IssuedCookie(
          cookie,
          domain ?? uri.host,
          cookie.path?.startsWith('/') == true
              ? cookie.path!
              : lastSlash <= 0
              ? '/'
              : path.substring(0, lastSlash),
          hostOnly: domain == null,
          expires: expires,
        );
        revoked.remove(cookie.name);
      }

      if (!_redirects.contains(response.statusCode)) {
        final values = {
          for (final entry in issued.entries)
            if (entry.value.expires?.isAfter(receivedAt) != false)
              entry.key: entry.value.cookie.value,
        };
        final session = DouyuProjectionSession.fromCookies(values);
        if (!values.containsKey('dy_auth') ||
            session.validationIssue != null ||
            session.uid != expectedUid) {
          throw CoreError('斗鱼自动续期未取得完整的同账号授权，请重新打开网页登录授权');
        }
        return DouyuAuthRenewalResult._(
          [for (final name in values.keys) issued[name]!.toRecord()],
          {
            for (final name in _longCookieNames)
              if (revoked.contains(name) ||
                  issued.containsKey(name) && !values.containsKey(name))
                name,
          },
        );
      }
      final location = response.headers.value('location');
      if (location == null || location.trim().isEmpty) break;
      uri = uri.resolve(location).removeFragment();
    }
    throw CoreError('斗鱼自动续期返回了无效跳转');
  }
}

class _IssuedCookie {
  final Cookie cookie;
  final String domain;
  final String path;
  final bool hostOnly;
  final DateTime? expires;

  _IssuedCookie(
    this.cookie,
    this.domain,
    this.path, {
    required this.hostOnly,
    required this.expires,
  });

  bool matches(Uri uri, DateTime now) =>
      (uri.host == domain || !hostOnly && uri.host.endsWith('.$domain')) &&
      (uri.path == path ||
          uri.path.startsWith(path.endsWith('/') ? path : '$path/')) &&
      expires?.isAfter(now) != false;

  Map<String, dynamic> toRecord() => {
    'name': cookie.name,
    'value': cookie.value,
    if (expires != null) 'expiresDate': expires!.millisecondsSinceEpoch,
  };
}
