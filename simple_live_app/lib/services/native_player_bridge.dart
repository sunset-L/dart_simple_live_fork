import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart';
import 'package:simple_live_core/simple_live_core.dart';

/// 原生播放器事件
enum NativePlayerEventType {
  buffering,
  playing,
  completed,
  error,
  videoSize,
  floatingTap,
  floatingClosed,
  playbackNotificationTap,
  playbackStopped,

  /// 小窗还在、Dart 侧刚重新订阅：说明是「退到桌面再回来」的场景，
  /// 需要把 FloatingSession 的状态补回来。
  floatingRestored,
  floatingSuspended,

  /// 播放参数更新（分辨率 / 码率 / 帧率等）
  ///
  /// 只有面板打开时原生端才会发这个事件；关闭后不再产生。
  metrics,
}

/// 当前播放流的技术参数
///
/// 数值来自**这条流本身**的实测统计，不是用户选择的清晰度标签：
/// - 分辨率：ExoPlayer 解码出的真实视频尺寸；
/// - 码率：统计 HTTP 实际下载字节 / 时间（含音频与容器开销）；
/// - 帧率：统计实际渲染出的帧数 / 时间。
///
/// 直播流的 Format 里 bitrate/frameRate 基本都是 -1，
/// 所以不能直接读，必须实测——这也是这几个值要等一两秒才出现的原因。
class PlaybackMetrics {
  /// 视频宽（像素）
  final int width;

  /// 视频高（像素）
  final int height;

  /// 实测整条流码率（bps），0 表示还在采样
  final int videoBitrate;

  /// 实测帧率，0 表示还在采样
  final double frameRate;

  /// 视频编码，如 avc1.640028 / hvc1.1.6.L120
  final String videoCodec;

  /// 音频编码
  final String audioCodec;

  /// 声道数
  final int audioChannels;

  /// 音频采样率（Hz）
  final int audioSampleRate;

  /// 码率是否为实测值（false 表示仍是取样中或仅为标称值）
  final bool bitrateMeasured;

  /// 帧率是否为实测值
  final bool frameRateMeasured;

  /// 当前播放地址
  final String url;

  const PlaybackMetrics({
    this.width = 0,
    this.height = 0,
    this.videoBitrate = 0,
    this.frameRate = 0,
    this.videoCodec = "",
    this.audioCodec = "",
    this.audioChannels = 0,
    this.audioSampleRate = 0,
    this.bitrateMeasured = false,
    this.frameRateMeasured = false,
    this.url = "",
  });

  /// 分辨率文案，如 1920×1080
  String get resolutionText {
    if (width <= 0 || height <= 0) {
      return "识别中…";
    }
    return "$width×$height";
  }

  /// 帧率文案
  String get frameRateText {
    if (!frameRateMeasured || frameRate <= 0) {
      return "采样中…";
    }
    if ((frameRate - frameRate.roundToDouble()).abs() < 0.05) {
      return "${frameRate.round()} fps";
    }
    return "${frameRate.toStringAsFixed(1)} fps";
  }

  /// 码率文案
  String get videoBitrateText {
    if (!bitrateMeasured || videoBitrate <= 0) {
      return "采样中…";
    }
    if (videoBitrate >= 1000 * 1000) {
      return "${(videoBitrate / 1000 / 1000).toStringAsFixed(2)} Mbps";
    }
    return "${(videoBitrate / 1000).toStringAsFixed(0)} kbps";
  }

  /// 音频描述，如 AAC / 2 声道 / 48.0 kHz
  String get audioText {
    final parts = <String>[];
    if (audioCodec.isNotEmpty) {
      parts.add(audioCodec.split('.').first);
    }
    if (audioChannels > 0) {
      parts.add("$audioChannels 声道");
    }
    if (audioSampleRate > 0) {
      parts.add("${(audioSampleRate / 1000).toStringAsFixed(1)} kHz");
    }
    if (parts.isEmpty) {
      return "未知";
    }
    return parts.join(" / ");
  }

  static PlaybackMetrics fromMap(Map raw) {
    int asInt(String key) => (raw[key] as num?)?.toInt() ?? 0;
    bool asBool(String key) => raw[key] == true;
    return PlaybackMetrics(
      width: asInt("width"),
      height: asInt("height"),
      videoBitrate: asInt("videoBitrate"),
      frameRate: (raw["frameRate"] as num?)?.toDouble() ?? 0,
      videoCodec: raw["videoCodec"]?.toString() ?? "",
      audioCodec: raw["audioCodec"]?.toString() ?? "",
      audioChannels: asInt("audioChannels"),
      audioSampleRate: asInt("audioSampleRate"),
      bitrateMeasured: asBool("bitrateMeasured"),
      frameRateMeasured: asBool("frameRateMeasured"),
      url: raw["url"]?.toString() ?? "",
    );
  }
}

class NativePlayerEvent {
  final NativePlayerEventType type;
  final bool? boolValue;
  final String? stringValue;
  final int? width;
  final int? height;
  final String? siteId;
  final String? roomId;

  /// 原生侧按 SAR 修正后的真实显示宽高比（仅 [NativePlayerEventType.videoSize] 有值）。
  ///
  /// 布局必须优先用它，而不是 `width / height`：
  /// 变形宽银幕流 `pixelWidthHeightRatio != 1` 时直接相除会明显偏差。
  final double? aspectRatio;

  /// 仅 [NativePlayerEventType.metrics] 有值
  final PlaybackMetrics? metrics;

  const NativePlayerEvent({
    required this.type,
    this.boolValue,
    this.stringValue,
    this.width,
    this.height,
    this.siteId,
    this.roomId,
    this.aspectRatio,
    this.metrics,
  });

  static NativePlayerEvent? fromMap(dynamic raw) {
    if (raw is! Map) {
      return null;
    }
    final type = raw["type"]?.toString();
    switch (type) {
      case "buffering":
        return NativePlayerEvent(
          type: NativePlayerEventType.buffering,
          boolValue: raw["value"] == true,
        );
      case "playing":
        return NativePlayerEvent(
          type: NativePlayerEventType.playing,
          boolValue: raw["value"] == true,
        );
      case "completed":
        return const NativePlayerEvent(type: NativePlayerEventType.completed);
      case "error":
        return NativePlayerEvent(
          type: NativePlayerEventType.error,
          stringValue: raw["value"]?.toString() ?? "播放错误",
        );
      case "videoSize":
        final aspect = (raw["aspectRatio"] as num?)?.toDouble();
        return NativePlayerEvent(
          type: NativePlayerEventType.videoSize,
          width: (raw["width"] as num?)?.toInt(),
          height: (raw["height"] as num?)?.toInt(),
          aspectRatio: (aspect != null && aspect > 0) ? aspect : null,
        );
      case "floatingTap":
        return const NativePlayerEvent(type: NativePlayerEventType.floatingTap);
      case "playbackNotificationTap":
        return const NativePlayerEvent(
            type: NativePlayerEventType.playbackNotificationTap);
      case "playbackStopped":
        return NativePlayerEvent(
          type: NativePlayerEventType.playbackStopped,
          siteId: raw['siteId']?.toString(),
          roomId: raw['roomId']?.toString(),
        );
      case "floatingClosed":
        return const NativePlayerEvent(
          type: NativePlayerEventType.floatingClosed,
        );
      case "floatingSuspended":
        return NativePlayerEvent(
          type: NativePlayerEventType.floatingSuspended,
          boolValue: raw["value"] == true,
        );
      case "floatingRestored":
        return const NativePlayerEvent(
          type: NativePlayerEventType.floatingRestored,
        );
      case "metrics":
        return NativePlayerEvent(
          type: NativePlayerEventType.metrics,
          metrics: PlaybackMetrics.fromMap(raw),
        );
      default:
        return null;
    }
  }
}

/// 小窗弹幕条目
///
/// 只保留原生渲染必需的文本、颜色及平台标识。字号、不透明度、字重、
/// 显示区域、滚动速度等属于**全局样式**，通过
/// [NativePlayerBridge.setFloatingDanmakuOptions] 一次性同步，
/// 不跟每条弹幕重复传输。
class FloatingDanmakuItem {
  const FloatingDanmakuItem({
    required this.text,
    required this.color,
    this.siteId = '',
  });

  /// 弹幕文本
  final String text;

  /// 文字颜色，ARGB 整数（与 `Color.value` 一致）
  final int color;

  /// 表情名称按来源平台解析，避免同名表情跨平台替换。
  final String siteId;

  // 同一批通常来自一个平台。按连续相同内容编码，关闭合并时原生按次数展开。
  static List<Object> encodeBatch(List<FloatingDanmakuItem> items) {
    if (items.isEmpty) return const [];
    final site = items.first.siteId;
    final result = <Object>[site];
    for (var i = 0; i < items.length;) {
      final item = items[i];
      if (item.siteId != site) {
        return items
            .map((e) => {'text': e.text, 'color': e.color, 'siteId': e.siteId})
            .toList(growable: false);
      }
      var end = i + 1;
      while (end < items.length &&
          items[end].color == item.color &&
          items[end].text == item.text &&
          items[end].siteId == site) {
        end++;
      }
      result
        ..add(item.text)
        ..add(item.color)
        ..add(end - i);
      i = end;
    }
    return result;
  }
}

/// 设备媒体音量的真实档位，不是播放器内部增益。
class SystemVolumeState {
  const SystemVolumeState({
    required this.currentIndex,
    required this.maxIndex,
  });

  final int currentIndex;
  final int maxIndex;

  double get volume => maxIndex > 0 ? currentIndex / maxIndex : 0.0;

  factory SystemVolumeState.fromMap(Map<String, dynamic>? data) {
    final current = data?["currentIndex"];
    final maximum = data?["maxIndex"];
    if (current is! int ||
        maximum is! int ||
        maximum < 0 ||
        current < 0 ||
        current > maximum) {
      throw const FormatException("系统音量档位无效");
    }
    return SystemVolumeState(currentIndex: current, maxIndex: maximum);
  }
}

/// 原生播放器桥接
///
/// 对应 Android 侧 `NativePlayerManager`。
/// 全应用只有一个原生播放器实例，播放页和悬浮窗共用同一条流，
/// 因此「页面 → 悬浮窗」切换不需要重新取流。
class NativePlayerBridge {
  NativePlayerBridge._() {
    _method.setMethodCallHandler((call) async {
      if (call.method == 'cancelCastSources') {
        final arguments = call.arguments;
        if (arguments is Map) {
          _castRequests.remove(arguments['requestId'])?.cancel();
        }
        return null;
      }
      if (call.method != 'resolveCastSources') {
        throw MissingPluginException('不支持的播放器请求');
      }
      final resolve = onResolveCastSources;
      if (resolve == null) {
        return {'error': '直播间已关闭，请重新打开后投屏'};
      }
      if (call.arguments is! Map) {
        return {'error': '投屏参数无效，请重新打开投屏'};
      }
      final arguments = Map<String, dynamic>.from(call.arguments as Map);
      final requestId = arguments['requestId'];
      if (requestId is! int) {
        return {'error': '投屏请求无效，请重新打开投屏'};
      }
      final scope = LiveRequestScope();
      _castRequests.remove(requestId)?.cancel();
      _castRequests[requestId] = scope;
      try {
        return await scope.run(() => resolve(arguments));
      } on CoreError {
        return {'error': '投屏地址准备已取消，请重新投屏'};
      } finally {
        if (identical(_castRequests[requestId], scope)) {
          _castRequests.remove(requestId);
        }
        scope.cancel();
      }
    });
    _activity.setMethodCallHandler((call) async {
      if (call.method == 'playerPageAction' && call.arguments is Map) {
        final data = call.arguments as Map;
        final action = data['action'];
        if (action is String) {
          onPageAction?.call(action, data['value']);
        }
      }
    });
  }

  void Function(String action, dynamic value)? onPageAction;

  Future<Map<String, dynamic>> Function(Map<String, dynamic>)?
      onResolveCastSources;

  final _castRequests = <int, LiveRequestScope>{};

  void cancelCastRequests() {
    final requests = _castRequests.values.toList();
    _castRequests.clear();
    for (final request in requests) {
      request.cancel();
    }
  }

  /// 在业务路由覆盖当前页前保存短暂底层，供原生播放页推入使用。
  Future<void> preparePlayerEntry() =>
      _activity.invokeMethod<void>('preparePlayerEntry');

  Future<void> cancelPlayerEntry() =>
      _activity.invokeMethod<void>('cancelPlayerEntry');

  Future<void> openPlayerPage(Map<String, dynamic> data) =>
      _activity.invokeMethod<void>('openPlayerPage', data);

  Future<void> closePlayerPage() async {
    await _activity.invokeMethod<void>('closePlayerPage');
    // Surface 被恢复不等于 Dart 自己会有脏帧；主动提交当前返回路由的一帧。
    SchedulerBinding.instance.scheduleForcedFrame();
    // 关闭请求先确认以便恢复 Flutter 出帧，再等原生推出结束。
    // 上层 resetSystem 随后才释放解码器，避免同步 release 阻塞转场。
    await _activity.invokeMethod<void>('waitPlayerPageClosed');
  }

  Future<void> setPlayerFullscreen(bool fullscreen, bool landscape) =>
      _activity.invokeMethod<void>('setPlayerFullscreen',
          {'fullscreen': fullscreen, 'landscape': landscape});

  Future<bool> dismissPlayerOverlay() async =>
      await _activity.invokeMethod<bool>('dismissPlayerOverlay') ?? false;

  Future<void> updatePlayerPage(Map<String, dynamic> data) =>
      _activity.invokeMethod<void>('updatePlayerPage', data);

  Future<dynamic> showPlayerDialog(String kind,
          [Map<String, dynamic> data = const {}]) =>
      _activity.invokeMethod('showPlayerDialog', {'kind': kind, ...data});

  Future<void> showPlayerToast(String text) =>
      _activity.invokeMethod<void>('playerToast', text);

  Future<void> replacePlayerMessages(List<Map<String, dynamic>> messages) =>
      _activity.invokeMethod<void>('replacePlayerMessages', messages);

  Future<void> addPlayerMessages(List<Map<String, dynamic>> messages) =>
      _activity.invokeMethod<void>('addPlayerMessages', messages);

  Future<void> clearFullscreenDanmaku() =>
      _activity.invokeMethod<void>('clearPlayerFullscreenDanmaku');

  Future<void> addFullscreenDanmaku(
    List<FloatingDanmakuItem> items, {
    required List<int> agesMs,
  }) =>
      _activity.invokeMethod<void>('addPlayerFullscreenDanmaku', {
        'items': FloatingDanmakuItem.encodeBatch(items),
        'agesMs': agesMs,
      });

  static final NativePlayerBridge instance = NativePlayerBridge._();

  static const MethodChannel _method =
      MethodChannel("simple_live/native_player");
  static const MethodChannel _activity = MethodChannel("simple_live/activity");
  static const EventChannel _event =
      EventChannel("simple_live/native_player/events");

  StreamSubscription<dynamic>? _eventSubscription;

  final _controller = StreamController<NativePlayerEvent>.broadcast();

  /// 原生播放器事件流
  ///
  /// 关键：getter 里必须保证原生 EventChannel 已经订阅上。
  ///
  /// 之前这里只返回 [_controller].stream，而真正的原生订阅
  /// [_ensureListening] 只在 open / switchSource 里调。
  /// 「一路返回退到桌面再点小窗」这条路径上，Dart 侧跑完 main() 后
  /// 只会执行 [FloatingSession.init] → 订阅这个 Dart 流，
  /// **没有任何一处会去订阅原生 EventChannel**，
  /// 于是原生侧的 emit 永远送不到 Dart，表现为「点小窗只把 App 打开，
  /// 回不到直播页」。这里让 getter 顺带完成订阅，把这个坑封住。
  Stream<NativePlayerEvent> get events {
    _ensureListening();
    return _controller.stream;
  }

  /// 视频尺寸变化
  int? videoWidth;
  int? videoHeight;

  bool _listening = false;

  /// 重新订阅原生事件流
  ///
  /// 正常情况只需订阅一次。但「一路返回退到桌面」会把 Activity 与
  /// Flutter 引擎一起销毁，再次进入 App 时 Dart 侧是全新的 isolate，
  /// 这个单例也随之重建，所以订阅本身也会重来一遍——不需要额外处理。
  ///
  /// 保留这个方法是为了在「引擎重建但 Dart isolate 复用」的极端情况下
  /// 能强制刷新订阅（旧 EventChannel 绑在已销毁引擎上，收不到任何事件）。
  void restartListening() {
    _eventSubscription?.cancel();
    _eventSubscription = null;
    _listening = false;
    _ensureListening();
  }

  void _ensureListening() {
    if (_listening) {
      return;
    }
    _listening = true;
    _eventSubscription = _event.receiveBroadcastStream().listen(
      (dynamic raw) {
        final event = NativePlayerEvent.fromMap(raw);
        if (event == null) {
          return;
        }
        if (event.type == NativePlayerEventType.videoSize) {
          videoWidth = event.width;
          videoHeight = event.height;
        }
        if (!_controller.isClosed) {
          _controller.add(event);
        }
      },
      onError: (Object e) {
        // 原生侧未就绪时忽略，页面会自行重试
      },
    );
  }

  Future<void> open(String url,
      {required String siteId,
      required String roomId,
      Map<String, String>? headers,
      bool forceReload = false}) async {
    _ensureListening();
    videoWidth = null;
    videoHeight = null;
    await _method.invokeMethod("open", {
      "url": url,
      "headers": headers,
      "forceReload": forceReload,
      "siteId": siteId,
      "roomId": roomId,
    });
  }

  Future<void> play() async {
    await _method.invokeMethod("play");
  }

  /// 无缝换源：保留播放器实例与原生视图绑定，只替换媒体源
  ///
  /// 与 [open] 的区别：open 会重置首帧标记，Dart 侧随之盖上 loading 遮罩，
  /// 表现为黑屏转圈。switchSource 不做这个重置，画面上上一帧还在，
  /// 用于直播地址签名过期后的续播。
  Future<void> switchSource(String url,
      {required String siteId,
      required String roomId,
      Map<String, String>? headers}) async {
    _ensureListening();
    // 换源失败必须上报，不能让界面误以为已经成功切换。
    videoWidth = null;
    videoHeight = null;
    await _method.invokeMethod("switchSource", {
      "url": url,
      "headers": headers,
      "siteId": siteId,
      "roomId": roomId,
    });
  }

  /// 当前媒体源所属的直播间，不受尚未播放的新页面元数据影响。
  Future<Map<String, String>?> getPlaybackRoom() async {
    final room =
        await _method.invokeMapMethod<String, dynamic>("getPlaybackRoom");
    final siteId = room?["siteId"]?.toString();
    final roomId = room?["roomId"]?.toString();
    if (siteId == null || roomId == null || siteId.isEmpty || roomId.isEmpty) {
      return null;
    }
    return {"siteId": siteId, "roomId": roomId};
  }

  /// 原生播放器里是否还有活着的流；交还页面时用 [requireReady] 排除缓冲流。
  Future<bool> hasActiveStream({bool requireReady = false}) async {
    try {
      final result = await _method.invokeMethod<bool>(
        "hasActiveStream",
        {"requireReady": requireReady},
      );
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> pause() async {
    await _method.invokeMethod("pause");
  }

  /// 本次主动退到桌面听播，原生先请求媒体前台服务，再隐藏页面。
  Future<bool> startBackgroundPlayback({
    required String siteId,
    required String roomId,
    required String title,
    required String artist,
    required String avatarUrl,
  }) async =>
      await _method.invokeMethod<bool>('startBackgroundPlayback', {
        'siteId': siteId,
        'roomId': roomId,
        'title': title,
        'artist': artist,
        'avatarUrl': avatarUrl,
      }) ??
      false;

  Future<void> stop() async {
    await _method.invokeMethod("stop");
  }

  Future<void> release() async {
    await _method.invokeMethod("release");
  }

  Future<void> setVolume(double volume) async {
    await _method.invokeMethod("setVolume", volume);
  }

  /// 读取 Android 媒体音量的当前档位及最大档位。
  Future<SystemVolumeState> getSystemVolumeState() async {
    final data =
        await _method.invokeMapMethod<String, dynamic>("getSystemVolumeState");
    return SystemVolumeState.fromMap(data);
  }

  /// 设置系统媒体音量并在同一次调用中返回实际结果。
  /// 不显示系统音量条，也不改变播放器内部增益。
  Future<SystemVolumeState> setSystemVolumeIndex(int index) async {
    final data = await _method.invokeMapMethod<String, dynamic>(
        "setSystemVolumeIndex", index);
    return SystemVolumeState.fromMap(data);
  }

  Future<bool> isPlaying() async {
    final result = await _method.invokeMethod<bool>("isPlaying");
    return result ?? false;
  }

  /// 当前视频的真实分辨率
  ///
  /// `videoSize` 事件只在尺寸变化时发射，复用播放器时新页面收不到，
  /// 需要主动查一次，否则宽高比会停在默认 16:9，
  /// 横屏视频双击全屏时不会转横屏。
  Future<Map<String, num>?> getVideoSize() async {
    try {
      final raw = await _method.invokeMethod<Map>("getVideoSize");
      if (raw == null) {
        return null;
      }
      final width = (raw["width"] as num?)?.toInt() ?? 0;
      final height = (raw["height"] as num?)?.toInt() ?? 0;
      if (width <= 0 || height <= 0) {
        return null;
      }
      // aspectRatio 是原生侧按 SAR 修正过的真实显示比例，
      // 变形宽银幕流（pixelWidthHeightRatio != 1）用 width/height 相除会偏，
      // 所以一并返回，由调用方优先使用。
      final aspect = (raw["aspectRatio"] as num?)?.toDouble() ?? 0;
      return {
        "width": width,
        "height": height,
        "aspectRatio": aspect > 0 ? aspect : width / height,
      };
    } catch (_) {
      return null;
    }
  }

  /// 当前正在播放的地址
  ///
  /// 供播放信息面板展示与排障使用。直播地址带有签名/过期参数，
  /// 断流时先看这里能直接判断是哪一类问题（签名过期、鉴权失败、换不到源）。
  Future<String?> getCurrentUrl() async {
    try {
      final result = await _method.invokeMethod<String>("getCurrentUrl");
      if (result == null || result.isEmpty) {
        return null;
      }
      return result;
    } catch (_) {
      return null;
    }
  }

  /// 开关播放参数采集
  ///
  /// 面板打开时传 true，原生端开始采集并通过 [events] 推
  /// [NativePlayerEventType.metrics]；传 false 后原生端采集逻辑全部短路，
  /// 不再计算、不再回调——需求要求「关闭后不在后台继续监听」。
  Future<void> setMetricsListening(bool listening) async {
    try {
      await _method.invokeMethod("setMetricsListening", listening);
    } catch (_) {
      // 桌面端 / 旧版本原生实现没有这个通道，静默忽略
    }
  }

  /// 主动读一次播放参数
  ///
  /// 面板刚打开时流可能已经播了很久，Format 回调不会重放，
  /// 必须主动回读一次，否则面板会一直是「未知」。
  ///
  /// 不按「是否为空」过滤：刚打开面板时码率/帧率还在采样，
  /// 此时分辨率可能已经有了，直接丢掉会让面板一直空白到采样完成。
  Future<PlaybackMetrics?> getPlaybackMetrics() async {
    try {
      final raw = await _method.invokeMethod<Map>("getPlaybackMetrics");
      if (raw == null) {
        return null;
      }
      return PlaybackMetrics.fromMap(raw);
    } catch (_) {
      return null;
    }
  }

  Future<void> setFloatingWindowSettings({
    required bool enabled,
    required bool onLeave,
    bool returnInSystemWindow = false,
    required double cornerRadius,
    required bool dockEnabled,
    bool dockVolumeEnabled = true,
    int? dockVolumePercent,
  }) async {
    // 兼容旧调用方的开关参数，明确百分比时以百分比为准。
    final percent =
        (dockVolumePercent ?? (dockVolumeEnabled ? 30 : 100)).clamp(10, 100);
    await _method.invokeMethod("setFloatingWindowSettings", {
      "enabled": enabled,
      "onLeave": onLeave,
      "returnInSystemWindow": returnInSystemWindow,
      "cornerRadius": cornerRadius,
      "dockEnabled": dockEnabled,
      "dockVolumeEnabled": percent < 100,
      "dockVolumePercent": percent,
    });
  }

  /// 进入悬浮小窗
  Future<bool> enterFloating({
    int width = 480,
    int height = 270,
  }) async {
    final result = await _method.invokeMethod<bool>("enterFloating", {
      "width": width,
      "height": height,
    });
    return result ?? false;
  }

  Future<void> exitFloating({bool handoverToPage = false}) async {
    await _method
        .invokeMethod("exitFloating", {'handoverToPage': handoverToPage});
  }

  /// 选择小窗房间：保留窗口、展开贴边状态，并停止上一条加载中的流。
  /// 返回原生选择序号，后续打开流时据此拒绝过期请求；-1 表示继续播放同房间。
  Future<int?> selectFloatingRoom({
    required String siteId,
    required String roomId,
    bool keepCurrent = false,
    bool createIfNeeded = false,
  }) =>
      _method.invokeMethod<int>('selectFloatingRoom', {
        'siteId': siteId,
        'roomId': roomId,
        'keepCurrent': keepCurrent,
        'createIfNeeded': createIfNeeded,
      });

  /// 取流失败时结束对应换房的 loading，不影响后来的换房。
  Future<void> finishFloatingRoomLoading(int revision) async {
    await _method.invokeMethod('finishFloatingRoomLoading', {
      'revision': revision,
    });
  }

  Future<bool> openFloatingRoom(
    int revision,
    String url, {
    Map<String, String>? headers,
  }) async {
    _ensureListening();
    videoWidth = null;
    videoHeight = null;
    return await _method.invokeMethod<bool>('openFloatingRoom', {
          'revision': revision,
          'url': url,
          'headers': headers,
        }) ??
        false;
  }

  Future<bool> isFloating() async {
    final result = await _method.invokeMethod<bool>("isFloating");
    return result ?? false;
  }

  /// 读取小窗正在播放的房间（原生侧保管）
  ///
  /// 「一路返回退到桌面」会把 Activity 连同 Flutter 引擎一起销毁，
  /// 再进来时 Dart 侧是全新的，FloatingSession 里房间信息全没了，
  /// 但系统级小窗和播放器还活着。这里把房间信息读回来。
  Future<Map<String, String>?> getFloatingRoom() async {
    try {
      final raw = await _method.invokeMethod<Map>("getFloatingRoom");
      if (raw == null) {
        return null;
      }
      final siteId = raw["siteId"]?.toString();
      final roomId = raw["roomId"]?.toString();
      if (siteId == null ||
          siteId.isEmpty ||
          roomId == null ||
          roomId.isEmpty) {
        return null;
      }
      return {"siteId": siteId, "roomId": roomId};
    } catch (_) {
      return null;
    }
  }

  /// 记录小窗正在播放的房间，供引擎重建后恢复
  Future<void> setFloatingRoom({
    required String siteId,
    required String roomId,
  }) async {
    try {
      await _method.invokeMethod("setFloatingRoom", {
        "siteId": siteId,
        "roomId": roomId,
      });
    } catch (_) {}
  }

  // ------------------------------------------------------------ 小窗弹幕
  //
  // 小窗是系统悬浮窗（原生 TextureView），弹幕同样由原生绘制。
  // 这里只负责把「开关 / 样式 / 内容」送过去。

  /// 开关小窗弹幕显示
  ///
  /// 关闭时原生侧把弹幕层置 GONE 并清空，配合 Dart 侧停止下发数据，
  /// 弹幕整条链路零开销。
  Future<bool> setFloatingDanmakuEnabled(bool enabled) async {
    try {
      final result = await _method.invokeMethod<bool>(
        "setFloatingDanmakuEnabled",
        {"enabled": enabled},
      );
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 同步小窗弹幕样式与重复弹幕合并设置。
  Future<void> setFloatingDanmakuOptions({
    required double fontSize,
    required int fontWeight,
    required double strokeWidth,
    required double opacity,
    required double area,
    required int duration,
    required double topMargin,
    required double bottomMargin,
    required int maxConcurrent,
    required int dedupWindowSeconds,
  }) async {
    try {
      await _method.invokeMethod("setFloatingDanmakuOptions", {
        "fontSize": fontSize,
        "fontWeight": fontWeight,
        "strokeWidth": strokeWidth,
        "opacity": opacity,
        "area": area,
        "duration": duration,
        "topMargin": topMargin,
        "bottomMargin": bottomMargin,
        "maxConcurrent": maxConcurrent,
        "dedupWindowSeconds": dedupWindowSeconds,
      });
    } catch (_) {}
  }

  /// 批量追加小窗弹幕
  ///
  /// 一次送多条：直播弹幕天然是批量的，每条一次 channel 往返
  /// 会明显增加主线程开销。
  Future<void> addFloatingDanmaku(List<FloatingDanmakuItem> items) async {
    if (items.isEmpty) {
      return;
    }
    try {
      await _method.invokeMethod("addFloatingDanmaku", {
        "items": FloatingDanmakuItem.encodeBatch(items),
      });
    } catch (_) {}
  }

  /// 清空小窗弹幕（切换房间、关闭小窗时）
  Future<void> clearFloatingDanmaku() async {
    try {
      await _method.invokeMethod("clearFloatingDanmaku");
    } catch (_) {}
  }

  Future<bool> hasOverlayPermission() async {
    final result = await _method.invokeMethod<bool>("hasOverlayPermission");
    return result ?? false;
  }

  Future<void> requestOverlayPermission() async {
    await _method.invokeMethod("requestOverlayPermission");
  }

  /// 是否电视设备（TV 端禁用悬浮窗）
  Future<bool> isTvDevice() async {
    try {
      final result = await _method.invokeMethod<bool>("isTvDevice");
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 把 App 拉回前台（点击悬浮窗时使用）
  Future<void> bringToFront() async {
    try {
      await _method.invokeMethod("bringToFront");
    } catch (_) {}
  }

  /// 把 App 退到后台，但保留 Activity 与页面实例
  Future<void> moveToBack() async {
    try {
      await _method.invokeMethod("moveToBack");
    } catch (_) {}
  }

  void dispose() {
    _eventSubscription?.cancel();
    _eventSubscription = null;
    _listening = false;
  }
}
