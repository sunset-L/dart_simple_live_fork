import 'package:simple_live_core/simple_live_core.dart';

/// 用途开关和实际请求共用校验，避免保存成功但授权请求使用空凭据。
class DouyinAuthorization {
  DouyinAuthorization(this.account);

  final Map<String, dynamic> account;
  static const uses = ['stream', 'search', 'danmaku'];
  static const sessionNames = {'sessionid', 'sessionid_ss', 'sid_tt'};
  static const urls = [
    'https://www.douyin.com/',
    'https://www.douyin.com/aweme/v1/web/discover/search/',
    'https://www.douyin.com/aweme/v1/web/live/search/',
    'https://www.douyin.com/aweme/v1/web/user/profile/other/',
    'https://live.douyin.com/',
    'https://live.douyin.com/webcast/room/web/enter/',
    'https://live.douyin.com/webcast/im/fetch/',
    'https://sso.douyin.com/',
  ];

  Map get _cookies => (account['authorization'] as Map)['cookies'] as Map;
  String get manualCookie => account['cookie'] as String;
  bool get hasSearchBrowser => DouyinSearchBrowser.sanitize(
    (account['authorization'] as Map)['searchBrowser'],
  ).isNotEmpty;
  bool get hasData =>
      manualCookie.isNotEmpty ||
      _cookies.values.any((value) => (value as List).isNotEmpty);
  bool get hasAuthorization => [
    ..._forUrl('https://www.douyin.com/'),
    ..._forUrl('https://live.douyin.com/'),
  ].any((cookie) => usable(cookie) && sessionNames.contains(cookie['name']));

  static String key(String use) => '${use}AuthEnabled';
  static String label(String use) => switch (use) {
    'stream' => '取流授权',
    'search' => '搜索授权',
    _ => '弹幕授权',
  };
  bool enabled(String use) => account[key(use)] == true;
  List<Map> _forUrl(String url) => [
    for (final cookie in _cookies[url] as List? ?? const []) cookie as Map,
  ];
  List<Map> _forUse(String use) => _forUrl(
    use == 'search' ? 'https://www.douyin.com/' : 'https://live.douyin.com/',
  );

  static bool usable(Map cookie) {
    final expires = cookie['expiresDate'];
    return cookie['name'] is String &&
        cookie['value'] is String &&
        (cookie['name'] as String).isNotEmpty &&
        (cookie['value'] as String).isNotEmpty &&
        (expires is! num ||
            expires < 0 ||
            expires > DateTime.now().millisecondsSinceEpoch);
  }

  String? issue(String use) {
    final saved = _forUse(use);
    final valid = saved.where(usable).toList();
    final issues = <String>[];
    if (!valid.any((cookie) => sessionNames.contains(cookie['name']))) {
      final expired = saved.any(
        (cookie) =>
            sessionNames.contains(cookie['name']) &&
            '${cookie['value'] ?? ''}'.isNotEmpty,
      );
      issues.add(
        expired ? '登录凭证已过期，请重新登录' : '缺少登录凭证 sessionid（或 sessionid_ss、sid_tt）',
      );
    }
    if (use != 'search' && !valid.any((cookie) => cookie['name'] == 'ttwid')) {
      final expired = saved.any(
        (cookie) =>
            cookie['name'] == 'ttwid' && '${cookie['value'] ?? ''}'.isNotEmpty,
      );
      issues.add(expired ? 'ttwid 已过期' : '缺少 ttwid');
    }
    return issues.isEmpty ? null : issues.join('；');
  }

  String cookieFor(String use) {
    if (!enabled(use)) {
      if (use == 'search') {
        throw CoreError('请到账号管理的“抖音直播”完成登录，并启用搜索授权');
      }
      return '';
    }
    final problem = issue(use);
    if (problem != null) {
      throw CoreError('${label(use)}不可用：$problem。请到账号管理更新 Cookie');
    }
    return _forUse(use)
        .where(usable)
        .map((cookie) => "${cookie['name']}=${cookie['value']}")
        .join('; ');
  }

  Map<String, String> browserForSearch() {
    cookieFor('search');
    return DouyinSearchBrowser.sanitize(
      (account['authorization'] as Map)['searchBrowser'],
    );
  }

  String searchCookieForPath(String path) {
    cookieFor('search');
    final url = 'https://www.douyin.com$path';
    if (!urls.contains(url) || !path.startsWith('/aweme/v1/web/')) {
      throw CoreError('不支持的抖音搜索授权地址');
    }
    final saved = _cookies.containsKey(url) ? _forUrl(url) : _forUse('search');
    return saved
        .where(usable)
        .map((cookie) => "${cookie['name']}=${cookie['value']}")
        .join('; ');
  }

  Map<String, dynamic> summary({required bool browserLoginSupported}) => {
    'hasAuthorization': hasAuthorization,
    'cookieCount': {
      for (final entry in _cookies.entries)
        for (final cookie in (entry.value as List).cast<Map>().where(usable))
          "${Uri.parse(entry.key as String).host}:${cookie['name']}:${cookie['domain']}:${cookie['path']}",
    }.length,
    for (final use in uses) key(use): enabled(use) && issue(use) == null,
    'issues': {for (final use in uses) use: issue(use)},
    'browserLoginSupported': browserLoginSupported,
  };
}
