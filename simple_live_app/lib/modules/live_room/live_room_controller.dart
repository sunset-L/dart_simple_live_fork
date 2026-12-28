import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:share_plus/share_plus.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/event_bus.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/modules/live_room/live_room_error.dart';
import 'package:simple_live_app/modules/live_room/player/player_controller.dart';
import 'package:simple_live_app/services/native_player_bridge.dart';
import 'package:simple_live_app/services/manual_live_status_cache.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_app/routes/route_path.dart';
import 'package:simple_live_app/services/danmaku_shielder.dart';
import 'package:simple_live_app/services/douyu_account_service.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/services/floating_session.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

class LiveRoomController extends PlayerController with WidgetsBindingObserver {
  final Site pSite;
  final String pRoomId;
  late LiveDanmaku liveDanmaku;
  LiveRoomController({
    required this.pSite,
    required this.pRoomId,
    String initialAvatar = '',
  }) {
    rxSite = pSite.obs;
    rxRoomId = pRoomId.obs;
    _entryAvatar = _resolveEntryAvatar(initialAvatar);
    liveDanmaku = site.liveSite.getDanmaku();
    // 抖音应该默认是竖屏的
    if (site.id == "douyin") {
      isVertical.value = true;
    }
  }

  late Rx<Site> rxSite;
  Site get site => rxSite.value;
  late Rx<String> rxRoomId;
  String get roomId => rxRoomId.value;

  // 原生页推入期间会合并更新，首次打开就带上同一平台、同一房间的已知头像。
  String? _entryAvatar;
  String? _resolveEntryAvatar(String? selected) {
    final id = '${site.id}_$roomId';
    return Utils.usableImageUrl(selected) ??
        Utils.usableImageUrl(DBService.instance.getHistory(id)?.face) ??
        FollowService.instance.knownAvatar(id);
  }

  // 只缓存刚刚移交小窗的同一房间资料；接回画面不等网络详情。
  static MapEntry<String, LiveRoomDetail>? _floatingDetail;
  Rx<LiveRoomDetail?> detail = Rx<LiveRoomDetail?>(null);
  String get displayUserName {
    final name = detail.value?.userName ?? '';
    return name.isNotEmpty ? name : '${site.name} · $roomId';
  }

  var online = 0.obs;

  /// 本次进房或切房加载的热度，不跟随弹幕推送或播放地址续期更新。
  final roomPopularity = 0.obs;
  var followed = false.obs;
  var liveStatus = false.obs;

  /// 直播间信息是否已经拿到（detail 是否已返回）
  ///
  /// 用来把「还没查到」和「查到了但没开播」区分开。
  /// 只用 [liveStatus] 一个布尔量时，它的初值 false 会被当成「未开播」，
  /// 于是进入页面的瞬间就先闪一下黑底 +「未开播」再变成画面，观感很差。
  var detailLoaded = false.obs;

  /// 列表页带过来的封面地址
  ///
  /// 已不再用于播放器底层垫图（改为黑屏 + loading，见 live_room_page），
  /// 但详情页刷新后会用它覆盖列表页可能过期的封面，留给其它 UI 使用。
  var coverUrl = "".obs;

  // 同一房间内保留 SC，原生页只在新增留言时接收新快照。
  final superChats = <LiveSuperChatMessage>[].obs;
  final _superChatKeys = <(int, int, String, String)>{};
  List<Map<String, Object>> _nativeSuperChats = const [];

  /// 已显示的记录由原生列表保管，全屏期间只保留最近 200 条未同步的消息引用。
  static const _chatLimit = 200;
  final messages = ListQueue<LiveMessage>(_chatLimit);

  /// 清晰度数据
  RxList<LivePlayQuality> qualites = RxList<LivePlayQuality>();

  /// 当前清晰度
  final _currentQuality = (-1).obs;
  int get currentQuality => _currentQuality.value;
  set currentQuality(int value) => _currentQuality.value = value;
  LivePlayQuality? _requestedQuality;
  _PlaybackLineSelection? _lineSelection;
  var currentQualityInfo = "".obs;

  /// 线路数据
  RxList<String> playUrls = RxList<String>();

  int? _douyinWebLineStart;
  bool _douyinWebLinesRequested = false;
  Future<void>? _douyinWebLinesRequest;

  bool _isDouyinWebLine(int index) =>
      site.id == Constant.kDouyin &&
      _douyinWebLineStart != null &&
      index >= _douyinWebLineStart! &&
      index < playUrls.length;

  String _lineLabel(int index) {
    if (_isDouyinWebLine(index)) {
      return '网页线路 ${index - _douyinWebLineStart! + 1}';
    }
    return site.id == Constant.kDouyin
        ? '默认线路 ${index + 1}'
        : '线路 ${index + 1}';
  }

  Map<String, String>? playHeaders;

  /// 当前选择或正在连接的线路，供线路面板立即显示选中状态。
  final _currentLineIndex = (-1).obs;
  int get currentLineIndex => _currentLineIndex.value;
  set currentLineIndex(int value) => _currentLineIndex.value = value;

  /// 原生播放器确认已起播的线路，仅用于播放确认和恢复逻辑。
  final playingLineIndex = (-1).obs;
  final lineConnecting = false.obs;
  var currentLineInfo = "".obs;

  /// 退出倒计时
  var countdown = 60.obs;

  Timer? autoExitTimer;
  DateTime? _autoExitDeadline;
  Duration? _autoExitRemainingBeforeFloating;

  /// 设置的自动关闭时间（分钟）
  var autoExitMinutes = 60.obs;

  ///是否延迟自动关闭
  var delayAutoExit = false.obs;

  /// 是否启用自动关闭
  var autoExitEnable = false.obs;

  /// 是否处于后台
  var isBackground = false;
  bool _backgroundPlaybackSuspended = false;
  bool _backgroundPlaybackExplicitlyStopped = false;
  bool _backgroundAudioEnabled = false;
  Future<void>? _backgroundDanmakuStop;
  Timer? _backgroundLiveStatusTimer;
  LiveRequestScope? _backgroundLiveStatusScope;
  Future<void>? _backgroundLiveStatusRequest;
  final _backgroundLiveStatusCooldown = Stopwatch();
  int _backgroundLiveStatusRevision = 0;
  LiveRequestScope _playbackRequests = LiveRequestScope();

  @override
  bool get canSyncNativePage => !isBackground;

  /// 直播间加载失败
  var loadError = false.obs;
  Object? error;

  /// 分类后的错误信息，供播放器内的状态提示展示
  ///
  /// 页面不再直接显示 `error.toString()`：那既解释不了原因，
  /// 也提示不了下一步动作（见 live_room_error.dart 的说明）。
  LiveRoomErrorInfo get errorInfo =>
      describeLiveRoomError(error, siteName: site.name);

  String get _nativeStatusKind {
    if (loadError.value) {
      return errorInfo.kind == LiveRoomErrorKind.notLive ? 'offline' : 'error';
    }
    if (detailLoaded.value && !liveStatus.value) return 'offline';
    if (errorMsg.value.isNotEmpty) return 'error';
    return '';
  }

  // 开播时长状态变量
  var liveDuration = "".obs;
  Timer? _liveDurationTimer;

  Worker? _nativeRoomWorker;
  Worker? _nativeFollowWorker;
  final _historyLiveStatus = ManualLiveStatusCache();
  bool _nativeFollowRefreshing = false;
  bool _nativeHistoryRefreshing = false;
  // 即使开始/结束状态被合并、列表内容相同，也必须通知原生控件结束刷新。
  int _nativeRoomRefreshRevision = 0;

  @override
  Future<Map<String, dynamic>> resolveCastSources(
      Map<String, dynamic> arguments) async {
    final fallback = await super.resolveCastSources(arguments);
    if (fallback.containsKey('error')) return fallback;
    final generation = _playbackGeneration;
    final revision = _sourceRevision;
    final expectedRoomKey = '${site.id}_$roomId';
    final expectedUrl = arguments['url'] as String;
    final selectedQualityIndex = currentQuality;
    final selectedQuality =
        selectedQualityIndex >= 0 && selectedQualityIndex < qualites.length
            ? qualites[selectedQualityIndex]
            : null;
    final roomDetail = detail.value;
    final liveSite = site.liveSite;
    int? douyuAccountEpoch;
    bool isCurrent() =>
        _isPlaybackCurrent(generation) &&
        !_disposed &&
        !isPlayerHandedOver &&
        revision == _sourceRevision &&
        expectedRoomKey == '${site.id}_$roomId' &&
        arguments['roomKey'] == expectedRoomKey &&
        selectedQualityIndex == currentQuality &&
        (selectedQuality == null ||
            (selectedQualityIndex < qualites.length &&
                identical(qualites[selectedQualityIndex], selectedQuality))) &&
        (douyuAccountEpoch == null ||
            douyuAccountEpoch == DouyuAccountService.instance.accountEpoch);
    const changed = {'error': '直播间、画质或线路已变化，请重新打开投屏'};
    final scope = LiveRequestScope();
    final parentCancellation = LiveRequestScope.currentCancelToken;
    if (parentCancellation?.isCancelled == true) {
      scope.cancel();
    } else if (parentCancellation != null) {
      unawaited(parentCancellation.whenCancel.then((_) => scope.cancel()));
    }
    try {
      // 整个 Dart 解析阶段限时，避免串行 CDN 请求超过原生的 25 秒等待。
      return await scope.run(() async {
        if (!isCurrent() ||
            await nativePlayer.getCurrentUrl() != expectedUrl ||
            !isCurrent()) {
          return changed;
        }
        Map<String, dynamic> result = fallback;
        if (liveSite is BiliBiliSite ||
            liveSite is DouyuSite ||
            _huyaUrlExpired(expectedUrl)) {
          if (selectedQuality == null || roomDetail == null) {
            return {'error': '当前画质尚未确认，请等待播放后重试投屏'};
          }
          if (liveSite is HuyaSite) {
            // 电视需要新建连接，单独取同画质、同线路的地址，不打断手机播放。
            final sources = await liveSite.getPlayUrls(
                detail: roomDetail, quality: selectedQuality);
            if (!isCurrent()) return changed;
            final line =
                _PlaybackLineSelection.fromUrl(currentLineIndex, expectedUrl);
            final url = sources.urls.firstWhere(line.matches, orElse: () => '');
            if (url.isEmpty || _huyaUrlExpired(url)) {
              return {'error': '当前虎牙线路暂不可用，请更换线路后重试投屏'};
            }
            result = {
              ...fallback,
              'urls': [_effectivePlayUrl(url)],
            };
          } else if (liveSite is BiliBiliSite) {
            final sources = await liveSite.getCastPlayUrlsByRoomId(
              roomId: roomDetail.roomId,
              quality: selectedQuality,
            );
            result = {
              'urls': sources.urls,
              'requireHls': true,
              'platform': 'bilibili',
            };
          } else if (liveSite is DouyuSite) {
            final originalStream = arguments['originalStream'] == true;
            // 最高档沿用官方列表首项，rate=0 在部分房间仅为 1080P。
            final castQuality =
                originalStream ? qualites.first : selectedQuality;
            final account = DouyuAccountService.instance;
            if (originalStream) {
              douyuAccountEpoch = account.accountEpoch;
            }
            final sources = originalStream
                ? await account.getProjectionPlayUrls(
                    roomId: roomDetail.roomId,
                    quality: castQuality,
                  )
                : await (DouyuSite()..dyAuth = liveSite.dyAuth)
                    .getHlsPlayUrlsByRoomId(
                    roomId: roomDetail.roomId,
                  );
            if (originalStream && douyuAccountEpoch != account.accountEpoch) {
              return {'error': '斗鱼账号授权已变化，请重新投屏'};
            }
            result = {
              'urls': sources.urls,
              'requireHls': !originalStream,
              'platform': 'douyu',
            };
          }
        }
        if (!isCurrent() ||
            await nativePlayer.getCurrentUrl() != expectedUrl ||
            !isCurrent()) {
          return changed;
        }
        return result;
      }).timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return {'error': '获取投屏地址超时，请检查网络后重试'};
    } on CoreError catch (error) {
      if (!isCurrent()) return changed;
      // 只返回明确的业务提示，不把网络异常中的签名地址或请求头带回界面。
      final message = error.message;
      return {
        'error': (message.contains('投屏') || message.contains('授权')) &&
                !message.contains('://') &&
                !message.contains('\n')
            ? message
            : '${site.name}投屏取流失败，请检查网络、当前画质或授权后重试',
      };
    } catch (_) {
      return isCurrent() ? {'error': '获取投屏地址失败，请稍后重试'} : changed;
    } finally {
      scope.cancel();
    }
  }

  @override
  Map<String, dynamic> get nativePageData => {
        ...super.nativePageData,
        'title': detail.value?.title ?? '直播间',
        'roomKey': '${site.id}_$roomId',
        'dark': Get.isDarkMode,
        'backgroundColor': Get.theme.scaffoldBackgroundColor.toARGB32(),
        'cardColor': Get.theme.cardColor.toARGB32(),
        'sheetColor': (Get.theme.bottomSheetTheme.backgroundColor ??
                Get.theme.colorScheme.surfaceContainerLow)
            .toARGB32(),
        'foregroundColor':
            (Get.theme.textTheme.bodyLarge?.color ?? Colors.black).toARGB32(),
        'primaryColor': Get.theme.colorScheme.primary.toARGB32(),
        'tabInactiveColor': Get.theme.colorScheme.onSurfaceVariant.toARGB32(),
        'tabDividerColor': Get.theme.colorScheme.outlineVariant.toARGB32(),
        'dialogColor': Get.theme.colorScheme.surfaceContainerHigh.toARGB32(),
        'inputColor': Get.theme.colorScheme.surfaceContainerHighest.toARGB32(),
        'primaryContainerColor':
            Get.theme.colorScheme.primaryContainer.toARGB32(),
        'onPrimaryContainerColor':
            Get.theme.colorScheme.onPrimaryContainer.toARGB32(),
        'errorColor': Get.theme.colorScheme.error.toARGB32(),
        'siteId': site.id,
        'roomId': roomId,
        'siteLogo': site.logo,
        'roomListLocked': LocalStorageService.instance
            .getValue(LocalStorageService.kPlayerRoomListLocked, true),
        'accent': AppSettingsController.instance.styleColor.value,
        'userName': displayUserName,
        'avatar': Utils.usableImageUrl(detail.value?.userAvatar) ??
            _entryAvatar ??
            (detailLoaded.value || loadError.value ? '' : null),
        'siteName': site.name,
        'hasSC': site.id == Constant.kBiliBili,
        'popularity': Utils.onlineToString(roomPopularity.value),
        'followed': followed.value,
        'aspectRatio': videoAspectRatio.value,
        'chatSize': AppSettingsController.instance.chatTextSize.value,
        'chatGap': AppSettingsController.instance.chatTextGap.value,
        'chatBubble': AppSettingsController.instance.chatBubbleStyle.value,
        'durationText': liveDuration.value,
        'autoExitEnabled': autoExitEnable.value,
        'autoExitCountdown': countdown.value,
        'follows': _nativeFollows,
        'history': _nativeHistory,
        'followRefreshing': _nativeFollowRefreshing,
        'historyRefreshing': _nativeHistoryRefreshing,
        'roomRefreshRevision': _nativeRoomRefreshRevision,
        'qualities': qualites.map((e) => e.quality).toList(),
        'qualityIndex': currentQuality,
        'playbackSuspended': _backgroundPlaybackSuspended,
        'preparingPlayback': !_backgroundPlaybackSuspended &&
            !loadError.value &&
            !_recoveryStopped &&
            ((!detailLoaded.value &&
                    !_shouldAdoptStream &&
                    !_checkingFloatingReturn) ||
                (liveStatus.value && lineConnecting.value)),
        'lineCount':
            currentLineIndex >= 0 ? effectiveLineCount : playUrls.length,
        'lineIndex': currentLineIndex,
        'lineLabels': List.generate(effectiveLineCount, _lineLabel),
        'floatingEnabled': floatingEnabled,
        'superChatEnabled':
            AppSettingsController.instance.playershowSuperChat.value,
        'superChats': _nativeSuperChats,
        'statusKind': _nativeStatusKind,
        'status': loadError.value
            ? errorInfo.title
            : errorMsg.value.isNotEmpty
                ? errorMsg.value
                : !detailLoaded.value
                    ? '正在加载直播间…'
                    : !liveStatus.value
                        ? '主播暂未开播'
                        : '',
      };

  List<Map<String, dynamic>> _nativeFollows = [];
  List<Map<String, dynamic>> _nativeHistory = [];
  Timer? _nativeMessageTimer;

  Map<String, dynamic> _nativeMessage(LiveMessage message) => {
        'siteId': site.id,
        'userName': message.userName,
        'message': message.message,
      };

  void _queueNativeMessage(LiveMessage message, {required bool fullscreen}) {
    if (messages.length >= _chatLimit) messages.removeFirst();
    messages.add(message);
    if (fullscreen) return;
    _nativeMessageTimer ??=
        Timer(const Duration(milliseconds: 50), _flushNativeMessages);
  }

  void _cancelChatTimer() {
    _nativeMessageTimer?.cancel();
    _nativeMessageTimer = null;
  }

  void _flushNativeMessages() {
    _cancelChatTimer();
    if (_disposed ||
        isBackground ||
        fullScreenState.value ||
        messages.isEmpty) {
      return;
    }
    final batch = messages.map(_nativeMessage).toList(growable: false);
    messages.clear();
    unawaited(nativePlayer.addPlayerMessages(batch).catchError((e) {
      Log.logPrint(e);
    }));
  }

  @override
  void onFullScreenChanged(bool fullscreen) {
    if (fullscreen) {
      _cancelChatTimer();
    } else {
      // 只追加未发送的消息，保留用户正在阅读的旧消息和滚动位置。
      _flushNativeMessages();
    }
  }

  Future<void> _reloadNativeRooms({
    bool refresh = false,
    bool refreshHistory = false,
  }) async {
    if (refresh) await FollowService.instance.loadData(waitForStatus: true);
    if (_disposed) return;
    _nativeFollows = FollowService.instance.liveList
        .map((item) => {
              'siteId': item.siteId,
              'roomId': item.roomId,
              'userName': item.userName,
              'avatar': FollowService.instance.knownAvatar(item.id) ??
                  DBService.instance.getHistory(item.id)?.face ??
                  '',
              'liveStartTime': item.liveStartTime,
              'siteName': Sites.allSites[item.siteId]?.name ?? item.siteId,
              'siteLogo': Sites.allSites[item.siteId]?.logo ?? '',
              'status': item.liveStatus.value == 2
                  ? '直播中'
                  : item.liveStatus.value == 1
                      ? '未开播'
                      : '未知',
            })
        .toList();
    // 历史仅在打开弹窗或主动刷新时读取，切房和关注变化不重排当前列表。
    if (refreshHistory) {
      final history = <Map<String, dynamic>>[];
      for (final item in DBService.instance.getHistores().take(20)) {
        final cached = _historyLiveStatus[item.id];
        final status = cached == null ? null : await cached;
        history.add({
          'siteId': item.siteId,
          'roomId': item.roomId,
          'userName': item.userName,
          'avatar': Utils.usableImageUrl(item.face) ??
              FollowService.instance.knownAvatar(item.id) ??
              '',
          'siteName': Sites.allSites[item.siteId]?.name ?? item.siteId,
          'siteLogo': Sites.allSites[item.siteId]?.logo ?? '',
          'status': status == null
              ? null
              : status
                  ? '直播中'
                  : '未开播',
        });
      }
      if (_disposed) return;
      _nativeHistory = history;
    }
    syncNativePage();
  }

  Future<void> _refreshNativeFollow() async {
    if (_disposed || _nativeFollowRefreshing) return;
    _nativeFollowRefreshing = true;
    syncNativePage();
    try {
      await _reloadNativeRooms(refresh: true);
    } catch (e) {
      Log.logPrint(e);
      if (!_disposed) _showToast('关注列表刷新失败');
    } finally {
      _nativeFollowRefreshing = false;
      _nativeRoomRefreshRevision++;
      if (!_disposed) syncNativePage();
    }
  }

  Future<void> _refreshNativeHistory() async {
    if (_disposed || _backgroundPlaybackSuspended || _nativeHistoryRefreshing) {
      return;
    }
    final generation = _playbackGeneration;
    _nativeHistoryRefreshing = true;
    syncNativePage();
    try {
      final queries = <String, Future<bool> Function()>{};
      for (final item in DBService.instance.getHistores().take(20)) {
        final source = Sites.allSites[item.siteId];
        if (source != null) {
          queries[item.id] = () async {
            // 后台/切房后不再启动尚未开始的状态请求。
            if (!_isPlaybackCurrent(generation)) throw StateError('刷新已取消');
            return source.liveSite.getLiveStatus(roomId: item.roomId);
          };
        }
      }
      await _historyLiveStatus.refresh(queries);
      // 刷新期间已经切房时，保留当前弹窗顺序，不让旧任务再重排历史。
      if (_isPlaybackCurrent(generation)) {
        await _reloadNativeRooms(refreshHistory: true);
      }
    } catch (e) {
      Log.logPrint(e);
      if (!_disposed) _showToast('历史直播状态刷新失败');
    } finally {
      _nativeHistoryRefreshing = false;
      _nativeRoomRefreshRevision++;
      if (!_disposed) syncNativePage();
    }
  }

  @override
  void onNativePageOpenFailed(Object error) {
    if (_disposed || _closingLiveRoom) return;
    _backgroundPlaybackSuspended = true;
    _invalidatePlaybackGeneration();
    _cancelUrlRefresh();
    stopHealthCheck();
    liveDanmaku.stop();
    unawaited(nativePlayer.stop().catchError((e) {
      Log.logPrint(e);
    }));
    _showToast('播放页初始化失败，请重新进入');
    Get.back();
  }

  @override
  void onNativePageAction(String action, dynamic value) {
    if (_disposed) return;
    if (action == 'floatingOnLeave') {
      if (_closingLiveRoom ||
          isPlayerHandedOver ||
          value is! Map ||
          value['siteId'] != site.id ||
          value['roomId'] != roomId) {
        return;
      }
      // 强制小窗只移交播放，保留当前路由和原生页，回前台时原地接回。
      isBackground = true;
      _invalidatePlaybackGeneration();
      _resetPlaybackRecovery();
      _cancelUrlRefresh();
      disposeStream();
      autoExitTimer?.cancel();
      if (_autoExitDeadline != null) {
        final remaining = _autoExitDeadline!.difference(DateTime.now());
        _autoExitRemainingBeforeFloating =
            remaining.isNegative ? Duration.zero : remaining;
        _autoExitDeadline = null;
      }
      _pausePageUpdates();
      _handOverToFloating();
      return;
    }
    if (action == 'background') {
      // 强制小窗未能显示时，原生可能已接管为后台听播。
      if (value == true) _backgroundAudioEnabled = true;
      _suspendBackgroundPlayback();
      return;
    }
    if (action == 'foreground') {
      _resumeBackgroundPlayback();
      return;
    }
    // 旋转会取消当前手势，仍需接收最终浮点音量，不能被转屏锁挡掉。
    if (action == 'volume') {
      super.onNativePageAction(action, value);
      return;
    }
    if (fullScreenTransitioning.value) return;
    final settings = AppSettingsController.instance;
    switch (action) {
      case 'roomListLocked':
        if (value is bool) {
          LocalStorageService.instance
              .setValue(LocalStorageService.kPlayerRoomListLocked, value);
        }
        return;
      case 'back':
        unawaited(handleBackPressed());
        return;
      case 'quality':
        if (value is num) changePlayQuality(value.toInt());
        return;
      case 'line':
        if (value is num) changePlayLine(value.toInt());
        return;
      case 'refresh':
        refreshRoom();
        return;
      case 'follow':
        followUser();
        return;
      case 'unfollow':
        removeFollowUser();
        return;
      case 'share':
      case 'copyRoom':
        unawaited(share());
        return;
      case 'backgroundAudio':
        unawaited(_startBackgroundAudio());
        return;
      case 'playbackInfo':
        unawaited(showDebugInfo());
        return;
      case 'copyMessage':
        if (value is String) Utils.copyToClipboard(value);
        return;
      case 'copyError':
        copyErrorDetail();
        return;
      case 'copyStream':
        copyPlayUrl();
        return;
      case 'openApp':
        openNaviteAPP();
        return;
      case 'reloadHistory':
        unawaited(_refreshNativeHistory());
        return;
      case 'reloadFollow':
        unawaited(_refreshNativeFollow());
        return;
      case 'rooms':
        final side = value is Map &&
                (value['side'] == 'left' || value['side'] == 'right')
            ? value['side'] as String
            : null;
        unawaited(_reloadNativeRooms(refreshHistory: true).then((_) =>
            nativePlayer.showPlayerDialog(
                'rooms', side == null ? <String, dynamic>{} : {'side': side})));
        return;
      case 'openRoom':
        if (value is Map) {
          final selectedSite = Sites.allSites[value['siteId']];
          final selectedRoom = value['roomId'];
          if (selectedSite != null && selectedRoom is String) {
            resetRoom(selectedSite, selectedRoom,
                avatar: value['avatar'] as String?);
          }
        }
        return;
      case 'floating':
        unawaited(() async {
          if (await enterFloatingWindow() && !_disposed) Get.back();
        }());
        return;
      case 'shieldSettings':
        unawaited(showDanmuShield());
        return;
      case 'addShield':
        if (value is String && value.isNotEmpty) {
          settings.addShieldList(value);
        }
        return;
      case 'autoExitChanged':
        if (value is Map) {
          final minutes =
              ((value['minutes'] as num?)?.toInt() ?? 60).clamp(1, 1439);
          final durationChanged = autoExitMinutes.value != minutes;
          autoExitEnable.value = value['enabled'] == true;
          autoExitMinutes.value = minutes;
          // 选择器确认即保存房间时长（含同值确认），开关不会覆盖记忆值。
          if (durationChanged || value['durationSelected'] == true) {
            AppSettingsController.instance.setRoomAutoExitDuration(minutes);
          }
          setAutoExit();
          syncNativePage();
        }
        return;
      case 'autoExitSettings':
        unawaited(showAutoExitSheet());
        return;
      case 'chatSize':
        if (value is num) settings.setChatTextSize(value.toDouble());
        break;
      case 'chatGap':
        if (value is num) settings.setChatTextGap(value.toDouble());
        break;
      case 'chatBubble':
        if (value is bool) settings.setChatBubbleStyle(value);
        break;
      case 'showSC':
        if (value is bool) settings.setPlayerShowSuperChat(value);
        break;
      default:
        super.onNativePageAction(action, value);
        return;
    }
    syncNativePage();
  }

  @override
  void onInit() {
    WidgetsBinding.instance.addObserver(this);
    FloatingSession.instance.onRestoreRoomPage = _restoreRoomFromFloating;
    final cached = _floatingDetail;
    if (cached?.key == '${site.id}_$roomId' &&
        FloatingSession.instance.isSameRoom(site, roomId)) {
      detail.value = cached!.value;
      detailLoaded.value = true;
      liveStatus.value = cached.value.status || cached.value.isRecord;
      roomPopularity.value = cached.value.online;
    }
    _nativeFollowWorker = ever(FollowService.instance.liveList,
        (_) => unawaited(_reloadNativeRooms()));
    if (FollowService.instance.followList.isEmpty) {
      FollowService.instance.loadData();
    }
    _nativeRoomWorker = everAll([
      detail,
      qualites,
      _currentQuality,
      playUrls,
      _currentLineIndex,
      playingLineIndex,
      loadError,
      detailLoaded,
      liveStatus,
      lineConnecting,
      errorMsg,
      superChats,
      roomPopularity,
      followed,
      liveDuration,
      autoExitEnable,
      countdown,
      videoAspectRatio,
      AppSettingsController.instance.chatTextSize,
      AppSettingsController.instance.chatTextGap,
      AppSettingsController.instance.chatBubbleStyle,
      AppSettingsController.instance.floatingWindowEnable,
    ], (_) => syncNativePage());
    unawaited(_reloadNativeRooms());
    initAutoExit();
    showDanmakuState.value = AppSettingsController.instance.danmuEnable.value;
    followed.value = DBService.instance.getFollowExist("${site.id}_$roomId");

    // 从悬浮小窗点回来：原生播放器里那条流还在跑，直接接管画面，
    // 不重新取流、不重置播放器，避免黑一下再重新加载。
    _restoreFromFloating();

    super.onInit();
  }

  /// 是否要在页面加载完成后直接接管原生播放器里已经在跑的那条流
  ///
  /// 两种情况都成立：
  /// 1. 点小窗返回（restoredFromFloating）；
  /// 2. 小窗正在播 A 主播，用户又点了 A 主播进播放页。
  ///    此时原生播放器里那条流是好的，没理由重新取流再 loading 一次。
  ///
  /// 一旦在 [loadData] 中消费掉就立即置 false，
  /// 避免后续 refreshRoom 等操作误走接管分支。
  bool _shouldAdoptStream = false;

  // 引擎重建后房间资料尚未恢复。先确认同房间小窗的流，实际缓冲仍由原生播放器显示。
  bool get _checkingFloatingReturn =>
      FloatingSession.instance.restoredFromFloating &&
      FloatingSession.instance.isSameRoom(site, roomId);

  /// 页面未销毁时，也必须按小窗当前的主播接管，不能只恢复旧页面画面。
  Future<bool> _restoreRoomFromFloating(
      Site targetSite, String targetRoomId) async {
    if (_disposed || _closingLiveRoom) return false;
    final resumePage = isBackground && isPlayerHandedOver;
    isBackground = false;
    _backgroundPlaybackSuspended = false;
    _backgroundPlaybackExplicitlyStopped = false;
    _backgroundAudioEnabled = false;
    isFloating.value = false;
    isPlayerHandedOver = false;
    if (resumePage) {
      final remaining = _autoExitRemainingBeforeFloating;
      if (remaining != null) {
        _autoExitDeadline = DateTime.now().add(remaining);
        _autoExitRemainingBeforeFloating = null;
      }
      initStream();
      _resumeAutoExitCountdown();
    }
    // 页面仍存活时，旧小窗续流回调也可能正在等待网络结果。
    // 先换代并清掉恢复任务，再判断能否接管，旧结果不能写回新页面。
    final generation = _invalidatePlaybackGeneration();
    _shouldAdoptStream = false;
    _resetPlaybackRecovery();
    _cancelUrlRefresh();
    stopHealthCheck();
    final session = FloatingSession.instance;
    if (site.id != targetSite.id ||
        roomId != targetRoomId ||
        session.urlFetchedAt != _urlFetchedAt) {
      resetRoom(targetSite, targetRoomId, fromFloating: true);
      return true;
    }
    final active = await nativePlayer.hasActiveStream(requireReady: true);
    if (!_isPlaybackCurrent(generation) ||
        !session.isSameRoom(targetSite, targetRoomId)) {
      return true;
    }
    if (!active) {
      resetRoom(targetSite, targetRoomId, fromFloating: true);
      return true;
    }
    // FloatingSession 已在通知页面前交还视频输出。
    session.restoredFromFloating = false;
    buffering.value = false;
    resetHealthCheck();
    startHealthCheck();
    _scheduleUrlRefresh();
    if (resumePage) {
      _resumePageUpdates();
      syncNativePage();
    } else {
      unawaited(_restorePlaybackWakelock());
    }
    return true;
  }

  void _restoreFromFloating() async {
    final generation = _playbackGeneration;
    bool isCurrent() => _isPlaybackCurrent(generation);
    _shouldAdoptStream = false;
    // 冷启动时先从原生补齐房间；点击返回已关闭窗口时则沿用会话快照。
    await FloatingSession.instance.syncFromNative();
    if (!isCurrent()) return;

    final session = FloatingSession.instance;
    final playbackRoom = await nativePlayer.getPlaybackRoom();
    if (!isCurrent()) return;
    final sameRoom = (session.hasSession && session.isSameRoom(site, roomId)) ||
        (playbackRoom?['siteId'] == site.id &&
            playbackRoom?['roomId'] == roomId);
    // BUFFERING 只代表播放器尝试过加载，不保证旧流仍可播放。
    // 加载中返回必须重新取流，不能跳过加载后继续守着失效地址。
    if (sameRoom) {
      final active = await nativePlayer.hasActiveStream(requireReady: true);
      if (!isCurrent()) return;
      _shouldAdoptStream = active;
    }
    session.restoredFromFloating = false;

    // 接管结果不是响应式字段。失效时及时恢复加载提示，正常播放时无需等房间资料返回。
    syncNativePage();
    if (_shouldAdoptStream) {
      isFloating.value = false;
      isPlayerHandedOver = false;
      // 先恢复小窗记录的选中线路，不等待房间资料、画质或起播事件。
      if (session.isSameRoom(site, roomId) && playUrls.isEmpty) {
        adaptedLineCount = session.lineCount;
        currentLineIndex =
            session.lineIndex >= 0 && session.lineIndex < effectiveLineCount
                ? session.lineIndex
                : -1;
      }
      await session.detachKeepAlive();
      if (!isCurrent()) return;
      // 关闭窗口不等待首帧，播放器和网络流保持存活。
      await nativePlayer.exitFloating(handoverToPage: true);
      if (!isCurrent()) return;
      loadData();
      return;
    }

    // 不可接管时先解除小窗输出，再停止旧源并正常读取直播资料。
    await session.closeIfPlaying(site: site, roomId: roomId);
    if (!isCurrent()) return;
    isFloating.value = false;
    isPlayerHandedOver = false;
    await _resetPlayerForFreshEntry();
    if (!isCurrent()) return;
    loadData();
  }

  /// 普通进房停止旧流，原生 PlayerView 清掉旧房间画面。
  Future<void> _resetPlayerForFreshEntry() async {
    try {
      await nativePlayer.stop();
    } catch (e) {
      Log.logPrint(e);
    }
  }

  /// 初始化自动关闭倒计时
  void initAutoExit() {
    if (AppSettingsController.instance.autoExitEnable.value) {
      autoExitEnable.value = true;
      autoExitMinutes.value =
          AppSettingsController.instance.autoExitDuration.value;
      setAutoExit();
    } else {
      autoExitMinutes.value =
          AppSettingsController.instance.roomAutoExitDuration.value;
    }
  }

  void setAutoExit() {
    autoExitTimer?.cancel();
    autoExitTimer = null;
    _autoExitRemainingBeforeFloating = null;
    if (!autoExitEnable.value) {
      _autoExitDeadline = null;
      countdown.value = 0;
      return;
    }
    _autoExitDeadline =
        DateTime.now().add(Duration(minutes: autoExitMinutes.value));
    _resumeAutoExitCountdown();
  }

  void _resumeAutoExitCountdown() {
    autoExitTimer?.cancel();
    if (!autoExitEnable.value ||
        _autoExitDeadline == null ||
        _backgroundPlaybackSuspended) {
      return;
    }
    if (isBackground) {
      // 后台只保留一次到点唤醒，不逐秒刷新不可见倒计时。
      final delay = _autoExitDeadline!.difference(DateTime.now());
      autoExitTimer = Timer(delay.isNegative ? Duration.zero : delay, () {
        if (_disposed ||
            !autoExitEnable.value ||
            isFloating.value ||
            FloatingSession.instance.isFloating.value ||
            isPlayerHandedOver) {
          return;
        }
        _autoExitDeadline = null;
        if (isBackground || _backgroundAudioEnabled) {
          _stopBackgroundPlaybackStream(explicitStop: true);
        } else {
          unawaited(showAutoExitPrompt());
        }
      });
      return;
    }
    void tick() {
      final remaining =
          _autoExitDeadline!.difference(DateTime.now()).inMilliseconds;
      countdown.value = remaining > 0 ? (remaining / 1000).ceil() : 0;
      if (countdown.value <= 0) {
        autoExitTimer?.cancel();
        _autoExitDeadline = null;
        unawaited(showAutoExitPrompt());
      }
    }

    tick();
    if (_autoExitDeadline != null) {
      autoExitTimer = Timer.periodic(const Duration(seconds: 1), (_) => tick());
    }
  }

  bool _autoExitPromptShowing = false;
  bool _closingLiveRoom = false;

  Future<void> showAutoExitPrompt() async {
    if (_disposed ||
        _closingLiveRoom ||
        _autoExitPromptShowing ||
        isFloating.value ||
        FloatingSession.instance.isFloating.value ||
        isPlayerHandedOver) {
      return;
    }
    if (isBackground || _backgroundAudioEnabled) {
      // 后台没有用户可以确认倒计时弹窗；到点直接停播，不创建隐藏的界面。
      _stopBackgroundPlaybackStream(explicitStop: true);
      return;
    }
    _autoExitPromptShowing = true;
    dynamic action;
    try {
      action = await nativePlayer.showPlayerDialog('autoExit');
    } finally {
      _autoExitPromptShowing = false;
    }
    if (_disposed || _closingLiveRoom) {
      return;
    }
    switch (action) {
      case 'delay':
        delayAutoExit.value = true;
        // 原版点击“延迟”就立即按当前时长续计时，设置面板关闭不能再重置一次。
        setAutoExit();
        unawaited(showAutoExitSheet());
        break;
      case 'closeLive':
        delayAutoExit.value = false;
        await closeLiveRoom();
        break;
      case 'exitApplication':
        await WakelockPlus.disable();
        exit(0);
      case null:
        break;
    }
  }

  Future<void> closeLiveRoom() async {
    if (_disposed || _closingLiveRoom) {
      return;
    }
    _closingLiveRoom = true;
    _invalidatePlaybackGeneration();
    _stablePlaybackTimer?.cancel();
    autoExitTimer?.cancel();
    _retryTimer?.cancel();
    _cancelUrlRefresh();
    stopHealthCheck();
    liveDanmaku.stop();
    FloatingSession.instance.isFloating.value = false;
    FloatingSession.instance.clear();
    isFloating.value = false;
    isPlayerHandedOver = false;
    if (fullScreenState.value) {
      exitFull();
    }
    try {
      // 先静音暂停，播放器由父类在原生推出结束后统一释放。
      // 提前 release 会阻塞退出、丢失转场画面，并在 onClose 再释放一次。
      await nativePlayer.pause();
      await nativePlayer.exitFloating();
    } catch (e) {
      Log.logPrint(e);
    }
    // 先收起播放器面板，再退出直播路由；不能误把底部面板当成直播页。
    await SmartDialog.dismiss(status: SmartStatus.allCustom);
    if (_disposed) return;
    Get.until((route) =>
        route.settings.name == RoutePath.kLiveRoomDetail || route.isFirst);
    if (Get.currentRoute == RoutePath.kLiveRoomDetail) Get.back();
  }
  // 弹窗逻辑

  void refreshRoom() {
    if (_disposed || _closingLiveRoom) return;
    if (!isBackground) {
      _backgroundPlaybackSuspended = false;
      _backgroundPlaybackExplicitlyStopped = false;
    }
    if (currentQuality >= 0 && currentQuality < qualites.length) {
      _requestedQuality = qualites[currentQuality];
    }
    _rememberCurrentLine();
    _invalidatePlaybackGeneration();
    _shouldAdoptStream = false;
    clearDanmakuBatch();
    liveDanmaku.stop();

    _resetPlaybackRecovery();
    _cancelUrlRefresh();
    // 手动刷新时重置自愈相关的状态
    _retryTimer?.cancel();
    _retryTimer = null;
    _refreshFailCount = 0;
    _refreshingPlayUrl = false;
    mediaErrorRetryCount = 0;
    stopHealthCheck();

    // 复位「已加载」标记：未开播界面会切回 loading 转圈，
    // 让用户看到确实在重新请求，而不是点了没反应。
    // （拿到详情后 loadData 会重新置 true）
    detailLoaded.value = false;

    loadData();
  }

  /// 弹幕业务回调；聊天滚动由原生 ListView 管理。
  void initDanmau() {
    liveDanmaku.onMessage = onWSMessage;
    liveDanmaku.onClose = onWSClose;
    liveDanmaku.onReady = onWSReady;
  }

  /// 接收到WebSocket信息
  void onWSMessage(LiveMessage msg) {
    if (_disposed || _backgroundPlaybackSuspended || isBackground) return;
    if (msg.type == LiveMessageType.chat) {
      if (DanmakuShielder.shouldBlock(msg)) return;
      final fullscreen = fullScreenState.value;
      _queueNativeMessage(msg, fullscreen: fullscreen);
      if (!fullscreen || !liveStatus.value || !showDanmakuState.value) return;
      addDanmakuItem(FloatingDanmakuItem(
        siteId: site.id,
        text: msg.message,
        color:
            0xff000000 | (msg.color.r << 16) | (msg.color.g << 8) | msg.color.b,
      ));
    } else if (msg.type == LiveMessageType.online) {
      online.value = msg.data;
    } else if (msg.type == LiveMessageType.superChat) {
      _addSuperChats([msg.data as LiveSuperChatMessage]);
    }
  }

  /// 添加一条系统消息
  void addSysMsg(String msg) {
    if (_disposed || isBackground || fullScreenState.value) return;
    final message = LiveMessage(
      type: LiveMessageType.chat,
      userName: "LiveSysMessage",
      message: msg,
      color: LiveMessageColor.white,
    );
    _queueNativeMessage(message, fullscreen: false);
  }

  /// 接收到WebSocket关闭信息
  void onWSClose(String msg) {
    addSysMsg(msg);
  }

  /// WebSocket准备就绪
  void onWSReady() {
    addSysMsg("弹幕服务器连接正常");
  }

  /// 加载直播间信息
  void loadData() async {
    final generation = _playbackGeneration;
    if (!_isPlaybackCurrent(generation)) return;
    try {
      // 不在这里显示全屏 loading：
      // 页面自身已有「未开播」遮罩与骨架，再加一层弹窗会让进入页面时明显卡顿。
      loadError.value = false;
      error = null;
      update();
      addSysMsg("正在读取直播间信息");
      final loadedDetail = await _playbackRequests
          .run(() => site.liveSite.getRoomDetail(roomId: roomId));
      if (!_isPlaybackCurrent(generation)) return;
      detail.value = loadedDetail;

      if (site.id == Constant.kDouyin) {
        // 1.6.0之前收藏的WebRid
        // 1.6.0收藏的RoomID
        // 1.6.0之后改回WebRid
        if (detail.value!.roomId != roomId) {
          var oldId = roomId;
          rxRoomId.value = detail.value!.roomId;
          if (followed.value) {
            // 更新关注列表
            DBService.instance.deleteFollow("${site.id}_$oldId");
            DBService.instance.addFollow(
              FollowUser(
                id: "${site.id}_$roomId",
                roomId: roomId,
                siteId: site.id,
                userName: detail.value!.userName,
                face: detail.value!.userAvatar,
                addTime: DateTime.now(),
              ),
            );
          } else {
            followed.value =
                DBService.instance.getFollowExist("${site.id}_$roomId");
          }
        }
      }

      getSuperChatMessage();

      addHistory();
      // 确认房间关注状态
      followed.value = DBService.instance.getFollowExist("${site.id}_$roomId");
      online.value = detail.value!.online;
      roomPopularity.value = detail.value!.online;
      // 详情里带的封面比列表页的更新，拿到后覆盖
      if (detail.value!.cover.isNotEmpty) {
        coverUrl.value = detail.value!.cover;
      }
      liveStatus.value = detail.value!.status || detail.value!.isRecord;
      // 详情、取流、缓冲共用一次加载过程，详情就绪时不能先隐藏加载环。
      if (liveStatus.value && !_shouldAdoptStream) _beginLineConnection();
      // 标记「信息已到手」，页面据此区分「加载中」与「确实未开播」
      detailLoaded.value = true;
      if (liveStatus.value) {
        if (_shouldAdoptStream) {
          // 原生播放器里那条流还在跑：跳过取流，直接接管画面
          _shouldAdoptStream = false;
          await _adoptExistingStream();
        } else {
          getPlayQualites();
        }
      }
      if (!_isPlaybackCurrent(generation)) return;
      if (detail.value!.isRecord) {
        addSysMsg("当前主播未开播，正在轮播录像");
      }
      if (!isBackground) {
        if (site.id != Constant.kKuaishou || liveStatus.value) {
          addSysMsg("开始连接弹幕服务器");
          initDanmau();
          liveDanmaku.start(detail.value?.danmakuData);
        }
        startLiveDurationTimer();
      }
    } catch (e) {
      if (!_isPlaybackCurrent(generation)) return;
      Log.logPrint(e);
      //_showToast(e.toString());
      // 这里不能写成 e as Error：网络异常/解析异常多为 Exception 或 FormatException，
      // 强转失败会抛出新的 TypeError，掩盖真实错误并让页面白屏。
      error = e;
      loadError.value = true;
    }
  }

  /// 接管已有播放或回到前台时恢复保亮，不依赖再次收到 playing 事件。
  Future<void> _restorePlaybackWakelock() async {
    if (_disposed || isBackground || isPlayerHandedOver || isFloating.value) {
      return;
    }
    try {
      final playing = await nativePlayer.isPlaying();
      if (playing &&
          !_disposed &&
          !isBackground &&
          !isPlayerHandedOver &&
          !isFloating.value) {
        await WakelockPlus.enable();
      }
    } catch (e) {
      Log.logPrint(e);
    }
  }

  /// 接管原生播放器里已经在跑的那条流
  ///
  /// 从小窗回到直播页、或小窗正在播同一主播时使用：
  /// 画面输出会自动从悬浮窗 Surface 切回原生播放页，
  /// 播放器实例、解码器、网络连接全都不动，因此不会出现重新加载的空白期。
  ///
  /// 关键补充：跳过取流意味着 `qualites` / `currentQuality` / `playUrls`
  /// 这些**只在取流流程里才会被填充**的字段仍是初值（空列表、-1），
  /// 结果是回到页面后「清晰度」「线路」两处都显示不出来、点开也是空的。
  /// 所以接管完画面后必须把这些元数据补上（见 [_restoreStreamMeta]）。
  Future<void> _adoptExistingStream() async {
    final generation = _playbackGeneration;
    if (!_isPlaybackCurrent(generation)) return;
    await initializePlayer();
    if (!_isPlaybackCurrent(generation)) return;
    await _restorePlaybackWakelock();
    if (!_isPlaybackCurrent(generation)) return;
    resetHealthCheck();
    startHealthCheck();
    // 补齐清晰度/线路等元数据（不重新取流）
    await _restoreStreamMeta();
    if (!_isPlaybackCurrent(generation)) return;
    // 以原生实际地址匹配新线路列表；元数据暂不可用时才沿用小窗记录。
    // 不插入空地址占位，不重开正在播放的流。
    final session = FloatingSession.instance;
    adaptedLineCount = session.lineCount;
    final actualIndex = playUrls.indexWhere(
        (url) => _lineIdentity(url) == _lineIdentity(currentPlayUrl.value));
    currentLineIndex = actualIndex >= 0
        ? actualIndex
        : (session.isSameRoom(site, roomId) &&
                session.lineIndex >= 0 &&
                session.lineIndex < effectiveLineCount
            ? session.lineIndex
            : -1);
    _urlFetchedAt = session.urlFetchedAt ?? DateTime.now();
    currentLineInfo.value =
        currentLineIndex >= 0 ? "线路${currentLineIndex + 1}" : "当前线路待确认";
    await _confirmPlayingLine();
    if (!_isPlaybackCurrent(generation)) return;
    _scheduleUrlRefresh();
  }

  /// 接管已有流时的线路条目数
  ///
  /// 接管不会重新取流，`playUrls` 为空，但界面上仍应显示「线路1/线路2」，
  /// 否则用户会觉得线路信息丢了。取两者较大值：一旦真正取过流就以后者为准。
  int get effectiveLineCount {
    if (playUrls.isNotEmpty) {
      return playUrls.length;
    }
    return adaptedLineCount < 1 ? 1 : adaptedLineCount;
  }

  /// 接管时记录下来的线路数（playUrls 为空时用于界面显示）
  int adaptedLineCount = 1;

  /// 补回「清晰度 / 线路」元数据，但不重新取流
  ///
  /// 这些数据平时只在 [getPlayQualites] → [getPlayUrl] 这条链路里被写入。
  /// 接管已有流时整条链路被跳过，于是：
  /// - `qualites` 是空列表 → 清晰度面板打不开 / 显示空；
  /// - `currentQuality` 是 -1 → 无法在地址过期后按当前画质续期；
  /// - `playUrls` 是空、`currentLineIndex` 是 -1 → 线路信息显示不出来。
  ///
  /// 只获取清晰度与线路元数据，不调用播放器换源；
  /// 根据原生实际地址恢复原选择，因此不会打断正在播放的画面。
  Future<void> _restoreStreamMeta() async {
    final generation = _playbackGeneration;
    final requests = _playbackRequests;
    if (!_isPlaybackCurrent(generation) || detail.value == null) {
      return;
    }
    try {
      final actualSource = await nativePlayer.getCurrentUrl();
      if (!_isPlaybackCurrent(generation)) return;
      if (actualSource != null) currentPlayUrl.value = actualSource;
      final playQualites = await requests
          .run(() => site.liveSite.getPlayQualites(detail: detail.value!));
      if (!_isPlaybackCurrent(generation) || playQualites.isEmpty) {
        return;
      }
      qualites.value = playQualites;

      // 画质：优先沿用小窗期间记下的那一档
      final remembered = FloatingSession.instance.quality;
      final followIndex = _defaultQualityIndex(
        playQualites,
        await getQualityLevel(),
      );
      if (!_isPlaybackCurrent(generation)) return;
      bool adoptedRemembered = false;
      if (remembered != null) {
        final idx = playQualites.indexWhere(
          (e) => e.quality == remembered.quality,
        );
        if (idx >= 0) {
          currentQuality = idx;
          adoptedRemembered = true;
        } else {
          currentQuality = -1;
          currentQualityInfo.value = "${remembered.quality}（不可用）";
          throw const _PlaybackSelectionUnavailable("小窗原画质暂不可用，请重新选择，未切换默认画质");
        }
      } else {
        final actual = await nativePlayer.getCurrentUrl();
        if (!_isPlaybackCurrent(generation)) return;
        currentQuality = FloatingSession.instance
            .findPlayingQuality(site, playQualites, actual ?? '');
        if (currentQuality < 0) {
          currentQualityInfo.value = "当前画质待确认";
          throw const _PlaybackSelectionUnavailable("无法确认小窗当前画质，请手动选择，未切换默认画质");
        }
      }
      if (currentQuality >= 0 && currentQuality < playQualites.length) {
        currentQualityInfo.value = playQualites[currentQuality].quality;
        final urls = await requests.run(() => site.liveSite.getPlayUrls(
              detail: detail.value!,
              quality: playQualites[currentQuality],
            ));
        if (!_isPlaybackCurrent(generation)) return;
        final actualUrl = await nativePlayer.getCurrentUrl();
        if (!_isPlaybackCurrent(generation)) return;
        playUrls.value = List<String>.from(urls.urls);
        playHeaders = urls.headers;
        if (actualUrl != null && actualUrl.isNotEmpty) {
          currentPlayUrl.value = actualUrl;
          if (!playUrls
              .any((url) => _lineIdentity(url) == _lineIdentity(actualUrl))) {
            playUrls.add(actualUrl);
          }
        }
      }
      // 沿用的档位低于「按当前设置应取的档位」时提示一次。
      // 否则用户在设置里改成「最高」后，只是从小窗切回来，
      // 画质仍是旧值，表现就是「设置改了但没生效」。
      if (adoptedRemembered && currentQuality > followIndex) {
        _notifyQualityFollowsSetting(playQualites, followIndex);
      }
    } catch (e) {
      // 拿不到清晰度不影响继续播放，只影响面板显示
      Log.logPrint(e);
      Log.d("恢复清晰度列表失败：$e");
    }
  }

  /// 小窗接管后沿用了较低画质时的轻提示
  ///
  /// 只有一次淡入的 toast，不打断播放、不改用户的选择：
  /// 用户可能是有意在低画质下开的小窗，直接强行切档反而更糟。
  /// 所以只告知「可以切到哪一档」，把决定权留给用户。
  void _notifyQualityFollowsSetting(
    List<LivePlayQuality> list,
    int followIndex,
  ) {
    if (_qualityTipShown) {
      return;
    }
    _qualityTipShown = true;
    final current = currentQuality >= 0 && currentQuality < list.length
        ? list[currentQuality].quality
        : "";
    final target = followIndex >= 0 && followIndex < list.length
        ? list[followIndex].quality
        : "";
    if (target.isEmpty || target == current) {
      return;
    }
    _showToast(
      current.isEmpty
          ? "当前画质未跟随设置，可在清晰度中切换到$target"
          : "当前为$current，可在清晰度中切换到$target",
    );
  }

  /// 小窗接管画质提示的防刷屏标记
  bool _qualityTipShown = false;

  /// 按用户设置挑选默认清晰度下标
  ///
  /// [level] 由 [getQualityLevel] 给出：它会按当前网络类型（Wi-Fi / 移动网络）
  /// 在 `qualityLevel` 与 `qualityLevelCellular` 之间切换。
  /// 这里不能直接读 `qualityLevel`，否则小窗回来后的默认画质
  /// 会和正常进入时选的不一致（移动网络下尤其明显）。
  int _defaultQualityIndex(List<LivePlayQuality> list, int level) {
    if (list.isEmpty) {
      return -1;
    }
    if (level == 2) {
      // 最高
      return 0;
    }
    if (level == 0) {
      // 最低
      return list.length - 1;
    }
    // 中间值
    return (list.length / 2).floor().clamp(0, list.length - 1);
  }

  /// 首次进入才使用默认画质；刷新保留用户当前选择。
  void getPlayQualites() async {
    final generation = _playbackGeneration;
    final sourceRevision = _sourceRevision;
    bool isCurrent() =>
        _isPlaybackCurrent(generation) && sourceRevision == _sourceRevision;
    if (!isCurrent() || detail.value == null) return;
    if (currentQuality >= 0 && currentQuality < qualites.length) {
      _requestedQuality = qualites[currentQuality];
    }
    _rememberCurrentLine();
    final requested = _requestedQuality;
    try {
      final list = await _playbackRequests
          .run(() => site.liveSite.getPlayQualites(detail: detail.value!));
      if (!isCurrent()) return;
      if (list.isEmpty) throw const _PlaybackSelectionUnavailable("当前直播没有可用画质");
      qualites.value = list;
      var index = -1;
      if (requested != null) {
        index = list.indexWhere((item) =>
            item.quality == requested.quality && item.sort == requested.sort);
        if (index < 0) {
          index = list.indexWhere((item) => item.quality == requested.quality);
        }
        if (index < 0) {
          currentQuality = -1;
          currentQualityInfo.value = "${requested.quality}（不可用）";
          playUrls.clear();
          throw _PlaybackSelectionUnavailable(
              "所选${requested.quality}暂不可用，请稍后刷新或手动选择画质");
        }
      } else {
        index = _defaultQualityIndex(list, await getQualityLevel());
        if (!isCurrent()) return;
      }
      qualites.value = list;
      currentQuality = index;
      _requestedQuality = list[index];
      getPlayUrl();
    } catch (e) {
      if (!isCurrent()) return;
      Log.logPrint(e);
      errorMsg.value =
          e is _PlaybackSelectionUnavailable ? e.message : "读取画质失败，请稍后刷新";
      _stopPlaybackRecovery();
    }
  }

  void _rememberCurrentLine() {
    if (currentLineIndex >= 0 && currentLineIndex < playUrls.length) {
      _lineSelection = _PlaybackLineSelection.fromUrl(
          currentLineIndex, playUrls[currentLineIndex],
          webSource: _isDouyinWebLine(currentLineIndex));
    }
  }

  int _resolveSelectedLine(
      List<String> urls, _PlaybackLineSelection? selection) {
    if (urls.isEmpty) return -1;
    if (selection == null) return 0;
    // 列表重排或画质改变时按 CDN + 协议找回，不能让旧下标指向另一条线路。
    if (selection.index >= 0 &&
        selection.index < urls.length &&
        selection.webSource == _isDouyinWebLine(selection.index) &&
        selection.matches(urls[selection.index])) {
      return selection.index;
    }
    final start = selection.webSource ? (_douyinWebLineStart ?? 0) : 0;
    final end = !selection.webSource &&
            _douyinWebLineStart != null &&
            _douyinWebLineStart! > 0
        ? _douyinWebLineStart!
        : urls.length;
    for (var index = start; index < end && index < urls.length; index++) {
      if (selection.matches(urls[index])) return index;
    }
    return start < urls.length ? start : 0;
  }

  void changePlayQuality(int index) {
    if (index < 0 || index >= qualites.length || !_canResumePlayback) return;
    if (index == currentQuality &&
        playingLineIndex.value >= 0 &&
        !_recoveryStopped) {
      return;
    }
    _rememberCurrentLine();
    currentQuality = index;
    _requestedQuality = qualites[index];
    getPlayUrl();
  }

  Future<int> getQualityLevel() async {
    var qualityLevel = AppSettingsController.instance.qualityLevel.value;
    try {
      var connectivityResult = await (Connectivity().checkConnectivity());
      if (connectivityResult.first == ConnectivityResult.mobile) {
        qualityLevel =
            AppSettingsController.instance.qualityLevelCellular.value;
      }
    } catch (e) {
      Log.logPrint(e);
    }
    return qualityLevel;
  }

  void getPlayUrl() async {
    final generation = _playbackGeneration;
    if (!_isPlaybackCurrent(generation) ||
        detail.value == null ||
        currentQuality < 0 ||
        currentQuality >= qualites.length) {
      return;
    }
    _rememberCurrentLine();
    final selectedLine = _lineSelection;
    final selectedQuality = qualites[currentQuality];
    _requestedQuality = selectedQuality;
    _resetPlaybackRecovery();
    final sourceRevision = _sourceRevision;
    _beginLineConnection();
    _douyinWebLineStart = null;
    _douyinWebLinesRequested = false;
    _douyinWebLinesRequest = null;
    playUrls.clear();
    currentQualityInfo.value = qualites[currentQuality].quality;
    try {
      var playUrl = await _playbackRequests.run(() => site.liveSite
          .getPlayUrls(detail: detail.value!, quality: selectedQuality));
      if (!_isPlaybackCurrent(generation) ||
          sourceRevision != _sourceRevision) {
        return;
      }
      if (playUrl.urls.isEmpty) throw StateError("直播地址为空");
      if (site.liveSite is DouyinSite && selectedLine?.webSource == true) {
        try {
          final web = await _fetchDouyinWebUrls(
            site.liveSite as DouyinSite,
            detail.value!.roomId,
            selectedQuality,
            currentQuality == 0,
          );
          if (!_isPlaybackCurrent(generation) ||
              sourceRevision != _sourceRevision) {
            return;
          }
          _douyinWebLineStart = playUrl.urls.length;
          _douyinWebLinesRequested = true;
          playUrl = LivePlayUrl(
            urls: [...playUrl.urls, ...web.urls],
            headers: playUrl.headers,
          );
        } catch (e) {
          Log.logPrint(e);
          if (!_isPlaybackCurrent(generation) ||
              sourceRevision != _sourceRevision) {
            return;
          }
          _showToast('网页线路暂不可用，使用默认线路');
        }
      }
      playUrls.value = playUrl.urls;
      playHeaders = playUrl.headers;
      final selectedIndex = _resolveSelectedLine(playUrl.urls, selectedLine);
      if (selectedIndex < 0) {
        currentLineIndex = -1;
        throw const _PlaybackSelectionUnavailable(
            "所选线路暂不支持当前画质，请手动选择线路，画质未自动更改");
      }
      currentLineIndex = selectedIndex;
      //重置错误次数
      mediaErrorRetryCount = 0;
      _refreshFailCount = 0;
      // 从拿到地址的这一刻开始计时，续期定时器必须以此为基准，
      // 否则会按「上次刷新时间」算，首次进入时可能是 null。
      _markUrlRefreshed();
      _notifyIfAuthRejected();
      await initPlaylist();
    } catch (e) {
      if (!_isPlaybackCurrent(generation) ||
          sourceRevision != _sourceRevision) {
        return;
      }
      Log.logPrint(e);
      Log.d("获取播放地址失败：$e");
      // 取不到地址就直接进入退避重试（内部会重新拉房间详情再取一次）。
      //
      // 这里**不再降清晰度兜底**。
      // 原先的逻辑是：当前档取不到就自动降一档再播，
      // 理由是「哔哩哔哩登录后 accept_qn 带了原画但账号没权限」。
      // 但这个兜底有明确的副作用：用户明明选了某个清晰度，
      // 播放器却擅自换成另一档，画质在用户不知情的情况下变差，
      // 而且降档后再也回不去（currentQuality 已被改写）。
      // 现在的策略是：画质只由用户选择决定，播不了就重试/续签，
      // 失败多次再明确报错，让用户自己决定要不要手动换档。
      if (e is _PlaybackSelectionUnavailable) {
        errorMsg.value = e.message;
        _stopPlaybackRecovery();
      } else {
        _onRefreshFailed();
      }
    }
  }

  /// 重新获取播放地址并恢复到当前线路继续播放
  /// - 虎牙已建立的连接可继续播放，断流后按原画质、线路重新取址。
  /// - [lineIndex] 为恢复后要使用的线路下标，默认沿用当前线路。
  Future<void> refreshPlayUrlAndResume({
    int? lineIndex,
    bool forceReload = false,
  }) async {
    final generation = _playbackGeneration;
    final sourceRevision = _sourceRevision;
    bool isCurrent() =>
        _isPlaybackCurrent(generation) &&
        sourceRevision == _sourceRevision &&
        !_recoveryStopped;
    if (!isCurrent() ||
        _refreshingPlayUrl ||
        detail.value == null ||
        currentQuality < 0 ||
        currentQuality >= qualites.length) {
      return;
    }

    final requestId = ++_refreshRequestId;
    final requests = _playbackRequests;
    final wasRecord = detail.value!.isRecord;
    final selectedQuality = qualites[currentQuality];
    final previousUrl =
        currentLineIndex >= 0 && currentLineIndex < playUrls.length
            ? playUrls[currentLineIndex]
            : currentPlayUrl.value;
    _refreshingPlayUrl = true;
    Future<void> handleOfflineDetail() async {
      if (isBackground && _backgroundAudioEnabled) {
        // 详情可能以缺失字段兜底为未开播，后台停播必须再读有效状态。
        await _checkBackgroundLiveStatus(force: true);
        if (!isCurrent()) return;
      } else {
        final live = await _readLiveStatus(requests, site, roomId);
        if (!isCurrent()) return;
        if (!live) {
          liveStatus.value = false;
          if (isBackground && _backgroundAudioEnabled) {
            _finishBackgroundPlayback('主播已下播');
          } else {
            errorMsg.value = '主播已下播';
            _stopPlaybackRecovery();
          }
          return;
        }
      }
      throw StateError('暂时未获取到可用直播信息');
    }

    try {
      LivePlayUrl playUrl;
      // 抖音地址存放在详情内，必须重新请求详情，不能重用旧 quality.data。
      if (site.id == Constant.kDouyin) {
        final douyin = site.liveSite as DouyinSite;
        final hadWebLines = _douyinWebLineStart != null;
        LivePlayUrl? defaultUrls;
        Object? defaultError;
        try {
          final newDetail =
              await requests.run(() => douyin.getRoomDetail(roomId: roomId));
          if (!isCurrent()) return;
          if (!newDetail.status &&
              (!newDetail.isRecord ||
                  (isBackground && _backgroundAudioEnabled && !wasRecord))) {
            await handleOfflineDetail();
            return;
          }
          defaultUrls = await requests.run(() => douyin.getPlayUrls(
                detail: newDetail,
                quality: selectedQuality,
              ));
          if (!isCurrent()) return;
          detail.value = newDetail;
        } catch (e) {
          defaultError = e;
          if (!hadWebLines) rethrow;
        }
        if (!isCurrent()) return;
        LivePlayUrl? webUrls;
        if (hadWebLines) {
          try {
            webUrls = await _fetchDouyinWebUrls(
              douyin,
              detail.value!.roomId,
              selectedQuality,
              currentQuality == 0,
            );
          } catch (e) {
            Log.logPrint(e);
          }
        }
        if (!isCurrent()) return;
        final defaults = defaultUrls?.urls ?? <String>[];
        final web = webUrls?.urls ?? <String>[];
        if (defaults.isEmpty && web.isEmpty) {
          throw defaultError ?? StateError('抖音未返回可用播放地址');
        }
        _douyinWebLineStart = web.isEmpty ? null : defaults.length;
        _douyinWebLinesRequested = hadWebLines;
        playUrl = LivePlayUrl(
          urls: [...defaults, ...web],
          headers: defaultUrls?.headers ?? webUrls?.headers,
        );
      } else {
        final liveSite = site.liveSite;
        LivePlayUrl? urls;
        // 快手的签名地址来自房间详情，续期时先取得新的详情。
        if (liveSite is! KuaishouSite) {
          try {
            urls = await requests.run(() => liveSite.getPlayUrls(
                  detail: detail.value!,
                  quality: selectedQuality,
                ));
          } catch (_) {
            // 旧详情的取流信息可能已失效，重取后再请求一次。
          }
        }
        if (urls == null || urls.urls.isEmpty) {
          if (!isCurrent()) return;
          final newDetail =
              await requests.run(() => liveSite.getRoomDetail(roomId: roomId));
          if (!isCurrent()) return;
          if (!newDetail.status &&
              (!newDetail.isRecord ||
                  (isBackground && _backgroundAudioEnabled && !wasRecord))) {
            await handleOfflineDetail();
            return;
          }
          detail.value = newDetail;
          playUrl = await requests.run(() => liveSite.getPlayUrls(
                detail: newDetail,
                quality: selectedQuality,
              ));
        } else {
          playUrl = urls;
        }
      }
      if (!isCurrent()) return;
      if (playUrl.urls.isEmpty) throw StateError("直播地址为空");
      final selection = _lineSelection ??
          (previousUrl.isNotEmpty
              ? _PlaybackLineSelection.fromUrl(
                  currentLineIndex < 0 ? 0 : currentLineIndex, previousUrl)
              : null);
      final targetLine =
          lineIndex ?? _resolveSelectedLine(playUrl.urls, selection);
      if (targetLine < 0 || targetLine >= playUrl.urls.length) {
        // 保留新候选供用户手动选择，但不擅自更换线路。
        playUrls.value = playUrl.urls;
        playHeaders = playUrl.headers;
        currentLineIndex = -1;
        throw const _PlaybackSelectionUnavailable("所选线路暂不可用，请手动选择其他线路，画质未更改");
      }
      if (_huyaUrlExpired(playUrl.urls[targetLine])) {
        throw StateError('虎牙返回的直播地址已过期');
      }
      playUrls.value = playUrl.urls;
      playHeaders = playUrl.headers;
      currentLineIndex = targetLine.clamp(0, playUrls.length - 1);
      _notifyIfAuthRejected();
      _markUrlRefreshed();
      _refreshFailCount = 0;
      _retryTimer?.cancel();
      errorMsg.value = "";

      final url = _effectivePlayUrl(playUrls[currentLineIndex]);
      // 定时续期获取到了同一个地址且仍在播放：只更新期限，不重新 prepare。
      // 故障恢复则允许强制重载同地址，不能被这个保护挡住。
      if (!forceReload &&
          url == currentPlayUrl.value &&
          await nativePlayer.isPlaying()) {
        if (!isCurrent()) return;
        _rememberCurrentLine();
        await _confirmPlayingLine();
        if (!isCurrent()) return;
        _scheduleUrlRefresh();
        return;
      }
      if (!isCurrent()) return;
      Log.d("直播换源：${forceReload ? '故障恢复' : '地址续期'}，线路${currentLineIndex + 1}");
      await _switchToCurrentLine();
      if (_isPlaybackCurrent(generation) && requestId == _refreshRequestId) {
        _scheduleUrlRefresh();
      }
    } catch (e) {
      Log.logPrint(e);
      if (isCurrent()) {
        if (e is _PlaybackSelectionUnavailable) {
          errorMsg.value = e.message;
          _stopPlaybackRecovery();
        } else {
          _onRefreshFailed();
        }
      }
    } finally {
      if (requestId == _refreshRequestId) {
        _refreshingPlayUrl = false;
        if (isCurrent()) {
          unawaited(_ensureDouyinWebLines());
          _scheduleDouyinResolutionCheck();
        }
      }
    }
  }

  /// 保留已有画面换源；仍会真实缓冲，不能靠隐藏 loading 冒充恢复成功。
  Future<void> _switchToCurrentLine() =>
      _playCurrentLine(forceReload: true, preserveFrame: true);

  String _effectivePlayUrl(String url) =>
      AppSettingsController.instance.playerForceHttps.value
          ? url.replaceFirst("http://", "https://")
          : url;

  String _lineIdentity(String url) {
    final uri = Uri.tryParse(url);
    return uri == null ? url : '${uri.host}${uri.path}';
  }

  void _beginLineConnection() {
    _stablePlaybackTimer?.cancel();
    _cancelDouyinResolutionCheck();
    if (_pendingDouyinWebSwitch?.revision != _sourceRevision) {
      _clearPendingDouyinWebSwitch();
    }
    playingLineIndex.value = -1;
    lineConnecting.value = true;
    currentLineInfo.value = currentLineIndex >= 0
        ? '${_lineLabel(currentLineIndex)}（连接中）'
        : '线路取流中';
  }

  @override
  bool get allowPlaybackWakelock =>
      !isBackground && !_backgroundPlaybackSuspended;

  @override
  void onVideoSizeChanged(int width, int height) {
    if (playingLineIndex.value == currentLineIndex && !lineConnecting.value) {
      _scheduleDouyinResolutionCheck();
    }
  }

  @override
  void onPlaybackPlayingChanged(bool playing) {
    if (!playing) {
      _stablePlaybackTimer?.cancel();
      return;
    }
    _confirmPlayingLine();
  }

  Future<void> _confirmPlayingLine() async {
    final generation = _playbackGeneration;
    final revision = _sourceRevision;
    final index = currentLineIndex;
    // 接管小窗后重新获取的线路地址可能已有新签名，不能拿新地址的完整
    // 查询串与仍在播放的旧地址比较，否则画面正常却永远无法确认线路。
    final expectedUrl = currentPlayUrl.value;
    if (index < 0 ||
        index >= effectiveLineCount ||
        expectedUrl.isEmpty ||
        _recoveryStopped ||
        (playUrls.isNotEmpty &&
            _lineIdentity(playUrls[index]) != _lineIdentity(expectedUrl))) {
      return;
    }
    final actualUrl = await nativePlayer.getCurrentUrl();
    final playing = await nativePlayer.isPlaying();
    if (!_isPlaybackCurrent(generation) ||
        revision != _sourceRevision ||
        index != currentLineIndex ||
        expectedUrl != currentPlayUrl.value ||
        actualUrl != expectedUrl ||
        !playing) {
      return;
    }
    playingLineIndex.value = index;
    lineConnecting.value = false;
    currentLineInfo.value = _lineLabel(index);
    _syncFloatingLine();
    _stablePlaybackTimer?.cancel();
    // 短暂 READY 后马上断流不算恢复，避免重试次数被无限清零。
    _stablePlaybackTimer = Timer(const Duration(seconds: 30), () {
      if (!_isPlaybackCurrent(generation) ||
          revision != _sourceRevision ||
          buffering.value) {
        return;
      }
      mediaErrorRetryCount = 0;
      _recoveryRounds = 0;
      _failedLines.clear();
      _refreshFailCount = 0;
    });
    unawaited(_ensureDouyinWebLines());
    _scheduleDouyinResolutionCheck();
  }

  /// 在默认线路已经起播后加载网页线路，不增加默认进房的等待时间。
  Future<void> _ensureDouyinWebLines() async {
    final douyin = site.liveSite;
    if (!_canResumePlayback ||
        _recoveryStopped ||
        !liveStatus.value ||
        isBackground ||
        douyin is! DouyinSite ||
        detail.value?.isRecord == true ||
        _douyinWebLineStart != null ||
        _refreshingPlayUrl ||
        currentQuality < 0 ||
        currentQuality >= qualites.length) {
      return;
    }
    final pending = _douyinWebLinesRequest;
    if (pending != null) return pending;
    if (_douyinWebLinesRequested) return;
    _douyinWebLinesRequested = true;
    final generation = _playbackGeneration;
    final revision = _sourceRevision;
    final quality = qualites[currentQuality];
    final highest = currentQuality == 0;
    final webRid = detail.value!.roomId;
    bool isCurrent() =>
        _isPlaybackCurrent(generation) &&
        revision == _sourceRevision &&
        !_recoveryStopped &&
        liveStatus.value &&
        !isBackground &&
        !_refreshingPlayUrl;
    late final Future<void> request;
    request = () async {
      try {
        final web = await _fetchDouyinWebUrls(douyin, webRid, quality, highest);
        if (!isCurrent() || playUrls.isEmpty) return;
        _douyinWebLineStart = playUrls.length;
        playUrls.addAll(web.urls);
        _syncFloatingLine();
        syncNativePage();
      } catch (e) {
        Log.logPrint(e);
      } finally {
        if (identical(_douyinWebLinesRequest, request)) {
          _douyinWebLinesRequest = null;
          // 换线使旧请求作废时，允许当前源重新加载；网络失败不循环请求。
          if (!isCurrent() && generation == _playbackGeneration) {
            _douyinWebLinesRequested = false;
            if (_canResumePlayback) unawaited(_ensureDouyinWebLines());
          }
        }
      }
    }();
    _douyinWebLinesRequest = request;
    await request;
  }

  Future<LivePlayUrl> _fetchDouyinWebUrls(
    DouyinSite douyin,
    String webRid,
    LivePlayQuality selectedQuality,
    bool highest,
  ) async {
    final requests = _playbackRequests;
    final webDetail =
        await requests.run(() => douyin.getRoomDetailByWebRidHtml(webRid));
    if (!webDetail.status || webDetail.isRecord) {
      throw StateError('抖音网页线路未开播');
    }
    final qualities =
        await requests.run(() => douyin.getPlayQualites(detail: webDetail));
    if (qualities.isEmpty) throw StateError('抖音网页未返回可用画质');
    final urls = await requests.run(() => douyin.getPlayUrls(
          detail: webDetail,
          quality: highest ? qualities.first : selectedQuality,
        ));
    if (urls.urls.isEmpty) throw StateError('抖音网页未返回可用播放地址');
    return urls;
  }

  void _scheduleDouyinResolutionCheck() {
    if (isBackground) return;
    if (site.id != Constant.kDouyin ||
        detail.value?.isRecord == true ||
        currentQuality != 0 ||
        _douyinResolutionTimer != null ||
        (_douyinWebFallbackAttempted && _pendingDouyinWebSwitch == null) ||
        (_isDouyinWebLine(currentLineIndex) &&
            _pendingDouyinWebSwitch == null) ||
        lineConnecting.value ||
        playingLineIndex.value != currentLineIndex ||
        _refreshingPlayUrl ||
        !_isPlaybackCurrent(_playbackGeneration)) {
      return;
    }
    final generation = _playbackGeneration;
    final revision = _sourceRevision;
    final index = currentLineIndex;
    final expectedUrl = currentPlayUrl.value;
    _douyinResolutionTimer = Timer(const Duration(seconds: 2), () {
      _douyinResolutionTimer = null;
      unawaited(_checkDouyinResolution(generation, revision, index, expectedUrl)
          .catchError((Object e) => Log.logPrint(e)));
    });
  }

  Future<void> _checkDouyinResolution(
    int generation,
    int revision,
    int index,
    String expectedUrl,
  ) async {
    bool isCurrent() =>
        !isBackground &&
        _isPlaybackCurrent(generation) &&
        revision == _sourceRevision &&
        index == currentLineIndex &&
        playingLineIndex.value == index &&
        currentPlayUrl.value == expectedUrl &&
        currentQuality == 0 &&
        !_refreshingPlayUrl &&
        !buffering.value;
    if (!isCurrent()) return;
    final size = await nativePlayer.getVideoSize();
    final actualUrl = await nativePlayer.getCurrentUrl();
    final playing = await nativePlayer.isPlaying();
    if (!isCurrent() || actualUrl != expectedUrl || !playing || size == null) {
      return;
    }
    final width = (size['width'] ?? 0).toInt();
    final height = (size['height'] ?? 0).toInt();
    if (width <= 0 || height <= 0) return;
    final shortSide = width < height ? width : height;
    final pending = _pendingDouyinWebSwitch;
    if (pending != null) {
      if (pending.revision != revision) return;
      if (shortSide > 740) {
        _clearPendingDouyinWebSwitch();
        _showToast('网页线路已确认分辨率为 $width×$height');
      } else {
        await _restoreDouyinLine(pending, '网页流未提高实际分辨率，恢复原线路');
      }
      return;
    }
    if (shortSide < 700 || shortSide > 740 || _douyinWebFallbackAttempted) {
      return;
    }
    _douyinWebFallbackAttempted = true;
    _showToast('检测到最高档实际为720p，尝试网页线路');
    await _ensureDouyinWebLines();
    if (!isCurrent()) return;
    final start = _douyinWebLineStart;
    if (start == null || start >= playUrls.length) {
      _showToast('网页线路暂不可用，保持当前播放');
      return;
    }
    final selection = _PlaybackLineSelection.fromUrl(index, expectedUrl);
    var target = playUrls.indexWhere(selection.matches, start);
    if (target < 0) target = start;
    if (_effectivePlayUrl(playUrls[target]) == expectedUrl) {
      _showToast('网页线路与当前地址相同，保持当前播放');
      return;
    }
    final backup =
        _DouyinLineBackup(_sourceRevision + 1, index, _lineSelection);
    _pendingDouyinWebSwitch = backup;
    _douyinWebConfirmationTimer = Timer(const Duration(seconds: 20), () {
      unawaited(_restoreDouyinLine(backup, '网页线路未能确认播放，恢复原线路'));
    });
    currentLineIndex = target;
    await _switchToCurrentLine();
  }

  void _cancelDouyinResolutionCheck() {
    _douyinResolutionTimer?.cancel();
    _douyinResolutionTimer = null;
  }

  void _clearPendingDouyinWebSwitch() {
    _pendingDouyinWebSwitch = null;
    _douyinWebConfirmationTimer?.cancel();
    _douyinWebConfirmationTimer = null;
  }

  Future<void> _restoreDouyinLine(
      _DouyinLineBackup backup, String message) async {
    if (!identical(_pendingDouyinWebSwitch, backup)) return;
    _clearPendingDouyinWebSwitch();
    if (!_isPlaybackCurrent(_playbackGeneration) ||
        backup.revision != _sourceRevision ||
        backup.index >= playUrls.length) {
      return;
    }
    currentLineIndex = backup.index;
    _lineSelection = backup.selection;
    _showToast(message);
    await _switchToCurrentLine();
  }

  void _syncFloatingLine() {
    final session = FloatingSession.instance;
    if (session.isSameRoom(site, roomId)) {
      session.updatePlaybackMetadata(
        quality: currentQuality >= 0 && currentQuality < qualites.length
            ? qualites[currentQuality]
            : null,
        lineIndex: currentLineIndex,
        lineCount: playUrls.length,
        playUrl: currentPlayUrl.value,
        playUrls: playUrls.toList(),
        urlFetchedAt: _urlFetchedAt,
      );
    }
  }

  /// 连续刷新失败次数
  int _refreshFailCount = 0;

  /// 斗鱼授权失效提示的防刷屏标记
  bool _authTipShown = false;

  /// 取流时如果斗鱼 `dy_auth` 未被服务端认可，提示一次并标记失效
  ///
  /// 三个触发来源：
  /// - **请求原画却拿到带码率后缀的流**（`_4000` / `_2000` / `_900`）：
  ///   这是最常见也最隐蔽的一种——匿名取流是「成功」的，只是画质被压到
  ///   蓝光4M 且地址只有 300 秒有效期。过去这种情况完全不提示，
  ///   用户以为配好了，实际一直在看降级流。
  /// - **返回地址的 expire > 0**：匿名取原画必然 expire=300。
  /// - 带 cookie 取流失败后回退到普通方式并成功。
  ///
  /// 三种情况用户都**能看**，只是看的是匿名态的画质，
  /// 所以这里只给一个 toast 提示，不打断播放、不弹对话框。
  ///
  /// 只提示一次：地址每次续签都会重新取流，不设标记会变成
  /// 每 2 分钟弹一次「授权失效」，非常烦人。
  void _notifyIfAuthRejected() {
    final site = this.site.liveSite;
    if (site is! DouyuSite) {
      return;
    }
    if (!site.authNotEffective) {
      return;
    }
    DouyuAccountService.instance.markInvalid();
    if (_authTipShown) {
      return;
    }
    _authTipShown = true;
    // 被静默降档时告诉用户「现在是哪一档」，比笼统说「画质受限」有用得多
    final label = site.lastQualityDowngraded ? site.lastDowngradeLabel : "";
    if (label.isNotEmpty) {
      _showToast(
        "斗鱼未登录或票据已失效，当前为$label（登录后可看原画）",
      );
    } else if (site.lastQualityDowngraded) {
      _showToast(
        "斗鱼未登录或票据已失效，画质被降档且地址会定期失效（登录后可看原画）",
      );
    } else {
      _showToast("斗鱼授权已失效，已用普通方式取流（画质与地址有效期会受限）");
    }
  }

  void _onRefreshFailed() {
    if (!_canResumePlayback || _recoveryStopped) return;
    _refreshFailCount++;
    Log.d("重新获取播放地址失败（第$_refreshFailCount次）");

    // 只在前几次给用户反馈，避免长时间挂着页面时反复弹提示
    if (_refreshFailCount <= 3) {
      _showToast("直播地址刷新失败，正在重试");
    }

    // 退避重试：5s、10s、20s……最长 60s，最多再试 6 次
    if (_refreshFailCount > 6) {
      errorMsg.value = "直播地址刷新失败，请稍后刷新或手动选择画质";
      _stopPlaybackRecovery();
      return;
    }
    final delay =
        Duration(seconds: 5 * (1 << (_refreshFailCount - 1)).clamp(1, 12));
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () {
      if (_disposed) {
        return;
      }
      refreshPlayUrlAndResume(forceReload: true);
    });
  }

  Timer? _retryTimer;
  bool _disposed = false;

  // 切房、刷新或主动关闭后，旧请求不能再写回状态或重新起播。
  int _playbackGeneration = 0;
  Future<void> Function()? _floatingRefreshHandler;
  bool _isPlaybackCurrent(int generation) =>
      generation == _playbackGeneration && _canResumePlayback;
  bool get _canResumePlayback =>
      !_closingLiveRoom &&
      !_backgroundPlaybackSuspended &&
      (!_disposed ||
          (isPlayerHandedOver &&
              _floatingRefreshHandler != null &&
              FloatingSession.instance.onRefreshUrl ==
                  _floatingRefreshHandler &&
              FloatingSession.instance.isFloating.value &&
              FloatingSession.instance.isSameRoom(site, roomId)));

  /// 是否正在刷新播放地址
  bool _refreshingPlayUrl = false;

  void changePlayLine(int index) {
    if (index < 0 ||
        index >= playUrls.length ||
        !_canResumePlayback ||
        currentQuality < 0 ||
        currentQuality >= qualites.length) {
      return;
    }
    if (index == playingLineIndex.value &&
        !buffering.value &&
        !_recoveryStopped) {
      return;
    }
    _resetPlaybackRecovery();
    currentLineIndex = index;
    startHealthCheck();
    if (_huyaUrlExpired(playUrls[index])) {
      _rememberCurrentLine();
      _beginLineConnection();
      unawaited(refreshPlayUrlAndResume(forceReload: true));
      return;
    }
    _playCurrentLine(forceReload: true, preserveFrame: true);
  }

  Future<void> initPlaylist() async {
    final generation = _playbackGeneration;
    final sourceRevision = _sourceRevision;
    if (!_isPlaybackCurrent(generation)) return;
    errorMsg.value = "";

    await initializePlayer();
    if (!_isPlaybackCurrent(generation) || sourceRevision != _sourceRevision) {
      return;
    }

    // 用户主动刷新同地址也要重新加载，不能只清首帧标记却被原生去重挡住。
    await _playCurrentLine(forceReload: true);
    if (!_isPlaybackCurrent(generation)) return;

    if (_recoveryStopped) return;
    resetHealthCheck();
    startHealthCheck();
    _scheduleUrlRefresh();
  }

  // ------------------------------------------------------- 播放地址主动续期

  /// 最近一次拿到新播放地址的时间
  DateTime? _urlFetchedAt;

  /// 主动续期定时器
  Timer? _urlRefreshTimer;

  void _markUrlRefreshed() {
    _urlFetchedAt = DateTime.now();
  }

  bool _huyaUrlExpired(String url) {
    if (site.id != Constant.kHuya) return false;
    final now = DateTime.now();
    final expiry = LiveStreamExpiry.expiresAt(url,
        siteId: site.id, fetchedAt: _urlFetchedAt ?? now);
    return expiry != null && !expiry.isAfter(now);
  }

  void _scheduleUrlRefresh() {
    _cancelUrlRefresh();
    // 虎牙签名到期不代表已建立的 FLV 连接中断，健康播放时不主动换源。
    if (site.id == Constant.kHuya) return;
    if (_disposed ||
        _closingLiveRoom ||
        _recoveryStopped ||
        !liveStatus.value ||
        detail.value?.isRecord == true ||
        playUrls.isEmpty) {
      return;
    }
    final index = currentLineIndex.clamp(0, playUrls.length - 1);
    final fetchedAt = _urlFetchedAt ?? DateTime.now();
    final expiresAt = LiveStreamExpiry.expiresAt(
      playUrls[index],
      siteId: site.id,
      fetchedAt: fetchedAt,
    );
    if (expiresAt == null) return;
    final lifetime = expiresAt.difference(fetchedAt);
    // 过期或损坏的参数交由真实故障恢复处理，不构造每 20 秒换源的循环。
    if (lifetime <= Duration.zero) {
      Log.d("直播地址期限已过，不安排周期性换源");
      return;
    }
    final lead = Duration(seconds: (lifetime.inSeconds ~/ 2).clamp(30, 300));
    final delay = expiresAt.subtract(lead).difference(DateTime.now());
    if (delay <= Duration.zero) return;
    Log.d(
        "安排 ${delay.inSeconds} 秒后续期，平台=${site.id}，线路${index + 1}，到期=$expiresAt");
    _urlRefreshTimer = Timer(delay, () {
      if (_disposed ||
          _closingLiveRoom ||
          _recoveryStopped ||
          !liveStatus.value) {
        return;
      }
      Log.d("主动续期触发：距上次取流 ${DateTime.now().difference(fetchedAt).inSeconds} 秒");
      refreshPlayUrlAndResume();
    });
  }

  void _cancelUrlRefresh() {
    _urlRefreshTimer?.cancel();
    _urlRefreshTimer = null;
  }

  /// 播放当前线路
  Future<void> _playCurrentLine(
      {bool forceReload = false, bool preserveFrame = false}) async {
    final generation = _playbackGeneration;
    final revision = ++_sourceRevision;
    _cancelDirectLinkRequest();
    bool isCurrent() =>
        _isPlaybackCurrent(generation) && revision == _sourceRevision;
    if (!isCurrent() || _recoveryStopped || playUrls.isEmpty) return;
    currentLineIndex = currentLineIndex.clamp(0, playUrls.length - 1);
    final url = _effectivePlayUrl(playUrls[currentLineIndex]);
    _rememberCurrentLine();
    _beginLineConnection();
    resetHealthCheck();
    try {
      if (isPlayerHandedOver) {
        if (!isCurrent()) return;
        currentPlayUrl.value = url;
        await nativePlayer.switchSource(url,
            siteId: site.id, roomId: roomId, headers: playHeaders);
        if (!isCurrent()) return;
        _syncFloatingLine();
      } else {
        await ensureVideoOutput();
        if (!isCurrent()) return;
        final alive = preserveFrame && await nativePlayer.hasActiveStream();
        if (!isCurrent()) return;
        currentPlayUrl.value = url;
        if (alive) {
          await nativePlayer.switchSource(url,
              siteId: site.id, roomId: roomId, headers: playHeaders);
        } else {
          await nativePlayer.open(url,
              siteId: site.id,
              roomId: roomId,
              headers: playHeaders,
              forceReload: forceReload);
        }
      }
      if (!isCurrent()) return;
      _scheduleUrlRefresh();
      await _confirmPlayingLine();
    } catch (e) {
      Log.logPrint(e);
      if (isCurrent()) _recoverPlayback("换源失败：$e", skipRetry: true);
    }
  }

  Future<void> setPlayer() => _playCurrentLine(forceReload: true);

  int mediaErrorRetryCount = 0;
  int _sourceRevision = 0;
  int _refreshRequestId = 0;
  int _recoveryRevision = 0;
  int? _recoveringRevision;
  int _recoveryRounds = 0;
  bool _recoveryStopped = false;
  String? _pendingRecoveryReason;
  bool _pendingSkipRetry = false;
  final Set<String> _failedLines = {};
  Timer? _stablePlaybackTimer;
  Timer? _douyinResolutionTimer;
  Timer? _douyinWebConfirmationTimer;
  bool _douyinWebFallbackAttempted = false;
  _DouyinLineBackup? _pendingDouyinWebSwitch;

  void _resetPlaybackRecovery() {
    _sourceRevision++;
    _cancelDirectLinkRequest();
    _refreshRequestId++;
    _recoveryRevision++;
    _refreshingPlayUrl = false;
    _pendingRecoveryReason = null;
    _pendingSkipRetry = false;
    _cancelDouyinResolutionCheck();
    _clearPendingDouyinWebSwitch();
    _stablePlaybackTimer?.cancel();
    _retryTimer?.cancel();
    _recoveryStopped = false;
    _recoveryRounds = 0;
    _failedLines.clear();
    mediaErrorRetryCount = 0;
    _refreshFailCount = 0;
    errorMsg.value = "";
  }

  void _stopPlaybackRecovery() {
    _recoveryStopped = true;
    _pendingRecoveryReason = null;
    _stablePlaybackTimer?.cancel();
    _retryTimer?.cancel();
    _cancelUrlRefresh();
    stopHealthCheck();
    playingLineIndex.value = -1;
    lineConnecting.value = false;
    final selected = _lineSelection;
    currentLineInfo.value =
        selected == null ? "线路不可用" : "线路${selected.index + 1}（不可用）";
    if (isBackground && _backgroundAudioEnabled) {
      _finishBackgroundPlayback(
          errorMsg.value.isEmpty ? '后台听播已结束，请返回直播间刷新' : errorMsg.value);
      return;
    }
    // 明确失败后不继续播上一档音频，避免错误提示下仍在播放旧流。
    nativePlayer.pause().catchError((e) => Log.logPrint(e));
  }

  @override
  void mediaEnd() {
    super.mediaEnd();
    if (detail.value?.isRecord == true) {
      if (isBackground && _backgroundAudioEnabled) {
        _finishBackgroundPlayback('轮播播放已结束');
      }
      return;
    }
    _recoverPlayback("直播流结束");
  }

  @override
  void mediaError(String error) {
    super.mediaError(error);
    _recoverPlayback("播放报错：$error");
  }

  @override
  void onPlayStalled() => _recoverPlayback("持续缓冲约 20 秒", skipRetry: true);

  Future<void> _recoverPlayback(String reason, {bool skipRetry = false}) async {
    final generation = _playbackGeneration;
    final recovery = _recoveryRevision;
    bool isCurrent() =>
        _isPlaybackCurrent(generation) &&
        recovery == _recoveryRevision &&
        !_recoveryStopped;
    if (!isCurrent() || !liveStatus.value) return;
    final pendingWeb = _pendingDouyinWebSwitch;
    if (pendingWeb != null && pendingWeb.revision == _sourceRevision) {
      await _restoreDouyinLine(pendingWeb, '网页线路连接失败，恢复原线路');
      return;
    }
    _stablePlaybackTimer?.cancel();
    _pendingRecoveryReason = reason;
    _pendingSkipRetry = _pendingSkipRetry || skipRetry;
    if (_recoveringRevision == recovery) return;
    _recoveringRevision = recovery;
    try {
      while (isCurrent() && _pendingRecoveryReason != null) {
        final cause = _pendingRecoveryReason!;
        final immediate = _pendingSkipRetry;
        _pendingRecoveryReason = null;
        _pendingSkipRetry = false;
        if (_shouldCheckBackgroundLiveStatus) {
          // 状态确认与线路恢复并行，确认下播时统一取消正在进行的取流。
          unawaited(_checkBackgroundLiveStatus());
        }
        // 故障事件可能恰好发生在取流请求结束前，串行等它完成，不丢弃事件。
        while (isCurrent() && _refreshingPlayUrl) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        if (!isCurrent()) return;
        Log.d(
            "直播恢复：$cause，线路${currentLineIndex + 1}，重试=$mediaErrorRetryCount，轮次=$_recoveryRounds");
        // 虎牙不定时续期，首次故障重新取当前线路，再失败则走下方的备用线路。
        if (site.id == Constant.kHuya) {
          if (mediaErrorRetryCount == 0 &&
              currentQuality >= 0 &&
              currentQuality < qualites.length &&
              detail.value != null) {
            mediaErrorRetryCount++;
            await refreshPlayUrlAndResume(forceReload: true);
            continue;
          }
        } else if (!immediate &&
            playUrls.isNotEmpty &&
            mediaErrorRetryCount < 2) {
          mediaErrorRetryCount++;
          await _switchToCurrentLine();
          continue;
        }
        if (currentLineIndex >= 0 && currentLineIndex < playUrls.length) {
          _failedLines.add(_lineIdentity(playUrls[currentLineIndex]));
        }
        var next = -1;
        for (var step = 1; step <= playUrls.length; step++) {
          final index = (currentLineIndex + step) % playUrls.length;
          final url = playUrls[index];
          final expiry = LiveStreamExpiry.expiresAt(
            url,
            siteId: site.id,
            fetchedAt: _urlFetchedAt ?? DateTime.now(),
          );
          if (!_failedLines.contains(_lineIdentity(url)) &&
              (expiry == null || expiry.isAfter(DateTime.now()))) {
            next = index;
            break;
          }
        }
        if (next >= 0) {
          currentLineIndex = next;
          mediaErrorRetryCount = 0;
          Log.d("自动切换到线路${next + 1}，保持当前画质");
          await _switchToCurrentLine();
          continue;
        }
        _recoveryRounds++;
        if (_recoveryRounds > 2) {
          errorMsg.value = "当前画质的所有线路均不可用，请稍后刷新或手动选择画质";
          _stopPlaybackRecovery();
          return;
        }
        _failedLines.clear();
        mediaErrorRetryCount = 0;
        await refreshPlayUrlAndResume(forceReload: true);
      }
    } finally {
      if (_recoveringRevision == recovery) _recoveringRevision = null;
    }
  }

  // ------------------------------------------------------------------ 悬浮窗

  /// 是否已在悬浮窗中播放
  var isFloating = false.obs;

  /// 是否正在进入悬浮窗（防止重复触发）
  bool _enteringFloating = false;

  /// TV 端禁用，用户关闭后也不在返回直播间时自动开窗。
  bool get floatingEnabled =>
      !isTvDevice && AppSettingsController.instance.floatingWindowEnable.value;

  void _handOverToFloating() {
    final currentDetail = detail.value;
    if (currentDetail != null) {
      _floatingDetail = MapEntry('${site.id}_$roomId', currentDetail);
    }
    isFloating.value = true;
    // 播放器所有权移交给悬浮窗：此后即使控制器被销毁也不能释放播放器
    isPlayerHandedOver = true;
    FloatingSession.instance.bind(
      site,
      roomId,
      quality: (currentQuality >= 0 && currentQuality < qualites.length)
          ? qualites[currentQuality]
          : null,
      lineIndex: currentLineIndex < 0 ? 0 : currentLineIndex,
      lineCount: playUrls.length,
      playUrl: currentPlayUrl.value,
      playUrls: playUrls.toList(),
      urlFetchedAt: _urlFetchedAt,
      // 小窗弹幕需要它才能连上平台的弹幕服务器。
      // 注意这里只是把参数交出去，"是否真的连"由
      // AppSettingsController.floatingDanmuEnable 决定：
      // 关闭时 FloatingSession 会直接跳过，不建立任何连接。
      danmakuData: detail.value?.danmakuData,
    );
    FloatingSession.instance.isFloating.value = true;
    // 由全局小窗会话触发过期地址恢复。
    FloatingSession.instance.onRefreshUrl = _floatingRefreshHandler = () async {
      await _recoverPlayback("小窗播放故障", skipRetry: true);
    };
  }

  /// 进入悬浮小窗
  ///
  /// 关键点：不重新取流、不重建播放器，仅把视频输出切到悬浮窗的 Surface，
  /// 因此画面是无缝衔接的。
  Future<bool> enterFloatingWindow() async {
    if (_closingLiveRoom || _disposed) {
      return false;
    }
    if (!floatingEnabled) {
      return false;
    }
    if (_enteringFloating || isFloating.value) {
      return isFloating.value;
    }
    if (loadError.value || !liveStatus.value) {
      return false;
    }

    _enteringFloating = true;
    try {
      // 检查悬浮窗权限
      await refreshOverlayPermission();
      if (_closingLiveRoom || _disposed || !floatingEnabled) return false;
      if (!hasOverlayPermission.value) {
        _showToast("请先授予悬浮窗权限");
        await nativePlayer.requestOverlayPermission();
        return false;
      }

      // 根据视频比例计算小窗尺寸（宽固定 240dp）
      const double widthDp = 240;
      double ratio = videoAspectRatio.value;
      if (ratio <= 0 || ratio.isNaN || ratio.isInfinite) {
        ratio = 16 / 9;
      }
      final heightDp = widthDp / ratio;

      await AppSettingsController.instance.syncFloatingWindowSettings();
      if (isPlayerHandedOver) return false;
      if (_closingLiveRoom || _disposed || !floatingEnabled) return false;
      final success = await nativePlayer.enterFloating(
        width: widthDp.round(),
        height: heightDp.round(),
      );

      if (isPlayerHandedOver) return false;
      if (_closingLiveRoom || _disposed || !floatingEnabled) {
        if (success) await nativePlayer.exitFloating();
        return false;
      }
      if (success) {
        _handOverToFloating();
      } else {
        _showToast("悬浮窗启动失败");
      }
      return success;
    } catch (e) {
      Log.logPrint(e);
      return false;
    } finally {
      _enteringFloating = false;
    }
  }

  /// 退出悬浮窗，回到页面内播放
  Future<void> exitFloatingWindow() async {
    if (!isFloating.value) {
      return;
    }
    try {
      await nativePlayer.exitFloating();
    } catch (e) {
      Log.logPrint(e);
    }
    isFloating.value = false;
    // 所有权收回控制器，之后销毁页面才允许释放播放器
    isPlayerHandedOver = false;
  }

  /// 点击/关闭小窗由 [FloatingSession] 全局接管
  ///
  /// 因为返回进小窗后本控制器已经被销毁，收不到原生事件，
  /// 所以这里不做实现，避免「页面存活时处理一次、销毁后又处理一次」的重复。
  @override
  void onFloatingTap() {}

  @override
  void onFloatingClosed() {}

  /// 页面返回时的处理
  ///
  /// - 手机端：进入悬浮小窗后正常返回上一页（不是退到桌面），
  ///   视频实例由原生播放器持有，画面继续在小窗里播，不中断。
  /// - TV 端：不启用悬浮窗，直接返回
  Future<void> handleBackPressed() async {
    if (_disposed ||
        _closingLiveRoom ||
        _enteringFloating ||
        fullScreenTransitioning.value) {
      return;
    }
    if (await nativePlayer.dismissPlayerOverlay()) return;
    if (_disposed || _closingLiveRoom || _enteringFloating) return;
    if (fullScreenState.value) {
      exitFull();
      return;
    }
    if (floatingEnabled && liveStatus.value) {
      final entered = await enterFloatingWindow();
      // 等待手动开窗时若已由切后台完成交接，则无需再次返回。
      if (!entered && isPlayerHandedOver) return;
      if (_disposed || _closingLiveRoom) return;
    }
    Get.back();
  }

  /// 读取SC
  void getSuperChatMessage() async {
    if (isBackground || _disposed) return;
    final generation = _playbackGeneration;
    try {
      final sc = await _playbackRequests.run(() =>
          site.liveSite.getSuperChatMessage(roomId: detail.value!.roomId));
      if (!_isPlaybackCurrent(generation) || isBackground) return;
      _addSuperChats(
          sc.toList()..sort((a, b) => a.startTime.compareTo(b.startTime)));
    } catch (e) {
      if (!_isPlaybackCurrent(generation)) return;
      Log.logPrint(e);
      addSysMsg("SC读取失败");
    }
  }

  void _addSuperChats(List<LiveSuperChatMessage> incoming) {
    final additions = <Map<String, Object>>[];
    final newMessages = <LiveSuperChatMessage>[];
    for (final sc in incoming) {
      final start = sc.startTime.millisecondsSinceEpoch;
      // 首次拉取、刷新和实时弹幕可能包含同一条留言。
      final key = (start, sc.price, sc.userName, sc.message);
      if (!_superChatKeys.add(key)) continue;
      newMessages.add(sc);
      additions.add({
        'key': _superChatKeys.length.toString(),
        'color': sc.backgroundColor,
        'message': sc.message,
        'userName': sc.userName,
        'price': sc.price,
        'face': sc.face,
        'startTime': start,
      });
    }
    if (additions.isEmpty) return;
    _nativeSuperChats = [..._nativeSuperChats, ...additions];
    superChats.addAll(newMessages);
  }

  /// 添加历史记录
  void addHistory() {
    final room = detail.value;
    if (room == null) return;
    unawaited(DBService.instance.recordRoomVisit(
      siteId: site.id,
      roomId: roomId,
      userName: room.userName,
      avatar: room.userAvatar,
    ));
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
  }

  /// 取消关注用户
  void removeFollowUser() async {
    var id = "${site.id}_$roomId";
    DBService.instance.deleteFollow(id);
    followed.value = false;
    EventBus.instance.emit(Constant.kUpdateFollow, id);
  }

  Future<void> share() async {
    final url = detail.value?.url;
    if (url == null || url.isEmpty) return;
    try {
      await Clipboard.setData(ClipboardData(text: url));
      _showToast("已复制直播间链接");
    } catch (e) {
      Log.logPrint(e);
      _showToast("复制链接失败");
      return;
    }
    if (_disposed) return;
    try {
      await SharePlus.instance.share(ShareParams(uri: Uri.parse(url)));
    } catch (e) {
      Log.logPrint(e);
      _showToast("链接已复制，暂时无法打开分享");
    }
  }

  void copyUrl() {
    unawaited(share());
  }

  bool _copyingPlayUrl = false;
  bool _choosingDirectLink = false;
  LiveRequestScope? _directLinkScope;

  int _invalidatePlaybackGeneration() {
    _playbackGeneration++;
    _cancelBackgroundLiveStatusCheck();
    _playbackRequests.cancel();
    _playbackRequests = LiveRequestScope();
    _cancelDirectLinkRequest();
    return _playbackGeneration;
  }

  void _cancelDirectLinkRequest() {
    _directLinkScope?.cancel();
    if (_choosingDirectLink) {
      unawaited(nativePlayer
          .showPlayerDialog('dismissDirectLinkQuality')
          .then<void>((_) {}, onError: (Object _) {}));
    }
  }

  Future<LivePlayQuality?> _chooseDouyuDirectLinkQuality({
    required List<LivePlayQuality> qualities,
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent()) return null;
    _choosingDirectLink = true;
    try {
      final index = await nativePlayer.showPlayerDialog('directLinkQuality', {
        'items': [
          for (final quality in qualities) '复制${quality.quality}直链',
        ],
      });
      if (!isCurrent() || index is! int) return null;
      if (index < 0 || index >= qualities.length) return null;
      return qualities[index];
    } finally {
      _choosingDirectLink = false;
    }
  }

  Future<void> copyPlayUrl() async {
    if (_copyingPlayUrl) {
      _showToast(
          "\u6b63\u5728\u83b7\u53d6\u64ad\u653e\u76f4\u94fe\uff0c\u8bf7\u7a0d\u5019");
      return;
    }
    if (_disposed ||
        _closingLiveRoom ||
        !liveStatus.value ||
        detail.value == null ||
        isPlayerHandedOver) {
      _showToast(
          "\u5f53\u524d\u6ca1\u6709\u53ef\u7528\u7684\u64ad\u653e\u5730\u5740");
      return;
    }
    _copyingPlayUrl = true;
    final generation = _playbackGeneration;
    final revision = _sourceRevision;
    final selectedSite = site;
    final selectedRoom = roomId;
    final roomDetail = detail.value!;
    final scope = LiveRequestScope();
    _directLinkScope = scope;
    final account = DouyuAccountService.instance;
    final douyuAccountEpoch = account.accountEpoch;
    bool isCurrent() =>
        _isPlaybackCurrent(generation) &&
        !_disposed &&
        !_closingLiveRoom &&
        !isPlayerHandedOver &&
        revision == _sourceRevision &&
        identical(site, selectedSite) &&
        roomId == selectedRoom &&
        (selectedSite.liveSite is! DouyuSite ||
            douyuAccountEpoch == account.accountEpoch);
    var copying = false;
    try {
      final sourceUrl = await nativePlayer.getCurrentUrl();
      if (!isCurrent()) return;
      if (sourceUrl == null || sourceUrl.isEmpty) {
        _showToast(
            "\u5f53\u524d\u6ca1\u6709\u53ef\u7528\u7684\u64ad\u653e\u5730\u5740");
        return;
      }
      final liveSite = selectedSite.liveSite;
      if (liveSite is DouyuSite) {
        if (!account.hasAuth.value) account.requireProjectionSession();
        final qualities =
            qualites.where((item) => item.data is DouyuPlayData).toList();
        if (qualities.isEmpty) {
          _showToast('当前没有可用的斗鱼直链画质，请刷新直播间');
          return;
        }
        final quality = await _chooseDouyuDirectLinkQuality(
          qualities: qualities,
          isCurrent: isCurrent,
        );
        if (!isCurrent() || quality == null) return;
        _showToast('正在获取${quality.quality}直链…');
        final playUrl = await scope
            .run(() => account.getProjectionPlayUrls(
                  roomId: roomDetail.roomId,
                  quality: quality,
                ))
            .timeout(const Duration(seconds: 20));
        if (!isCurrent()) return;
        if (playUrl.urls.isEmpty) {
          _showToast('无法读取播放地址');
          return;
        }
        copying = true;
        await Clipboard.setData(ClipboardData(text: playUrl.urls.first));
        if (isCurrent()) {
          _showToast('已复制斗鱼 ${quality.quality} FLV 直链，请尽快使用');
        }
        return;
      }

      if (currentQuality < 0 || currentQuality >= qualites.length) {
        _showToast(
            "\u5f53\u524d\u6ca1\u6709\u53ef\u7528\u7684\u64ad\u653e\u753b\u8d28");
        return;
      }
      final quality = qualites[currentQuality];
      _showToast("\u6b63\u5728\u83b7\u53d6\u64ad\u653e\u76f4\u94fe\u2026");
      final playUrl = await scope.run(() async {
        if (liveSite is BiliBiliSite) {
          return liveSite.getCastPlayUrlsByRoomId(
              roomId: roomDetail.roomId, quality: quality);
        }
        final currentDetail = liveSite is KuaishouSite
            ? await liveSite.getRoomDetail(roomId: roomDetail.roomId)
            : roomDetail;
        return liveSite.getPlayUrls(detail: currentDetail, quality: quality);
      }).timeout(const Duration(seconds: 20));
      if (!isCurrent()) return;
      if (playUrl.urls.isEmpty) {
        _showToast("\u65e0\u6cd5\u8bfb\u53d6\u64ad\u653e\u5730\u5740");
        return;
      }
      final actualUrl = await nativePlayer.getCurrentUrl();
      if (!isCurrent() || actualUrl != sourceUrl) {
        if (isCurrent()) {
          _showToast(
              "\u64ad\u653e\u7ebf\u8def\u5df2\u53d8\u5316\uff0c\u8bf7\u91cd\u65b0\u83b7\u53d6\u76f4\u94fe");
        }
        return;
      }
      copying = true;
      await Clipboard.setData(ClipboardData(text: playUrl.urls.first));
      if (isCurrent()) {
        _showToast("\u5df2\u590d\u5236\u64ad\u653e\u76f4\u94fe");
      }
    } on TimeoutException {
      if (isCurrent()) {
        _showToast(
            "\u83b7\u53d6\u64ad\u653e\u76f4\u94fe\u8d85\u65f6\uff0c\u8bf7\u7a0d\u540e\u91cd\u8bd5");
      }
    } on CoreError catch (error) {
      if (isCurrent()) {
        final message = error.message;
        _showToast((message.contains('画质') ||
                    message.contains('清晰度') ||
                    message.contains('授权')) &&
                !message.contains('://') &&
                !message.contains('\n')
            ? message.replaceAll('\u6295\u5c4f', '\u76f4\u94fe')
            : "\u65e0\u6cd5\u8bfb\u53d6\u64ad\u653e\u5730\u5740\uff0c\u8bf7\u68c0\u67e5\u7f51\u7edc\u6216\u5f53\u524d\u6e05\u6670\u5ea6");
      }
    } catch (_) {
      if (isCurrent()) {
        _showToast(copying
            ? "\u590d\u5236\u64ad\u653e\u76f4\u94fe\u5931\u8d25\uff0c\u8bf7\u91cd\u8bd5"
            : "\u65e0\u6cd5\u8bfb\u53d6\u64ad\u653e\u5730\u5740\uff0c\u8bf7\u7a0d\u540e\u91cd\u8bd5");
      }
    } finally {
      scope.cancel();
      if (identical(_directLinkScope, scope)) _directLinkScope = null;
      _copyingPlayUrl = false;
    }
  }

  void showDanmuSettingsSheet() =>
      unawaited(nativePlayer.showPlayerDialog('settings'));
  void showPlayerSettingsSheet() => showDanmuSettingsSheet();
  void showQualitySheet() =>
      unawaited(nativePlayer.showPlayerDialog('quality'));
  void showPlayUrlsSheet() => unawaited(nativePlayer.showPlayerDialog('line'));

  Future<void> showDanmuShield() async {
    final settings = AppSettingsController.instance;
    final result = await nativePlayer
        .showPlayerDialog('shield', {'keywords': settings.shieldList.toList()});
    if (_disposed || result is! List) return;
    final updated = result.whereType<String>().toSet();
    for (final old in settings.shieldList.toList()) {
      if (!updated.contains(old)) settings.removeShieldList(old);
    }
    for (final keyword in updated) {
      settings.addShieldList(keyword);
    }
  }

  Future<void> showAutoExitSheet() async {
    if (AppSettingsController.instance.autoExitEnable.value &&
        !delayAutoExit.value) {
      _showToast('已设置了全局定时关闭');
      return;
    }
    await nativePlayer.showPlayerDialog('autoExitSettings',
        {'enabled': autoExitEnable.value, 'minutes': autoExitMinutes.value});
  }

  void _showToast(String text) {
    unawaited(nativePlayer.showPlayerToast(text).catchError((e) {
      Log.logPrint(e);
    }));
  }

  void openNaviteAPP() async {
    final room = detail.value;
    if (room == null) return;
    if (site.id == Constant.kKuaishou) {
      final url = KuaishouLiveLink.publicRoomUri(room.roomId);
      if (url != null) {
        try {
          if (await launchUrlString(url.toString(),
              mode: LaunchMode.externalApplication)) {
            return;
          }
        } catch (e) {
          Log.logPrint(e);
        }
      }
      _showToast("无法打开快手直播间");
      return;
    }
    var naviteUrl = "";
    var webUrl = "";
    if (site.id == Constant.kBiliBili) {
      naviteUrl = "bilibili://live/${detail.value?.roomId}";
      webUrl = "https://live.bilibili.com/${detail.value?.roomId}";
    } else if (site.id == Constant.kDouyin) {
      var args = detail.value?.danmakuData as DouyinDanmakuArgs;
      naviteUrl = "snssdk1128://webcast_room?room_id=${args.roomId}";
      webUrl = "https://live.douyin.com/${args.webRid}";
    } else if (site.id == Constant.kHuya) {
      var args = detail.value?.danmakuData as HuyaDanmakuArgs;
      naviteUrl =
          "yykiwi://homepage/index.html?banneraction=https%3A%2F%2Fdiy-front.cdn.huya.com%2Fzt%2Ffrontpage%2Fcc%2Fupdate.html%3Fhyaction%3Dlive%26channelid%3D${args.subSid}%26subid%3D${args.subSid}%26liveuid%3D${args.subSid}%26screentype%3D1%26sourcetype%3D0%26fromapp%3Dhuya_wap%252Fclick%252Fopen_app_guide%26&fromapp=huya_wap/click/open_app_guide";
      webUrl = "https://www.huya.com/${detail.value?.roomId}";
    } else if (site.id == Constant.kDouyu) {
      naviteUrl =
          "douyulink://?type=90001&schemeUrl=douyuapp%3A%2F%2Froom%3FliveType%3D0%26rid%3D${detail.value?.roomId}";
      webUrl = "https://www.douyu.com/${detail.value?.roomId}";
    }
    try {
      await launchUrlString(naviteUrl, mode: LaunchMode.externalApplication);
    } catch (e) {
      Log.logPrint(e);
      _showToast("无法打开APP，将使用浏览器打开");
      await launchUrlString(webUrl, mode: LaunchMode.externalApplication);
    }
  }

  void resetRoom(Site site, String roomId,
      {bool fromFloating = false, String? avatar}) async {
    if (_disposed ||
        _closingLiveRoom ||
        (!fromFloating && this.site == site && this.roomId == roomId)) {
      return;
    }

    _backgroundPlaybackSuspended = false;
    _backgroundPlaybackExplicitlyStopped = false;
    _backgroundAudioEnabled = false;
    final generation = _invalidatePlaybackGeneration();
    _shouldAdoptStream = false;
    _cancelUrlRefresh();
    _douyinWebFallbackAttempted = false;
    _douyinWebLineStart = null;
    _douyinWebLinesRequested = false;
    _douyinWebLinesRequest = null;
    rxSite.value = site;
    rxRoomId.value = roomId;
    _entryAvatar = _resolveEntryAvatar(avatar);

    // 新房间加载失败时，也不能继续展示上一位主播的资料和播放线路。
    detail.value = null;
    roomPopularity.value = 0;
    detailLoaded.value = false;
    liveStatus.value = false;
    coverUrl.value = '';
    followed.value = DBService.instance.getFollowExist('${site.id}_$roomId');
    qualites.clear();
    playUrls.clear();
    currentQuality = -1;
    currentQualityInfo.value = '';
    currentLineIndex = -1;
    currentLineInfo.value = '';
    error = null;
    loadError.value = false;

    // 切房时同步取消尚未发送的全屏批次。
    clearDanmakuBatch();
    liveDanmaku.stop();
    _cancelChatTimer();
    messages.clear();
    _superChatKeys.clear();
    _nativeSuperChats = const [];
    superChats.clear();

    unawaited(nativePlayer.clearFullscreenDanmaku().catchError((e) {
      Log.logPrint(e);
    }));
    // 重新设置LiveDanmaku
    liveDanmaku = site.liveSite.getDanmaku();

    _resetPlaybackRecovery();
    playingLineIndex.value = -1;
    lineConnecting.value = false;
    _requestedQuality = null;
    _lineSelection = null;
    // 切换房间时清理自愈状态
    _retryTimer?.cancel();
    _retryTimer = null;
    _refreshFailCount = 0;
    _refreshingPlayUrl = false;
    mediaErrorRetryCount = 0;
    stopHealthCheck();

    if (fromFloating) {
      // 资料切到新主播后接管小窗现有流，不停止正在播放的新房间。
      _restoreFromFloating();
      return;
    }

    // 停止播放
    await nativePlayer.exitFloating();
    if (!_isPlaybackCurrent(generation)) return;
    await _resetPlayerForFreshEntry();
    if (!_isPlaybackCurrent(generation)) return;

    // 刷新信息
    loadData();
  }

  void copyErrorDetail() {
    Utils.copyToClipboard('''直播平台：${rxSite.value.name}
房间号：${rxRoomId.value}
错误信息：
${error?.toString()}
----------------
${error is Error ? (error as Error).stackTrace : ""}''');
    _showToast("已复制错误信息");
  }

  Future<void> _startBackgroundAudio() async {
    if (_disposed ||
        _closingLiveRoom ||
        isBackground ||
        _backgroundAudioEnabled) {
      return;
    }
    final generation = _playbackGeneration;
    _backgroundAudioEnabled = true;
    try {
      final started = await nativePlayer.startBackgroundPlayback(
        siteId: site.id,
        roomId: roomId,
        title: detail.value?.title ?? '直播间',
        artist: '$displayUserName · ${site.name}',
        avatarUrl: detail.value?.userAvatar ?? '',
      );
      if (!started) _handleBackgroundAudioStartFailure(generation);
    } catch (e) {
      Log.logPrint(e);
      _handleBackgroundAudioStartFailure(generation);
    }
  }

  void _handleBackgroundAudioStartFailure(int generation) {
    if (!_isPlaybackCurrent(generation) || !_backgroundAudioEnabled) return;
    _backgroundAudioEnabled = false;
    if (isBackground) {
      _stopBackgroundPlaybackStream();
    } else {
      _showToast('暂时无法后台听播，请等待直播开始后重试');
    }
  }

  bool get _shouldCheckBackgroundLiveStatus =>
      isBackground &&
      _backgroundAudioEnabled &&
      _canResumePlayback &&
      !_recoveryStopped &&
      detail.value?.isRecord != true;

  Future<bool> _readLiveStatus(
    LiveRequestScope requests,
    Site targetSite,
    String targetRoomId,
  ) =>
      requests.run(
        () => targetSite.liveSite.getLiveStatus(roomId: targetRoomId),
        timeout: const Duration(seconds: 10),
      );

  /// 不依赖平台推送；也覆盖服务器仍返回占位流、未主动断开的下播场景。
  void _scheduleBackgroundLiveStatusCheck({bool immediate = false}) {
    _backgroundLiveStatusTimer?.cancel();
    _backgroundLiveStatusTimer = null;
    if (!_shouldCheckBackgroundLiveStatus) return;
    final generation = _playbackGeneration;
    final revision = _backgroundLiveStatusRevision;
    _backgroundLiveStatusTimer = Timer(
        immediate ? Duration.zero : const Duration(seconds: 60), () async {
      _backgroundLiveStatusTimer = null;
      await _checkBackgroundLiveStatus();
      if (_isPlaybackCurrent(generation) &&
          revision == _backgroundLiveStatusRevision) {
        _scheduleBackgroundLiveStatusCheck();
      }
    });
  }

  Future<void> _checkBackgroundLiveStatus({bool force = false}) async {
    if (!_shouldCheckBackgroundLiveStatus) return;
    final pending = _backgroundLiveStatusRequest;
    if (pending != null) return pending;
    if (!force &&
        _backgroundLiveStatusCooldown.isRunning &&
        _backgroundLiveStatusCooldown.elapsed < const Duration(seconds: 10)) {
      return;
    }
    final generation = _playbackGeneration;
    final targetSite = site;
    final targetRoomId = roomId;
    final scope = LiveRequestScope();
    _backgroundLiveStatusScope = scope;
    _backgroundLiveStatusCooldown
      ..reset()
      ..start();
    late final Future<void> request;
    request = () async {
      try {
        final live = await _readLiveStatus(scope, targetSite, targetRoomId);
        if (!_isPlaybackCurrent(generation) ||
            !_shouldCheckBackgroundLiveStatus ||
            !identical(_backgroundLiveStatusScope, scope)) {
          return;
        }
        if (!live) {
          liveStatus.value = false;
          _finishBackgroundPlayback('主播已下播');
        }
      } catch (e) {
        // 超时或接口异常只表示未知，不能据此把短暂断网当成下播。
        if (!scope.isCancelled) Log.d('暂时无法确认后台直播状态：$e');
      } finally {
        scope.cancel();
        if (identical(_backgroundLiveStatusScope, scope)) {
          _backgroundLiveStatusScope = null;
        }
        if (identical(_backgroundLiveStatusRequest, request)) {
          _backgroundLiveStatusRequest = null;
        }
      }
    }();
    _backgroundLiveStatusRequest = request;
    return request;
  }

  void _cancelBackgroundLiveStatusCheck() {
    _backgroundLiveStatusRevision++;
    _backgroundLiveStatusTimer?.cancel();
    _backgroundLiveStatusTimer = null;
    _backgroundLiveStatusScope?.cancel();
    _backgroundLiveStatusScope = null;
    _backgroundLiveStatusRequest = null;
    _backgroundLiveStatusCooldown.stop();
  }

  void _finishBackgroundPlayback(String message) {
    _stopBackgroundPlaybackStream(explicitStop: true);
    _recoveryStopped = true;
    buffering.value = false;
    playingLineIndex.value = -1;
    lineConnecting.value = false;
    errorMsg.value = message;
    unawaited(WakelockPlus.disable());
    syncNativePage();
    Log.d('后台听播已停止：$message');
  }

  void _suspendBackgroundPlayback() {
    if (_disposed ||
        isBackground ||
        isPlayerHandedOver ||
        isFloating.value ||
        FloatingSession.instance.isFloating.value) {
      return;
    }
    isBackground = true;
    if (!_backgroundAudioEnabled) {
      _stopBackgroundPlaybackStream();
    }
    _resumeAutoExitCountdown();
    _pausePageUpdates();
    syncNativePage();
    _scheduleBackgroundLiveStatusCheck(immediate: true);
  }

  void _pausePageUpdates() {
    clearDanmakuBatch();
    _cancelDouyinResolutionCheck();
    _douyinWebConfirmationTimer?.cancel();
    _douyinWebConfirmationTimer = null;
    _backgroundDanmakuStop = liveDanmaku.stop().catchError((Object e) {
      Log.logPrint(e);
    });
    _liveDurationTimer?.cancel();
    _cancelChatTimer();
    unawaited(nativePlayer.clearFullscreenDanmaku().catchError((e) {
      Log.logPrint(e);
    }));
    unawaited(WakelockPlus.disable());
  }

  void _resumeBackgroundPlayback() {
    if (_disposed || !isBackground || _closingLiveRoom || isPlayerHandedOver) {
      return;
    }
    _cancelBackgroundLiveStatusCheck();
    // 回到播放页结束本次听播，下次离开时重新判断小窗设置。
    _backgroundAudioEnabled = false;
    if (_backgroundPlaybackExplicitlyStopped) {
      isBackground = false;
      syncNativePage();
      return;
    }
    final streamStopped = _backgroundPlaybackSuspended;
    _backgroundPlaybackSuspended = false;
    isBackground = false;
    _flushNativeMessages();
    _resumeAutoExitCountdown();
    if (streamStopped) {
      _shouldAdoptStream = false;
      refreshRoom();
    } else {
      _resumePageUpdates();
    }
    syncNativePage();
  }

  void _resumePageUpdates() {
    unawaited(_resumeForegroundChat());
    startLiveDurationTimer();
    unawaited(_restorePlaybackWakelock());
    unawaited(_ensureDouyinWebLines());
    _scheduleDouyinResolutionCheck();
  }

  void _stopBackgroundPlaybackStream({bool explicitStop = false}) {
    _backgroundAudioEnabled = false;
    if (explicitStop) _backgroundPlaybackExplicitlyStopped = true;
    _backgroundPlaybackSuspended = true;
    _invalidatePlaybackGeneration();
    _resetPlaybackRecovery();
    _cancelUrlRefresh();
    stopHealthCheck();
    autoExitTimer?.cancel();
    unawaited(nativePlayer.stop().catchError((e) {
      Log.logPrint(e);
    }));
  }

  @override
  void onPlaybackStopped(NativePlayerEvent event) {
    if (_disposed ||
        isPlayerHandedOver ||
        isFloating.value ||
        event.siteId != site.id ||
        event.roomId != roomId) {
      return;
    }
    _stopBackgroundPlaybackStream(explicitStop: true);
    buffering.value = false;
    unawaited(WakelockPlus.disable());
    syncNativePage();
  }

  Future<void> _resumeForegroundChat() async {
    try {
      final generation = _playbackGeneration;
      await _backgroundDanmakuStop;
      if (!_isPlaybackCurrent(generation) ||
          isBackground ||
          !detailLoaded.value ||
          (site.id == Constant.kKuaishou && !liveStatus.value)) {
        return;
      }
      initDanmau();
      await liveDanmaku.start(detail.value?.danmakuData);
    } catch (e) {
      Log.logPrint(e);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _suspendBackgroundPlayback();
    } else if (state == AppLifecycleState.resumed) {
      _resumeBackgroundPlayback();
    }
  }

  // 用于启动开播时长计算和更新的函数
  void startLiveDurationTimer() {
    if (isBackground) return;
    _liveDurationTimer?.cancel();
    _liveDurationTimer = null;

    final startTimeStamp = int.tryParse(detail.value?.showTime?.trim() ?? "");
    final currentTimeStamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // 未开播或缺少有效开播时间时隐藏时长，不显示占位值。
    if (!(detail.value?.status ?? false) ||
        startTimeStamp == null ||
        startTimeStamp <= 0 ||
        startTimeStamp > currentTimeStamp) {
      liveDuration.value = "";
      return;
    }

    void updateLiveDuration() {
      final currentTimeStamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final durationInSeconds = currentTimeStamp - startTimeStamp;
      if (durationInSeconds < 0) {
        liveDuration.value = "";
        return;
      }

      final hours = durationInSeconds ~/ 3600;
      final minutes = (durationInSeconds % 3600) ~/ 60;
      final seconds = durationInSeconds % 60;

      liveDuration.value =
          '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }

    updateLiveDuration();
    _liveDurationTimer =
        Timer.periodic(const Duration(seconds: 1), (_) => updateLiveDuration());
  }

  @override
  void onClose() {
    _invalidatePlaybackGeneration();
    _disposed = true;
    if (FloatingSession.instance.onRestoreRoomPage ==
        _restoreRoomFromFloating) {
      FloatingSession.instance.onRestoreRoomPage = null;
    }
    _nativeRoomWorker?.dispose();
    _nativeFollowWorker?.dispose();
    _historyLiveStatus.dispose();
    _cancelChatTimer();
    messages.clear();
    _cancelDouyinResolutionCheck();
    _clearPendingDouyinWebSwitch();
    _stablePlaybackTimer?.cancel();
    _retryTimer?.cancel();
    _cancelUrlRefresh();
    WidgetsBinding.instance.removeObserver(this);
    autoExitTimer?.cancel();

    stopHealthCheck();
    liveDanmaku.stop();
    _liveDurationTimer?.cancel(); // 页面关闭时取消定时器

    // 播放器的唯一释放路径在父类：先关闭原生页，再按小窗所有权释放。
    super.onClose();
  }
}

/// 不包含签名和画质路径，切画质时保持同一 CDN/传输协议。
class _PlaybackLineSelection {
  final int index;
  final String host;
  final String protocol;
  final bool webSource;
  const _PlaybackLineSelection(
      this.index, this.host, this.protocol, this.webSource);
  factory _PlaybackLineSelection.fromUrl(int index, String url,
      {bool webSource = false}) {
    final uri = Uri.tryParse(url);
    return _PlaybackLineSelection(
        index, uri?.host ?? '', _protocol(uri), webSource);
  }
  bool matches(String url) {
    final uri = Uri.tryParse(url);
    return uri != null && uri.host == host && _protocol(uri) == protocol;
  }

  static String _protocol(Uri? uri) {
    final path = uri?.path.toLowerCase() ?? '';
    if (path.contains('.flv')) return 'flv';
    if (path.contains('.m3u8')) return 'hls';
    return uri?.scheme ?? '';
  }
}

class _PlaybackSelectionUnavailable implements Exception {
  final String message;
  const _PlaybackSelectionUnavailable(this.message);
  @override
  String toString() => message;
}

/// 自动尝试网页线路时，只保留原选中项，不替换房间详情与弹幕参数。
class _DouyinLineBackup {
  final int revision;
  final int index;
  final _PlaybackLineSelection? selection;
  const _DouyinLineBackup(this.revision, this.index, this.selection);
}
