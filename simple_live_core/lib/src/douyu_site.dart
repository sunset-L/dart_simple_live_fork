import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:simple_live_core/src/common/convert_helper.dart';
import 'package:simple_live_core/src/common/core_error.dart';
import 'package:simple_live_core/src/common/core_log.dart';
import 'package:simple_live_core/src/common/custom_interceptor.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:simple_live_core/src/common/live_request_scope.dart';
import 'package:simple_live_core/src/danmaku/douyu_danmaku.dart';
import 'package:simple_live_core/src/interface/live_danmaku.dart';
import 'package:simple_live_core/src/interface/live_site.dart';
import 'package:simple_live_core/src/model/douyu_projection_session.dart';
import 'package:simple_live_core/src/model/live_anchor_item.dart';
import 'package:simple_live_core/src/model/live_category.dart';
import 'package:simple_live_core/src/model/live_message.dart';
import 'package:simple_live_core/src/model/live_play_url.dart';
import 'package:simple_live_core/src/model/live_room_item.dart';
import 'package:simple_live_core/src/model/live_search_result.dart';
import 'package:simple_live_core/src/model/live_room_detail.dart';
import 'package:simple_live_core/src/model/live_room_profile.dart';
import 'package:simple_live_core/src/model/live_play_quality.dart';
import 'package:simple_live_core/src/model/live_category_result.dart';
import 'package:html_unescape/html_unescape.dart';
import 'package:simple_live_core/src/scripts/douyu_sign.dart';

class DouyuSite implements LiveSite, LiveSitePlaybackFastPath {
  @override
  String id = "douyu";

  @override
  String name = "斗鱼直播";

  /// 用户提供的 `dy_auth` 登录票据（可为空）
  ///
  /// 实测（2026-10，见 research/douyu_auth_summary.md）：
  /// - **只有 `dy_auth` 这一个字段起作用**，其余 18 个 cookie 字段
  ///   （含 acf_jwt_token / dy_did）剔除后结果完全不变；
  /// - 带上它请求 `getH5Play`，`rate=0` 才能拿到「原画 + expire=0」，
  ///   匿名状态下 `rate=0` 会被服务端悄悄降成 `rate=4`（蓝光 4M）且 expire=300；
  /// - 它只影响**签名那一刻**，播放阶段 CDN 不再校验 cookie
  ///   （uid 已经嵌进 token），所以播放器侧零改动。
  ///
  /// 注意：这是完整登录票据，等同账号凭证，只存在本地且可随时清除。
  String dyAuth = "";

  /// 客户端可选注入账号续期；未注入时保留原有匿名回退行为。
  Future<void> Function()? onBeforePlayback;
  Future<String?> Function(String rejectedAuth)? onAuthExpired;

  /// 只在用户换号、重新授权或退出时变化，同账号自动续期沿用现有值。
  int Function()? playbackAccountEpoch;
  final _authRenewals = <(int?, String), Future<String?>>{};
  static const _originalProbeInterval = Duration(minutes: 5);
  ({int? accountEpoch, String auth, Stopwatch elapsed})? _lastOriginalProbe;

  void _checkPlaybackContext(int? accountEpoch, {String? auth}) {
    if (LiveRequestScope.currentCancelToken?.isCancelled == true) {
      throw CoreError('请求已取消');
    }
    if (playbackAccountEpoch?.call() != accountEpoch ||
        (accountEpoch == null && auth != null && dyAuth != auth)) {
      throw CoreError('斗鱼授权已变化，请重新获取播放地址');
    }
  }

  Future<int?> _preparePlayback() async {
    final accountEpoch = playbackAccountEpoch?.call();
    _checkPlaybackContext(accountEpoch);
    await onBeforePlayback?.call();
    _checkPlaybackContext(accountEpoch);
    return accountEpoch;
  }

  Future<String?> _renewRejectedAuth(
    String rejectedAuth,
    int? accountEpoch,
  ) async {
    final renew = onAuthExpired;
    if (renew == null || rejectedAuth.isEmpty) return null;
    _checkPlaybackContext(accountEpoch, auth: rejectedAuth);
    if (dyAuth != rejectedAuth) return dyAuth.isEmpty ? null : dyAuth;

    final key = (accountEpoch, rejectedAuth);
    final operation = _authRenewals.putIfAbsent(key, () async {
      try {
        return await renew(rejectedAuth);
      } catch (_) {
        // 换票失败仍由原来的线路重试、匿名回退处理。
        return null;
      }
    });
    String? renewed;
    try {
      renewed = await operation;
    } finally {
      if (identical(_authRenewals[key], operation)) _authRenewals.remove(key);
    }
    _checkPlaybackContext(accountEpoch);
    final nextAuth = renewed?.isNotEmpty == true ? renewed : null;
    if (nextAuth != null && dyAuth == rejectedAuth) {
      dyAuth = nextAuth;
    }
    _checkPlaybackContext(accountEpoch, auth: nextAuth ?? rejectedAuth);
    if (dyAuth.isEmpty || (nextAuth == null && dyAuth == rejectedAuth)) {
      return null;
    }
    return dyAuth;
  }

  /// 取流时统一使用移动端 h5 的 referer / UA
  static const String kUserAgent =
      "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36 Edg/114.0.1823.43";

  /// 首选 CDN
  ///
  /// 实测 `cdn=hw-h5` 最稳；传空串会被派到 huosa（fcdn=hs），
  /// 该线路出现过 HTTP 400，因此不要排第一。
  static const String kPreferredCdn = "hw-h5";

  /// 构造取流请求头
  ///
  /// 只在 [dyAuth] 非空时附加 `Cookie: dy_auth=xxx`。
  /// 这个 cookie 是**完整登录态**，不要再拼其它字段：
  /// 实测拼接非 HttpOnly 字段（document.cookie 那一堆）
  /// 后反而 120 组对照零效果，徒增泄露面。
  Map<String, dynamic> _playHeaders(String roomId, String auth) {
    final headers = <String, dynamic>{
      'referer': 'https://www.douyu.com/$roomId',
      'user-agent': kUserAgent,
    };
    if (auth.isNotEmpty) {
      // dy_auth 是 base64 风格的票据，值里可能带 `+` / `=` / `.`。
      // cookie 头的值不允许出现分号、逗号、空格等分隔符，
      // 用户从 DevTools 复制时也可能带上前后的空格或引号 ——
      // 这些都会让服务端解析不到 dy_auth（表现为「明明填了却没效果」）。
      // 这里只做最小清洗：去掉会破坏 cookie 语法的字符，不改变有效内容。
      var value = auth.trim();
      if (value.endsWith(";")) {
        value = value.substring(0, value.length - 1).trim();
      }
      headers['cookie'] = 'dy_auth=$value';
    }
    return headers;
  }

  @override
  LiveDanmaku getDanmaku() => DouyuDanmaku();

  @override
  Future<List<LiveCategory>> getCategores() async {
    List<LiveCategory> categories = [];
    var result = await HttpClient.instance.getJson(
      "https://m.douyu.com/api/cate/list",
    );
    var subCateList = result["data"]["cate2Info"] as List;
    for (var item in result["data"]["cate1Info"]) {
      var cate1Id = item["cate1Id"];
      var cate1Name = item["cate1Name"];
      List<LiveSubCategory> subCategories = [];
      subCateList.where((x) => x["cate1Id"] == cate1Id).forEach((element) {
        subCategories.add(
          LiveSubCategory(
            pic: element["icon"],
            id: element["cate2Id"].toString(),
            parentId: cate1Id.toString(),
            name: element["cate2Name"].toString(),
          ),
        );
      });
      categories.add(
        LiveCategory(
          id: cate1Id.toString(),
          name: cate1Name.toString(),
          children: subCategories,
        ),
      );
    }
    // 根据ID排序
    categories.sort((a, b) => int.parse(a.id).compareTo(int.parse(b.id)));

    return categories;
  }

  @override
  Future<LiveCategoryResult> getCategoryRooms(
    LiveSubCategory category, {
    int page = 1,
  }) async {
    var result = await HttpClient.instance.getJson(
      "https://www.douyu.com/gapi/rkc/directory/mixList/2_${category.id}/$page",
      queryParameters: {},
    );

    var items = <LiveRoomItem>[];
    for (var item in result['data']['rl']) {
      if (item["type"] != 1) {
        continue;
      }
      var roomItem = LiveRoomItem(
        cover: item['rs16'].toString(),
        online: item['ol'],
        roomId: item['rid'].toString(),
        title: item['rn'].toString(),
        userName: item['nn'].toString(),
        isRecord: item['rst']?.toString() == '3',
      );
      items.add(roomItem);
    }
    // 推荐列表会用 0 表示总页数未知，此时以源数据是否为空继续翻页。
    final pageCount = int.tryParse(result['data']['pgcnt'].toString()) ?? 0;
    final hasMore = pageCount > 0
        ? page < pageCount
        : (result['data']['rl'] as List).isNotEmpty;
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  /// 读取清晰度列表
  ///
  /// 关键改动（对照 research/douyu_auth_summary.md）：
  /// - 请求带上 `Cookie: dy_auth=xxx`。这决定 `multirates` 里能不能出现
  ///   原画档位：匿名时服务端会把 `rate=0` 悄悄降成 `rate=4`（蓝光 4M），
  ///   列表里就只剩低档，用户根本选不到原画；
  /// - **删掉 `ive=1`**。实测 `ive=1` 是真降级：ffmpeg 实测只有 960×540 /
  ///   1029 kbps，比 `rate=3`（1280×720）还低一整档。
  /// - 这里仍用 `rate=-1` 表示「不指定档位」，目的是拿到完整的
  ///   `multirates` 列表供用户选择；真正取流时才用具体档位。
  @override
  Future<List<LivePlayQuality>> getPlayQualites({
    required LiveRoomDetail detail,
  }) async {
    final accountEpoch = await _preparePlayback();
    final auth = dyAuth;
    final roomId = detail.roomId;
    final args = detail.data.toString();
    final canRenew = auth.isNotEmpty && onAuthExpired != null;
    Future<List<LivePlayQuality>> request(String requestAuth) async {
      _checkPlaybackContext(accountEpoch, auth: requestAuth);
      final qualities = await _requestQualities(roomId, args, requestAuth);
      _checkPlaybackContext(accountEpoch, auth: requestAuth);
      return qualities;
    }

    List<LivePlayQuality> qualities;
    try {
      qualities = await request(auth);
    } on CoreError catch (error) {
      if (!canRenew || error.statusCode != 401) rethrow;
      final renewed = await _renewRejectedAuth(auth, accountEpoch);
      if (renewed == null) rethrow;
      return request(renewed);
    }

    // 缺少原画也可能是房间自身的限制。只有当前房间按原画取流时
    // 明确被拒绝或下发降档地址，才尝试换票并重新读取画质列表。
    if (!canRenew || !detail.status || qualities.isEmpty) return qualities;
    final available = qualities.map((quality) => quality.data as DouyuPlayData);
    if (available.any((data) => data.rate == 0)) return qualities;
    final cdns = available.first.cdns;
    if (cdns.isEmpty) return qualities;
    final previous = _lastOriginalProbe;
    if (previous != null &&
        previous.accountEpoch == accountEpoch &&
        previous.auth == auth &&
        previous.elapsed.elapsed < _originalProbeInterval) {
      return qualities;
    }
    _lastOriginalProbe = (
      accountEpoch: accountEpoch,
      auth: auth,
      elapsed: Stopwatch()..start(),
    );
    final line = await _requestPlayLine(roomId, args, 0, cdns.first, auth);
    _checkPlaybackContext(accountEpoch, auth: auth);
    if (line.authRejected || _originalDowngradeLabel(line.url) != null) {
      final renewed = await _renewRejectedAuth(auth, accountEpoch);
      if (renewed != null) return request(renewed);
    }
    return qualities;
  }

  Future<List<LivePlayQuality>> _requestQualities(
    String roomId,
    String args,
    String auth,
  ) async {
    final result = await _requestH5Play(
      roomId,
      '$args&cdn=&rate=-1&ver=Douyu_223061205&iar=1&hevc=0&fa=0',
      auth,
    );
    final data = result['data'];
    if (data is! Map ||
        data['cdnsWithName'] is! List ||
        data['multirates'] is! List) {
      throw CoreError('斗鱼未返回可用画质，请稍后重试');
    }

    var cdns = <String>[];
    for (var item in data['cdnsWithName']) {
      cdns.add(item["cdn"].toString());
    }

    // 首选 hw-h5 排第一：实测该线路最稳，
    // 而 scdn* 系列偶发 400，统一沉到末尾。
    cdns.sort((a, b) {
      if (a == kPreferredCdn && b != kPreferredCdn) {
        return -1;
      }
      if (b == kPreferredCdn && a != kPreferredCdn) {
        return 1;
      }
      if (a.startsWith("scdn") && !b.startsWith("scdn")) {
        return 1;
      } else if (!a.startsWith("scdn") && b.startsWith("scdn")) {
        return -1;
      }
      return 0;
    });

    return [
      for (final item in data['multirates'])
        LivePlayQuality(
          quality: item["name"].toString(),
          data: DouyuPlayData(item["rate"], cdns),
        ),
    ];
  }

  /// 上次取流时 `dy_auth` 是否被服务端拒绝
  ///
  /// 注入续期的客户端以取流接口的明确鉴权拒绝为准。
  /// 其他客户端沿用匿名回退成功时的提示。
  bool lastAuthRejected = false;

  /// 上次取流是否被服务端**静默降档**
  ///
  /// 这是比 [lastAuthRejected] 更常见、也更隐蔽的一种失败：
  /// 匿名（或票据已失效）请求 `rate=0` 时，服务端**不会报错**，
  /// 只会把画质压到 `rate=4`（蓝光 4M）并给一个 300 秒过期的地址。
  /// 取流本身是「成功」的，所以过去的回退分支不触发、界面毫无提示，
  /// 用户以为配好了，实际一直在看降级流。
  ///
  /// 判据（与 [verifyAuth] 完全一致，因为这是唯一可信的证据）：
  /// - 请求的是 `rate=0`，返回的流名却带 `_4000` / `_2000` / `_900` 这类数字后缀；
  /// - 或者返回地址的 `expire > 0`（匿名取原画必然 expire=300）。
  bool lastQualityDowngraded = false;

  /// 被降档后服务端实际授予的档位名称（如「蓝光4M」），用于提示文案
  ///
  /// 只在能从流名后缀解析出来时非空；仅因 `expire > 0` 判定降档时为空，
  /// 此时上层用不带档位的措辞。
  String lastDowngradeLabel = "";

  /// 任一渠道发现的「票据未生效」信号
  ///
  /// 两个来源：取流失败后回退（[lastAuthRejected]）、
  /// 以及取流成功但被静默降档（[lastQualityDowngraded]）。
  bool get authNotEffective => lastAuthRejected || lastQualityDowngraded;

  /// 取播放地址
  ///
  /// 只做一件事：按选定的清晰度取流，**不再提供任何降画质的兜底线路**。
  ///
  /// 历史包袱已移除：
  /// - 过去为了绕开 expire=300 的断流，会额外追加一条 `ive=1` 的
  ///   「不过期」线路当最后一道防线。但 `ive=1` 会被服务端压到 960×540，
  ///   比 rate=3 还低，属于「用画质换稳定」。
  /// - 现在的策略是：**任何时候都不降画质**。
  ///   地址快过期时由上层（LiveRoomController）提前主动重签，
  ///   断流了也是重签续播，而不是切到低画质。
  @override
  Future<LivePlayUrl> getPlayUrls({
    required LiveRoomDetail detail,
    required LivePlayQuality quality,
  }) async {
    final accountEpoch = await _preparePlayback();
    final data = quality.data as DouyuPlayData;
    final args = detail.data.toString();
    final auth = dyAuth;
    final canRenew = onAuthExpired != null;
    final attempt = await _fetchUrls(
      detail.roomId,
      args,
      data,
      auth,
      accountEpoch,
      tryRenewal: canRenew && auth.isNotEmpty,
    );
    var urls = attempt.urls;
    var authRejected = false;
    var downgradeLabel = attempt.downgradeLabel;
    if (urls.isEmpty && attempt.auth.isNotEmpty) {
      CoreLog.d("斗鱼：带 dy_auth 取流失败，回退到普通方式重试");
      final fallback = await _fetchUrls(
        detail.roomId,
        args,
        data,
        attempt.auth,
        accountEpoch,
        anonymous: true,
      );
      urls = fallback.urls;
      authRejected = urls.isNotEmpty && (attempt.authRejected || !canRenew);
      if (authRejected) downgradeLabel = fallback.downgradeLabel;
    }

    _checkPlaybackContext(accountEpoch, auth: attempt.auth);
    final ticketIsCurrent = dyAuth == attempt.auth;
    _recordPlaybackOutcome(
      authRejected: ticketIsCurrent && authRejected,
      downgradeLabel: ticketIsCurrent ? downgradeLabel : null,
    );
    if (urls.isEmpty) {
      throw CoreError("斗鱼取流失败：未获取到任何可用线路");
    }

    return LivePlayUrl(urls: urls);
  }

  /// 获取手机网页提供的原生 HLS，不复用本地播放器的地址或旧签名。
  ///
  /// 此接口不接受所选画质；手机网页目前可能固定返回约 2M 的流，
  /// 不能将其视为用户所选画质，也不据此修改普通播放的降档判断。
  /// Cookie 仅用于官方 API 请求，返回地址不附带播放器请求头。
  Future<LivePlayUrl> getHlsPlayUrlsByRoomId({required String roomId}) async {
    final auth = dyAuth;
    final args = await _getFreshPlaySign(roomId);
    final headers = <String, dynamic>{
      ..._playHeaders(roomId, auth),
      'referer': 'https://m.douyu.com/$roomId',
      'user-agent':
          'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/119.0.0.0 Mobile Safari/537.36',
    };
    final Map result;
    try {
      result = await _postPlayJson(
        'https://m.douyu.com/hgapi/livenc/room/getStreamUrl',
        '$args&ver=Douyu_22011191&rid=$roomId&rate=-1',
        headers,
      );
    } catch (_) {
      // 不向调用者传播响应正文、签名参数或登录票据。
      throw CoreError('斗鱼 HLS 取流失败，请稍后重试');
    }
    if (result['error']?.toString() != '0') {
      throw CoreError('斗鱼 HLS 取流失败，请稍后重试');
    }
    final data = result['data'];
    if (data is! Map || data['pass']?.toString() != '0') {
      throw CoreError('斗鱼当前直播无法获取可用 HLS 地址');
    }
    final value = data['url'];
    if (value is! String || value.isEmpty) {
      throw CoreError('斗鱼未返回可用 HLS 地址');
    }
    final uri = Uri.tryParse(value);
    if (RegExp(r'[\x00-\x20\x7f\\]').hasMatch(value) ||
        uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.authority.contains('@') ||
        uri.hasFragment ||
        !uri.path.toLowerCase().endsWith('.m3u8')) {
      throw CoreError('斗鱼返回的 HLS 地址无效');
    }
    return LivePlayUrl(urls: [value]);
  }

  /// 用完整账号会话向官方投屏接口重新签名取流。
  ///
  /// 会话仅参与 API 签名，返回的 CDN 地址可直接交给投屏接收端。
  /// 请求原画时同时检查响应档位和流名，拒绝静默降档。
  Future<LivePlayUrl> getProjectionPlayUrlsByRoomId({
    required String roomId,
    required LivePlayQuality quality,
    required DouyuProjectionSession session,
    LiveRequestScope? scope,
  }) {
    if (roomId.isEmpty || RegExp(r'[^0-9]').hasMatch(roomId)) {
      throw CoreError('斗鱼房间号必须为纯数字');
    }
    final qualityData = quality.data;
    if (qualityData is! DouyuPlayData || qualityData.rate < 0) {
      throw CoreError('当前画质无法用于斗鱼投屏');
    }
    final issue = session.validationIssue;
    if (issue != null) {
      throw CoreError(issue);
    }
    Future<LivePlayUrl> request() =>
        _getProjectionPlayUrls(roomId, qualityData.rate, session);
    return scope == null ? request() : scope.run(request);
  }

  Future<LivePlayUrl> _getProjectionPlayUrls(
    String roomId,
    int rate,
    DouyuProjectionSession session,
  ) async {
    final query = <String, String>{
      'rid': roomId,
      'channel': 'projection',
      'cdn': 'unkown',
      'rate': '$rate',
      'net_type': '4G',
      'iar': '0',
      'is_dytv': '0',
      'uid': session.uid,
      'token': session.token,
      'phone-model': 'Android',
      'client_sys': 'android',
    };
    final time = '${DateTime.now().millisecondsSinceEpoch ~/ 1000}';
    const aid = 'android1';
    final signParameters = <String, String>{...query, 'aid': aid, 'time': time};
    final keys = signParameters.keys.toList()..sort();
    final signQuery = keys
        .map((key) => '$key=${signParameters[key]}')
        .join('&');
    final auth = md5
        .convert(
          utf8.encode(
            'lapi/live/projection/stream?${signQuery}vq47Hd9JUgfDCytC',
          ),
        )
        .toString();
    final dynamic result;
    try {
      final response = await HttpClient.instance.dio.get<dynamic>(
        'https://playclient.douyucdn.cn/lapi/live/projection/stream',
        queryParameters: query,
        options: _sensitivePlayOptions({
          'channel': '94',
          'User-Agent': 'okhttp/3.14.9',
          'aid': aid,
          'time': time,
          'auth': auth,
          'User-Device':
              'MTAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDE1MTF8djguMi42LjA=',
        }),
        cancelToken: LiveRequestScope.currentCancelToken,
      );
      result = response.data;
    } on DioException catch (error) {
      if (error.response?.statusCode == 401) {
        throw DouyuProjectionAuthorizationError();
      }
      if (error.type == DioExceptionType.cancel) {
        throw CoreError('请求已取消');
      }
      throw CoreError('取流请求失败，请稍后重试');
    }
    if (result is! Map || result['error']?.toString() != '0') {
      throw CoreError('斗鱼投屏取流失败，请检查登录授权或稍后重试');
    }
    final data = result['data'];
    if (data is! Map) {
      throw CoreError('斗鱼未返回可用投屏地址');
    }
    if (data['rate']?.toString() != '$rate') {
      throw CoreError('斗鱼投屏接口未返回所选画质，请重新授权或选择其他画质');
    }
    var value = data['mixed_url'];
    if (value is! String || value.isEmpty) {
      final baseUrl = data['rtmp_url'];
      final stream = data['rtmp_live'];
      if (baseUrl is! String ||
          baseUrl.isEmpty ||
          stream is! String ||
          stream.isEmpty) {
        throw CoreError('斗鱼未返回可用投屏地址');
      }
      value = '$baseUrl/$stream';
    }
    final url = HtmlUnescape().convert(value);
    final uri = Uri.tryParse(url);
    if (RegExp(r'[\x00-\x20\x7f\\]').hasMatch(url) ||
        uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.authority.contains('@') ||
        uri.hasFragment ||
        !uri.path.toLowerCase().endsWith('.flv')) {
      throw CoreError('斗鱼返回的投屏地址无效');
    }
    String fileName;
    try {
      fileName = Uri.decodeComponent(uri.path.split('/').last);
    } on FormatException {
      throw CoreError('斗鱼返回的投屏地址无效');
    }
    if (rate == 0 &&
        RegExp(r'_\d+\.flv$', caseSensitive: false).hasMatch(fileName)) {
      throw CoreError('斗鱼投屏接口下发了较低画质，请重新登录授权');
    }
    return LivePlayUrl(urls: [url]);
  }

  /// 为投屏单独获取一条新鲜 FLV，保留当前画质和 CDN 优先顺序。
  ///
  /// 首条非空地址立即返回，不预读媒体，也不等待其余 CDN。
  /// 调用方应使用隔离实例并检查降档状态；本方法不自动撤掉 Cookie。
  Future<LivePlayUrl> getCastFlvPlayUrlsByRoomId({
    required String roomId,
    required LivePlayQuality quality,
  }) async {
    final data = quality.data;
    if (data is! DouyuPlayData || data.cdns.isEmpty) {
      throw CoreError('当前画质没有可用的斗鱼 FLV 线路');
    }
    final auth = dyAuth;
    final args = await _getFreshPlaySign(roomId);
    for (final cdn in data.cdns) {
      final url = await getPlayUrl(
        roomId,
        args,
        data.rate,
        cdn,
        authOverride: auth,
      );
      if (url.isNotEmpty) {
        _recordPlaybackOutcome(
          authRejected: false,
          downgradeLabel: data.rate == 0 ? _originalDowngradeLabel(url) : null,
        );
        return LivePlayUrl(urls: [url]);
      }
    }
    _recordPlaybackOutcome(authRejected: false);
    throw CoreError('斗鱼 FLV 取流失败，请稍后重试');
  }

  /// 独立取流必须重新获取签名脚本，不能沿用 detail.data 的旧签名。
  Future<String> _getFreshPlaySign(String roomId) async {
    if (roomId.isEmpty || RegExp(r'[^0-9]').hasMatch(roomId)) {
      throw CoreError('斗鱼房间号必须为纯数字');
    }
    dynamic result;
    try {
      final response = await HttpClient.instance.getText(
        'https://www.douyu.com/swf_api/homeH5Enc',
        queryParameters: {'rids': roomId},
        header: _playHeaders(roomId, ''),
      );
      result = json.decode(response);
    } catch (_) {
      throw CoreError('斗鱼签名脚本获取失败，请稍后重试');
    }
    if (result is! Map || result['error']?.toString() != '0') {
      throw CoreError('斗鱼签名脚本获取失败，请稍后重试');
    }
    final data = result['data'];
    final enc = data is Map ? data['room$roomId'] : null;
    if (enc is! String || enc.trim().isEmpty) {
      throw CoreError('斗鱼未返回可用签名脚本');
    }
    String args;
    try {
      args = DouyuSign.getSign(enc, roomId);
    } catch (_) {
      throw CoreError('斗鱼取流签名失败，请稍后重试');
    }
    if (args.trim().isEmpty) {
      throw CoreError('斗鱼未生成可用取流签名');
    }
    return args;
  }

  Future<_DouyuPlayAttempt> _fetchUrls(
    String roomId,
    String args,
    DouyuPlayData data,
    String auth,
    int? accountEpoch, {
    bool tryRenewal = false,
    bool anonymous = false,
  }) async {
    _checkPlaybackContext(accountEpoch, auth: auth);
    final urls = <String>[];
    String? downgradeLabel;
    var authRejected = false;
    // 沿用清晰度列表的 CDN 顺序，只从首条可用地址读取画质。
    for (final cdn in data.cdns) {
      final line = await _requestPlayLine(
        roomId,
        args,
        data.rate,
        cdn,
        anonymous ? '' : auth,
      );
      _checkPlaybackContext(accountEpoch, auth: auth);
      authRejected = authRejected || line.authRejected;
      if (line.url.isNotEmpty && !urls.contains(line.url)) {
        if (urls.isEmpty && data.rate == 0) {
          downgradeLabel = _originalDowngradeLabel(line.url);
        }
        urls.add(line.url);
      }

      final hasRequestedQuality = urls.isNotEmpty && downgradeLabel == null;
      if (tryRenewal &&
          !hasRequestedQuality &&
          (line.authRejected || downgradeLabel != null)) {
        tryRenewal = false;
        final renewed = await _renewRejectedAuth(auth, accountEpoch);
        if (renewed != null) {
          return _fetchUrls(roomId, args, data, renewed, accountEpoch);
        }
      }
    }
    return (
      urls: urls,
      auth: auth,
      authRejected: authRejected,
      downgradeLabel: downgradeLabel,
    );
  }

  /// 判断服务端是否把我们**静默降档**了
  ///
  /// 这是比「取流失败」隐蔽得多的失败模式：匿名请求 `rate=0` 时服务端
  /// 不报错，只是把画质压到 `rate=4`（蓝光 4M）并给个 300 秒过期的地址。
  /// 取流本身是成功的，所以只看「有没有地址」永远发现不了问题。
  ///
  /// 判据与 [verifyAuth] 完全一致 —— 这是唯一可信的证据链：
  /// 流名后缀 `_4000 / _2000 / _900` 就是 CDN 真正要校验的那段码率，
  /// 比 multirates 和返回 JSON 里的 rate 字段都可靠（后者会被服务端改写）。
  ///
  /// 仅用于指定 `rate=0` 的取流响应，空字符串表示无法确定档位名称。
  String? _originalDowngradeLabel(String url) {
    if (url.isEmpty) return null;
    final pathSegments = Uri.tryParse(url)?.pathSegments;
    if (pathSegments != null && pathSegments.isNotEmpty) {
      final suffix = RegExp(
        r'_(\d+)\.(?:flv|m3u8)$',
        caseSensitive: false,
      ).firstMatch(pathSegments.last);
      if (suffix != null) return _rateSuffixLabel(suffix.group(1)!);
    }
    return (_parseExpire(url) ?? 0) > 0 ? '' : null;
  }

  void _recordPlaybackOutcome({
    required bool authRejected,
    String? downgradeLabel,
  }) {
    lastAuthRejected = authRejected;
    lastQualityDowngraded = downgradeLabel != null;
    lastDowngradeLabel = downgradeLabel ?? '';
  }

  /// 把流名后缀的数字换成用户看得懂的档位名
  ///
  /// 后缀就是服务端实际授予的码率（单位 kbps）：
  /// `_4000` = 蓝光4M，`_2000` = 超清，`_900` = 高清。
  /// 未知后缀直接显示码率，不要瞎猜档位名。
  static String _rateSuffixLabel(String value) {
    switch (value) {
      case "4000":
        return "蓝光4M";
      case "2000":
        return "超清";
      case "900":
        return "高清";
      default:
        return "${value}kbps";
    }
  }

  /// 把斗鱼的 HTTP-FLV 地址转换成同源的 HLS 地址
  ///
  /// 实测：同一条 cdn、同一份签名下，把路径末尾的 `.flv` 换成 `.m3u8`，
  /// 可以直接拿到标准的 HLS 主播放列表（`application/vnd.apple.mpegurl`），
  /// 分片是 `video/mp2t`，且不需要额外的 referer / cookie。
  ///
  /// 保留这个方法是为了排障和后续可能的画质切换策略，
  /// 注意它**不能**解决 token 到期断流：HLS 与 FLV 共用同一个 token。
  static String? toHlsUrl(String flvUrl) {
    // 只替换路径末尾的 .flv，查询串里的签名必须原样保留
    final match = RegExp(r'\.flv(?=\?|$)').firstMatch(flvUrl);
    if (match == null) {
      return null;
    }
    return flvUrl.replaceRange(match.start, match.end, '.m3u8');
  }

  /// 取单条线路的播放地址
  /// - 任何一条线路失败都不应该影响其它线路，因此这里吞掉异常并返回空串
  Future<String> getPlayUrl(
    String roomId,
    String args,
    int rate,
    String cdn, {
    String? authOverride,
  }) async => (await _requestPlayLine(
    roomId,
    args,
    rate,
    cdn,
    authOverride ?? dyAuth,
  )).url;

  Future<({String url, bool authRejected})> _requestPlayLine(
    String roomId,
    String args,
    int rate,
    String cdn,
    String auth,
  ) async {
    try {
      final result = await _requestH5Play(
        roomId,
        '$args&cdn=$cdn&rate=$rate',
        auth,
      );
      final data = result['data'];
      if (data is Map) {
        final rtmpUrl = data['rtmp_url']?.toString() ?? '';
        final rtmpLive = data['rtmp_live']?.toString() ?? '';
        if (rtmpUrl.isNotEmpty && rtmpLive.isNotEmpty) {
          return (
            url: '$rtmpUrl/${HtmlUnescape().convert(rtmpLive)}',
            authRejected: false,
          );
        }
      }
    } on CoreError catch (error) {
      return (
        url: '',
        authRejected: error.statusCode == 401 && auth.isNotEmpty,
      );
    } catch (_) {
      return (url: '', authRejected: false);
    }
    return (url: '', authRejected: false);
  }

  Future<Map> _requestH5Play(String roomId, String form, String auth) =>
      _postPlayJson(
        'https://www.douyu.com/lapi/live/getH5Play/$roomId',
        form,
        _playHeaders(roomId, auth),
      );

  Future<Map> _postPlayJson(
    String url,
    String form,
    Map<String, dynamic> headers,
  ) async {
    try {
      final response = await HttpClient.instance.dio.post<dynamic>(
        url,
        data: form,
        options: _sensitivePlayOptions(
          headers,
          contentType: Headers.formUrlEncodedContentType,
        ),
        cancelToken: LiveRequestScope.currentCancelToken,
      );
      final result = response.data;
      if (result is Map) return result;
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) {
        throw CoreError('请求已取消');
      }
      throw CoreError(
        '斗鱼取流失败，请稍后重试',
        statusCode: error.response?.statusCode ?? 0,
      );
    }
    throw CoreError('斗鱼取流失败，请稍后重试');
  }

  Options _sensitivePlayOptions(
    Map<String, dynamic> headers, {
    String? contentType,
  }) => Options(
    responseType: ResponseType.json,
    receiveDataWhenStatusError: false,
    followRedirects: false,
    headers: headers,
    contentType: contentType,
    extra: {CustomInterceptor.sensitiveRequestKey: true},
  );

  /// 校验 `dy_auth` 是否真的有效（用于账号页/登录页的即时反馈）
  ///
  /// 文档里最重要的一条：**不要用 www 站的登录态接口判断 cookie 是否有效**，
  /// 它们会误报（member/cp 302 到登录页、follow/list 直接回未登录），
  /// 但 CDN 取流接口认它。唯一可靠的验收标准就是直接请求 `getH5Play`。
  ///
  /// 判据的可靠性分层（这点很关键，不能只看 expire）：
  /// - **能拿到「被降档」的证据 → 明确无效**。
  ///   流名后缀 `_4000` / `_2000` / `_900` 就是服务端实际授予的码率，
  ///   这是 CDN 真正要校验的那一段，比 multirates / rate 字段可靠得多。
  /// - **expire > 0 → 明确无效**。匿名取原画必然 expire=300。
  /// - 剩下「无后缀 + expire=0」只能算**未能证伪**，不能断言成功：
  ///   房间本身只有单档画质时（multirates.length == 1），
  ///   匿名也能拿到 expire=0（实测 30/30、44/44），
  ///   这时返回 true 会骗用户「授权已生效」，实际是房间特殊。
  ///   所以这种模糊情况返回 `null`（无法判断），由调用方措辞为「已保存」。
  ///
  /// 返回：`true` 明确有效 / `false` 明确无效 / `null` 无法判断。
  Future<bool?> verifyAuth(String roomId, {String args = ""}) async {
    final auth = dyAuth;
    if (auth.isEmpty) return false;
    try {
      final result = await _requestH5Play(
        roomId,
        '$args&cdn=$kPreferredCdn&rate=0',
        auth,
      );
      if (dyAuth != auth) return null;
      final data = result['data'];
      if (data is! Map) return null;
      final rtmpLive = data['rtmp_live']?.toString() ?? '';
      if (rtmpLive.isEmpty) return null;
      final stream = HtmlUnescape().convert(rtmpLive);
      if (_originalDowngradeLabel(stream) != null) return false;
      final multirates = data['multirates'];
      if (_parseExpire(stream) == 0 &&
          multirates is List &&
          multirates.length > 1) {
        return true;
      }
      return null;
    } on CoreError catch (error) {
      return dyAuth == auth && error.statusCode == 401 ? false : null;
    } catch (_) {
      return null;
    }
  }

  int? _parseExpire(String url) {
    final m = RegExp(r'[?&]expire=(\d+)').firstMatch(url);
    if (m == null) {
      return null;
    }
    return int.tryParse(m.group(1)!);
  }

  @override
  Future<LiveCategoryResult> getRecommendRooms({int page = 1}) async {
    var result = await HttpClient.instance.getJson(
      "https://www.douyu.com/japi/weblist/apinc/allpage/6/$page",
      queryParameters: {},
    );

    var items = <LiveRoomItem>[];
    for (var item in result['data']['rl']) {
      if (item["type"] != 1) {
        continue;
      }
      var roomItem = LiveRoomItem(
        cover: item['rs16'].toString(),
        online: item['ol'],
        roomId: item['rid'].toString(),
        title: item['rn'].toString(),
        userName: item['nn'].toString(),
        isRecord: item['rst']?.toString() == '3',
      );
      items.add(roomItem);
    }
    // 推荐列表会用 0 表示总页数未知，此时以源数据是否为空继续翻页。
    final pageCount = int.tryParse(result['data']['pgcnt'].toString()) ?? 0;
    final hasMore = pageCount > 0
        ? page < pageCount
        : (result['data']['rl'] as List).isNotEmpty;
    return LiveCategoryResult(hasMore: hasMore, items: items);
  }

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) =>
      _getRoomDetail(roomId: roomId, includeShowTime: true);

  @override
  Future<LiveRoomDetail> getRoomPlaybackDetail({required String roomId}) =>
      _getRoomDetail(roomId: roomId, includeShowTime: false);

  // 斗鱼取流依赖房间数据中的签名，不能只按 roomId 跳过详情。
  @override
  Future<List<LivePlayQuality>?> getPlayQualitesByRoomId({
    required String roomId,
  }) => Future.value(null);

  @override
  Future<LivePlayUrl?> getPlayUrlsByRoomId({
    required String roomId,
    required LivePlayQuality quality,
  }) => Future.value(null);

  Future<LiveRoomDetail> _getRoomDetail({
    required String roomId,
    required bool includeShowTime,
  }) async {
    // 房间资料、签名脚本和开播时间互不依赖；小窗不请求无用的开播时间。
    final results = await Future.wait<Object?>([
      _getRoomInfo(roomId),
      HttpClient.instance.getText(
        "https://www.douyu.com/swf_api/homeH5Enc?rids=$roomId",
        queryParameters: {},
        header: {
          'referer': 'https://www.douyu.com/$roomId',
          'user-agent': kUserAgent,
        },
      ),
      if (includeShowTime) getLiveStartTime(roomId: roomId),
    ]);
    final roomInfo = results[0] as Map;
    final jsEncResult = results[1] as String;
    final showTime = includeShowTime ? results[2] as String? : null;
    var crptext = json.decode(jsEncResult)["data"]["room$roomId"].toString();

    if (showTime != null && showTime.isNotEmpty) {
      try {
        int startTimeStamp = int.parse(showTime);
        int currentTimeStamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        int durationInSeconds = currentTimeStamp - startTimeStamp;

        int hours = durationInSeconds ~/ 3600;
        int minutes = (durationInSeconds % 3600) ~/ 60;
        int seconds = durationInSeconds % 60;

        String formattedDuration =
            '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
        print('斗鱼直播间 $roomId 开播时长: $formattedDuration');
      } catch (e) {
        print('计算开播时长出错: $e');
      }
    }

    return LiveRoomDetail(
      cover: roomInfo["room_pic"].toString(),
      online: int.tryParse(roomInfo["room_biz_all"]["hot"].toString()) ?? 0,
      roomId: roomInfo["room_id"].toString(),
      title: roomInfo["room_name"].toString(),
      userName: roomInfo["owner_name"].toString(),
      userAvatar: roomInfo["owner_avatar"].toString(),
      introduction: roomInfo["show_details"].toString(),
      notice: "",
      status: roomInfo["show_status"] == 1 && roomInfo["videoLoop"] != 1,
      danmakuData: roomInfo["room_id"].toString(),
      data: DouyuSign.getSign(crptext, roomInfo["room_id"].toString()),
      url: "https://www.douyu.com/$roomId",
      isRecord: roomInfo["videoLoop"] == 1,
      showTime: showTime,
    );
  }

  @override
  Future<LiveSearchRoomResult> searchRooms(
    String keyword, {
    int page = 1,
  }) async {
    var did = generateRandomString(32);
    var result = await HttpClient.instance.getJson(
      "https://www.douyu.com/japi/search/api/searchShow",
      queryParameters: {"kw": keyword, "page": page, "pageSize": 20},
      header: {
        'User-Agent': kUserAgent,
        'referer': 'https://www.douyu.com/search/',
        'Cookie': 'dy_did=$did;acf_did=$did',
      },
    );
    if (result['error'] != 0) {
      throw Exception(result['msg']);
    }
    var items = <LiveRoomItem>[];
    for (var item in result["data"]["relateShow"]) {
      var roomItem = LiveRoomItem(
        roomId: item["rid"].toString(),
        title: item["roomName"].toString(),
        cover: item["roomSrc"].toString(),
        userName: item["nickName"].toString(),
        online: parseHotNum(item["hot"].toString()),
      );
      items.add(roomItem);
    }
    var hasMore = result["data"]["relateShow"].isNotEmpty;
    return LiveSearchRoomResult(hasMore: hasMore, items: items);
  }

  Future<Map> _getRoomInfo(
    String roomId, {
    bool validateLiveStatus = false,
  }) async {
    var result = await HttpClient.instance.getJson(
      "https://www.douyu.com/betard/$roomId",
      queryParameters: {},
      header: {
        'referer': 'https://www.douyu.com/$roomId',
        'user-agent': kUserAgent,
      },
    );
    if (validateLiveStatus) {
      final data = result is String ? json.decode(result) : result;
      if (data is! Map ||
          ['error', 'code'].any(
            (key) =>
                data.containsKey(key) && parseLiveStatusInteger(data[key]) != 0,
          ) ||
          data['room'] is! Map) {
        throw CoreError('斗鱼直播状态接口返回异常');
      }
      return data['room'] as Map;
    }
    Map roomInfo;
    if (result is String) {
      roomInfo = json.decode(result)["room"];
    } else {
      roomInfo = result["room"];
    }
    return roomInfo;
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

  @override
  Future<LiveSearchAnchorResult> searchAnchors(
    String keyword, {
    int page = 1,
  }) async {
    var did = generateRandomString(32);
    var result = await HttpClient.instance.getJson(
      "https://www.douyu.com/japi/search/api/searchUser",
      queryParameters: {
        "kw": keyword,
        "page": page,
        "pageSize": 20,
        "filterType": 1,
      },
      header: {
        'User-Agent': kUserAgent,
        'referer': 'https://www.douyu.com/search/',
        'Cookie': 'dy_did=$did;acf_did=$did',
      },
    );

    var items = <LiveAnchorItem>[];
    for (var item in result["data"]["relateUser"]) {
      var liveStatus =
          (int.tryParse(item["anchorInfo"]["isLive"].toString()) ?? 0) == 1;
      var roomType =
          (int.tryParse(item["anchorInfo"]["roomType"].toString()) ?? 0);
      var roomItem = LiveAnchorItem(
        roomId: item["anchorInfo"]["rid"].toString(),
        avatar: item["anchorInfo"]["avatar"].toString(),
        userName: item["anchorInfo"]["nickName"].toString(),
        liveStatus: liveStatus && roomType == 0,
        // searchUser 未返回热度；fansNum/followerCount 是粉丝数。
      );
      items.add(roomItem);
    }
    var hasMore = result["data"]["relateUser"].isNotEmpty;
    return LiveSearchAnchorResult(hasMore: hasMore, items: items);
  }

  @override
  Future<LiveRoomProfile> getRoomProfile({required String roomId}) async {
    final roomInfo = await _getRoomInfo(roomId);
    final isLiving = roomInfo["show_status"] == 1 && roomInfo["videoLoop"] != 1;
    String? showTime;
    if (isLiving) {
      try {
        showTime = await getLiveStartTime(
          roomId: roomId,
        ).timeout(const Duration(seconds: 8));
      } catch (_) {
        // 开播时间为补充资料，失败不影响已经获取的状态、封面等信息。
      }
    }
    final roomBiz = roomInfo["room_biz_all"];
    return LiveRoomProfile(
      status: isLiving,
      cover: roomInfo["room_pic"]?.toString() ?? '',
      title: roomInfo["room_name"]?.toString() ?? '',
      userName: roomInfo["owner_name"]?.toString() ?? '',
      userAvatar: roomInfo["owner_avatar"]?.toString() ?? '',
      online: roomBiz is Map ? int.tryParse(roomBiz["hot"].toString()) ?? 0 : 0,
      showTime: showTime,
    );
  }

  @override
  Future<bool> getLiveStatus({required String roomId}) async {
    final roomInfo = await _getRoomInfo(roomId, validateLiveStatus: true);
    final status = parseLiveStatusInteger(roomInfo["show_status"]);
    if (status == 2) return false;
    if (status != 1) throw CoreError('斗鱼直播状态缺失或未知');
    return switch (parseLiveStatusInteger(roomInfo["videoLoop"])) {
      0 => true,
      1 => false,
      _ => throw CoreError('斗鱼轮播状态缺失或未知'),
    };
  }

  Future<String?> getLiveStartTime({required String roomId}) async {
    final roomInfo = await HttpClient.instance.getJson(
      "https://www.douyu.com/swf_api/h5room/$roomId",
      queryParameters: {},
      header: {
        'referer': 'https://www.douyu.com/$roomId',
        'user-agent': kUserAgent,
      },
    );
    return roomInfo["data"]?["show_time"]?.toString();
  }

  int parseHotNum(String hn) {
    try {
      var num = double.parse(hn.replaceAll("万", ""));
      if (hn.contains("万")) {
        num *= 10000;
      }
      return num.round();
    } catch (_) {
      return -999;
    }
  }

  @override
  Future<List<LiveSuperChatMessage>> getSuperChatMessage({
    required String roomId,
  }) {
    //尚不支持
    return Future.value([]);
  }
}

/// 官方投屏接口在 HTTP 层明确拒绝登录授权。
class DouyuProjectionAuthorizationError extends CoreError {
  DouyuProjectionAuthorizationError() : super('斗鱼直链登录授权已失效，请重新登录授权');
}

typedef _DouyuPlayAttempt = ({
  List<String> urls,
  String auth,
  bool authRejected,
  String? downgradeLabel,
});

class DouyuPlayData {
  final int rate;
  final List<String> cdns;
  DouyuPlayData(this.rate, this.cdns);
}
