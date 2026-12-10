import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/convert_helper.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/douyin_search.dart';
import 'package:simple_live_core/src/scripts/douyin_sign.dart';

class DouyinSearchVerificationRequired extends CoreError {
  DouyinSearchVerificationRequired() : super('抖音暂未接受本次搜索请求，请稍后重试；持续失败时请检查搜索授权');
}

class DouyinSite implements LiveSite {
  @override
  String id = "douyin";

  @override
  String name = "抖音直播";

  @override
  LiveDanmaku getDanmaku() => DouyinDanmaku();

  /// 使用 QQBrowser User-Agent（参考 DouyinLiveRecorder）
  static const String kDefaultUserAgent =
      "Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/116.0.5845.97 Safari/537.36 Core/1.116.567.400 QQBrowser/19.7.6764.400";

  static const String kDefaultReferer = "https://live.douyin.com";

  static const String kDefaultAuthority = "live.douyin.com";

  @Deprecated("The default ttwid is now fetched automatically.")
  static const String kDefaultCookie =
      "ttwid=1%7CB1qls3GdnZhUov9o2NxOMxxYS2ff6OSvEWbv0ytbES4%7C1680522049%7C280d802d6d478e3e78d0c807f7c487e7ffec0ae4e5fdd6a0fe74c3c6af149511";

  static const Duration _guestTtwidCacheDuration = Duration(hours: 6);
  static const Duration _guestTtwidFailureCacheDuration = Duration(minutes: 1);

  /// 用户手动设置的 Cookie（兼容单独的 ttwid）；留空时自动获取匿名凭证。
  ///
  /// 仅用于取流，搜索与弹幕不会借用该值。
  String cookie = "";

  /// 仅在取流授权开启时返回完整 Cookie；为空时沿用手动 ttwid/游客路径。
  Future<String> Function()? streamCookieProvider;

  /// 仅在弹幕授权开启时返回完整 Cookie；与取流、搜索授权相互独立。
  Future<String> Function()? danmakuCookieProvider;

  /// 可选的网页登录态，仅用于搜索和用户资料。
  Future<String> Function()? searchCookieProvider;

  /// 按接口地址读取网页 Cookie。未提供时沿用通用的搜索授权。
  Future<String> Function(Uri url)? searchCookieProviderForUrl;

  /// 记录搜索请求的页码和状态，供客户端排查搜索失败。
  set searchDiagnosticLogger(void Function(String)? logger) {
    _searchClient.onDiagnostic = logger;
  }

  late final DouyinSearchClient _searchClient = DouyinSearchClient((url) async {
    final provider = searchCookieProviderForUrl;
    final searchCookie = await _readCookieProvider(
      provider == null ? searchCookieProvider : () => provider(url),
    );
    if (searchCookie.isNotEmpty) return searchCookie;
    // 不经过取流请求头，也不使用手动覆盖值，防止搜索借用其他授权。
    return await _getGuestTtwid() ?? '';
  });

  Future<String> _readCookieProvider(
    Future<String> Function()? provider,
  ) async {
    try {
      return (await provider?.call() ?? '').trim();
    } on CoreError {
      rethrow;
    } catch (_) {
      // provider 的异常可能包含凭证，不将原始异常交给日志或调用方。
      throw CoreError('读取抖音授权失败，请到“账号管理”的“抖音直播”重新登录');
    }
  }

  String? _cachedGuestTtwid;
  DateTime? _guestTtwidFetchedAt;
  Future<String?>? _guestTtwidRequest;
  int _guestTtwidGeneration = 0;

  // 复用连接但不保存 Cookie，所有凭证仅通过每次请求的 Options 传入。
  late final Dio _cookieClient = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 20),
      sendTimeout: const Duration(seconds: 20),
    ),
  );

  void _logDebug(String msg) {
    // 同时使用 print 和 CoreLog 确保日志输出
    print("[Douyin] $msg");
    CoreLog.d("[Douyin] $msg");
  }

  Map<String, dynamic> headers = {
    "Authority": kDefaultAuthority,
    "Referer": kDefaultReferer,
    "User-Agent": kDefaultUserAgent,
  };

  Future<Map<String, dynamic>> getRequestHeaders({String? referer}) async {
    final requestHeaders = Map<String, dynamic>.from(headers);
    if (referer != null && referer.isNotEmpty) {
      requestHeaders["Referer"] = referer;
    }

    final streamCookie = await _readCookieProvider(streamCookieProvider);
    // 未授权时完全保留原有手动 ttwid/游客路径。
    final requestCookie = streamCookie.isNotEmpty
        ? streamCookie
        : (cookie.isNotEmpty ? cookie : await _getGuestTtwid());
    if (requestCookie != null && requestCookie.isNotEmpty) {
      requestHeaders["cookie"] = requestCookie;
    }
    return requestHeaders;
  }

  Map<String, String> _parseCookie(String value) {
    final cookies = <String, String>{};
    for (final pair in value.split(';')) {
      final separator = pair.indexOf('=');
      if (separator <= 0) continue;
      cookies[pair.substring(0, separator).trim()] = pair
          .substring(separator + 1)
          .trim();
    }
    return cookies;
  }

  /// 签名参数与请求头必须取自同一次 provider 返回的完整 Cookie。
  String _signRequestUrl(Uri uri, Map<String, dynamic> requestHeaders) {
    final cookies = <String, String>{};
    for (final entry in requestHeaders.entries) {
      if (entry.key.toLowerCase() == 'cookie') {
        cookies.addAll(_parseCookie(entry.value.toString()));
      }
    }
    final msToken = cookies['msToken'];
    final fingerprint = cookies['s_v_web_id'];
    // getAbogusUrl 会追加现有或动态生成的 token，只保留这一个实际值。
    final query = Map<String, String>.from(uri.queryParameters)
      ..remove('msToken');
    if (fingerprint != null && fingerprint.isNotEmpty) {
      query['verifyFp'] = fingerprint;
      query['fp'] = fingerprint;
    }
    return DouyinSign.getAbogusUrl(
      uri.replace(queryParameters: query).toString(),
      kDefaultUserAgent,
      msToken: msToken,
    );
  }

  /// 带 Cookie 的请求不能进入会记录完整请求头及 Set-Cookie 的共享拦截器。
  Future<dynamic> _getWithHeaders(
    String url, {
    Map<String, dynamic>? queryParameters,
    required Map<String, dynamic> header,
    ResponseType responseType = ResponseType.json,
    String method = 'GET',
  }) async {
    final hasCookie = header.entries.any(
      (entry) =>
          entry.key.toLowerCase() == 'cookie' &&
          entry.value.toString().trim().isNotEmpty,
    );
    if (!hasCookie && method != 'HEAD') {
      if (responseType == ResponseType.plain) {
        return HttpClient.instance.getText(
          url,
          queryParameters: queryParameters,
          header: header,
        );
      }
      return HttpClient.instance.getJson(
        url,
        queryParameters: queryParameters,
        header: header,
      );
    }

    try {
      final response = await _cookieClient.request<dynamic>(
        url,
        queryParameters: queryParameters,
        options: Options(
          method: method,
          headers: header,
          responseType: responseType,
          receiveDataWhenStatusError: true,
        ),
        cancelToken: LiveRequestScope.currentCancelToken,
      );
      return method == 'HEAD' ? response : response.data;
    } on DioException catch (error) {
      // 保留原 HEAD 方法在非成功状态下仍读取 Set-Cookie 的语义。
      if (method == 'HEAD' &&
          error.type == DioExceptionType.badResponse &&
          error.response != null) {
        return error.response!;
      }
      // 不透传异常、响应体或请求头，避免调用方日志间接输出登录态。
      switch (error.type) {
        case DioExceptionType.cancel:
          throw CoreError('请求已取消');
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
          throw CoreError('网络请求超时，请检查网络后重试');
        case DioExceptionType.connectionError:
          throw CoreError('无法连接到服务器，请检查网络后重试');
        case DioExceptionType.badCertificate:
          throw CoreError('服务器证书校验失败');
        default:
          throw CoreError(
            '抖音请求失败，请稍后重试',
            statusCode: error.response?.statusCode ?? 0,
          );
      }
    }
  }

  Future<String?> _getGuestTtwid({bool forceRefresh = false}) {
    final now = DateTime.now();
    final cachedAt = _guestTtwidFetchedAt;
    final cacheDuration = _cachedGuestTtwid == null
        ? _guestTtwidFailureCacheDuration
        : _guestTtwidCacheDuration;
    if (!forceRefresh &&
        cachedAt != null &&
        now.difference(cachedAt) < cacheDuration) {
      return Future.value(_cachedGuestTtwid);
    }

    final pendingRequest = _guestTtwidRequest;
    if (pendingRequest != null) {
      return pendingRequest;
    }

    final generation = _guestTtwidGeneration;
    late final Future<String?> request;
    request = _fetchGuestTtwid()
        .then((ttwid) {
          // A manual reset may supersede this request while it is in flight.
          // Do not let that older result repopulate the cleared cache.
          if (generation == _guestTtwidGeneration) {
            _cachedGuestTtwid = ttwid;
            _guestTtwidFetchedAt = DateTime.now();
          }
          if (ttwid == null) {
            _logDebug("未获取到访客 ttwid，将尝试无 Cookie 请求");
          } else {
            _logDebug("已自动获取抖音访客 ttwid");
          }
          return ttwid;
        })
        .whenComplete(() {
          if (identical(_guestTtwidRequest, request)) {
            _guestTtwidRequest = null;
          }
        });
    _guestTtwidRequest = request;
    return request;
  }

  /// 清除内存中的访客凭证并立即重新获取。
  ///
  /// 等待已开始的请求结束，避免它在刷新后把旧凭证写回缓存。
  Future<String?> refreshGuestTtwid() async {
    _guestTtwidGeneration++;
    _cachedGuestTtwid = null;
    _guestTtwidFetchedAt = null;

    final pendingRequest = _guestTtwidRequest;
    if (pendingRequest != null) {
      try {
        await pendingRequest;
      } catch (_) {
        // 即使旧请求失败，也继续执行新的凭证获取。
      }
    }

    return _getGuestTtwid(forceRefresh: true);
  }

  Future<String?> _fetchGuestTtwid() async {
    String? parseTtwid(dynamic setCookies) {
      if (setCookies is! Iterable) return null;
      for (final setCookie in setCookies) {
        final cookiePair = setCookie.toString().split(";").first.trim();
        final separator = cookiePair.indexOf("=");
        if (separator <= 0) continue;
        final cookieName = cookiePair.substring(0, separator).trim();
        if (cookieName.toLowerCase() == "ttwid") {
          return cookiePair;
        }
      }
      return null;
    }

    // Avoid the shared HTTP interceptor here: verbose HTTP logs include Set-Cookie.
    final client = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 20),
        sendTimeout: const Duration(seconds: 20),
      ),
    );
    try {
      try {
        final response = await client.post(
          "https://ttwid.bytedance.com/ttwid/union/register/",
          data: {
            "aid": 6383,
            "union": true,
            "needFid": false,
            "region": "cn",
            "cbUrlProtocol": "https",
            "service": "live.douyin.com",
          },
          options: Options(
            headers: {"User-Agent": kDefaultUserAgent},
            contentType: Headers.jsonContentType,
            responseType: ResponseType.plain,
          ),
        );
        final ttwid = parseTtwid(response.headers["set-cookie"]);
        if (ttwid != null) return ttwid;
      } catch (_) {
        // 注册接口不可用时，再尝试从直播首页获取访客 Cookie。
      }

      try {
        final response = await client.head(
          "https://live.douyin.com/",
          options: Options(headers: Map<String, dynamic>.from(headers)),
        );
        return parseTtwid(response.headers["set-cookie"]);
      } catch (_) {
        // 获取失败时保留无 Cookie 请求路径，避免阻断普通房间解析。
        return null;
      }
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<List<LiveCategory>> getCategores() async {
    List<LiveCategory> categories = [];
    var result = await _getWithHeaders(
      "https://live.douyin.com/",
      queryParameters: {},
      header: await getRequestHeaders(),
      responseType: ResponseType.plain,
    );

    final categoryData = _extractCategoryData(result);
    if (categoryData == null || categoryData.isEmpty) {
      // 拿不到分类说明页面结构又变了，抛明确异常让界面提示，
      // 而不是返回空列表让用户对着空白页无从下手。
      throw CoreError("抖音分类解析失败：首页未找到 categoryData");
    }

    for (var item in categoryData) {
      List<LiveSubCategory> subs = [];
      var partition = item["partition"];
      if (partition is! Map) {
        continue;
      }
      var id = '${partition["id_str"]},${partition["type"]}';
      final subList = item["sub_partition"];
      if (subList is List) {
        for (var subItem in subList) {
          final subPartition = subItem["partition"];
          if (subPartition is! Map) {
            continue;
          }
          var subCategory = LiveSubCategory(
            id: '${subPartition["id_str"]},${subPartition["type"]}',
            name: asT<String?>(subPartition["title"]) ?? "",
            parentId: id,
            pic: "",
          );
          subs.add(subCategory);
        }
      }

      var category = LiveCategory(
        children: subs,
        id: id,
        name: asT<String?>(partition["title"]) ?? "",
      );
      subs.insert(
        0,
        LiveSubCategory(
          id: category.id,
          name: category.name,
          parentId: category.id,
          pic: "",
        ),
      );
      categories.add(category);
    }
    return categories;
  }

  /// 从首页 HTML 里提取 `categoryData` 数组
  ///
  /// 之前用的是一条正则：`\{\\"pathname\\":\\"/\\",\\"categoryData.*?\]\\n`，
  /// 它依赖两个非常脆弱的特征——数据以 `]\n` 结尾、且整段在同一行里。
  /// 抖音首页改成 Next.js RSC 的流式输出后，这行数据不再换行结尾，
  /// 正则匹配到空串，json.decode 直接抛异常，分类页就成了空白页。
  ///
  /// 现在改成「定位起点 + 括号配平」：从 `categoryData":` 往后扫描，
  /// 跳过字符串内的括号（要考虑转义），数到配平为止。
  /// 这样不管数据里有没有换行、嵌套多深都能正确截取。
  List? _extractCategoryData(String html) {
    // 数据是 JSON 字符串里嵌 JSON，引号被转义成了 \"
    const escapedKey = '\\"categoryData\\":';
    const rawKey = '"categoryData":';

    var start = html.indexOf(escapedKey);
    var fromEscaped = true;
    if (start < 0) {
      start = html.indexOf(rawKey);
      fromEscaped = false;
    }
    if (start < 0) {
      return null;
    }

    final bodyStart = start + (fromEscaped ? escapedKey.length : rawKey.length);
    final end = _matchBracketEnd(html, bodyStart);
    if (end < 0) {
      return null;
    }

    var raw = html.substring(bodyStart, end);
    if (fromEscaped) {
      raw = raw.replaceAll('\\"', '"').replaceAll(r'\\', r'\');
    }

    try {
      final decoded = json.decode(raw);
      return decoded is List ? decoded : null;
    } catch (_) {
      _logDebug('抖音分类数据解析失败');
      return null;
    }
  }

  /// 从 [start] 开始找到一个完整 JSON 数组/对象的结束位置（下标 exclusive）
  ///
  /// 需要正确处理字符串与转义，否则 `{"title":"a]b"}` 这类内容会提前截断。
  int _matchBracketEnd(String s, int start) {
    // 跳过数组前的空白
    var i = start;
    while (i < s.length && (s[i] == ' ' || s[i] == '\n' || s[i] == '\r')) {
      i++;
    }
    if (i >= s.length || (s[i] != '[' && s[i] != '{')) {
      return -1;
    }

    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var idx = i; idx < s.length; idx++) {
      final ch = s[idx];
      if (escaped) {
        escaped = false;
        continue;
      }
      if (ch == r'\') {
        escaped = true;
        continue;
      }
      if (ch == '"') {
        inString = !inString;
        continue;
      }
      if (inString) {
        continue;
      }
      if (ch == '[' || ch == '{') {
        depth++;
      } else if (ch == ']' || ch == '}') {
        depth--;
        if (depth == 0) {
          return idx + 1;
        }
      }
    }
    return -1;
  }

  @override
  Future<LiveCategoryResult> getCategoryRooms(
    LiveSubCategory category, {
    int page = 1,
  }) async {
    var ids = category.id.split(',');
    var partitionId = ids[0];
    var partitionType = ids[1];

    String serverUrl =
        "https://live.douyin.com/webcast/web/partition/detail/room/v2/";
    var uri = Uri.parse(serverUrl).replace(
      scheme: "https",
      port: 443,
      queryParameters: {
        "aid": '6383',
        "app_name": "douyin_web",
        "live_id": '1',
        "device_platform": "web",
        "language": "zh-CN",
        "enter_from": "link_share",
        "cookie_enabled": "true",
        "screen_width": "1980",
        "screen_height": "1080",
        "browser_language": "zh-CN",
        "browser_platform": "Win32",
        "browser_name": "Edge",
        "browser_version": "125.0.0.0",
        "browser_online": "true",
        "count": '15',
        "offset": ((page - 1) * 15).toString(),
        "partition": partitionId,
        "partition_type": partitionType,
        "req_from": '2',
      },
    );
    final requestHeaders = await getRequestHeaders();
    final requestUrl = _signRequestUrl(uri, requestHeaders);

    var result = await _getWithHeaders(requestUrl, header: requestHeaders);

    var hasMore = (result["data"]["data"] as List).length >= 15;
    var items = <LiveRoomItem>[];
    for (var item in result["data"]["data"]) {
      var roomItem = LiveRoomItem(
        roomId: item["web_rid"],
        title: item["room"]["title"].toString(),
        cover: item["room"]["cover"]["url_list"][0].toString(),
        userName: item["room"]["owner"]["nickname"].toString(),
        online:
            int.tryParse(
              item["room"]["room_view_stats"]["display_value"].toString(),
            ) ??
            0,
      );
      items.add(roomItem);
    }
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  @override
  Future<LiveCategoryResult> getRecommendRooms({int page = 1}) async {
    String serverUrl =
        "https://live.douyin.com/webcast/web/partition/detail/room/v2/";
    var uri = Uri.parse(serverUrl).replace(
      scheme: "https",
      port: 443,
      queryParameters: {
        "aid": '6383',
        "app_name": "douyin_web",
        "live_id": '1',
        "device_platform": "web",
        "language": "zh-CN",
        "enter_from": "link_share",
        "cookie_enabled": "true",
        "screen_width": "1980",
        "screen_height": "1080",
        "browser_language": "zh-CN",
        "browser_platform": "Win32",
        "browser_name": "Edge",
        "browser_version": "125.0.0.0",
        "browser_online": "true",
        "count": '15',
        "offset": ((page - 1) * 15).toString(),
        "partition": '720',
        "partition_type": '1',
        "req_from": '2',
      },
    );
    final requestHeaders = await getRequestHeaders();
    final requestUrl = _signRequestUrl(uri, requestHeaders);

    var result = await _getWithHeaders(requestUrl, header: requestHeaders);

    var hasMore = (result["data"]["data"] as List).length >= 15;
    var items = <LiveRoomItem>[];
    for (var item in result["data"]["data"]) {
      var roomItem = LiveRoomItem(
        roomId: item["web_rid"],
        title: item["room"]["title"].toString(),
        cover: item["room"]["cover"]["url_list"][0].toString(),
        userName: item["room"]["owner"]["nickname"].toString(),
        online:
            int.tryParse(
              item["room"]["room_view_stats"]["display_value"].toString(),
            ) ??
            0,
      );
      items.add(roomItem);
    }
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) async {
    if (roomId.startsWith(DouyinSearchClient.userRoomPrefix)) {
      return _getRoomDetailBySearchUser(roomId);
    }
    // 有两种roomId，一种是webRid，一种是roomId
    // roomId是一次性的，用户每次重新开播都会生成一个新的roomId
    // roomId一般长度为19位，例如：7376429659866598196
    // webRid是固定的，用户每次开播都是同一个webRid
    // webRid一般长度为11-12位，例如：416144012050
    // 这里简单进行判断，如果roomId长度小于15，则认为是webRid
    if (roomId.length <= 16) {
      var webRid = roomId;
      return await getRoomDetailByWebRid(webRid);
    }

    return await getRoomDetailByRoomId(roomId);
  }

  /// 未开播主播以 sec_uid 定位用户资料，开播后再解析真正的房间号。
  Future<LiveRoomDetail> _getRoomDetailBySearchUser(String reference) async {
    final secUserId = reference.substring(
      DouyinSearchClient.userRoomPrefix.length,
    );
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(secUserId)) {
      throw CoreError('无效的抖音主播标识');
    }
    final result = await _searchClient.user(secUserId);
    final user = DouyinSearchClient.map(result['user']);
    if (user.isEmpty) throw CoreError('未获取到主播资料，请重新搜索后重试');
    final live = DouyinSearchClient.room(user);
    final resolved = DouyinSearchClient.roomId(user, live);
    if (resolved.isNotEmpty) return getRoomDetail(roomId: resolved);
    if ('${user['live_status']}' == '1') {
      throw CoreError('主播正在直播，但未获取到直播间地址，请重新搜索后重试');
    }
    return LiveRoomDetail(
      roomId: reference,
      title: DouyinSearchClient.text(user['nickname']),
      cover: '',
      userName: DouyinSearchClient.text(user['nickname']),
      userAvatar: DouyinSearchClient.image(
        user['avatar_thumb'] ?? user['avatar_larger'],
      ),
      online: 0,
      status: false,
      url: 'https://www.douyin.com/user/$secUserId',
      introduction: DouyinSearchClient.text(user['signature']),
      notice: '',
      danmakuData: null,
      data: null,
    );
  }

  /// 通过roomId获取直播间信息
  /// - [roomId] 直播间ID
  /// - 返回直播间信息
  Future<LiveRoomDetail> getRoomDetailByRoomId(String roomId) async {
    final danmakuCookieFuture = cookie.isNotEmpty ? _getGuestTtwid() : null;
    // 读取房间信息
    var roomData = await _getRoomDataByRoomId(roomId);

    // 通过房间信息获取WebRid
    var webRid = roomData["data"]["room"]["owner"]["web_rid"].toString();

    // 游客连接保留随机 ID；授权身份由 _getDanmakuArgs 独立解析。
    var userUniqueId = generateRandomNumber(12).toString();

    var room = roomData["data"]["room"];
    var owner = room["owner"];

    var status = asT<int?>(room["status"]) ?? 0;

    // roomId是一次性的，用户每次重新开播都会生成一个新的roomId
    // 所以如果roomId对应的直播间状态不是直播中，就通过webRid获取直播间信息
    if (status == 4) {
      var result = await getRoomDetailByWebRid(webRid);
      return result;
    }

    var roomStatus = status == 2;
    final danmakuArgs = await _getDanmakuArgs(
      webRid: webRid,
      roomId: roomId,
      guestUserId: userUniqueId,
      guestCookieFuture: danmakuCookieFuture,
    );

    return LiveRoomDetail(
      roomId: webRid,
      title: room["title"].toString(),
      cover: roomStatus ? room["cover"]["url_list"][0].toString() : "",
      userName: owner["nickname"].toString(),
      userAvatar: owner["avatar_thumb"]["url_list"][0].toString(),
      online: roomStatus
          ? asT<int?>(room["room_view_stats"]["display_value"]) ?? 0
          : 0,
      status: roomStatus,
      url: "https://live.douyin.com/$webRid",
      introduction: owner["signature"].toString(),
      notice: "",
      danmakuData: danmakuArgs,
      data: room["stream_url"],
    );
  }

  /// 通过WebRid获取直播间信息
  /// - [webRid] 直播间RID
  /// - 返回直播间信息
  Future<LiveRoomDetail> getRoomDetailByWebRid(String webRid) async {
    final danmakuCookieFuture = cookie.isNotEmpty ? _getGuestTtwid() : null;
    try {
      return await _getRoomDetailByWebRidApi(
        webRid,
        danmakuCookieFuture: danmakuCookieFuture,
      );
    } catch (_) {
      if (LiveRequestScope.currentCancelToken?.isCancelled ?? false) {
        throw CoreError('请求已取消');
      }
      _logDebug('直播间 API 解析失败，尝试备用来源');
    }

    // 访客 Cookie 可能已失效，自动刷新一次后再尝试 API。
    if (cookie.isEmpty &&
        _cachedGuestTtwid != null &&
        (await _readCookieProvider(streamCookieProvider)).isEmpty) {
      _guestTtwidFetchedAt = null;
      await _getGuestTtwid(forceRefresh: true);
      try {
        return await _getRoomDetailByWebRidApi(webRid);
      } catch (_) {
        if (LiveRequestScope.currentCancelToken?.isCancelled ?? false) {
          throw CoreError('请求已取消');
        }
        _logDebug('刷新游客凭证后 API 解析仍失败，尝试网页来源');
      }
    }
    return await getRoomDetailByWebRidHtml(webRid);
  }

  /// 通过WebRid访问直播间API，从API中获取直播间信息
  /// - [webRid] 直播间RID
  /// - 返回直播间信息
  Future<LiveRoomDetail> _getRoomDetailByWebRidApi(
    String webRid, {
    Future<String?>? danmakuCookieFuture,
  }) async {
    // 读取房间信息
    var data = await _getRoomDataByApi(webRid);

    var roomData = data["data"][0];
    var userData = data["user"];
    var roomId = roomData["id_str"].toString();

    // 游客连接保留随机 ID；授权身份由 _getDanmakuArgs 独立解析。
    var userUniqueId = generateRandomNumber(12).toString();

    var owner = roomData["owner"];

    var roomStatus = (asT<int?>(roomData["status"]) ?? 0) == 2;

    final danmakuArgs = await _getDanmakuArgs(
      webRid: webRid,
      roomId: roomId,
      guestUserId: userUniqueId,
      guestCookieFuture: danmakuCookieFuture,
    );
    return LiveRoomDetail(
      roomId: webRid,
      title: roomData["title"].toString(),
      cover: roomStatus ? roomData["cover"]["url_list"][0].toString() : "",
      userName: roomStatus
          ? owner["nickname"].toString()
          : userData["nickname"].toString(),
      userAvatar: roomStatus
          ? owner["avatar_thumb"]["url_list"][0].toString()
          : userData["avatar_thumb"]["url_list"][0].toString(),
      online: roomStatus
          ? asT<int?>(roomData["room_view_stats"]["display_value"]) ?? 0
          : 0,
      status: roomStatus,
      url: "https://live.douyin.com/$webRid",
      introduction: owner?["signature"]?.toString() ?? "",
      notice: "",
      danmakuData: danmakuArgs,
      data: roomStatus ? roomData["stream_url"] : {},
    );
  }

  /// 通过WebRid访问直播间网页，从网页HTML中获取直播间信息
  /// - [webRid] 直播间RID
  /// - 返回直播间信息
  /// 供播放器确认实际分辨率偏低时尝试网页备用来源。
  Future<LiveRoomDetail> getRoomDetailByWebRidHtml(String webRid) async {
    final streamCookie = await _readCookieProvider(streamCookieProvider);
    final requestCookie = streamCookie.isNotEmpty ? streamCookie : cookie;
    var roomData = await _getRoomDataByHtml(
      webRid,
      requestCookie: requestCookie,
    );
    var roomId = roomData["roomStore"]["roomInfo"]["room"]["id_str"].toString();
    // 取流授权网页中的 UID 属于账号，不能搭配游客 Cookie 连接弹幕。
    final guestUserId = requestCookie.isEmpty
        ? roomData["userStore"]["odin"]["user_unique_id"].toString()
        : generateRandomNumber(12).toString();

    var room = roomData["roomStore"]["roomInfo"]["room"];
    var owner = room["owner"];
    var anchor = roomData["roomStore"]["roomInfo"]["anchor"];
    var roomStatus = (asT<int?>(room["status"]) ?? 0) == 2;

    final danmakuArgs = await _getDanmakuArgs(
      webRid: webRid,
      roomId: roomId,
      guestUserId: guestUserId,
    );

    return LiveRoomDetail(
      roomId: webRid,
      title: room["title"].toString(),
      cover: roomStatus ? room["cover"]["url_list"][0].toString() : "",
      userName: roomStatus
          ? owner["nickname"].toString()
          : anchor["nickname"].toString(),
      userAvatar: roomStatus
          ? owner["avatar_thumb"]["url_list"][0].toString()
          : anchor["avatar_thumb"]["url_list"][0].toString(),
      online: roomStatus
          ? asT<int?>(room["room_view_stats"]["display_value"]) ?? 0
          : 0,
      status: roomStatus,
      url: "https://live.douyin.com/$webRid",
      introduction: owner?["signature"]?.toString() ?? "",
      notice: "",
      danmakuData: danmakuArgs,
      data: roomStatus ? room["stream_url"] : {},
    );
  }

  /// 独立解析弹幕身份，禁止复用取流请求的账号 Cookie 或 UID。
  Future<DouyinDanmakuArgs> _getDanmakuArgs({
    required String webRid,
    required String roomId,
    required String guestUserId,
    Future<String?>? guestCookieFuture,
    String? authorizedCookie,
    bool resolveIdentity = false,
  }) async {
    final String danmakuCookie;
    try {
      danmakuCookie =
          authorizedCookie ?? await _readCookieProvider(danmakuCookieProvider);
    } on CoreError {
      if (resolveIdentity ||
          (LiveRequestScope.currentCancelToken?.isCancelled ?? false)) {
        rethrow;
      }
      // provider 的缺字段/过期错误也延迟到连接时报告，不阻断房间取流。
      return DouyinDanmakuArgs(
        webRid: webRid,
        roomId: roomId,
        userId: '',
        cookie: '',
        refresh: () => _getDanmakuArgs(
          webRid: webRid,
          roomId: roomId,
          guestUserId: generateRandomNumber(12).toString(),
          resolveIdentity: true,
        ),
      );
    }
    var userId = guestUserId;
    var resolvedRoomId = roomId;
    final String connectionCookie;
    if (danmakuCookie.isEmpty) {
      connectionCookie = await (guestCookieFuture ?? _getGuestTtwid()) ?? '';
    } else {
      connectionCookie = danmakuCookie;
      // 授权身份只在真正连接弹幕时解析，避免网页失败拖累取流或关注状态查询。
      // 空 UID 是待解析标记，refresh 完成前不会交给 WebSocket。
      userId = '';
      if (resolveIdentity) {
        if ((_parseCookie(danmakuCookie)['ttwid'] ?? '').isEmpty) {
          throw CoreError('抖音弹幕授权缺少 ttwid，请到“账号管理”的“抖音直播”重新登录');
        }
        // 同一份授权 Cookie 同时用于身份解析与后续 WebSocket 握手。
        // 不复用取流页面；两个授权可能关闭其中一路，或来自不同账号。
        final webInfo = await _getRoomDataByHtml(
          webRid,
          requestCookie: danmakuCookie,
        );
        userId =
            webInfo['userStore']?['odin']?['user_unique_id']?.toString() ?? '';
        resolvedRoomId =
            webInfo['roomStore']?['roomInfo']?['room']?['id_str']?.toString() ??
            '';
        if (!RegExp(r'^[1-9]\d*$').hasMatch(userId) ||
            !RegExp(r'^[1-9]\d*$').hasMatch(resolvedRoomId)) {
          throw CoreError('抖音弹幕授权身份解析失败，请到“账号管理”的“抖音直播”重新登录');
        }
      }
    }

    late final DouyinDanmakuArgs args;
    args = DouyinDanmakuArgs(
      webRid: webRid,
      roomId: resolvedRoomId,
      userId: userId,
      cookie: connectionCookie,
      refresh: () async {
        // roomDetail 可能被小窗等调用方缓存；每次新连接检查当前授权。
        final currentCookie = await _readCookieProvider(danmakuCookieProvider);
        if (currentCookie == danmakuCookie &&
            (currentCookie.isEmpty || resolveIdentity)) {
          return args;
        }
        return _getDanmakuArgs(
          webRid: webRid,
          roomId: resolvedRoomId,
          // 关闭授权后不能复用旧账号 UID；重新使用原有随机游客身份。
          guestUserId: generateRandomNumber(12).toString(),
          authorizedCookie: currentCookie,
          resolveIdentity: true,
        );
      },
    );
    return args;
  }

  /// 进入直播间前需要先获取cookie
  /// - [webRid] 直播间RID
  Future<String> _getWebCookie(String webRid) async {
    final Response headResp = await _getWithHeaders(
      "https://live.douyin.com/$webRid",
      header: headers,
      method: 'HEAD',
    );
    var dyCookie = "";
    headResp.headers["set-cookie"]?.forEach((element) {
      var cookie = element.split(";")[0];
      if (cookie.contains("ttwid")) {
        dyCookie += "$cookie;";
      }
      if (cookie.contains("__ac_nonce")) {
        dyCookie += "$cookie;";
      }
      if (cookie.contains("msToken")) {
        dyCookie += "$cookie;";
      }
    });
    return dyCookie;
  }

  /// 通过webRid获取直播间Web信息
  /// - [webRid] 直播间RID
  Future<Map> _getRoomDataByHtml(
    String webRid, {
    String requestCookie = '',
  }) async {
    // 显式传入的取流/弹幕授权不可混入另一条路径或游客 HEAD 的 Cookie。
    final dyCookie = requestCookie.isNotEmpty
        ? requestCookie
        : await _getWebCookie(webRid);
    var result = await _getWithHeaders(
      "https://live.douyin.com/$webRid",
      queryParameters: {},
      header: {
        "Authority": kDefaultAuthority,
        "Referer": kDefaultReferer,
        "Cookie": dyCookie,
        "User-Agent": kDefaultUserAgent,
      },
      responseType: ResponseType.plain,
    );

    var renderData =
        RegExp(
          r'\{\\"state\\":\{\\"appStore.*?\]\\n',
        ).firstMatch(result)?.group(0) ??
        "";
    var str = renderData
        .trim()
        .replaceAll('\\"', '"')
        .replaceAll(r"\\", r"\")
        .replaceAll(']\\n', "");
    try {
      final renderDataJson = json.decode(str);
      final state = renderDataJson['state'];
      if (state is Map) return state;
    } catch (_) {
      // FormatException 可能携带原始授权页面，禁止透传给调用方日志。
    }
    throw CoreError('抖音直播间网页解析失败，请稍后重试');
  }

  /// 通过webRid获取直播间Web信息
  /// - [webRid] 直播间RID
  Future<Map> _getRoomDataByApi(
    String webRid, {
    bool validateLiveStatus = false,
  }) async {
    String serverUrl = "https://live.douyin.com/webcast/room/web/enter/";

    final requestHeader = await getRequestHeaders(
      referer: "https://live.douyin.com/$webRid",
    );

    var uri = Uri.parse(serverUrl).replace(
      scheme: "https",
      port: 443,
      queryParameters: {
        "aid": '6383',
        "app_name": "douyin_web",
        "live_id": '1',
        "device_platform": "web",
        "language": "zh-CN",
        "browser_language": "zh-CN",
        "browser_platform": "Win32",
        "browser_name": "Chrome",
        "browser_version": "125.0.0.0",
        "web_rid": webRid,
      },
    );
    final requestUrl = _signRequestUrl(uri, requestHeader);

    var result = await _getWithHeaders(requestUrl, header: requestHeader);

    if (result is! Map) {
      throw Exception("抖音接口返回格式异常");
    }
    if (validateLiveStatus &&
        (parseLiveStatusInteger(result["status_code"]) != 0 ||
            result["data"] is! Map)) {
      throw CoreError('抖音直播状态接口返回异常');
    }

    return result["data"];
  }

  /// 通过roomId获取直播间信息
  /// - [roomId] 直播间ID
  Future<Map> _getRoomDataByRoomId(String roomId) async {
    var result = await _getWithHeaders(
      'https://webcast.amemv.com/webcast/room/reflow/info/',
      queryParameters: {
        "type_id": 0,
        "live_id": 1,
        "room_id": roomId,
        "sec_user_id": "",
        "version_code": "99.99.99",
        "app_id": 6383,
      },
      header: await getRequestHeaders(),
    );
    return result;
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites({
    required LiveRoomDetail detail,
  }) async {
    final qualities = <LivePlayQuality>[];
    final resolutionPixels = <LivePlayQuality, int>{};
    final pullData = detail.data?["live_core_sdk_data"]?["pull_data"];
    if (pullData is! Map) return qualities;
    final options = pullData["options"]?["qualities"];
    if (options is! List) return qualities;
    final raw = pullData["stream_data"]?.toString().trim() ?? "";
    final streams = raw.startsWith('{') ? json.decode(raw)["data"] : null;
    for (final option in options) {
      if (option is! Map || option["disable"] == 1) continue;
      final sdkKey = option["sdk_key"]?.toString() ?? "";
      final level = asT<int?>(option["level"]) ?? 0;
      final urls = <String>[];
      dynamic sdkParams;
      void addUrl(dynamic value) {
        final url = value?.toString() ?? "";
        final uri = Uri.tryParse(url);
        if (uri != null &&
            (uri.scheme == 'https' || uri.scheme == 'http') &&
            uri.host.isNotEmpty &&
            !urls.contains(url)) {
          urls.add(url);
        }
      }

      if (streams is Map) {
        final stream = streams[sdkKey];
        if (stream is Map && stream["main"] is Map) {
          sdkParams = stream["main"]["sdk_params"];
        }
        // 优先在同一种协议中切到备用 CDN，再尝试 HLS，保持原画不降档。
        for (final protocol in ['flv', 'hls']) {
          for (final role in ['main', 'backup']) {
            if (stream is Map && stream[role] is Map) {
              addUrl(stream[role][protocol]);
            }
          }
        }
      } else {
        // 兼容旧接口：仍按原有 level 对应关系取流，缺少一种协议不影响另一种。
        for (final key in ['flv_pull_url', 'hls_pull_url_map']) {
          final map = detail.data?[key];
          if (map is! Map) continue;
          final values = map.values.toList();
          final index = values.length - level;
          if (index >= 0 && index < values.length) addUrl(values[index]);
        }
      }
      if (urls.isNotEmpty) {
        final quality = _DouyinPlayQuality(
          sdkKey: sdkKey,
          quality: option["name"]?.toString() ?? sdkKey,
          sort: level,
          data: urls,
        );
        qualities.add(quality);
        final pixels = _getDouyinResolutionPixels(
          sdkParams,
          option["resolution"],
        );
        if (pixels != null) resolutionPixels[quality] = pixels;
      }
    }
    final originalOrder = {
      for (var i = 0; i < qualities.length; i++) qualities[i]: i,
    };
    int compareOriginal(LivePlayQuality a, LivePlayQuality b) {
      final levelOrder = b.sort.compareTo(a.sort);
      return levelOrder != 0
          ? levelOrder
          : originalOrder[a]!.compareTo(originalOrder[b]!);
    }

    qualities.sort(compareOriginal);
    // 只在已知分辨率的候选之间交换位置；未知候选保留原 level 顺序中的位置，
    // 避免缺失信息时擅自降低原画，也避免混合像素和 level 比较导致非传递排序。
    final knownQualities =
        qualities.where(resolutionPixels.containsKey).toList()..sort((a, b) {
          final pixelOrder = resolutionPixels[b]!.compareTo(
            resolutionPixels[a]!,
          );
          return pixelOrder != 0 ? pixelOrder : compareOriginal(a, b);
        });
    var knownIndex = 0;
    for (var i = 0; i < qualities.length; i++) {
      if (resolutionPixels.containsKey(qualities[i])) {
        qualities[i] = knownQualities[knownIndex++];
      }
    }
    _logDebug("获取到的画质列表: ${qualities.map((q) => q.quality).toList()}");
    return qualities;
  }

  /// 本次 profile 的尺寸优先于展示选项；解析失败时不参与像素排序。
  int? _getDouyinResolutionPixels(dynamic sdkParams, dynamic optionResolution) {
    int? parseResolution(dynamic value) {
      if (value is! String) return null;
      final match = RegExp(r'^\s*(\d+)\s*[xX×]\s*(\d+)\s*$').firstMatch(value);
      if (match == null) return null;
      final width = int.tryParse(match[1]!);
      final height = int.tryParse(match[2]!);
      if (width == null ||
          height == null ||
          width <= 0 ||
          height <= 0 ||
          width > 32768 ||
          height > 32768) {
        return null;
      }
      return width * height;
    }

    if (sdkParams is String) {
      try {
        sdkParams = json.decode(sdkParams);
      } on FormatException {
        sdkParams = null;
      }
    }
    if (sdkParams is Map) {
      final pixels =
          parseResolution(sdkParams["resolution"]) ??
          parseResolution('${sdkParams["vwidth"]}x${sdkParams["vheight"]}');
      if (pixels != null) return pixels;
    }
    return parseResolution(optionResolution);
  }

  @override
  Future<LivePlayUrl> getPlayUrls({
    required LiveRoomDetail detail,
    required LivePlayQuality quality,
  }) async {
    // 必须从这次 detail 解析，不能复制旧 quality.data 中已经过期的地址。
    final current = await getPlayQualites(detail: detail);
    final matches = current.where((item) {
      if (quality is _DouyinPlayQuality &&
          item is _DouyinPlayQuality &&
          quality.sdkKey.isNotEmpty) {
        return item.sdkKey == quality.sdkKey;
      }
      return item.quality == quality.quality && item.sort == quality.sort;
    });
    if (matches.isEmpty) {
      throw CoreError("当前${quality.quality}直播流不可用，请稍后重试或手动选择画质");
    }
    return LivePlayUrl(
      urls: List<String>.from(matches.first.data),
      headers: {"User-Agent": kDefaultUserAgent, "Referer": detail.url},
    );
  }

  @override
  Future<LiveSearchRoomResult> searchRooms(
    String keyword, {
    int page = 1,
  }) async {
    if (keyword.trim().isEmpty || page < 1) {
      return LiveSearchRoomResult(hasMore: false, items: []);
    }
    return parseSearchRoomsResponse(
      await _searchClient.search(keyword.trim(), anchors: false, page: page),
    );
  }

  /// 解析抖音 API 的直播间搜索响应。
  LiveSearchRoomResult parseSearchRoomsResponse(dynamic response) =>
      DouyinSearchClient.parseRooms(response);

  /// 解析抖音 API 的主播搜索响应。
  LiveSearchAnchorResult parseSearchAnchorsResponse(dynamic response) =>
      DouyinSearchClient.parseAnchors(response);

  @override
  Future<LiveSearchAnchorResult> searchAnchors(
    String keyword, {
    int page = 1,
  }) async {
    if (keyword.trim().isEmpty || page < 1) {
      return LiveSearchAnchorResult(hasMore: false, items: []);
    }
    return parseSearchAnchorsResponse(
      await _searchClient.search(keyword.trim(), anchors: true, page: page),
    );
  }

  @override
  Future<LiveRoomProfile> getRoomProfile({required String roomId}) async {
    return LiveRoomProfile.fromDetail(await getRoomDetail(roomId: roomId));
  }

  @override
  Future<bool> getLiveStatus({required String roomId}) async {
    if (roomId.startsWith(DouyinSearchClient.userRoomPrefix)) {
      final secUserId = roomId.substring(
        DouyinSearchClient.userRoomPrefix.length,
      );
      if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(secUserId)) {
        throw CoreError('无效的抖音主播标识');
      }
      final result = await _searchClient.user(secUserId);
      if (parseLiveStatusInteger(result['status_code']) != 0 ||
          result['user'] is! Map) {
        throw CoreError('抖音主播状态接口返回异常');
      }
      final user = result['user'] as Map;
      return switch (parseLiveStatusInteger(user['live_status'])) {
        0 => false,
        1 => true,
        _ => throw CoreError('抖音主播直播状态缺失或未知'),
      };
    }
    if (!RegExp(r'^\d{1,20}$').hasMatch(roomId)) {
      throw CoreError('无效的抖音直播间标识');
    }
    if (roomId.length <= 16) return _getLiveStatusByWebRid(roomId);

    final result = await _getRoomDataByRoomId(roomId);
    final data = result['data'];
    final room = data is Map ? data['room'] : null;
    if (parseLiveStatusInteger(result['status_code']) != 0 || room is! Map) {
      throw CoreError('抖音直播状态接口返回异常');
    }
    if (_readRoomLiveStatus(room)) return true;
    // 旧的一次性 roomId 已结束时，仍确认固定 webRid，避免错过新一场直播。
    final owner = room['owner'];
    final webRid = owner is Map ? owner['web_rid']?.toString() ?? '' : '';
    if (!RegExp(r'^\d{1,16}$').hasMatch(webRid)) {
      throw CoreError('抖音直播间固定标识缺失');
    }
    return _getLiveStatusByWebRid(webRid);
  }

  Future<bool> _getLiveStatusByWebRid(String webRid) async {
    final result = await _getRoomDataByApi(webRid, validateLiveStatus: true);
    final rooms = result['data'];
    if (rooms is! List || rooms.isEmpty || rooms.first is! Map) {
      throw CoreError('抖音直播间状态资料缺失');
    }
    return _readRoomLiveStatus(rooms.first as Map);
  }

  bool _readRoomLiveStatus(Map room) {
    return switch (parseLiveStatusInteger(room['status'])) {
      2 => true,
      4 => false,
      _ => throw CoreError('抖音直播状态缺失或未知'),
    };
  }

  @override
  Future<List<LiveSuperChatMessage>> getSuperChatMessage({
    required String roomId,
  }) {
    return Future.value(<LiveSuperChatMessage>[]);
  }

  //生成指定长度的16进制随机字符串
  String generateRandomString(int length) {
    var random = Random.secure();
    var values = List<int>.generate(length, (i) => random.nextInt(16));
    StringBuffer stringBuffer = StringBuffer();
    for (var item in values) {
      stringBuffer.write(item.toRadixString(16));
    }
    return stringBuffer.toString();
  }

  // 生成随机的数字
  int generateRandomNumber(int length) {
    var random = Random.secure();
    var values = List<int>.generate(length, (i) => random.nextInt(10));
    StringBuffer stringBuffer = StringBuffer();
    for (var item in values) {
      stringBuffer.write(item);
    }
    return int.tryParse(stringBuffer.toString()) ??
        Random().nextInt(1000000000);
  }
}

/// 保留 SDK 档位身份，同时保持 LivePlayQuality.data 的 URL 列表兼容性。
class _DouyinPlayQuality extends LivePlayQuality {
  final String sdkKey;

  _DouyinPlayQuality({
    required this.sdkKey,
    required super.quality,
    required super.sort,
    required super.data,
  });
}
