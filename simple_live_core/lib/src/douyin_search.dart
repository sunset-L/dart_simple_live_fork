import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/scripts/douyin_search_sign.dart';

/// 搜索的网页登录态只用于搜索和用户资料，不参与取流或弹幕。
class DouyinSearchClient {
  static const userRoomPrefix = 'douyin-user:';
  static const pageSize = 10;
  static const _authorizationHint = '请到“账号管理”的“抖音直播”完成网页登录并启用搜索授权后重试';
  final Future<String> Function() cookieProvider;

  DouyinSearchClient(this.cookieProvider);

  // 仅在内存中保存本次账号的分页状态，不写回登录 Cookie 或 WebView。
  String? _cookie;
  String? _msToken;
  bool _sendTokenCookie = false;
  final _sessions = <(String, bool), _DouyinSearchSession>{};

  Future<Map<String, dynamic>> search(
    String keyword, {
    required bool anchors,
    required int page,
  }) async {
    final cookie = await cookieProvider();
    _prepareAccount(cookie);
    final key = (keyword, anchors);
    late final _DouyinSearchSession session;
    if (page == 1) {
      session = _DouyinSearchSession(_msToken!, _sendTokenCookie);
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
      session: session,
    );
  }

  Future<Map<String, dynamic>> _searchPage(
    String keyword, {
    required bool anchors,
    required int page,
    required String cookie,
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
          'search_source': 'switch_tab',
          'query_correct_type': '1',
          'is_filter_search': '0',
          'from_group_id': '',
          'offset': session.nextOffset,
          'count': '$pageSize',
          if (page > 1 && session.searchId != null)
            'search_id': session.searchId!,
          if (anchors) 'user_search_method': 'hub_search',
        },
        referer: searchUrl(keyword, anchors: anchors),
        cookie: cookie,
        msToken: session.msToken,
        sendTokenCookie: session.sendTokenCookie,
      );
      final response = result.data;
      final data = rows(response);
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
        final token = result.msToken;
        if (token != null && token.isNotEmpty) {
          session.msToken = token;
          session.sendTokenCookie = true;
          _msToken = token;
          _sendTokenCookie = true;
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
    _prepareAccount(cookie);
    final result = await _request(
      '/aweme/v1/web/user/profile/other/',
      {'sec_user_id': secUserId, 'publish_video_strategy_type': '2'},
      referer: 'https://www.douyin.com/user/${Uri.encodeComponent(secUserId)}',
      cookie: cookie,
      msToken: _msToken!,
      sendTokenCookie: _sendTokenCookie,
    );
    return result.data;
  }

  void _prepareAccount(String cookie) {
    if (_cookie == cookie) return;
    _cookie = cookie;
    _sessions.clear();
    final token = _cookieValues(cookie)['msToken'];
    _sendTokenCookie = token != null && token.isNotEmpty;
    _msToken = token == null || token.isEmpty
        ? DouyinSearchSign.generateMsToken()
        : token;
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

  static String searchUrl(String keyword, {required bool anchors}) =>
      'https://www.douyin.com/search/${Uri.encodeComponent(keyword)}?type=${anchors ? 'user' : 'live'}';

  Future<({Map<String, dynamic> data, String? msToken})> _request(
    String path,
    Map<String, String> parameters, {
    required String referer,
    required String cookie,
    required String msToken,
    required bool sendTokenCookie,
  }) async {
    final cookies = _cookieValues(cookie);
    // Cookie 与查询参数使用同一份会话 token，不修改持久化授权快照。
    if (sendTokenCookie) cookies['msToken'] = msToken;
    final params = {
      'device_platform': 'webapp',
      'aid': '6383',
      'channel': 'channel_pc_web',
      ...parameters,
      'pc_client_type': '1',
      'version_code': '190500',
      'version_name': '19.5.0',
      'cookie_enabled': 'true',
      'screen_width': '1920',
      'screen_height': '1080',
      'browser_language': 'zh-CN',
      'browser_platform': 'Win32',
      'browser_name': 'Chrome',
      'browser_version': '116.0.0.0',
      'browser_online': 'true',
      'engine_name': 'Blink',
      'engine_version': '116.0.0.0',
      'os_name': 'Windows',
      'os_version': '10',
      'platform': 'PC',
      if ((cookies['s_v_web_id'] ?? '').isNotEmpty)
        'verifyFp': cookies['s_v_web_id']!,
      if ((cookies['s_v_web_id'] ?? '').isNotEmpty)
        'fp': cookies['s_v_web_id']!,
    };
    params['msToken'] = msToken;
    final uri = Uri.https('www.douyin.com', path, params);
    final signature = DouyinSearchSign.sign(
      uri.query,
      DouyinSite.kDefaultUserAgent,
    );
    final url = '$uri&a_bogus=${Uri.encodeComponent(signature)}';
    // 不走会打印完整请求头的共享拦截器，避免将搜索登录态写入日志。
    final client = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 20),
        sendTimeout: const Duration(seconds: 15),
      ),
    );
    try {
      final response = await client.get<String>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          headers: {
            'User-Agent': DouyinSite.kDefaultUserAgent,
            'Referer': referer,
            'Accept': 'application/json, text/plain, */*',
            'Accept-Language': 'zh-CN,zh;q=0.9',
            'Cookie': cookies.entries
                .map((entry) => '${entry.key}=${entry.value}')
                .join('; '),
          },
        ),
        cancelToken: LiveRequestScope.currentCancelToken,
      );
      return (
        data: readResponse(response.data),
        msToken: response.headers.value('x-ms-token'),
      );
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) throw CoreError('搜索已取消');
      throw CoreError('抖音搜索请求失败，$_authorizationHint');
    } finally {
      client.close(force: true);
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
      throw CoreError('抖音搜索暂不可用，$_authorizationHint');
    }
    final nilInfo = map(response['search_nil_info']);
    if (nilInfo['search_nil_type'] == 'verify_check' ||
        nilInfo['search_nil_item'] == 'verify_check') {
      throw CoreError('抖音暂未接受本次搜索请求，请稍后重试；持续失败时请检查搜索授权');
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

/// 一轮搜索的服务端游标、搜索标识和 token；刷新首屏时整体替换。
class _DouyinSearchSession {
  String msToken;
  bool sendTokenCookie;
  String nextOffset = '0';
  int nextPage = 1;
  String? searchId;
  Future<Map<String, dynamic>>? pending;

  _DouyinSearchSession(this.msToken, this.sendTokenCookie);
}
