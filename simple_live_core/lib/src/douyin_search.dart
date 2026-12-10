import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/scripts/douyin_search_sign.dart';

/// 搜索的网页登录态只用于搜索和用户资料，不参与取流或弹幕。
class DouyinSearchClient {
  static const userRoomPrefix = 'douyin-user:';
  static const pageSize = 10;
  static const _authorizationHint = '请到“账号管理”的“抖音直播”完成网页登录并启用搜索授权后重试';
  final Future<String> Function(Uri url) cookieProvider;
  void Function(String)? onDiagnostic;
  int _requestSequence = 0;

  DouyinSearchClient(this.cookieProvider);

  // 会话仅保存在内存，只在原始 Cookie 相同的接口间共用。
  final _accounts = <Uri, _DouyinSearchAccount>{};

  Future<Map<String, dynamic>> search(
    String keyword, {
    required bool anchors,
    required int page,
  }) async {
    final endpoint = Uri.https(
      'www.douyin.com',
      anchors ? '/aweme/v1/web/discover/search/' : '/aweme/v1/web/live/search/',
    );
    final account = _prepareAccount(endpoint, await cookieProvider(endpoint));
    final sessions = account.sessions;
    final key = (keyword, anchors);
    late final _DouyinSearchSession session;
    if (page == 1) {
      session = _DouyinSearchSession(account.msToken);
      sessions.remove(key);
      sessions[key] = session;
      // 只保留最近的少量查询，避免搜索历史无限占用内存。
      if (sessions.length > 8) sessions.remove(sessions.keys.first);
    } else {
      final saved = sessions[key];
      if (saved == null || page != saved.nextPage) {
        throw CoreError('搜索分页已失效，请下拉刷新后再加载更多');
      }
      session = saved;
      if (session.pending != null) return session.pending!;
    }
    return session.pending = _searchPage(
      endpoint,
      keyword,
      anchors: anchors,
      page: page,
      account: account,
      session: session,
    );
  }

  Future<Map<String, dynamic>> _searchPage(
    Uri endpoint,
    String keyword, {
    required bool anchors,
    required int page,
    required _DouyinSearchAccount account,
    required _DouyinSearchSession session,
  }) async {
    try {
      final result = await _request(
        endpoint,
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
        cookie: account.cookie,
        msToken: session.msToken,
        page: page,
      );
      final response = result.data;
      final data = rows(response);
      // 旧关键词、旧刷新或旧账号的迟到响应不能覆盖新一轮分页状态。
      if (identical(_accounts[endpoint], account) &&
          identical(account.sessions[(keyword, anchors)], session)) {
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
          account.msToken = token;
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
    final endpoint = Uri.https(
      'www.douyin.com',
      '/aweme/v1/web/user/profile/other/',
    );
    final account = _prepareAccount(endpoint, await cookieProvider(endpoint));
    final result = await _request(
      endpoint,
      {'sec_user_id': secUserId, 'publish_video_strategy_type': '2'},
      referer: 'https://www.douyin.com/user/${Uri.encodeComponent(secUserId)}',
      cookie: account.cookie,
      msToken: account.msToken,
    );
    return result.data;
  }

  _DouyinSearchAccount _prepareAccount(Uri endpoint, String cookie) {
    final current = _accounts[endpoint];
    if (current != null && current.cookie == cookie) return current;
    for (final account in _accounts.values) {
      if (account.cookie == cookie) return _accounts[endpoint] = account;
    }
    return _accounts[endpoint] = _DouyinSearchAccount(cookie);
  }

  static String _cookieHeader(String cookie, String msToken) {
    if (msToken.isEmpty || msToken == cookieValue(cookie, 'msToken')) {
      return cookie;
    }
    // 更新服务端续发的 token，其余 Cookie 保持原顺序和作用域内的同名条目。
    return [
      for (final pair in cookie.split(';').map((part) => part.trim()))
        if (pair.isNotEmpty && pair.split('=').first.trim() != 'msToken') pair,
      'msToken=$msToken',
    ].join('; ');
  }

  static String searchUrl(String keyword, {required bool anchors}) =>
      'https://www.douyin.com/search/${Uri.encodeComponent(keyword)}?type=${anchors ? 'user' : 'live'}';

  Future<({Map<String, dynamic> data, String? msToken})> _request(
    Uri endpoint,
    Map<String, String> parameters, {
    required String referer,
    required String cookie,
    required String msToken,
    int? page,
  }) async {
    final fingerprint = cookieValue(cookie, 's_v_web_id');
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
      if (fingerprint.isNotEmpty) 'verifyFp': fingerprint,
      if (fingerprint.isNotEmpty) 'fp': fingerprint,
      if (msToken.isNotEmpty) 'msToken': msToken,
    };
    final uri = endpoint.replace(queryParameters: params);
    final signature = DouyinSearchSign.sign(
      uri.query,
      DouyinSite.kDefaultUserAgent,
    );
    final url = '$uri&a_bogus=${Uri.encodeComponent(signature)}';
    final log = page == null ? null : onDiagnostic;
    final label = log == null
        ? ''
        : '[抖音搜索] #${++_requestSequence} '
              '${endpoint.path.endsWith('/discover/search/') ? '主播' : '房间'} 第$page页';
    // 不走会打印完整请求头的共享拦截器，避免将搜索登录态写入日志。
    final client = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 20),
        sendTimeout: const Duration(seconds: 15),
      ),
    );
    try {
      log?.call('$label 发起请求 msToken=${msToken.isEmpty ? '无' : '已携带'}');
      final response = await client.get<String>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          headers: {
            'User-Agent': DouyinSite.kDefaultUserAgent,
            'Referer': referer,
            'Accept': 'application/json, text/plain, */*',
            'Accept-Language': 'zh-CN,zh;q=0.9',
            'Cookie': _cookieHeader(cookie, msToken),
          },
        ),
        cancelToken: LiveRequestScope.currentCancelToken,
      );
      return (
        data: readResponse(
          response.data,
          onStatus: log == null
              ? null
              : (code, verificationRequired) => log(
                  '$label HTTP ${response.statusCode} 业务码=${code ?? '无'}'
                  '${verificationRequired ? ' verify_check' : ''}',
                ),
        ),
        msToken: response.headers.value('x-ms-token'),
      );
    } on DioException catch (error) {
      log?.call(
        '$label HTTP ${error.response?.statusCode ?? '无'} ${error.type.name}',
      );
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

  static Map<String, dynamic> readResponse(
    dynamic value, {
    void Function(int? code, bool verificationRequired)? onStatus,
  }) {
    final response = map(value);
    if (response.isEmpty) {
      onStatus?.call(null, false);
      throw CoreError('抖音未返回有效搜索数据，请稍后重试；持续失败时请检查搜索授权');
    }
    final code = int.tryParse('${response['status_code'] ?? 0}') ?? -1;
    if (code != 0) {
      onStatus?.call(code, false);
      if (code == 2483) {
        throw CoreError('抖音搜索需要网页登录，ttwid 不能代替登录，$_authorizationHint');
      }
      throw CoreError('抖音搜索暂不可用，$_authorizationHint');
    }
    final nilInfo = map(response['search_nil_info']);
    final verificationRequired =
        nilInfo['search_nil_type'] == 'verify_check' ||
        nilInfo['search_nil_item'] == 'verify_check';
    onStatus?.call(code, verificationRequired);
    if (verificationRequired) {
      throw DouyinSearchVerificationRequired();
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

class _DouyinSearchAccount {
  final String cookie;
  String msToken;
  final sessions = <(String, bool), _DouyinSearchSession>{};

  _DouyinSearchAccount(this.cookie) : msToken = cookieValue(cookie, 'msToken');
}

/// 一轮搜索的服务端游标、搜索标识和 token；刷新首屏时整体替换。
class _DouyinSearchSession {
  String msToken;
  String nextOffset = '0';
  int nextPage = 1;
  String? searchId;
  Future<Map<String, dynamic>>? pending;

  _DouyinSearchSession(this.msToken);
}
