import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';

import 'common/cookie_util.dart';
import 'common/core_error.dart';
import 'common/custom_interceptor.dart';
import 'common/http_client.dart';
import 'common/kuaishou_live_link.dart';
import 'common/live_request_scope.dart';
import 'danmaku/kuaishou_danmaku.dart';
import 'interface/live_site.dart';
import 'model/kuaishou_authorization.dart';
import 'model/live_anchor_item.dart';
import 'model/live_category.dart';
import 'model/live_category_result.dart';
import 'model/live_play_quality.dart';
import 'model/live_play_url.dart';
import 'model/live_room_detail.dart';
import 'model/live_room_item.dart';
import 'model/live_search_result.dart';

class KuaishouSite extends LiveSite {
  static const userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';
  static const _origin = KuaishouLiveLink.origin;
  static const _roomError = '快手直播间状态暂时不可用，请稍后重试';
  static const _searchError = '快手搜索暂时不可用，请稍后重试';
  static const _playError = '快手暂未提供可用的 H.264 播放线路，请刷新重试';
  static const _loginRejected = '快手登录失效或需要验证，请在账号设置中重新登录';
  static final _initialState = RegExp(r'window\.__INITIAL_STATE__\s*=\s*');
  static const _kwwSuffix = '###ssrc';
  static final _unsafeHeaderValue = RegExp(r'[^\x20-\x7e]');

  KuaishouSite() {
    id = 'kuaishou';
    name = '快手直播';
  }

  KuaishouAuthorization Function()? authorizationProvider;

  KuaishouAuthorization _authorization() {
    try {
      return authorizationProvider?.call() ?? const KuaishouAuthorization();
    } catch (_) {
      throw CoreError('无法读取快手登录凭证，请在账号设置中重新登录');
    }
  }

  KuaishouAuthorization _requireAuthorization() {
    final auth = _authorization();
    final issue = auth.issue;
    if (issue != null) throw CoreError(issue);
    return auth;
  }

  Future<T?> _get<T>(
    String path, {
    required String failure,
    Map<String, Object>? query,
    String? referer,
    KuaishouAuthorization? auth,
    String kww = '',
    ResponseType type = ResponseType.json,
    CancelToken? cancel,
  }) async {
    try {
      final result = await HttpClient.instance.dio.get<T>(
        '$_origin$path',
        queryParameters: query,
        options: Options(
          headers: {
            'User-Agent': userAgent,
            'Accept': type == ResponseType.plain
                ? 'text/html,application/xhtml+xml'
                : 'application/json, text/plain, */*',
            if (referer != null) 'Referer': referer,
            if (auth != null) 'Cookie': normalizeCookie(auth.cookie),
            if (kww.isNotEmpty) 'Kww': kww,
          },
          responseType: type,
          followRedirects: false,
          receiveDataWhenStatusError: false,
          extra: {CustomInterceptor.sensitiveRequestKey: true},
        ),
        cancelToken: cancel ?? LiveRequestScope.currentCancelToken,
      );
      return result.data;
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) throw CoreError('请求已取消');
      final status = error.response?.statusCode ?? 0;
      if (auth != null &&
          ({401, 403, 412}.contains(status) ||
              (status >= 300 && status < 400))) {
        throw CoreError(_loginRejected);
      }
      if (status == 429) throw CoreError('快手请求过于频繁，请稍后重试');
      throw CoreError(failure);
    }
  }

  Future<Map<String, dynamic>> _getData(
    String path, {
    required String failure,
    Map<String, Object>? query,
    String? referer,
    KuaishouAuthorization? auth,
    String kww = '',
    CancelToken? cancel,
  }) async {
    final response = await _get<Object>(
      path,
      failure: failure,
      query: query,
      referer: referer,
      auth: auth,
      kww: kww,
      cancel: cancel,
    );
    final payload = _map(response);
    final data = payload['data'];
    if (data is Map<String, dynamic>) return data;
    throw CoreError(failure);
  }

  @override
  Future<List<LiveCategory>> getCategores() async {
    const names = ['热门', '网游', '单机', '手游', '棋牌', '娱乐', '综合', '文化'];
    final categories = await Future.wait([
      for (final (index, name) in names.indexed)
        _getCategory((index + 1).toString(), name),
    ]);
    return categories
        .where((category) => category.children.isNotEmpty)
        .toList();
  }

  Future<LiveCategory> _getCategory(String id, String name) async {
    const pageSize = 30;
    final children = <LiveSubCategory>[];
    final seen = <String>{};
    for (var page = 1; ; page++) {
      final data = await _getData(
        '/live_api/category/data',
        failure: '快手分类暂时不可用，请稍后重试',
        query: {'type': id, 'page': page, 'size': pageSize},
      );
      final rows = _rows(data['list']);
      final before = children.length;
      for (final item in rows) {
        final categoryId = _text(item['id']);
        final categoryName = _text(item['name']);
        if (categoryId.isEmpty ||
            categoryName.isEmpty ||
            !seen.add(categoryId)) {
          continue;
        }
        final poster = _image(item['poster']);
        children.add(
          LiveSubCategory(
            id: categoryId,
            name: categoryName,
            parentId: id,
            pic: poster.isEmpty ? null : poster,
          ),
        );
      }
      if (children.length == before ||
          !_hasMore(data, rows.length >= pageSize)) {
        break;
      }
    }
    return LiveCategory(id: id, name: name, children: children);
  }

  @override
  Future<LiveCategoryResult> getCategoryRooms(
    LiveSubCategory category, {
    int page = 1,
  }) async {
    const pageSize = 20;
    final path = category.id.length < 7 ? 'gameboard' : 'non-gameboard';
    final data = await _getData(
      '/live_api/$path/list',
      failure: '快手分类直播暂时不可用，请稍后重试',
      query: {
        'filterType': 0,
        'pageSize': pageSize,
        'gameId': category.id,
        'page': page,
      },
    );
    final rows = _rows(data['list']);
    return LiveCategoryResult(
      hasMore: _hasMore(data, rows.length >= pageSize),
      items: _roomItems(rows),
    );
  }

  @override
  Future<LiveCategoryResult> getRecommendRooms({int page = 1}) async {
    if (page > 1) return LiveCategoryResult(hasMore: false, items: []);
    final data = await _getData(
      '/live_api/home/list',
      failure: '快手推荐直播暂时不可用，请稍后重试',
    );
    final items = _roomItems([
      for (final group in _rows(data['list']))
        for (final game in _rows(group['gameLiveInfo']))
          ..._rows(game['liveInfo']),
    ]);
    if (items.any((item) => item.online > 0)) {
      items.sort((a, b) => b.online.compareTo(a.online));
    }
    return LiveCategoryResult(hasMore: false, items: items);
  }

  @override
  Future<LiveSearchRoomResult> searchRooms(
    String keyword, {
    int page = 1,
  }) async {
    final search = await _search(keyword, page, anchors: false);
    return LiveSearchRoomResult(
      hasMore: search.hasMore,
      items: _roomItems(search.rows),
    );
  }

  @override
  Future<LiveSearchAnchorResult> searchAnchors(
    String keyword, {
    int page = 1,
  }) async {
    final search = await _search(keyword, page, anchors: true);
    return LiveSearchAnchorResult(
      hasMore: search.hasMore,
      items: [
        for (final item in search.rows)
          if (KuaishouLiveLink.publicRoomUri(_text(item['id'])) != null)
            LiveAnchorItem(
              roomId: _text(item['id']),
              avatar: _image(item['avatar']),
              userName: _text(item['name']),
              liveStatus: _flag(item['living']) || _flag(item['isLiving']),
              online: _number(item['watchingCount']),
            ),
      ],
    );
  }

  Future<({Iterable<Map<String, dynamic>> rows, bool hasMore})> _search(
    String keyword,
    int page, {
    required bool anchors,
  }) async {
    final auth = _requireAuthorization();
    keyword = keyword.trim();
    if (keyword.isEmpty) {
      return (rows: const <Map<String, dynamic>>[], hasMore: false);
    }
    final referer = Uri.https(KuaishouLiveLink.liveHost, '/search', {
      'keyword': keyword,
    }).toString();
    final mode = anchors ? 'author' : 'liveStream';
    final data = await _getData(
      '/live_api/search/$mode',
      failure: _searchError,
      referer: referer,
      auth: auth,
      query: {
        'keyword': keyword,
        'page': page,
        'ussid': '',
        if (anchors) ...{'key': keyword, 'count': 15, 'lssid': ''},
      },
    );
    if (data['result'] != null && _number(data['result']) != 1) {
      throw CoreError(_loginRejected);
    }
    final rows = _rows(data['list']);
    if (rows.isNotEmpty || page > 1) {
      return (
        rows: rows,
        hasMore: _hasMore(data, rows.length >= (anchors ? 15 : 1)),
      );
    }

    final overview = await _getData(
      '/live_api/search/overview',
      failure: _searchError,
      referer: referer,
      auth: auth,
      query: {'keyword': keyword, 'ussid': ''},
    );
    if (overview['result'] != null && _number(overview['result']) != 1) {
      throw CoreError(_loginRejected);
    }
    final section = anchors ? 'authors' : 'liveStreams';
    return (
      rows: _rows(overview['list'])
          .where((item) => item['type'] == section)
          .expand((item) => _rows(item['list'])),
      hasMore: false,
    );
  }

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) async {
    KuaishouAuthorization? auth;
    try {
      final snapshot = _authorization();
      if (snapshot.issue == null) auth = snapshot;
    } on CoreError {
      // 访客取流独立于账号存储状态。
    }
    final url =
        KuaishouLiveLink.publicRoomUri(roomId) ??
        KuaishouLiveLink.publicRoomUri(
          await KuaishouLiveLink.resolveRoomId(roomId) ?? '',
        );
    if (url == null) throw CoreError('请输入有效的快手直播间地址或房间号');
    final id = url.pathSegments.last;

    LiveRoomDetail? guest;
    try {
      guest = await _loadDetail(url, id);
      if (guest != null && guest.status && guest.data is _KuaishouPlayback) {
        return guest;
      }
    } on CoreError {
      if (LiveRequestScope.currentCancelToken?.isCancelled == true ||
          auth == null) {
        rethrow;
      }
    }
    if (auth != null) {
      try {
        final authenticated = await _loadDetail(url, id, auth: auth);
        if (authenticated != null && (guest == null || authenticated.status)) {
          return authenticated;
        }
      } on CoreError {
        if (LiveRequestScope.currentCancelToken?.isCancelled == true) rethrow;
      }
    }
    if (guest != null) return guest;
    throw CoreError(_roomError);
  }

  Future<LiveRoomDetail?> _loadDetail(
    Uri url,
    String roomId, {
    KuaishouAuthorization? auth,
  }) async {
    final liveroom = await _getRoomPage(url, auth: auth);
    if (liveroom['playList'] is! List) return null;
    final room = _selectRoom(liveroom, roomId);
    var author = _map(room['author']);
    if (author.isEmpty) author = _map(liveroom['author']);
    final stream = _map(room['liveStream']);
    final game = _map(room['gameInfo']);
    final isLiving = _isLiving(room);
    final canonicalId = _roomId(room);
    final publicUrl = KuaishouLiveLink.publicRoomUri(canonicalId) ?? url;
    final streamId = _firstText([stream['id'], room['liveStreamId']]);
    final name = _text(author['name']);
    final description = _text(author['description']);
    return LiveRoomDetail(
      roomId: publicUrl.pathSegments.last,
      title: _firstText([_roomTitle(room), name]),
      cover: _image(
        _firstText([stream['poster'], room['poster']]),
        appendExtension: true,
      ),
      userName: name,
      userAvatar: _image(author['avatar']),
      online: isLiving
          ? _number(room['watchingCount'] ?? game['watchingCount'])
          : 0,
      introduction: description.isEmpty ? null : description,
      status: isLiving,
      url: publicUrl.toString(),
      data: isLiving ? _playback(stream['playUrls']) : null,
      danmakuData: isLiving && streamId.isNotEmpty
          ? KuaishouDanmakuRoom(
              url: publicUrl,
              streamId: streamId,
              expTag: _text(stream['expTag']),
              attach: _text(room['expTag']),
            )
          : null,
    );
  }

  Future<Map<String, dynamic>> _getRoomPage(
    Uri url, {
    KuaishouAuthorization? auth,
    CancelToken? cancel,
  }) async {
    final page = await _get<String>(
      url.path,
      failure: _roomError,
      auth: auth,
      type: ResponseType.plain,
      cancel: cancel,
    );
    if (page == null) return const {};
    return _map(_readRoomState(page)['liveroom']);
  }

  Map<String, dynamic> _readRoomState(String page) {
    final start = _initialState.firstMatch(page)?.end;
    if (start == null || !page.startsWith('{', start)) return const {};
    var depth = 0;
    var inString = false;
    var escaped = false;
    var offset = start;
    final json = StringBuffer();
    for (var index = start; index < page.length; index++) {
      final character = page[index];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (character == r'\') {
          escaped = true;
        } else if (character == '"') {
          inString = false;
        }
        continue;
      }
      if (character == '"') {
        inString = true;
      } else if (character == '{') {
        depth++;
      } else if (character == '}' && --depth == 0) {
        json.write(page.substring(offset, index + 1));
        try {
          return _map(jsonDecode(json.toString()));
        } on FormatException {
          return const {};
        }
      } else if (character == 'u' && page.startsWith('undefined', index)) {
        json.write(page.substring(offset, index));
        json.write('null');
        index += 'undefined'.length - 1;
        offset = index + 1;
      }
    }
    return const {};
  }

  @override
  Future<bool> getLiveStatus({required String roomId}) async =>
      (await getRoomDetail(roomId: roomId)).status;

  @override
  Future<List<LivePlayQuality>> getPlayQualites({
    required LiveRoomDetail detail,
  }) async {
    if (!detail.status) return [];
    final playback = detail.data;
    if (playback is! _KuaishouPlayback) throw CoreError(_playError);
    return [
      for (final entry in playback.qualities.entries)
        LivePlayQuality(
          quality: entry.key.name,
          sort: entry.key.sort,
          data: entry.value,
        ),
    ]..sort((a, b) => b.sort.compareTo(a.sort));
  }

  @override
  Future<LivePlayUrl> getPlayUrls({
    required LiveRoomDetail detail,
    required LivePlayQuality quality,
  }) async {
    if (!detail.status) throw CoreError('快手主播暂未开播');
    final playback = detail.data;
    if (playback is! _KuaishouPlayback) throw CoreError(_playError);
    final urls =
        playback.qualities[(name: quality.quality, sort: quality.sort)];
    if (urls == null) throw CoreError('快手当前画质已不可用，请刷新后重新选择');
    return LivePlayUrl(urls: urls);
  }

  @override
  KuaishouDanmaku getDanmaku() => KuaishouDanmaku(_getDanmakuTicket);

  Future<KuaishouDanmakuTicket> _getDanmakuTicket(
    KuaishouDanmakuRoom room,
    CancelToken cancel,
  ) async {
    final auth = _requireAuthorization();
    try {
      final liveroom = await _getRoomPage(room.url, auth: auth, cancel: cancel);
      final target = _selectRoom(liveroom, room.url.pathSegments.last);
      final streamId = _firstText([
        _map(target['liveStream'])['id'],
        target['liveStreamId'],
      ]);
      if (room.streamId == streamId) {
        final info = _map(target['websocketInfo']);
        final ticket = _buildTicket(
          _firstText([info['token'], liveroom['token']]),
          info['websocketUrls'] ??
              info['webSocketAddresses'] ??
              liveroom['websocketUrls'],
        );
        if (ticket != null) return ticket;
      }
    } on CoreError catch (error) {
      if (cancel.isCancelled || error.message == _loginRejected) rethrow;
    }
    final data = await _getData(
      '/live_api/liveroom/websocketinfo',
      failure: '快手弹幕连接失败，请刷新直播间后重试',
      query: {'liveStreamId': room.streamId},
      auth: auth,
      referer: room.url.toString(),
      kww: _serverKww(auth),
      cancel: cancel,
    );
    return _buildTicket(
          _text(data['token']),
          data['websocketUrls'] ?? data['webSocketAddresses'],
        ) ??
        (throw CoreError(_loginRejected));
  }

  KuaishouDanmakuTicket? _buildTicket(String token, Object? addresses) {
    final urls = <String>{
      if (addresses is List)
        for (final value in addresses.whereType<String>())
          if (KuaishouDanmaku.isSocketUrl(value)) value,
    };
    if (token.isEmpty || urls.isEmpty) return null;
    final random = Random.secure();
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
    final pageId = List.generate(
      16,
      (_) => chars[random.nextInt(chars.length)],
    ).join();
    return KuaishouDanmakuTicket(
      token: token,
      urls: urls.toList(growable: false),
      pageId: pageId,
      userAgent: userAgent,
    );
  }

  static String _serverKww(KuaishouAuthorization auth) {
    final fromCookie = cookieValue(auth.cookie, 'kwfv1');
    if (fromCookie.isNotEmpty) {
      try {
        final header = Uri.decodeComponent(fromCookie);
        final formatted = _formatKww(header);
        if (formatted.isNotEmpty) {
          return formatted;
        }
      } on ArgumentError {
        // 使用同一登录快照中的显式请求头。
      } on FormatException {
        // 使用同一登录快照中的显式请求头。
      }
    }
    return _formatKww(auth.kww);
  }

  static String _formatKww(String value) {
    if (_unsafeHeaderValue.hasMatch(value)) return '';
    final header = value.trim();
    if (header.isEmpty) return '';
    // 兼容网页保存的 kwfv1 和从官方请求复制的完整 Kww。
    final formatted = header.contains('###') ? header : '$header$_kwwSuffix';
    return formatted.length <= 4096 ? formatted : '';
  }
}

typedef _QualityKey = ({String name, int sort});

class _KuaishouPlayback {
  final Map<_QualityKey, List<String>> qualities;
  _KuaishouPlayback(this.qualities);
}

_KuaishouPlayback? _playback(Object? playUrls) {
  final h264 = _map(_map(playUrls)['h264']);
  final raw = h264['adaptationSet'];
  final sets = raw is List ? _rows(raw) : [_map(raw)];
  final sources = <_QualityKey, Set<String>>{};
  for (final set in sets) {
    for (final quality in _rows(set['representation'])) {
      if (_flag(quality['hidden'])) continue;
      final name = _text(quality['name']);
      final sort = _number(quality['level']);
      final backups = quality['backupUrls'];
      final urls = [
        quality['url'],
        quality['backupUrl'],
        if (backups is List) ...backups,
      ].map(_httpUrl).where((url) => url.isNotEmpty);
      if (urls.isEmpty) continue;
      sources
          .putIfAbsent((name: name.isEmpty ? '默认' : name, sort: sort), () => {})
          .addAll(urls);
    }
  }
  if (sources.isEmpty) return null;
  return _KuaishouPlayback({
    for (final entry in sources.entries)
      entry.key: List.unmodifiable(entry.value),
  });
}

Map<String, dynamic> _map(Object? value) =>
    value is Map<String, dynamic> ? value : const {};

Iterable<Map<String, dynamic>> _rows(Object? value) =>
    value is List ? value.whereType<Map<String, dynamic>>() : const [];

String _text(Object? value) {
  if (value is String) return value.trim();
  if (value is int) return value.toString();
  return '';
}

String _firstText(Iterable<Object?> values) =>
    values.map(_text).firstWhere((value) => value.isNotEmpty, orElse: () => '');

int _number(Object? value) {
  if (value is num && value.isFinite) return value.toInt();
  return int.tryParse(_text(value)) ?? 0;
}

bool _flag(Object? value) =>
    value == true ||
    value == 1 ||
    _text(value).toLowerCase() == 'true' ||
    _text(value) == '1';

bool _hasMore(Map<String, dynamic> data, bool fallback) =>
    data['hasMore'] == null ? fallback : _flag(data['hasMore']);

String _roomId(Map<String, dynamic> room) =>
    _firstText([_map(room['author'])['id'], room['authorId'], room['userId']]);

Map<String, dynamic> _selectRoom(Map<String, dynamic> liveroom, String roomId) {
  final rooms = _rows(liveroom['playList']);
  final matches = rooms.where((room) => _roomId(room) == roomId);
  return matches.where(_isLiving).firstOrNull ??
      matches.firstOrNull ??
      (rooms.length == 1 ? rooms.first : const {});
}

String _roomTitle(Map<String, dynamic> room) {
  final stream = _map(room['liveStream']);
  return _firstText([
    room['caption'],
    room['title'],
    stream['caption'],
    stream['title'],
    _map(room['gameInfo'])['name'],
    _map(room['author'])['name'],
    room['userName'],
  ]);
}

bool _isLiving(Map<String, dynamic> room) =>
    _flag(room['isLiving']) ||
    _flag(room['living']) ||
    _firstText([
      _map(room['liveStream'])['id'],
      room['liveStreamId'],
    ]).isNotEmpty;

List<LiveRoomItem> _roomItems(Iterable<Map<String, dynamic>> rows) {
  final rooms = <LiveRoomItem>[];
  for (final room in rows) {
    final id = _roomId(room);
    if (KuaishouLiveLink.publicRoomUri(id) == null) continue;
    final game = _map(room['gameInfo']);
    final author = _map(room['author']);
    rooms.add(
      LiveRoomItem(
        roomId: id,
        title: _roomTitle(room),
        cover: _image(
          _firstText([
            room['poster'],
            room['coverUrl'],
            _map(room['liveStream'])['poster'],
            game['poster'],
          ]),
          appendExtension: true,
        ),
        userName: _firstText([author['name'], room['userName']]),
        online: _number(room['watchingCount'] ?? game['watchingCount']),
      ),
    );
  }
  return rooms;
}

String _httpUrl(Object? value) {
  final text = _text(value);
  final url = text.startsWith('//') ? 'https:$text' : text;
  final uri = Uri.tryParse(url);
  return uri != null && KuaishouLiveLink.isHttpUri(uri) ? url : '';
}

String _image(Object? value, {bool appendExtension = false}) {
  final url = _httpUrl(value);
  if (url.isEmpty || !appendExtension) return url;
  final uri = Uri.parse(url);
  final filename = uri.pathSegments.lastOrNull ?? '';
  if (filename.isEmpty || filename.contains('.') || uri.hasQuery) return url;
  return url.replaceFirst(RegExp(r'(?=#|$)'), '.jpg');
}
