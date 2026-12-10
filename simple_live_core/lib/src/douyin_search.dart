import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/scripts/douyin_search_sign.dart';

/// 搜索的网页登录态只用于搜索和用户资料，不参与取流或弹幕。
class DouyinSearchClient {
  static const userRoomPrefix = 'douyin-user:';
  static const pageSize = 10;
  static const _authorizationHint = '请到“账号管理”的“抖音直播”完成网页登录并启用搜索授权后重试';
  final Future<String> Function() cookieProvider;
  final Future<Map<String, String>> Function()? browserProvider;
  final Future<String?> Function(String path)? requestCookieProvider;
  final bool Function()? browserSessionRequired;

  DouyinSearchClient(
    this.cookieProvider, {
    this.browserProvider,
    this.requestCookieProvider,
    this.browserSessionRequired,
  });

  // 仅在内存中保存本次账号的分页状态，不写回登录 Cookie 或 WebView。
  String? _cookie;
  _DouyinSearchAccount? _account;
  final _sessions = <(String, bool), _DouyinSearchSession>{};

  Future<Map<String, dynamic>> search(
    String keyword, {
    required bool anchors,
    required int page,
  }) async {
    final cookie = await cookieProvider();
    final account = await _prepareAccount(cookie);
    final key = (keyword, anchors);
    late final _DouyinSearchSession session;
    if (page == 1) {
      session = _DouyinSearchSession();
      _sessions.remove(key);
      _sessions[key] = session;
      // 只保留最近的少量查询，避免搜索历史无限占用内存。
      if (_sessions.length > 8) _sessions.remove(_sessions.keys.first);
    } else {
      final saved = _sessions[key];
      if (saved == null || page != saved.nextPage) {
        throw CoreError('搜索分页已失效，请下拉刷新后再加载更多');
      }
      session = saved;
      if (session.pending != null) return session.pending!;
    }
    return session.pending = _searchPage(
      keyword,
      anchors: anchors,
      page: page,
      cookie: cookie,
      account: account,
      session: session,
    );
  }

  Future<Map<String, dynamic>> _searchPage(
    String keyword, {
    required bool anchors,
    required int page,
    required String cookie,
    required _DouyinSearchAccount account,
    required _DouyinSearchSession session,
  }) async {
    try {
      final result = await _request(
        anchors
            ? '/aweme/v1/web/discover/search/'
            : '/aweme/v1/web/live/search/',
        {
          'search_channel': anchors ? 'aweme_user_web' : 'aweme_live',
          'keyword': keyword,
          'search_source': 'normal_search',
          'query_correct_type': '1',
          'is_filter_search': '0',
          'from_group_id': '',
          if (!anchors) 'disable_rs': '0',
          'offset': session.nextOffset,
          'count': '${!anchors && page == 1 ? 15 : pageSize}',
          if (!anchors) 'need_filter_settings': page == 1 ? '1' : '0',
          if (!anchors) 'list_type': 'single',
          if (!anchors)
            'pc_search_top_1_params': '{"enable_ai_search_top_1":1}',
          if (page > 1 && session.searchId != null)
            'search_id': session.searchId!,
          if (anchors) 'user_search_method': 'hub_search',
        },
        referer: searchUrl(keyword, anchors: anchors, pageId: session.pageId),
        cookie: cookie,
        account: account,
      );
      final response = result.data;
      final data = rows(response);
      response.putIfAbsent(
        'has_more',
        () => data.length >= (!anchors && page == 1 ? 15 : pageSize),
      );
      // 旧关键词、旧刷新或旧账号的迟到响应不能覆盖新一轮分页状态。
      if (_cookie == cookie &&
          identical(_sessions[(keyword, anchors)], session)) {
        final offset = int.parse(session.nextOffset);
        final cursor = int.tryParse('${response['cursor']}');
        // 有游标时必须原样续接；旧响应未提供游标时才按原始行数推进。
        final nextOffset = cursor ?? offset + data.length;
        if (hasMore(response, data.length) && nextOffset <= offset) {
          throw CoreError('抖音未返回有效的下一页游标，请下拉刷新后重试');
        }
        final searchId = text(map(response['log_pb'])['impr_id']);
        if (searchId.isNotEmpty) session.searchId = searchId;
        session.nextOffset = '$nextOffset';
        session.nextPage = page + 1;
      }
      return response;
    } finally {
      session.pending = null;
    }
  }

  Future<Map<String, dynamic>> user(String secUserId) async {
    final cookie = await cookieProvider();
    final account = await _prepareAccount(cookie);
    final result = await _request(
      '/aweme/v1/web/user/profile/other/',
      {'sec_user_id': secUserId, 'publish_video_strategy_type': '2'},
      referer: 'https://www.douyin.com/user/${Uri.encodeComponent(secUserId)}',
      cookie: cookie,
      account: account,
    );
    return result.data;
  }

  Future<_DouyinSearchAccount> _prepareAccount(String cookie) async {
    final browser = DouyinSearchBrowser(await browserProvider?.call() ?? {});
    if (await cookieProvider() != cookie) {
      throw CoreError('抖音搜索授权已变更，请刷新后重新搜索');
    }
    final previous = _account;
    if (_cookie == cookie &&
        previous != null &&
        jsonEncode(previous.browser.values) == jsonEncode(browser.values)) {
      return previous;
    }
    _cookie = cookie;
    _sessions.clear();
    return _account = _DouyinSearchAccount(browser, _cookieValues(cookie));
  }

  static Map<String, String> _cookieValues(String cookie) {
    final cookies = <String, String>{};
    for (final pair in cookie.split(';')) {
      final separator = pair.indexOf('=');
      if (separator > 0) {
        cookies[pair.substring(0, separator).trim()] = pair
            .substring(separator + 1)
            .trim();
      }
    }
    return cookies;
  }

  static String searchUrl(
    String keyword, {
    required bool anchors,
    String? pageId,
  }) =>
      'https://www.douyin.com/search/${Uri.encodeComponent(keyword)}?'
      '${pageId == null ? '' : 'aid=$pageId&'}type=${anchors ? 'user' : 'live'}';

  Future<({Map<String, dynamic> data})> _request(
    String path,
    Map<String, String> parameters, {
    required String referer,
    required String cookie,
    required _DouyinSearchAccount account,
  }) async {
    final endpointCookie = await requestCookieProvider?.call(path) ?? cookie;
    await _requireAccount(cookie, account);
    final initialCookies = _cookieValues(endpointCookie);
    // msToken 可能只在网页查询串或接口路径的 Cookie 中。
    if (!account.tokenUpdated) account.msToken ??= initialCookies['msToken'];
    final browser = account.browser;
    if (account.msToken == null ||
        !browser
            .parameters(account.cookies(path, initialCookies))
            .containsKey('webid')) {
      // 原生 HTTP 不执行网页 SDK。优先使用授权页采集值，缺失时只尝试
      // 从同账号的官方页面响应和 Cookie 补充，不虚构 webid/UIFID/token。
      await _ensureBootstrap(account, referer, _cookieValues(cookie));
    }
    final cookies = account.cookies(path, initialCookies);
    await _requireAccount(cookie, account);
    if (account.msToken == null && !(browserSessionRequired?.call() ?? false)) {
      // 尚未接入网页环境采集的旧 Core 调用方保留原有 token 兼容策略。
      account.msToken = DouyinSearchSign.generateMsToken();
    }
    final msToken = account.msToken;
    if (msToken == null || msToken.isEmpty) {
      throw CoreError('未取得抖音搜索会话，请在账号管理打开抖音网页，完成一次直播搜索及验证后重新保存授权');
    }
    if (cookies.containsKey('msToken') || account.sendTokenCookie) {
      cookies['msToken'] = msToken;
    }
    final environment = browser.parameters(cookies);
    final params = {
      'device_platform': 'webapp',
      'aid': '6383',
      'channel': 'channel_pc_web',
      ...parameters,
      ...environment,
      if (!environment.containsKey('webid') && account.webid != null)
        'webid': account.webid!,
      'msToken': msToken,
    };
    final uri = Uri.https('www.douyin.com', path, params);
    final signature = DouyinSearchSign.sign(
      uri.query,
      browser.userAgent,
      browserInfo: browser.browserInfo(cookies),
    );
    final url = '$uri&a_bogus=${Uri.encodeComponent(signature)}';
    // 不走会打印完整请求头的共享拦截器，避免将搜索登录态写入日志。
    final client = _client();
    try {
      final response = await client.get<String>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          followRedirects: false,
          headers: {
            ...browser.headers(cookies),
            'Referer': referer,
            'Cookie': cookies.entries
                .map((entry) => '${entry.key}=${entry.value}')
                .join('; '),
          },
        ),
        cancelToken: LiveRequestScope.currentCancelToken,
      );
      // 即使业务响应要求验证，也先接收服务端轮换的 Cookie/token。
      if (identical(_account, account)) account.accept(response, path);
      return (data: readResponse(response.data));
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) throw CoreError('搜索已取消');
      throw CoreError('抖音搜索请求失败，$_authorizationHint');
    } finally {
      client.close(force: true);
    }
  }

  static Dio _client() => Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 20),
      sendTimeout: const Duration(seconds: 15),
    ),
  );

  Future<void> _requireAccount(
    String cookie,
    _DouyinSearchAccount account,
  ) async {
    final currentBrowser = DouyinSearchBrowser(
      await browserProvider?.call() ?? {},
    );
    if (await cookieProvider() != cookie ||
        !identical(_account, account) ||
        jsonEncode(currentBrowser.values) !=
            jsonEncode(account.browser.values)) {
      throw CoreError('抖音搜索授权已变更，请刷新后重新搜索');
    }
  }

  Future<void> _bootstrap(
    _DouyinSearchAccount account,
    String referer,
    Map<String, String> initialCookies,
  ) async {
    final client = _client();
    try {
      final uri = Uri.parse(referer);
      final cookies = account.cookies(uri.path, initialCookies);
      final response = await client.get<String>(
        referer,
        options: Options(
          responseType: ResponseType.plain,
          // 不自动跨域重定向携带授权 Cookie。
          followRedirects: false,
          validateStatus: (status) => status != null && status < 400,
          headers: {
            'User-Agent': account.browser.userAgent,
            'Accept': 'text/html,application/xhtml+xml',
            'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
            'Cookie': cookies.entries
                .map((entry) => '${entry.key}=${entry.value}')
                .join('; '),
          },
        ),
        cancelToken: LiveRequestScope.currentCancelToken,
      );
      if (!identical(_account, account)) return;
      account.accept(response, uri.path);
      final html = response.data ?? '';
      // 仅提取公开页面初始化数据中的 webid，不保存页面或登录响应。
      final match = RegExp(
        r'"(?:webid|web_id)"\s*:\s*"(\d{10,25})"',
      ).firstMatch(html.replaceAll(r'\"', '"'));
      account.webid ??= match?.group(1);
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) throw CoreError('搜索已取消');
      // 页面补全不可用时，仍允许已有的真实网页会话发起请求。
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _ensureBootstrap(
    _DouyinSearchAccount account,
    String referer,
    Map<String, String> cookies,
  ) async {
    final pending = account.bootstrap ??= _bootstrap(account, referer, cookies);
    try {
      await pending;
    } catch (_) {
      if (identical(account.bootstrap, pending)) account.bootstrap = null;
      rethrow;
    }
  }

  static Map<String, dynamic> map(dynamic value) {
    if (value is String && value.trim().isNotEmpty) {
      try {
        value = jsonDecode(value);
      } on FormatException {
        return {};
      }
    }
    return value is Map ? Map<String, dynamic>.from(value) : {};
  }

  static Map<String, dynamic> readResponse(dynamic value) {
    final response = map(value);
    if (response.isEmpty) {
      throw CoreError('抖音未返回有效搜索数据，请稍后重试；持续失败时请检查搜索授权');
    }
    final code = int.tryParse('${response['status_code'] ?? 0}') ?? -1;
    if (code == 2483) {
      throw CoreError('抖音搜索需要网页登录，ttwid 不能代替登录，$_authorizationHint');
    }
    if (code != 0) {
      throw CoreError('抖音搜索暂不可用（状态码 $code），$_authorizationHint');
    }
    final nilInfo = map(response['search_nil_info']);
    if (nilInfo['search_nil_type'] == 'verify_check' ||
        nilInfo['search_nil_item'] == 'verify_check') {
      throw CoreError('抖音要求网页验证（verify_check），请在账号管理的抖音网页完成直播搜索及验证，再重新保存授权');
    }
    return response;
  }

  static List<dynamic> rows(Map<String, dynamic> response) {
    final data = response['user_list'] ?? response['data'];
    if (data is List) return data;
    if (data is Map && data['user_list'] is List) return data['user_list'];
    throw CoreError('抖音未返回搜索列表，$_authorizationHint');
  }

  static bool hasMore(Map<String, dynamic> response, int rowCount) {
    final value = response['has_more'];
    if (value != null) return value == true || '$value' == '1';
    return rowCount >= pageSize;
  }

  static String text(dynamic value) =>
      value == null || value == 0 || value == '0'
      ? ''
      : value.toString().trim();

  static String image(dynamic value) {
    final image = map(value);
    final urls = image['url_list'];
    if (urls is List && urls.isNotEmpty) return text(urls.first);
    return text(image['uri']).startsWith('http') ? text(image['uri']) : '';
  }

  static Map<String, dynamic> room(dynamic row) {
    final item = map(row);
    final lives = map(item['lives']);
    final raw = map(lives['rawdata']);
    if (raw.isNotEmpty) return raw;
    final room = map(item['room']);
    if (room.isNotEmpty) return room;
    final roomData = map(item['room_data']);
    if (roomData.isNotEmpty) {
      final nested = map(roomData['room']);
      return nested.isNotEmpty ? nested : roomData;
    }
    if (item['owner'] is Map &&
        (item.containsKey('title') || item.containsKey('stream_url'))) {
      return item;
    }
    return {};
  }

  /// 只接受真正的 web_rid 或本次开播 room_id，不把用户 uid 冒充房间号。
  static String roomId(Map<String, dynamic> user, Map<String, dynamic> room) {
    final owner = map(room['owner']);
    for (final value in [user['web_rid'], owner['web_rid'], room['web_rid']]) {
      final id = text(value);
      if (RegExp(r'^\d{1,16}$').hasMatch(id)) return id;
    }
    for (final value in [
      room['id_str'],
      room['id'],
      user['room_id_str'],
      user['room_id'],
    ]) {
      final id = text(value);
      if (RegExp(r'^\d{17,20}$').hasMatch(id)) return id;
    }
    return '';
  }

  static LiveSearchRoomResult parseRooms(dynamic value) {
    final response = readResponse(value);
    final data = rows(response);
    final items = <LiveRoomItem>[];
    final seen = <String>{};
    for (final row in data) {
      final live = room(row);
      final owner = map(live['owner']);
      final id = roomId(owner, live);
      if (id.isEmpty || !seen.add(id)) continue;
      items.add(
        LiveRoomItem(
          roomId: id,
          title: text(live['title']),
          cover: image(live['cover']),
          userName: text(owner['nickname']),
          online:
              int.tryParse(
                '${map(live['stats'])['total_user'] ?? map(live['room_view_stats'])['display_value'] ?? 0}',
              ) ??
              0,
        ),
      );
    }
    return LiveSearchRoomResult(
      hasMore: hasMore(response, data.length),
      items: items,
    );
  }

  static LiveSearchAnchorResult parseAnchors(dynamic value) {
    final response = readResponse(value);
    final data = rows(response);
    final items = <LiveAnchorItem>[];
    final seen = <String>{};
    for (final row in data) {
      final item = map(row);
      var user = map(item['user_info'] ?? item['user']);
      final liveRow = room(item);
      if (user.isEmpty) user = map(liveRow['owner']);
      if (user.isEmpty) user = item;
      final live = item.containsKey('lives') || item.containsKey('room')
          ? liveRow
          : room(user);
      var id = roomId(user, live);
      final secUserId = text(user['sec_uid']);
      if (id.isEmpty && RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(secUserId)) {
        id = '$userRoomPrefix$secUserId';
      }
      if (id.isEmpty || !seen.add(id)) continue;
      final status = int.tryParse('${user['live_status'] ?? 0}') ?? 0;
      items.add(
        LiveAnchorItem(
          roomId: id,
          avatar: image(
            user['avatar_thumb'] ??
                user['avatar_medium'] ??
                user['avatar_larger'],
          ),
          userName: text(user['nickname']),
          online:
              int.tryParse(
                '${map(live['stats'])['total_user'] ?? map(live['room_view_stats'])['display_value'] ?? 0}',
              ) ??
              0,
          liveStatus:
              status == 1 ||
              '${live['status']}' == '2' ||
              item.containsKey('lives'),
        ),
      );
    }
    return LiveSearchAnchorResult(
      hasMore: hasMore(response, data.length),
      items: items,
    );
  }
}

/// 一轮搜索的服务端游标和搜索标识；刷新首屏时整体替换。
class _DouyinSearchSession {
  // 与浏览器搜索页 Referer 的 aid 一样，每轮搜索使用独立的页面标识。
  final String pageId = _newPageId();
  String nextOffset = '0';
  int nextPage = 1;
  String? searchId;
  Future<Map<String, dynamic>>? pending;

  static String _newPageId() {
    final random = Random.secure();
    final bytes = List.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }
}

/// 按授权隔离的内存 Cookie 容器，不回写授权快照，不混用其他账号响应。
class _DouyinSearchAccount {
  final DouyinSearchBrowser browser;
  final _responseCookies = <String, Cookie>{};
  String? msToken;
  DateTime? tokenExpires;
  String? webid;
  bool sendTokenCookie = false;
  bool tokenUpdated = false;
  Future<void>? bootstrap;

  _DouyinSearchAccount(this.browser, Map<String, String> cookies) {
    final token = browser.values['msToken'] ?? cookies['msToken'];
    if (token != null && token.isNotEmpty) msToken = token;
    sendTokenCookie = (cookies['msToken'] ?? '').isNotEmpty;
  }

  Map<String, String> cookies(String path, Map<String, String> initial) {
    if (tokenExpires?.isBefore(DateTime.now()) ?? false) msToken = null;
    final result = {...initial};
    final saved = _responseCookies.values.toList()
      ..sort(
        (a, b) => (a.path ?? '/').length.compareTo((b.path ?? '/').length),
      );
    for (final cookie in saved) {
      final cookiePath = cookie.path ?? '/';
      if (path != cookiePath &&
          !(path.startsWith(cookiePath) &&
              (cookiePath.endsWith('/') ||
                  path.substring(cookiePath.length).startsWith('/')))) {
        continue;
      }
      if (cookie.expires?.isBefore(DateTime.now()) ?? false) {
        result.remove(cookie.name);
      } else {
        result[cookie.name] = cookie.value;
      }
    }
    return result;
  }

  void accept(Response<String> response, String path) {
    for (final value in response.headers['set-cookie'] ?? <String>[]) {
      try {
        final cookie = Cookie.fromSetCookieValue(value);
        final domain = cookie.domain?.replaceFirst(RegExp(r'^\.'), '');
        if (domain != null &&
            domain != 'douyin.com' &&
            domain != 'www.douyin.com') {
          continue;
        }
        final lastSlash = path.lastIndexOf('/');
        if (!(cookie.path?.startsWith('/') ?? false)) {
          cookie.path = lastSlash <= 0 ? '/' : path.substring(0, lastSlash);
        }
        // Max-Age 优先于 Expires，并从本次接收时刻计算到期时间。
        final maxAge = cookie.maxAge;
        if (maxAge != null) {
          cookie.expires = DateTime.now().add(
            Duration(seconds: maxAge.clamp(0, 400 * 24 * 60 * 60)),
          );
        }
        _responseCookies['${cookie.name}:${cookie.path}'] = cookie;
        if (cookie.name == 'msToken') {
          final expired = cookie.expires?.isBefore(DateTime.now()) ?? false;
          msToken = expired || cookie.value.isEmpty ? null : cookie.value;
          tokenExpires = cookie.expires;
          tokenUpdated = true;
          sendTokenCookie = msToken?.isNotEmpty ?? false;
        }
      } on FormatException {
        // 不将包含凭证的 Set-Cookie 解析异常写入日志。
      } on HttpException {
        // Dart Cookie 解析器的异常也可能携带原始响应头。
      }
    }
    final tokens = response.headers['x-ms-token'];
    final token = tokens == null || tokens.isEmpty ? null : tokens.last;
    if (token != null && token.isNotEmpty) {
      msToken = token;
      tokenExpires = null;
      tokenUpdated = true;
      sendTokenCookie = true;
    }
  }
}
