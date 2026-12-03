import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/convert_helper.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/scripts/douyin_sign.dart';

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

  /// 用户设置的访客 ttwid 覆盖值；留空时自动获取匿名 Cookie。
  String cookie = "";
  String? _cachedGuestTtwid;
  DateTime? _guestTtwidFetchedAt;
  Future<String?>? _guestTtwidRequest;
  int _guestTtwidGeneration = 0;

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

    // 手动配置仅作为覆盖；默认从公开页面获取访客 ttwid，不使用账号登录态。
    final ttwid = cookie.isNotEmpty ? cookie : await _getGuestTtwid();
    if (ttwid != null && ttwid.isNotEmpty) {
      requestHeaders["cookie"] = ttwid;
    }
    return requestHeaders;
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
    var result = await HttpClient.instance.getText(
      "https://live.douyin.com/",
      queryParameters: {},
      header: await getRequestHeaders(),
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
    } catch (e) {
      CoreLog.error(e);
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
    var requestUrl = DouyinSign.getAbogusUrl(uri.toString(), kDefaultUserAgent);

    var result = await HttpClient.instance.getJson(
      requestUrl,
      header: await getRequestHeaders(),
    );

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
    var requestUrl = DouyinSign.getAbogusUrl(uri.toString(), kDefaultUserAgent);

    var result = await HttpClient.instance.getJson(
      requestUrl,
      header: await getRequestHeaders(),
    );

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

  /// 通过roomId获取直播间信息
  /// - [roomId] 直播间ID
  /// - 返回直播间信息
  Future<LiveRoomDetail> getRoomDetailByRoomId(String roomId) async {
    final danmakuCookieFuture = cookie.isNotEmpty ? _getGuestTtwid() : null;
    // 读取房间信息
    var roomData = await _getRoomDataByRoomId(roomId);

    // 通过房间信息获取WebRid
    var webRid = roomData["data"]["room"]["owner"]["web_rid"].toString();

    // 读取用户唯一ID，用于弹幕连接
    // 似乎这个参数不是必须的，先随机生成一个
    //var userUniqueId = await _getUserUniqueId(webRid);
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
    // 主要是为了获取cookie,用于弹幕websocket连接
    final danmakuCookie = await (danmakuCookieFuture ?? _getGuestTtwid()) ?? "";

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
      danmakuData: DouyinDanmakuArgs(
        webRid: webRid,
        roomId: roomId,
        userId: userUniqueId,
        cookie: danmakuCookie,
      ),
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
    } catch (e) {
      CoreLog.error(e);
    }

    // 访客 Cookie 可能已失效，自动刷新一次后再尝试 API。
    if (cookie.isEmpty && _cachedGuestTtwid != null) {
      _guestTtwidFetchedAt = null;
      await _getGuestTtwid(forceRefresh: true);
      try {
        return await _getRoomDetailByWebRidApi(webRid);
      } catch (e) {
        CoreLog.error(e);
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

    // 读取用户唯一ID，用于弹幕连接
    // 似乎这个参数不是必须的，先随机生成一个
    //var userUniqueId = await _getUserUniqueId(webRid);
    var userUniqueId = generateRandomNumber(12).toString();

    var owner = roomData["owner"];

    var roomStatus = (asT<int?>(roomData["status"]) ?? 0) == 2;

    // 主要是为了获取cookie,用于弹幕websocket连接
    final danmakuCookie = await (danmakuCookieFuture ?? _getGuestTtwid()) ?? "";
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
      danmakuData: DouyinDanmakuArgs(
        webRid: webRid,
        roomId: roomId,
        userId: userUniqueId,
        cookie: danmakuCookie,
      ),
      data: roomStatus ? roomData["stream_url"] : {},
    );
  }

  /// 通过WebRid访问直播间网页，从网页HTML中获取直播间信息
  /// - [webRid] 直播间RID
  /// - 返回直播间信息
  /// 供播放器确认实际分辨率偏低时尝试网页备用来源。
  Future<LiveRoomDetail> getRoomDetailByWebRidHtml(String webRid) async {
    var roomData = await _getRoomDataByHtml(webRid);
    var roomId = roomData["roomStore"]["roomInfo"]["room"]["id_str"].toString();
    var userUniqueId = roomData["userStore"]["odin"]["user_unique_id"]
        .toString();

    var room = roomData["roomStore"]["roomInfo"]["room"];
    var owner = room["owner"];
    var anchor = roomData["roomStore"]["roomInfo"]["anchor"];
    var roomStatus = (asT<int?>(room["status"]) ?? 0) == 2;

    // 主要是为了获取cookie,用于弹幕websocket连接
    final danmakuCookie = await _getGuestTtwid() ?? "";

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
      danmakuData: DouyinDanmakuArgs(
        webRid: webRid,
        roomId: roomId,
        userId: userUniqueId,
        cookie: danmakuCookie,
      ),
      data: roomStatus ? room["stream_url"] : {},
    );
  }

  /// 读取用户的唯一ID
  /// - [webRid] 直播间RID
  // ignore: unused_element
  Future<String> _getUserUniqueId(String webRid) async {
    try {
      var webInfo = await _getRoomDataByHtml(webRid);
      return webInfo["userStore"]["odin"]["user_unique_id"].toString();
    } catch (e) {
      return generateRandomNumber(12).toString();
    }
  }

  /// 进入直播间前需要先获取cookie
  /// - [webRid] 直播间RID
  Future<String> _getWebCookie(String webRid) async {
    var headResp = await HttpClient.instance.head(
      "https://live.douyin.com/$webRid",
      header: headers,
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
  Future<Map> _getRoomDataByHtml(String webRid) async {
    var dyCookie = await _getWebCookie(webRid);
    var result = await HttpClient.instance.getText(
      "https://live.douyin.com/$webRid",
      queryParameters: {},
      header: {
        "Authority": kDefaultAuthority,
        "Referer": kDefaultReferer,
        "Cookie": dyCookie,
        "User-Agent": kDefaultUserAgent,
      },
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
    var renderDataJson = json.decode(str);
    return renderDataJson["state"];
  }

  /// 通过webRid获取直播间Web信息
  /// - [webRid] 直播间RID
  Future<Map> _getRoomDataByApi(String webRid) async {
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
        "msToken": "",
      },
    );
    var requestUrl = DouyinSign.getAbogusUrl(uri.toString(), kDefaultUserAgent);

    var result = await HttpClient.instance.getJson(
      requestUrl,
      header: requestHeader,
    );

    if (result is! Map) {
      throw Exception("抖音接口返回格式异常");
    }

    return result["data"];
  }

  /// 通过roomId获取直播间信息
  /// - [roomId] 直播间ID
  Future<Map> _getRoomDataByRoomId(String roomId) async {
    var result = await HttpClient.instance.getJson(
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
    String serverUrl = "https://www.douyin.com/aweme/v1/web/live/search/";
    var uri = Uri.parse(serverUrl).replace(
      scheme: "https",
      port: 443,
      queryParameters: {
        "device_platform": "webapp",
        "aid": "6383",
        "channel": "channel_pc_web",
        "search_channel": "aweme_live",
        "keyword": keyword,
        "search_source": "switch_tab",
        "query_correct_type": "1",
        "is_filter_search": "0",
        "from_group_id": "",
        "offset": ((page - 1) * 10).toString(),
        "count": "10",
        "pc_client_type": "1",
        "version_code": "170400",
        "version_name": "17.4.0",
        "cookie_enabled": "true",
        "screen_width": "1980",
        "screen_height": "1080",
        "browser_language": "zh-CN",
        "browser_platform": "Win32",
        "browser_name": "Edge",
        "browser_version": "125.0.0.0",
        "browser_online": "true",
        "engine_name": "Blink",
        "engine_version": "125.0.0.0",
        "os_name": "Windows",
        "os_version": "10",
        "cpu_core_num": "12",
        "device_memory": "8",
        "platform": "PC",
        "downlink": "10",
        "effective_type": "4g",
        "round_trip_time": "100",
        "webid": "7382872326016435738",
      },
    );
    //var requlestUrl = await getAbogusUrl(uri.toString());
    var requlestUrl = uri.toString();
    var headResp = await HttpClient.instance.head(
      'https://live.douyin.com',
      header: headers,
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
    });

    var result = await HttpClient.instance.getJson(
      requlestUrl,
      queryParameters: {},
      header: {
        "Authority": 'www.douyin.com',
        'accept': 'application/json, text/plain, */*',
        'accept-language': 'zh-CN,zh;q=0.9,en;q=0.8',
        'cookie': dyCookie,
        'priority': 'u=1, i',
        'referer':
            'https://www.douyin.com/search/${Uri.encodeComponent(keyword)}?type=live',
        'sec-ch-ua':
            '"Microsoft Edge";v="125", "Chromium";v="125", "Not.A/Brand";v="24"',
        'sec-ch-ua-mobile': '?0',
        'sec-ch-ua-platform': '"Windows"',
        'sec-fetch-dest': 'empty',
        'sec-fetch-mode': 'cors',
        'sec-fetch-site': 'same-origin',
        'user-agent': kDefaultUserAgent,
      },
    );
    if (result == "" || result == 'blocked') {
      throw Exception("抖音直播搜索被限制，请稍后再试");
    }
    var items = <LiveRoomItem>[];
    for (var item in result["data"] ?? []) {
      var itemData = json.decode(item["lives"]["rawdata"].toString());
      var roomItem = LiveRoomItem(
        roomId: itemData["owner"]["web_rid"].toString(),
        title: itemData["title"].toString(),
        cover: itemData["cover"]["url_list"][0].toString(),
        userName: itemData["owner"]["nickname"].toString(),
        online: int.tryParse(itemData["stats"]["total_user"].toString()) ?? 0,
      );
      items.add(roomItem);
    }
    return LiveSearchRoomResult(hasMore: items.length >= 10, items: items);
  }

  @override
  Future<LiveSearchAnchorResult> searchAnchors(
    String keyword, {
    int page = 1,
  }) async {
    throw Exception("抖音暂不支持搜索主播，请直接搜索直播间");
  }

  @override
  Future<LiveRoomProfile> getRoomProfile({required String roomId}) async {
    return LiveRoomProfile.fromDetail(await getRoomDetail(roomId: roomId));
  }

  @override
  Future<bool> getLiveStatus({required String roomId}) async {
    var result = await getRoomDetail(roomId: roomId);
    return result.status;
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
