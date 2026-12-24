import 'dart:async';

import 'package:canvas_danmaku/models/danmaku_content_item.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_tv_app/app/constant.dart';
import 'package:simple_live_tv_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_tv_app/app/event_bus.dart';
import 'package:simple_live_tv_app/app/log.dart';
import 'package:simple_live_tv_app/app/sites.dart';
import 'package:simple_live_tv_app/app/utils.dart';
import 'package:simple_live_tv_app/models/db/follow_user.dart';
import 'package:simple_live_tv_app/models/db/history.dart';
import 'package:simple_live_tv_app/modules/live_room/player/player_controller.dart';
import 'package:simple_live_tv_app/services/db_service.dart';
import 'package:simple_live_tv_app/services/follow_user_service.dart';
import 'package:simple_live_tv_app/services/kuaishou_account_service.dart';

class LiveRoomController extends PlayerController with WidgetsBindingObserver {
  final Site pSite;
  final String pRoomId;
  LiveDanmaku? liveDanmaku;
  int _roomRevision = 0;
  bool _roomReady = false;
  late final Worker _shieldWorker;
  late final RxSet<String> _shieldRules;
  List<Pattern>? _shieldPatterns;
  LiveRoomController({
    required this.pSite,
    required this.pRoomId,
  }) {
    rxSite = pSite.obs;
    rxRoomId = pRoomId.obs;
  }
  final FocusNode focusNode = FocusNode();
  late Rx<Site> rxSite;
  Site get site => rxSite.value;
  late Rx<String> rxRoomId;
  String get roomId => rxRoomId.value;

  Rx<LiveRoomDetail?> detail = Rx<LiveRoomDetail?>(null);
  var online = 0.obs;
  var followed = false.obs;
  var liveStatus = false.obs;

  /// 清晰度数据
  RxList<LivePlayQuality> qualites = RxList<LivePlayQuality>();

  /// 当前清晰度
  var currentQuality = -1;
  var currentQualityInfo = "".obs;

  /// 线路数据
  RxList<String> playUrls = RxList<String>();

  Map<String, String>? playHeaders;

  /// 当前线路
  var currentLineIndex = -1;
  var currentLineInfo = "".obs;

  /// 是否处于后台
  var isBackground = false;

  var datetime = "00:00".obs;
  Timer? _clockTimer;

  StreamSubscription? _douyinVideoParamsSubscription;
  StreamSubscription? _douyinPlayingSubscription;
  StreamSubscription? _douyinBufferingSubscription;
  Timer? _douyinResolutionTimer;
  Timer? _douyinFallbackTimer;
  Future<void>? _douyinWebLinesRequest;
  int _playbackRevision = 0;
  int? _kuaishouRecoveryRevision;
  bool _huyaRecovering = false;
  int _huyaRecoveryRounds = 0;
  final Set<String> _huyaFailedLines = {};
  Timer? _huyaStableTimer;
  bool _huyaSwitchingLine = false;
  int _douyinWebRequestRevision = 0;
  int? _douyinWebLineStart;
  bool _douyinWebLinesRequested = false;
  bool _douyinWebFallbackAttempted = false;
  _DouyinPendingWebSwitch? _pendingDouyinWebSwitch;

  void initTimer() {
    _clockTimer?.cancel();
    if (isClosed || isBackground) return;
    final now = DateTime.now();
    datetime.value =
        "${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}";
    // 播放栏只显示到分钟，按下一分钟的边界刷新。
    final delay =
        Duration(seconds: 60 - now.second, milliseconds: -now.millisecond);
    _clockTimer = Timer(delay, initTimer);
  }

  /// 双击退出Flag
  bool doubleClickExit = false;

  /// 双击退出Timer
  Timer? doubleClickTimer;

  @override
  void onInit() {
    WidgetsBinding.instance.addObserver(this);
    isBackground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused;
    initTimer();
    if (site.liveSite is DouyinSite) {
      // media_kit 的 videoParams 是解码器报告的真实分辨率，不依赖清晰度名称或 URL。
      _douyinVideoParamsSubscription = player.stream.videoParams.listen((_) {
        final pending = _pendingDouyinWebSwitch;
        if (pending != null &&
            currentLineIndex >= 0 &&
            currentLineIndex < playUrls.length &&
            _isCurrentDouyinMedia(playUrls[currentLineIndex])) {
          pending.receivedVideoParams = true;
        }
        _scheduleDouyinResolutionCheck();
      });
      _douyinPlayingSubscription = player.stream.playing.listen((playing) {
        if (playing) {
          if (currentQuality == 0 && detail.value?.isRecord != true) {
            unawaited(_ensureDouyinWebLines());
          }
          _scheduleDouyinResolutionCheck();
        } else {
          _douyinResolutionTimer?.cancel();
          _douyinResolutionTimer = null;
        }
      });
      _douyinBufferingSubscription =
          player.stream.buffering.listen((buffering) {
        if (!buffering) _scheduleDouyinResolutionCheck();
      });
    }
    final settings = AppSettingsController.instance;
    showDanmakuState.value = settings.danmuEnable.value;
    _shieldRules = settings.shieldList;
    _shieldWorker = ever(_shieldRules, (_) => _shieldPatterns = null);
    followed.value = DBService.instance.getFollowExist("${site.id}_$roomId");

    loadData();

    super.onInit();
  }

  void refreshRoom() {
    loadData();
  }

  void setDanmakuEnabled(bool enabled) {
    if (isClosed || showDanmakuState.value == enabled) return;
    showDanmakuState.value = enabled;
    AppSettingsController.instance.setDanmuEnable(enabled);
    if (enabled) {
      initDanmau();
    } else {
      _stopDanmaku();
    }
  }

  void _stopDanmaku() {
    final previous = liveDanmaku;
    liveDanmaku = null;
    danmakuController?.clear();
    if (previous == null) return;
    previous.onMessage = null;
    previous.onClose = null;
    unawaited(previous.stop().catchError((e) => Log.d('弹幕停止失败：$e')));
  }

  void initDanmau() {
    if (isClosed ||
        isBackground ||
        !_roomReady ||
        !showDanmakuState.value ||
        liveDanmaku != null) {
      return;
    }
    final danmaku = site.liveSite.getDanmaku();
    liveDanmaku = danmaku;
    danmaku.onMessage = (message) {
      if (!isClosed && identical(danmaku, liveDanmaku)) {
        onWSMessage(message);
      }
    };
    if (site.id == Constant.kKuaishou) {
      danmaku.onClose = (message) {
        if (isClosed ||
            !identical(danmaku, liveDanmaku) ||
            !showDanmakuState.value ||
            message == KuaishouDanmaku.reconnectingMessage) {
          return;
        }
        final needsSync =
            KuaishouAccountService.instance.authorization.issue != null ||
                message.contains('账号设置中重新登录');
        SmartDialog.showToast(
          needsSync ? KuaishouAccountService.syncHint : message,
        );
      };
    }
    unawaited(danmaku.start(detail.value?.danmakuData).catchError((e) {
      if (identical(danmaku, liveDanmaku)) {
        _stopDanmaku();
        Log.d('弹幕连接失败：$e');
      }
    }));
  }

  List<Pattern> _compileRules() {
    final patterns = <Pattern>[];
    for (final keyword in _shieldRules) {
      if (!Utils.isRegexFormat(keyword)) {
        patterns.add(keyword);
        continue;
      }
      try {
        patterns.add(RegExp(Utils.removeRegexFormat(keyword)));
      } on FormatException {
        Log.d("关键词：$keyword 正则格式错误");
      }
    }
    return patterns;
  }

  void onWSMessage(LiveMessage msg) {
    if (isBackground || !showDanmakuState.value) return;
    if (msg.type == LiveMessageType.chat) {
      final controller = danmakuController;
      if (!_roomReady ||
          controller == null ||
          !controller.running ||
          msg.message.isEmpty) {
        return;
      }
      if (_shieldRules.isNotEmpty) {
        final patterns = _shieldPatterns ??= _compileRules();
        for (final pattern in patterns) {
          if (msg.message.contains(pattern)) {
            if (kDebugMode) Log.d("已屏蔽消息内容：${msg.message}");
            return;
          }
        }
      }
      controller.addDanmaku(DanmakuContentItem(
        msg.message,
        color: Color.fromARGB(255, msg.color.r, msg.color.g, msg.color.b),
      ));
    } else if (msg.type == LiveMessageType.online) {
      online.value = msg.data;
    } else if (msg.type == LiveMessageType.superChat) {
      //superChats.add(msg.data);
    }
  }

  /// 加载直播间信息
  void loadData({bool stopPlayer = false}) async {
    _resetHuyaRecovery();
    final revision = ++_roomRevision;
    _roomReady = false;
    _stopDanmaku();
    _resetDouyinPlaybackFallback();
    try {
      SmartDialog.showLoading(msg: "");
      pageLoadding.value = true;
      if (stopPlayer) {
        await player.stop();
        if (isClosed || revision != _roomRevision) return;
      }
      final roomDetail = await site.liveSite.getRoomDetail(roomId: roomId);
      if (isClosed || revision != _roomRevision) return;
      detail.value = roomDetail;

      addHistory();
      online.value = roomDetail.online;
      liveStatus.value = roomDetail.status || roomDetail.isRecord;
      _roomReady = liveStatus.value;
      if (liveStatus.value) {
        getPlayQualites();
        initDanmau();
      }
      if (roomDetail.isRecord) {
        SmartDialog.showToast("当前主播未开播，正在轮播录像");
      }
    } catch (e) {
      if (!isClosed && revision == _roomRevision) {
        SmartDialog.showToast(e.toString());
      }
    } finally {
      if (!isClosed && revision == _roomRevision) {
        SmartDialog.dismiss(status: SmartStatus.loading);
        pageLoadding.value = false;
      }
    }
  }

  /// 初始化播放器
  void getPlayQualites() async {
    _resetHuyaRecovery();
    qualites.clear();
    currentQuality = -1;
    _resetDouyinPlaybackFallback();
    final revision = _playbackRevision;
    try {
      var playQualites =
          await site.liveSite.getPlayQualites(detail: detail.value!);
      if (isClosed || revision != _playbackRevision) return;

      if (playQualites.isEmpty) {
        SmartDialog.showToast("无法读取播放清晰度");
        return;
      }
      qualites.value = playQualites;
      var qualityLevel = AppSettingsController.instance.qualityLevel.value;
      if (qualityLevel == 2) {
        //最高
        currentQuality = 0;
      } else if (qualityLevel == 0) {
        //最低
        currentQuality = playQualites.length - 1;
      } else {
        //中间值
        int middle = (playQualites.length / 2).floor();
        currentQuality = middle;
      }

      getPlayUrl();
    } catch (e) {
      if (isClosed || revision != _playbackRevision) return;
      Log.logPrint(e);
      SmartDialog.showToast("无法读取播放清晰度");
    }
  }

  void getPlayUrl() async {
    if (!_huyaSwitchingLine) _resetHuyaRecovery();
    _resetDouyinPlaybackFallback();
    final revision = _playbackRevision;
    playUrls.clear();
    currentQualityInfo.value = qualites[currentQuality].quality;
    currentLineInfo.value = "";
    currentLineIndex = -1;
    final LivePlayUrl playUrl;
    try {
      playUrl = await site.liveSite.getPlayUrls(
          detail: detail.value!, quality: qualites[currentQuality]);
    } catch (e) {
      if (isClosed || revision != _playbackRevision) return;
      Log.logPrint(e);
      SmartDialog.showToast("无法读取播放地址");
      return;
    }
    if (isClosed || revision != _playbackRevision) return;
    if (playUrl.urls.isEmpty) {
      SmartDialog.showToast("无法读取播放地址");
      return;
    }
    //重置错误次数
    mediaErrorRetryCount = 0;
    _playFromUrls(playUrl);
  }

  void _playFromUrls(LivePlayUrl playUrl) {
    playUrls.assignAll(playUrl.urls);
    playHeaders = playUrl.headers;
    currentLineIndex = 0;
    currentLineInfo.value = "线路${currentLineIndex + 1}";
    _notifyIfQualityDowngraded();
    setPlayer();
  }

  Future<bool> _recoverKuaishouPlayback(KuaishouSite liveSite) async {
    final revision = _playbackRevision;
    if (_kuaishouRecoveryRevision == revision) return true;
    if (mediaErrorRetryCount >= 2 ||
        currentQuality < 0 ||
        currentQuality >= qualites.length) {
      return false;
    }

    final previousQuality = qualites[currentQuality];
    _kuaishouRecoveryRevision = revision;
    try {
      while (mediaErrorRetryCount < 2) {
        if (mediaErrorRetryCount == 1) {
          await Future.delayed(const Duration(seconds: 1));
        }
        if (isClosed || revision != _playbackRevision) return true;
        mediaErrorRetryCount++;

        try {
          final fresh = await liveSite.getRoomDetail(roomId: roomId);
          if (isClosed || revision != _playbackRevision) return true;
          if (!fresh.status) {
            _markOffline();
            return true;
          }

          final qualities = await liveSite.getPlayQualites(detail: fresh);
          if (isClosed || revision != _playbackRevision) return true;
          if (qualities.isEmpty) continue;
          var index = qualities.indexWhere(
            (quality) => quality.quality == previousQuality.quality,
          );
          if (index < 0) {
            index = qualities.indexWhere(
              (quality) => quality.sort <= previousQuality.sort,
            );
          }
          if (index < 0) index = qualities.length - 1;

          final quality = qualities[index];
          final urls =
              await liveSite.getPlayUrls(detail: fresh, quality: quality);
          if (isClosed || revision != _playbackRevision) return true;
          if (urls.urls.isEmpty) continue;

          detail.value = fresh;
          qualites.assignAll(qualities);
          currentQuality = index;
          currentQualityInfo.value = quality.quality;
          _playFromUrls(urls);
          return true;
        } catch (_) {
          if (isClosed || revision != _playbackRevision) return true;
          // 快手的播放地址来自房间详情，重试时仍重新取流。
        }
      }
      return false;
    } finally {
      if (_kuaishouRecoveryRevision == revision) {
        _kuaishouRecoveryRevision = null;
      }
    }
  }

  void _resetDouyinPlaybackFallback() {
    _playbackRevision++;
    _douyinWebRequestRevision++;
    _douyinResolutionTimer?.cancel();
    _douyinResolutionTimer = null;
    _clearPendingDouyinWebSwitch();
    _douyinWebLineStart = null;
    _douyinWebLinesRequested = false;
    _douyinWebLinesRequest = null;
    _douyinWebFallbackAttempted = false;
  }

  void _scheduleDouyinResolutionCheck() {
    if (site.liveSite is! DouyinSite ||
        detail.value?.isRecord == true ||
        currentQuality != 0 ||
        currentLineIndex < 0 ||
        currentLineIndex >= playUrls.length ||
        !player.state.playing) {
      return;
    }
    final pending = _pendingDouyinWebSwitch;
    final webStart = _douyinWebLineStart;
    if (pending == null && webStart != null && currentLineIndex >= webStart) {
      return;
    }
    final revision = _playbackRevision;
    final index = currentLineIndex;
    final expectedUrl = playUrls[index];
    _douyinResolutionTimer?.cancel();
    _douyinResolutionTimer = Timer(const Duration(seconds: 2), () {
      _douyinResolutionTimer = null;
      if (revision != _playbackRevision ||
          index != currentLineIndex ||
          index >= playUrls.length ||
          playUrls[index] != expectedUrl ||
          currentQuality != 0 ||
          !player.state.playing ||
          player.state.buffering ||
          !_isCurrentDouyinMedia(expectedUrl)) {
        return;
      }
      final width = player.state.videoParams.w ?? 0;
      final height = player.state.videoParams.h ?? 0;
      if (width <= 0 || height <= 0) return;
      final shortSide = width < height ? width : height;
      final pending = _pendingDouyinWebSwitch;
      if (pending != null && pending.revision == revision) {
        if (!pending.receivedVideoParams) return;
        if (shortSide > 740) {
          _clearPendingDouyinWebSwitch();
          SmartDialog.showToast("网页线路已确认分辨率为 $width×$height");
        } else {
          _restoreDouyinLine(pending, "网页流未提高实际分辨率，恢复原线路");
        }
        return;
      }
      if (shortSide >= 700 &&
          shortSide <= 740 &&
          !_douyinWebFallbackAttempted) {
        _douyinWebFallbackAttempted = true;
        SmartDialog.showToast("检测到抖音最高档实际为720p，尝试网页线路");
        _tryDouyinWebFallback(revision, index, expectedUrl);
      }
    });
  }

  Future<void> _tryDouyinWebFallback(
    int revision,
    int index,
    String expectedUrl,
  ) async {
    try {
      await _ensureDouyinWebLines();
      if (revision != _playbackRevision ||
          index != currentLineIndex ||
          index >= playUrls.length ||
          playUrls[index] != expectedUrl ||
          currentQuality != 0 ||
          !player.state.playing ||
          player.state.buffering ||
          !_isCurrentDouyinMedia(expectedUrl)) {
        return;
      }
      final start = _douyinWebLineStart;
      if (start == null || start >= playUrls.length) {
        SmartDialog.showToast("抖音网页线路暂不可用，保持当前播放");
        return;
      }
      final target = _findDouyinWebLine(expectedUrl, start);
      if (target < 0) {
        SmartDialog.showToast("抖音网页线路与当前地址相同，保持当前播放");
        return;
      }
      final pending = _DouyinPendingWebSwitch(
        originalIndex: index,
        originalUrl: expectedUrl,
      );
      _pendingDouyinWebSwitch = pending;
      currentLineIndex = target;
      setPlayer();
      pending.revision = _playbackRevision;
      _douyinFallbackTimer?.cancel();
      _douyinFallbackTimer = Timer(const Duration(seconds: 20), () {
        if (identical(_pendingDouyinWebSwitch, pending)) {
          _restoreDouyinLine(pending, "网页线路未能确认播放，恢复原线路");
        }
      });
    } catch (e) {
      Log.logPrint(e);
      SmartDialog.showToast("抖音网页线路获取失败，保持当前播放");
    }
  }

  Future<void> _ensureDouyinWebLines() async {
    if (site.liveSite is! DouyinSite ||
        detail.value == null ||
        _douyinWebLineStart != null) {
      return;
    }
    final pending = _douyinWebLinesRequest;
    if (pending != null) return pending;
    if (_douyinWebLinesRequested) return;
    _douyinWebLinesRequested = true;
    final douyin = site.liveSite as DouyinSite;
    final roomDetail = detail.value!;
    final requestRevision = _douyinWebRequestRevision;
    late final Future<void> request;
    request = () async {
      try {
        final webDetail =
            await douyin.getRoomDetailByWebRidHtml(roomDetail.roomId);
        if (requestRevision != _douyinWebRequestRevision ||
            !identical(detail.value, roomDetail) ||
            site.liveSite is! DouyinSite ||
            !webDetail.status ||
            webDetail.isRecord) {
          return;
        }
        final qualities = await douyin.getPlayQualites(detail: webDetail);
        if (qualities.isEmpty) throw StateError("网页未返回可用画质");
        final web = await douyin.getPlayUrls(
          detail: webDetail,
          quality: qualities.first,
        );
        if (requestRevision != _douyinWebRequestRevision ||
            !identical(detail.value, roomDetail) ||
            web.urls.isEmpty) {
          throw StateError("网页未返回可用播放地址");
        }
        final uniqueUrls =
            web.urls.where((url) => !playUrls.contains(url)).toList();
        if (uniqueUrls.isNotEmpty) {
          _douyinWebLineStart = playUrls.length;
          playUrls.addAll(uniqueUrls);
        }
      } catch (e) {
        Log.logPrint(e);
      } finally {
        if (identical(_douyinWebLinesRequest, request)) {
          _douyinWebLinesRequest = null;
        }
      }
    }();
    _douyinWebLinesRequest = request;
    await request;
  }

  int _findDouyinWebLine(String currentUrl, int start) {
    final current = Uri.tryParse(currentUrl);
    String protocol(Uri? uri) {
      final path = uri?.path.toLowerCase() ?? "";
      if (path.contains(".flv")) return "flv";
      if (path.contains(".m3u8")) return "hls";
      return uri?.scheme ?? "";
    }

    final candidates = <int>[];
    for (var i = start; i < playUrls.length; i++) {
      if (playUrls[i] != currentUrl) candidates.add(i);
    }
    if (current != null) {
      for (final i in candidates) {
        final uri = Uri.tryParse(playUrls[i]);
        if (uri?.host == current.host && protocol(uri) == protocol(current)) {
          return i;
        }
      }
      for (final i in candidates) {
        if (protocol(Uri.tryParse(playUrls[i])) == protocol(current)) return i;
      }
    }
    return candidates.isEmpty ? -1 : candidates.first;
  }

  bool _isCurrentDouyinMedia(String expectedUrl) {
    final playlist = player.state.playlist;
    final index = playlist.index;
    return index >= 0 &&
        index < playlist.medias.length &&
        playlist.medias[index].uri == expectedUrl;
  }

  void _clearPendingDouyinWebSwitch() {
    _douyinFallbackTimer?.cancel();
    _douyinFallbackTimer = null;
    _pendingDouyinWebSwitch = null;
  }

  Future<void> _restoreDouyinLine(
    _DouyinPendingWebSwitch pending,
    String message,
  ) async {
    if (!identical(_pendingDouyinWebSwitch, pending)) return;
    _clearPendingDouyinWebSwitch();
    if (pending.originalIndex >= playUrls.length ||
        playUrls[pending.originalIndex] != pending.originalUrl) {
      return;
    }
    currentLineIndex = pending.originalIndex;
    mediaErrorRetryCount = 0;
    SmartDialog.showToast(message);
    setPlayer();
  }

  /// 斗鱼被静默降档时的提示（防刷屏）
  bool _authTipShown = false;

  /// 请求原画却拿到降档流时提示一次
  ///
  /// 匿名（或票据失效）请求 `rate=0` 时斗鱼**不报错**，
  /// 只会把画质压到蓝光4M 并给个 300 秒过期的地址。
  /// 取流本身是成功的，所以过去完全没有提示，用户以为配好了。
  /// 判据在核心库 `DouyuSite.lastQualityDowngraded`。
  void _notifyIfQualityDowngraded() {
    final liveSite = site.liveSite;
    if (liveSite is! DouyuSite) {
      return;
    }
    if (!liveSite.authNotEffective) {
      return;
    }
    if (_authTipShown) {
      return;
    }
    _authTipShown = true;
    final label =
        liveSite.lastQualityDowngraded ? liveSite.lastDowngradeLabel : "";
    if (label.isNotEmpty) {
      SmartDialog.showToast("斗鱼未登录或票据已失效，当前为$label（登录后可看原画）");
    } else if (liveSite.lastQualityDowngraded) {
      SmartDialog.showToast(
        "斗鱼未登录或票据已失效，画质被降档且地址会定期失效（登录后可看原画）",
      );
    } else {
      SmartDialog.showToast("斗鱼授权已失效，已用普通方式取流（画质与地址有效期会受限）");
    }
  }

  void changePlayLine(int index) {
    if (_pendingDouyinWebSwitch != null) _clearPendingDouyinWebSwitch();
    _resetHuyaRecovery();
    currentLineIndex = index;
    //重置错误次数
    mediaErrorRetryCount = 0;
    setPlayer();
  }

  Future<void> setPlayer() async {
    final revision = ++_playbackRevision;
    _douyinResolutionTimer?.cancel();
    _douyinResolutionTimer = null;
    currentLineInfo.value = "线路${currentLineIndex + 1}";
    errorMsg.value = "";
    // 初始化播放器并设置 ao 参数
    await initializePlayer();
    if (isClosed ||
        revision != _playbackRevision ||
        currentLineIndex < 0 ||
        currentLineIndex >= playUrls.length) {
      return;
    }
    final url = playUrls[currentLineIndex];
    player.open(Media(url, httpHeaders: playHeaders));
    if (isClosed || revision != _playbackRevision) return;
    _scheduleHuyaStableReset();

    if (site.id != Constant.kKuaishou) {
      Log.d("播放链接\r\n：$url");
    }
  }

  void _resetHuyaRecovery() {
    _huyaStableTimer?.cancel();
    _huyaStableTimer = null;
    _huyaRecoveryRounds = 0;
    _huyaFailedLines.clear();
  }

  String _huyaLineIdentity(String url) {
    final uri = Uri.tryParse(url);
    return uri == null ? url : '${uri.host}${uri.path}';
  }

  /// 虎牙签名到期不代表已建立的 FLV 连接中断，不按预测过期时间换源。
  /// 仅在断流/报错时按当前画质重新取址，优先保持当前 CDN 线路重连。
  Future<bool> _recoverHuyaPlayback(String reason) async {
    if (site.id != Constant.kHuya ||
        isClosed ||
        !_roomReady ||
        detail.value?.isRecord == true) {
      return false;
    }
    if (_huyaRecovering) return true;
    _huyaStableTimer?.cancel();
    _huyaStableTimer = null;
    final roomRevision = _roomRevision;
    _huyaRecovering = true;
    bool isCurrent() =>
        !isClosed &&
        _roomReady &&
        roomRevision == _roomRevision &&
        site.id == Constant.kHuya;
    try {
      while (isCurrent()) {
        final currentLine =
            currentLineIndex >= 0 && currentLineIndex < playUrls.length
                ? playUrls[currentLineIndex]
                : '';
        // 首次故障先重新取当前线路地址（getPlayUrls 每次都会取新 token），不立刻切线路。
        if (mediaErrorRetryCount == 0 &&
            currentQuality >= 0 &&
            currentQuality < qualites.length) {
          mediaErrorRetryCount++;
          Log.d('虎牙重连：$reason，重新取当前线路地址');
          try {
            var playUrl = await site.liveSite.getPlayUrls(
                detail: detail.value!, quality: qualites[currentQuality]);
            if (!isCurrent()) return true;
            if (playUrl.urls.isEmpty) {
              final fresh = await site.liveSite.getRoomDetail(roomId: roomId);
              if (!isCurrent()) return true;
              if (!fresh.status) {
                _markOffline();
                return true;
              }
              detail.value = fresh;
              playUrl = await site.liveSite.getPlayUrls(
                  detail: fresh, quality: qualites[currentQuality]);
              if (!isCurrent()) return true;
            }
            if (playUrl.urls.isNotEmpty) {
              final host = Uri.tryParse(currentLine)?.host;
              final nextIndex = host == null
                  ? -1
                  : playUrl.urls
                      .indexWhere((url) => Uri.tryParse(url)?.host == host);
              playUrls.assignAll(playUrl.urls);
              playHeaders = playUrl.headers;
              currentLineIndex = nextIndex >= 0
                  ? nextIndex
                  : currentLineIndex.clamp(0, playUrls.length - 1);
              currentLineInfo.value = '线路${currentLineIndex + 1}';
              await setPlayer();
              return true;
            }
          } catch (e) {
            Log.logPrint(e);
          }
          if (!isCurrent()) return true;
        }

        if (currentLine.isNotEmpty) {
          _huyaFailedLines.add(_huyaLineIdentity(currentLine));
        }
        var next = -1;
        for (var step = 1; step <= playUrls.length; step++) {
          final index = (currentLineIndex + step) % playUrls.length;
          if (!_huyaFailedLines.contains(_huyaLineIdentity(playUrls[index]))) {
            next = index;
            break;
          }
        }
        if (next >= 0) {
          Log.d('虎牙自动切换到线路${next + 1}');
          changePlayLine(next);
          return true;
        }

        _huyaRecoveryRounds++;
        if (_huyaRecoveryRounds > 2) {
          errorMsg.value = '播放失败';
          SmartDialog.showToast('虎牙播放失败，请稍后刷新');
          return true;
        }
        _huyaFailedLines.clear();
        mediaErrorRetryCount = 0;
        _huyaSwitchingLine = true;
        try {
          getPlayUrl();
        } finally {
          _huyaSwitchingLine = false;
        }
        return true;
      }
      return true;
    } finally {
      _huyaRecovering = false;
    }
  }

  void _scheduleHuyaStableReset() {
    if (site.id != Constant.kHuya || isClosed) return;
    _huyaStableTimer?.cancel();
    final roomRevision = _roomRevision;
    final playbackRevision = _playbackRevision;
    _huyaStableTimer = Timer(const Duration(seconds: 30), () {
      if (isClosed ||
          !_roomReady ||
          roomRevision != _roomRevision ||
          playbackRevision != _playbackRevision) {
        return;
      }
      mediaErrorRetryCount = 0;
      _huyaRecoveryRounds = 0;
      _huyaFailedLines.clear();
    });
  }

  void _markOffline() {
    _resetHuyaRecovery();
    liveStatus.value = false;
    _roomReady = false;
    _stopDanmaku();
  }

  @override
  void mediaEnd() async {
    if (isClosed || !_roomReady) return;
    _huyaStableTimer?.cancel();
    if (await _recoverHuyaPlayback('直播流结束')) return;
    final revision = _playbackRevision;
    final pending = _pendingDouyinWebSwitch;
    if (pending != null) {
      await _restoreDouyinLine(pending, "网页线路连接失败，恢复原线路");
      return;
    }
    final liveSite = site.liveSite;
    if (liveSite is KuaishouSite && await _recoverKuaishouPlayback(liveSite)) {
      return;
    }
    if (mediaErrorRetryCount < 2) {
      Log.d("播放结束，尝试第${mediaErrorRetryCount + 1}次刷新");
      if (mediaErrorRetryCount == 1) {
        //延迟一秒再刷新
        await Future.delayed(const Duration(seconds: 1));
      }
      if (isClosed || revision != _playbackRevision) return;
      mediaErrorRetryCount += 1;
      //刷新一次
      setPlayer();
      return;
    }

    Log.d("播放结束");
    // 遍历线路，如果全部链接都断开就是直播结束了
    if (playUrls.length - 1 == currentLineIndex) {
      _markOffline();
    } else {
      changePlayLine(currentLineIndex + 1);

      //setPlayer();
    }
  }

  int mediaErrorRetryCount = 0;
  @override
  void mediaError(String error) async {
    if (isClosed || !_roomReady) return;
    _huyaStableTimer?.cancel();
    if (await _recoverHuyaPlayback('播放报错：$error')) return;
    final revision = _playbackRevision;
    final pending = _pendingDouyinWebSwitch;
    if (pending != null) {
      await _restoreDouyinLine(pending, "网页线路连接失败，恢复原线路");
      return;
    }
    final liveSite = site.liveSite;
    if (liveSite is KuaishouSite && await _recoverKuaishouPlayback(liveSite)) {
      return;
    }
    if (mediaErrorRetryCount < 2) {
      Log.d("播放失败，尝试第${mediaErrorRetryCount + 1}次刷新");
      if (mediaErrorRetryCount == 1) {
        //延迟一秒再刷新
        await Future.delayed(const Duration(seconds: 1));
      }
      if (isClosed || revision != _playbackRevision) return;
      mediaErrorRetryCount += 1;
      //刷新一次
      setPlayer();
      return;
    }

    if (playUrls.length - 1 == currentLineIndex) {
      errorMsg.value = "播放失败";
      SmartDialog.showToast("播放失败:$error");
    } else {
      //currentLineIndex += 1;
      //setPlayer();
      changePlayLine(currentLineIndex + 1);
    }
  }

  /// 添加历史记录
  void addHistory() {
    if (detail.value == null) {
      return;
    }
    var id = "${site.id}_$roomId";
    var history = DBService.instance.getHistory(id);
    if (history != null) {
      history.updateTime = DateTime.now();
    }
    history ??= History(
      id: id,
      roomId: roomId,
      siteId: site.id,
      userName: detail.value?.userName ?? "",
      face: detail.value?.userAvatar ?? "",
      updateTime: DateTime.now(),
    );

    DBService.instance.addOrUpdateHistory(history);
  }

  /// 关注用户
  void followUser() {
    if (detail.value == null) {
      return;
    }
    var id = "${site.id}_$roomId";
    DBService.instance.addFollow(
      FollowUser(
        id: id,
        roomId: roomId,
        siteId: site.id,
        userName: detail.value?.userName ?? "",
        face: detail.value?.userAvatar ?? "",
        addTime: DateTime.now(),
      ),
    );
    followed.value = true;
    EventBus.instance.emit(Constant.kUpdateFollow, id);
    SmartDialog.showToast("已关注");
  }

  /// 取消关注用户
  void removeFollowUser() async {
    if (detail.value == null) {
      return;
    }
    // if (!await Utils.showAlertDialog("确定要取消关注该用户吗？", title: "取消关注")) {
    //   return;
    // }

    var id = "${site.id}_$roomId";
    DBService.instance.deleteFollow(id);
    followed.value = false;
    EventBus.instance.emit(Constant.kUpdateFollow, id);
    SmartDialog.showToast("已取消关注");
  }

  void resetRoom(Site site, String roomId) {
    if (this.site == site && this.roomId == roomId) {
      return;
    }

    rxSite.value = site;
    rxRoomId.value = roomId;
    loadData(stopPlayer: true);
  }

  void nextChannel() {
    //读取正在直播的频道
    var liveChannels = FollowUserService.instance.livingList;
    if (liveChannels.isEmpty) {
      SmartDialog.showToast("没有正在直播的频道");
      return;
    }
    var index = liveChannels
        .indexWhere((element) => element.id == "${site.id}_$roomId");
    // if (index == -1) {
    //   //当前频道不在列表中

    //   return;
    // }
    index += 1;
    if (index >= liveChannels.length) {
      index = 0;
    }
    var nextChannel = liveChannels[index];

    resetRoom(Sites.allSites[nextChannel.siteId]!, nextChannel.roomId);
  }

  void prevChannel() {
    //读取正在直播的频道
    var liveChannels = FollowUserService.instance.livingList;
    if (liveChannels.isEmpty) {
      SmartDialog.showToast("没有正在直播的频道");
      return;
    }
    var index = liveChannels
        .indexWhere((element) => element.id == "${site.id}_$roomId");
    // if (index == -1) {
    //   //当前频道不在列表中

    //   return;
    // }
    index -= 1;
    if (index < 0) {
      index = liveChannels.length - 1;
    }
    var nextChannel = liveChannels[index];

    resetRoom(Sites.allSites[nextChannel.siteId]!, nextChannel.roomId);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);

    if (state == AppLifecycleState.paused) {
      Log.d("进入后台");
      isBackground = true;
      _clockTimer?.cancel();
      _stopDanmaku();
      danmakuController?.pause();
    } else if (state == AppLifecycleState.resumed) {
      Log.d("返回前台");
      isBackground = false;
      initTimer();
      danmakuController?.resume();
      initDanmau();
    }
  }

  @override
  void onClose() {
    _resetHuyaRecovery();
    WidgetsBinding.instance.removeObserver(this);
    _clockTimer?.cancel();
    doubleClickTimer?.cancel();
    if (pageLoadding.value) SmartDialog.dismiss(status: SmartStatus.loading);
    _douyinVideoParamsSubscription?.cancel();
    _douyinPlayingSubscription?.cancel();
    _douyinBufferingSubscription?.cancel();
    _douyinResolutionTimer?.cancel();
    _clearPendingDouyinWebSwitch();
    _shieldWorker.dispose();
    _roomReady = false;
    _stopDanmaku();
    danmakuController = null;
    super.onClose();
  }
}

class _DouyinPendingWebSwitch {
  final int originalIndex;
  final String originalUrl;
  int revision = -1;
  bool receivedVideoParams = false;

  _DouyinPendingWebSwitch({
    required this.originalIndex,
    required this.originalUrl,
  });
}
