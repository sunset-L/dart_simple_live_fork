package com.kk.simple_live.player

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.app.Activity
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Bitmap
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.OrientationEventListener
import android.view.Surface
import android.view.animation.AccelerateDecelerateInterpolator
import androidx.media3.common.C
import androidx.media3.common.AudioAttributes
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.common.Timeline
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.TransferListener
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DecoderCounters
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

/**
 * 全局唯一播放器。竖屏与全屏复用同一张原生 PlayerView，小窗使用独立视频输出。
 * 视频不进入 Flutter 合成：横竖屏只由 Android 布局改变播放器区域。
 * 输出仅在完整播放页与小窗之间交接，不重建播放器、解码器或网络流。
 */
class NativePlayerManager private constructor() {

    companion object {
        val instance: NativePlayerManager by lazy { NativePlayerManager() }

        const val METHOD_CHANNEL = "simple_live/native_player"
        const val EVENT_CHANNEL = "simple_live/native_player/events"

        private const val TAG = "NativePlayer"
    }

    private var activity: Activity? = null
    private var appContext: Context? = null
    private var methodChannel: MethodChannel? = null
    private var eventSink: EventChannel.EventSink? = null
    private var engine: FlutterEngine? = null

    /** 上次 attach 的引擎，用于识别「引擎已重建」 */
    private var attachedEngine: FlutterEngine? = null

    /**
     * 小窗当前播放的房间。
     *
     * 为什么原生侧也要存一份：
     * 一路返回退到桌面会把 Activity 连同 Flutter 引擎一起销毁，
     * 而小窗是系统级 Window、播放器是本单例，两者都还活着。
     * 重新进入 App 时 Dart 侧是全新的 isolate，FloatingSession 里
     * 房间信息全部丢失，点击小窗就不知道该回哪个直播间。
     * 所以房间里必须由原生侧保管，Dart 启动后再读回去。
     */
    private var floatingSiteId: String? = null
        set(value) {
            field = value
            if (value != null) appContext?.let { PlatformEmotes.prepare(it, value) }
        }
    private var floatingRoomRevision = 0
    private var floatingRoomId: String? = null

    /** 点击后等 Activity 可见且 Dart 已订阅再交接，两个条件可能以任意顺序就绪。 */
    private var pendingFloatingTap = false
    // 只有本次离开播放页自动创建的小窗才随 App 回前台交还画面。
    private var restoreFloatingOnResume = false

    private var player: ExoPlayer? = null
    private var fullscreenView: NativeVideoView? = null
    private var surfaceBindingRevision = 0L
    var onPrepareFloatingReturn: (() -> Unit)? = null
    var onHoldFullscreenFrame: ((android.graphics.Bitmap?) -> Unit)? = null
    private var returningFromFloating = false
    private var floatingReturnFrame: android.graphics.Bitmap? = null
    private class FloatingExitRequest(
        val window: FloatingPlayerWindow,
        val completions: MutableList<() -> Unit>
    )
    private var pendingFloatingExit: FloatingExitRequest? = null

    // 返回页领取已准备好的过渡帧；先挂载的页面由交接回调补齐。
    fun floatingFrameForReturn(): android.graphics.Bitmap? = floatingReturnFrame
    fun attachFullscreenView(view: NativeVideoView) {
        fullscreenView = view
        applySurface()
        floatingReturnFrame = null
    }

    fun detachFullscreenView(view: NativeVideoView) {
        if (fullscreenView !== view) return
        view.player = null
        fullscreenView = null
        returningFromFloating = pendingFloatingExit != null
        boundSurface = null
        applySurface()
    }

    fun fullscreenPlayer(): ExoPlayer? = ensurePlayer()

    /** 保帧回调随小窗输出保留，换源重试交接时仍可向同一窗口交付快照。 */
    private class FloatingVideoOutput(
        val surface: Surface,
        val onFrameCaptured: (android.graphics.Bitmap?) -> Unit
    )
    private var floatingVideoOutput: FloatingVideoOutput? = null
    private var floatingEntryFrame: Bitmap? = null

    /** 当前实际绑定到播放器的 Surface，用于去重 */
    private var boundSurface: Surface? = null

    /** 当前播放地址，重复 open 同一个地址时直接忽略 */
    @Volatile internal var currentUrl: String? = null
        private set
    private var castController: DlnaCastController? = null
    private var castRequestId = 0L

    fun casting(): DlnaCastController? {
        val context = appContext ?: return null
        return castController ?: DlnaCastController(context.applicationContext).also { castController = it }
    }

    fun castSource(title: String): DlnaCastController.Source? {
        val url = currentUrl ?: return null
        return DlnaCastController.Source(url, title)
    }

    /** Dart 只准备投屏专用候选，不修改手机播放器；请求超时或换源后拒绝旧结果。 */
    fun resolveCastSources(source: DlnaCastController.Source, roomKey: String, originalStream: Boolean,
        onResult: (Map<*, *>) -> Unit): () -> Unit {
        val channel = methodChannel
        if (channel == null) {
            onResult(mapOf("error" to "播放器尚未准备完成，请重新打开直播间"))
            return {}
        }
        val requestId = ++castRequestId
        var finished = false
        lateinit var timeout: Runnable
        fun cancelPreparation() {
            runCatching { channel.invokeMethod("cancelCastSources", mapOf("requestId" to requestId)) }
        }
        fun finish(data: Map<*, *>) {
            if (finished) return
            finished = true
            mainHandler.removeCallbacks(timeout)
            onResult(if (currentUrl == source.url) data else mapOf("error" to "播放线路已变化，请重新投屏"))
        }
        timeout = Runnable {
            if (!finished) {
                cancelPreparation()
                finish(mapOf("error" to "准备投屏地址超时，请稍后重试"))
            }
        }
        mainHandler.postDelayed(timeout, 25000)
        channel.invokeMethod("resolveCastSources", mapOf("url" to source.url, "roomKey" to roomKey, "originalStream" to originalStream, "requestId" to requestId),
            object : MethodChannel.Result {
                override fun success(result: Any?) = finish(result as? Map<*, *>
                    ?: mapOf("error" to "未取得可用投屏地址，请稍后重试"))
                override fun error(code: String, message: String?, details: Any?) =
                    finish(mapOf("error" to "准备投屏地址失败，请刷新直播间后重试"))
                override fun notImplemented() = finish(mapOf("error" to "当前直播间暂不支持准备投屏地址"))
            })
        return {
            if (!finished) {
                finished = true
                mainHandler.removeCallbacks(timeout)
                cancelPreparation()
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())

    private var floatingWindow: FloatingPlayerWindow? = null
    private var floatingWindowEnabled = true
    var floatingOnLeaveEnabled = false
        private set
    private val mediaAudioAttributes = AudioAttributes.Builder().setUsage(C.USAGE_MEDIA)
        .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build()
    private var floatingWindowReturnInSystemWindow = false
    private var activityVisible = false
    private var floatingWindowCornerRadius = 0f
    private var floatingWindowDockEnabled = true
    private var floatingWindowDockVolumePercent = 30
    // 基准音量与贴边增益独立，避免反复贴边累积压低，也不触碰 AudioManager。
    private var playbackVolume = 1f
    private var floatingDocked = false
    private var floatingVolumeGain = 1f
    private var floatingVolumeTarget = 1f
    private var floatingVolumeAnimator: ValueAnimator? = null

    fun onFloatingDockStateChanged(docked: Boolean, animate: Boolean = true) {
        floatingDocked = docked
        updateFloatingVolumeGain(animate)
    }

    fun setPlaybackVolume(value: Float) {
        playbackVolume = if (value.isFinite()) value.coerceIn(0f, 1f) else 1f
        applyPlaybackVolume()
    }

    private fun applyPlaybackVolume() {
        player?.volume = (playbackVolume * floatingVolumeGain).coerceIn(0f, 1f)
    }

    private fun updateFloatingVolumeGain(animate: Boolean = true) {
        val target = if (floatingDocked) floatingWindowDockVolumePercent / 100f else 1f
        if (animate && target == floatingVolumeTarget) return
        floatingVolumeAnimator?.cancel()
        floatingVolumeAnimator = null
        floatingVolumeTarget = target
        if (!animate || floatingVolumeGain == target) {
            floatingVolumeGain = target
            applyPlaybackVolume()
            return
        }
        val animator = ValueAnimator.ofFloat(floatingVolumeGain, target).apply {
            duration = 800L
            interpolator = AccelerateDecelerateInterpolator()
            addUpdateListener {
                floatingVolumeGain = it.animatedValue as Float
                applyPlaybackVolume()
            }
        }
        floatingVolumeAnimator = animator
        animator.addListener(object : AnimatorListenerAdapter() {
            override fun onAnimationEnd(animation: Animator) {
                if (floatingVolumeAnimator === animator) floatingVolumeAnimator = null
            }
        })
        animator.start()
    }

    /** 全屏原生页面只响应稳定的横向姿态，退出方向由页面宿主管理。 */
    private var deviceOrientationListener: OrientationEventListener? = null
    private var deviceOrientation: Int = OrientationEventListener.ORIENTATION_UNKNOWN
    private var naturalLandscapeDisplay = false
    private var landscapeFullscreen = false
    private var landscapeFullscreenBeforeOrientationLock: Boolean? = null
    private var pendingLandscapeOrientation: Int? = null
    private var pendingLandscapeChange: Runnable? = null
    private var orientationChangeAllowedAt = 0L

    /** 悬浮窗是否显示中 */
    var isFloating: Boolean = false
        private set

    /** 是否处于错误状态 */
    private var hasError = false

    /** 本次页面是否已在后台停流，避免重复清理媒体源。 */
    private var stoppedPageInBackground = false
    private var backgroundPlaybackRequested = false
    private var manualListening = false
    private var suspendedForLock = false
    private var backgroundAudioOnly = false
    private var playbackTitle = "直播间"
    private var playbackArtist = "Simple Live"
    private var playbackAvatarUrl = ""
    private var playbackSiteId: String? = null
    private var playbackRoomId: String? = null
    private var pendingPlaybackNotificationTap = false

    /** 最近一次已知的**显示**视频尺寸（只由 VideoSize 回调写入） */
    private var videoWidth = 0
    private var videoHeight = 0
    private var videoSizeReadyForSource = false
    private var videoSourceSequence = 0L

    /** 只在当前源首帧后提供裁切后的画面尺寸，避免换源时沿用旧帧或编码填充尺寸。 */
    internal val displayVideoSize: android.util.Size?
        get() = if (videoSizeReadyForSource && videoWidth > 0 && videoHeight > 0) {
            android.util.Size(videoWidth, videoHeight)
        } else null

    /**
     * 由 `Format.width/height` 得到的**编码**尺寸，在实际显示尺寸未就绪时用于兜底。
     *
     * 【为什么必须和 [videoWidth] 分开存】
     * H.264 的编码尺寸按宏块对齐，1080p 实际编码成 1920×**1088**
     * （多出的 8 行是填充，播放时会被裁掉）。ExoPlayer 的
     * `onVideoSizeChanged` 给的是**裁切后的显示尺寸**（1920×1080），
     * 而 `Format.width/height` 是**编码尺寸**（1920×1088）。
     *
     * 这两个值一旦共用一个字段，就会出现「用一段时间后画面被拉伸」：
     * 打开播放信息面板 → onVideoInputFormatChanged 把 1920×1088 写进
     * videoWidth/videoHeight → Dart 侧 `_syncVideoSize()` 读到 1088，
     * 算出宽高比 1.765（正确是 1.778）→ 画面被轻微拉伸；
     * 而且原来的 VideoSize 回调因为「尺寸没变化」不会再发一次，
     * 所以这个错误值会一直粘住，重启应用才恢复。
     */
    private var metricsWidth = 0
    private var metricsHeight = 0

    /**
     * 当前播放流的显示宽高比（含 SAR 修正），0 表示未知。
     *
     * 单独缓存一份而不是让 Dart 自己用 width/height 相除，
     * 是因为横屏流带 `pixelWidthHeightRatio != 1`（变形宽银幕）时，
     * 直接相除偏差很大，必须乘上 SAR 才是真实显示比例。
     */
    private var videoAspect = 0.0

    // ------------------------------------------------ 播放参数（信息面板用）
    //
    // 【为什么不能只读 Format】
    // 直播流的 Format 里 bitrate / frameRate 基本都是 -1（未知）：
    // FLV/HLS 的 manifest 与首个媒体包并不携带这两个值，
    // ExoPlayer 只把 mimeType / codecs / 分辨率填进去。
    // 所以「用户选了 1080P 就显示 1080P」那种做法只能拿到**期望值**，
    // 不是这条流真实的样子。
    //
    // 要拿到真实数据只能实测：
    // - 码率：统计 HTTP 实际收到的字节数 / 经过的时间
    //   （TransferListener 拿到的是真正的网络字节，含容器开销，
    //    这才是用户说的「视频流的信息」）；
    // - 帧率：按当前视频解码器已实际渲染的输出帧数采样，避免标称帧率
    //   与播放器实际输出不一致。
    //
    // 这些字段只在面板打开时维护，[metricsListening] 为 false 时全部短路。

    /** 面板是否打开中；false 时指标采集全部短路 */
    @Volatile
    private var metricsListening = false

    /** 视频编码格式名，如 avc1.640028 / hvc1.1.6.L120 */
    private var videoCodec = ""

    /** 实测码率（bps）：0 表示还没采到 */
    private var measuredBitrate = 0L

    /** 实测帧率 */
    private var measuredFrameRate = 0f
    private var frameRateSampled = false
    private var frameRateCounters: DecoderCounters? = null
    private var frameCounterBaseline = 0
    private var frameRateSampleTime = 0L

    /** 静态信息里能拿到的标称码率（常常是 -1，仅作参考） */
    private var declaredBitrate = 0

    /** 静态信息里能拿到的标称帧率（常常是 0，仅作参考） */
    private var declaredFrameRate = 0f

    /** 音频编码格式名 */
    private var audioCodec = ""

    /** 音频声道数 */
    private var audioChannels = 0

    /** 音频采样率 */
    private var audioSampleRate = 0

    // --- 码率统计：累计字节 + 起始时刻
    private var loadStartBytes = 0L
    private var loadStartTime = 0L
    private var totalLoadedBytes = 0L

    // ---------------------------------------------------------------- 初始化

    private fun screenLocked(): Boolean {
        val context = appContext ?: return false
        return !(context.getSystemService(Context.POWER_SERVICE) as PowerManager).isInteractive ||
            (context.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager).isKeyguardLocked
    }

    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                Intent.ACTION_SCREEN_OFF -> suspendForLock()
                Intent.ACTION_SCREEN_ON, Intent.ACTION_USER_PRESENT -> resumeAfterUnlock()
            }
        }
    }

    private fun suspendForLock() {
        val source = player ?: return
        if (suspendedForLock || (backgroundPlaybackRequested && manualListening) ||
            source.mediaItemCount == 0) return
        suspendedForLock = true
        // stop 释放取流和解码资源，保留媒体源、小窗及用户的播放意图。
        source.stop()
        if (isFloating) emit("floatingSuspended", mapOf("value" to true))
    }

    private fun resumeAfterUnlock() {
        if (!suspendedForLock || screenLocked()) return
        suspendedForLock = false
        val source = player ?: return
        if (source.mediaItemCount > 0 && source.playWhenReady) {
            source.seekToDefaultPosition()
            source.prepare()
        }
        if (isFloating) emit("floatingSuspended", mapOf("value" to false))
    }

    private fun prepareSource(source: ExoPlayer) {
        // 锁屏前发出的换源请求可能在锁屏后才返回。
        if (screenLocked() && !(backgroundPlaybackRequested && manualListening)) {
            suspendForLock()
        } else {
            val resuming = suspendedForLock
            suspendedForLock = false
            source.prepare()
            if (resuming && isFloating) emit("floatingSuspended", mapOf("value" to false))
        }
    }

    fun attach(activity: Activity, engine: FlutterEngine) {
        // 进入播放页之前异步读取设备策略，给首次 FLV 加载留出时间。
        AvcSrgbDevicePolicy.preload()
        if (this.activity !== activity) {
            deviceOrientationListener?.disable()
            deviceOrientationListener = null
            stopLandscapeOrientationChanges()
        }
        this.activity = activity
        if (appContext == null) {
            // 小窗可跨 Activity 和 Flutter 引擎存活，按进程只监听一次。
            appContext = activity.applicationContext
            activity.applicationContext.registerReceiver(screenReceiver, IntentFilter().apply {
                addAction(Intent.ACTION_SCREEN_OFF)
                addAction(Intent.ACTION_SCREEN_ON)
                addAction(Intent.ACTION_USER_PRESENT)
            })
        }
        if (deviceOrientationListener == null) {
            initDeviceOrientationListener(activity)
        }

        // 引擎重建只重绑业务通道，不改变原生播放页/小窗的视频输出。
        if (attachedEngine !== engine) {
            methodChannel = null
            eventSink = null
            attachedEngine = engine
        }

        this.engine = engine

        if (methodChannel == null) {
            methodChannel = MethodChannel(
                engine.dartExecutor.binaryMessenger,
                METHOD_CHANNEL
            ).also { channel ->
                channel.setMethodCallHandler { call, result ->
                    handleMethodCall(call.method, call.arguments, result)
                }
            }

            EventChannel(engine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
                .setStreamHandler(object : EventChannel.StreamHandler {
                    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                        eventSink = events
                        // 新 Dart 侧刚订阅上事件流：如果小窗还开着，
                        // 立刻补发一次「小窗还在」的信号，
                        // 否则 Dart 侧不知道播放器还在跑。
                        if (isFloating) {
                            emit("floatingRestored")
                            if (suspendedForLock) emit("floatingSuspended", mapOf("value" to true))
                        }
                        dispatchPendingFloatingTap()
                        if (pendingPlaybackNotificationTap) {
                            pendingPlaybackNotificationTap = false
                            emit("playbackNotificationTap")
                        }
                    }

                    override fun onCancel(arguments: Any?) {
                        eventSink = null
                    }
                })
        } else {
            // Channel 已存在但监听的引擎变了，重建一次
            methodChannel?.setMethodCallHandler { call, result ->
                handleMethodCall(call.method, call.arguments, result)
            }
        }

        // 注意：这里不做任何「关闭悬浮窗」的清理。
        // 悬浮窗代表正在进行的播放，Activity 重建不应该把它关掉。
    }

    /**
     * Activity 销毁时由 MainActivity 调用。
     *
     * 必须把 Channel / Sink / engine 引用一起清掉，原因：
     *
     * 直播页返回进小窗后一路退到桌面，Activity 与 FlutterEngine 会被销毁，
     * 但系统级悬浮窗还挂在 WindowManager 上，进程因此不会退出。
     * 此时如果用户点小窗，[onFloatingTap] 会走 emit 把事件发给 eventSink——
     * 那个 sink 属于**已经销毁的引擎**，往它的 messenger 上发消息会直接崩
     * （这就是「多次小窗测试偶现闪退」的来源），
     * 而且就算没崩，事件也已经丢了，Dart 侧永远不知道该回哪个直播间
     * （「点小窗回不去」）。
     *
     * 清空之后 eventSink 为 null，onFloatingTap 会正确地把点击记成
     * pendingFloatingTap，等新引擎的 Dart 侧订阅时补发。
     */
    fun detachActivity() {
        onPrepareFloatingReturn = null
        onHoldFullscreenFrame = null
        fullscreenView?.let { detachFullscreenView(it) }
        deviceOrientationListener?.disable()
        deviceOrientationListener = null
        stopLandscapeOrientationChanges()
        activity = null
        activityVisible = false
        updateBackgroundVideoMode()
    }

    fun onActivityVisibilityChanged(visible: Boolean) {
        // 多窗口下失去焦点 / onPause 不代表不可见，使用 onStart / onStop 判断。
        activityVisible = visible
        updateBackgroundVideoMode()
        syncPlaybackService()
        if (visible) dispatchPendingFloatingTap()
    }

    /** 没有可见页面或小窗时停用视频轨道，避免向离屏 Surface 持续解码送帧。 */
    private fun updateBackgroundVideoMode() {
        val audioOnly = !activityVisible && !isFloating && !isFloatingVisible()
        if (backgroundAudioOnly == audioOnly) return
        backgroundAudioOnly = audioOnly
        if (audioOnly) PlatformEmotes.clearCache()
        val p = player ?: return
        // 回前台先重绑有效输出，再恢复视频；进后台不走截图和过渡动画。
        applySurface()
        p.trackSelectionParameters = p.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, audioOnly).build()
    }

    /** 房间身份随媒体源绑定，不能被尚未开始播放的新页面元数据覆盖。 */
    private fun bindPlaybackRoom(data: Map<*, *>): Boolean {
        val siteId = data["siteId"]?.toString()?.takeIf { it.isNotBlank() } ?: return false
        val roomId = data["roomId"]?.toString()?.takeIf { it.isNotBlank() } ?: return false
        if (playbackSiteId != siteId || playbackRoomId != roomId) {
            backgroundPlaybackRequested = false
            playbackTitle = "直播间"
            playbackArtist = "Simple Live"
            playbackAvatarUrl = ""
        }
        playbackSiteId = siteId
        playbackRoomId = roomId
        return true
    }

    private fun requestBackgroundAudio(title: String?, artist: String?, avatarUrl: String?, manual: Boolean) {
        playbackTitle = title?.takeIf { it.isNotBlank() } ?: "直播间"
        playbackArtist = artist?.takeIf { it.isNotBlank() } ?: "Simple Live"
        playbackAvatarUrl = avatarUrl?.trim().orEmpty()
        backgroundPlaybackRequested = true
        manualListening = manual
        stoppedPageInBackground = false
    }

    private fun startBackgroundPlayback(data: Map<*, *>, result: MethodChannel.Result) {
        val act = activity
        val p = player
        if (act == null || p == null || !activityVisible || fullscreenView == null ||
            isFloating || isFloatingVisible() || backgroundPlaybackRequested ||
            !hasActiveStream() || data["siteId"] != playbackSiteId || data["roomId"] != playbackRoomId) {
            result.success(false)
            return
        }
        requestBackgroundAudio(data["title"] as? String, data["artist"] as? String,
            data["avatarUrl"] as? String, manual = true)
        NativePlaybackService.start(act.applicationContext) { ready ->
            if (player !== p || activity !== act || !needsPlaybackService()) {
                result.success(false)
                return@start
            }
            if (!ready) {
                if (!activityVisible) stop()
                else {
                    backgroundPlaybackRequested = false
                    syncPlaybackService()
                }
                result.success(false)
                return@start
            }
            // 等待系统完成前台服务提升后，再由应用主动退到桌面。
            val wasPlaying = p.playWhenReady
            p.playWhenReady = true
            val moved = !activityVisible || try {
                act.moveTaskToBack(true)
            } catch (error: RuntimeException) {
                Log.w(TAG, "Unable to enter background playback", error)
                false
            }
            if (!moved) {
                backgroundPlaybackRequested = false
                p.playWhenReady = wasPlaying
                syncPlaybackService()
            }
            result.success(moved)
        }
    }

    fun playbackServicePlayer(): ExoPlayer? = player
    fun playbackNotificationTitle(): String = playbackTitle
    fun playbackNotificationArtist(): String = playbackArtist
    fun playbackNotificationAvatarUrl(): String = playbackAvatarUrl
    fun isBackgroundAudioOnly(): Boolean = backgroundAudioOnly

    fun needsPlaybackService(): Boolean {
        // 手动听播和开窗失败后的听播共用通知，缓冲或断流恢复期间也保留停止入口。
        return backgroundPlaybackRequested && player != null && !currentUrl.isNullOrEmpty() &&
            !stoppedPageInBackground && !isFloating && !isFloatingVisible()
    }

    private fun syncPlaybackService() {
        val context = appContext ?: return
        NativePlaybackService.sync(context)
    }

    fun setPlaybackFromNotification(playing: Boolean) {
        if (!needsPlaybackService()) return
        player?.playWhenReady = playing
    }

    fun stopPlaybackFromNotification() {
        if (!needsPlaybackService()) return
        val room = mapOf("siteId" to playbackSiteId, "roomId" to playbackRoomId)
        stop()
        emit("playbackStopped", room)
    }

    fun onPlaybackNotificationTap() {
        if (isFloating || isFloatingVisible()) {
            onFloatingTap(allowSystemWindow = false)
            return
        }
        if (eventSink == null) pendingPlaybackNotificationTap = true
        else emit("playbackNotificationTap")
    }

    /**
     * 小窗此刻是否真的显示在屏幕上。
     *
     * 【绝不能写成 `floatingWindow != null`】
     * 那个字段只是个可复用的窗口对象，用户第一次进小窗时创建，
     * 之后**永远不会被置空**。用它判断「现在是不是小窗播放」，
     * 会把已关闭的小窗也当成正在播放，错误跳过默认后台停流。
     * 必须问窗口自己当前是否可见。
     */
    private fun isFloatingVisible(): Boolean = floatingWindow?.isWindowShowing() == true

    /** 普通播放页离开时停流；仅显式后台听播与可见小窗保留播放。 */
    fun onBackground() {
        if (backgroundPlaybackRequested) return
        if (fullscreenView != null && !isFloatingVisible() && !isFloating) {
            if (!stoppedPageInBackground) {
                stoppedPageInBackground = true
                stop()
                Log.d(TAG, "player page suspended: stream stopped")
            }
            return
        }
    }

    /** 回到前台结束本次听播；停流后的有效 URL 由 Dart 页面重新获取。 */
    fun onUserReturn() {
        resumeAfterUnlock()
        backgroundPlaybackRequested = false
        syncPlaybackService()
        stoppedPageInBackground = false
        if (restoreFloatingOnResume && isFloating && !returningFromFloating) {
            requestFloatingReturn()
        }
    }

    private fun windowOrientation(act: Activity): Int {
        val view = act.window.decorView
        if (view.width > 0 && view.height > 0) {
            return if (view.width > view.height) {
                Configuration.ORIENTATION_LANDSCAPE
            } else {
                Configuration.ORIENTATION_PORTRAIT
            }
        }
        return act.resources.configuration.orientation
    }

    fun clearFullscreenOrientation() {
        landscapeFullscreenBeforeOrientationLock = null
        stopLandscapeOrientationChanges()
    }

    private fun stopLandscapeOrientationChanges() {
        landscapeFullscreen = false
        cancelPendingLandscapeChange()
    }

    private fun cancelPendingLandscapeChange() {
        pendingLandscapeChange?.let { mainHandler.removeCallbacks(it) }
        pendingLandscapeChange = null
        pendingLandscapeOrientation = null
    }

    private fun initDeviceOrientationListener(act: Activity) {
        val rotation = act.window.decorView.display?.rotation ?: Surface.ROTATION_0
        val quarterTurn = rotation == Surface.ROTATION_90 || rotation == Surface.ROTATION_270
        naturalLandscapeDisplay =
            (windowOrientation(act) == Configuration.ORIENTATION_LANDSCAPE) != quarterTurn
        deviceOrientation = OrientationEventListener.ORIENTATION_UNKNOWN
        deviceOrientationListener = object : OrientationEventListener(act.applicationContext) {
            override fun onOrientationChanged(orientation: Int) {
                deviceOrientation = orientation
                val target = landscapeOrientationForDevice(orientation)
                if (!landscapeFullscreen || activity !== act || !act.hasWindowFocus() ||
                    target == null || target == act.requestedOrientation
                ) {
                    cancelPendingLandscapeChange()
                    return
                }
                if (target == pendingLandscapeOrientation) return
                cancelPendingLandscapeChange()
                pendingLandscapeOrientation = target
                pendingLandscapeChange = Runnable {
                    pendingLandscapeChange = null
                    pendingLandscapeOrientation = null
                    if (landscapeFullscreen && activity === act && act.hasWindowFocus() &&
                        landscapeOrientationForDevice(deviceOrientation) == target
                    ) {
                        // 有效横向姿态持续 300ms 才翻向，竖着拿或平放时保持点击方向。
                        orientationChangeAllowedAt = SystemClock.uptimeMillis() + 600L
                        act.requestedOrientation = target
                    }
                }.also {
                    val delay = maxOf(300L, orientationChangeAllowedAt - SystemClock.uptimeMillis())
                    mainHandler.postDelayed(it, delay)
                }
            }
        }.also { it.enable() }
    }

    private fun landscapeOrientationForDevice(degrees: Int): Int? {
        if (degrees == OrientationEventListener.ORIENTATION_UNKNOWN) return null
        val rotation = when (degrees) {
            in 0..30, in 330..359 -> Surface.ROTATION_0
            in 60..120 -> Surface.ROTATION_270
            in 150..210 -> Surface.ROTATION_180
            in 240..300 -> Surface.ROTATION_90
            else -> return null
        }
        val normal = if (naturalLandscapeDisplay) Surface.ROTATION_0 else Surface.ROTATION_90
        val reverse = if (naturalLandscapeDisplay) Surface.ROTATION_180 else Surface.ROTATION_270
        return when (rotation) {
            normal -> ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
            reverse -> ActivityInfo.SCREEN_ORIENTATION_REVERSE_LANDSCAPE
            else -> null
        }
    }

    private fun orientationForWindow(orientation: Int, rotation: Int?): Int {
        val landscape = orientation == Configuration.ORIENTATION_LANDSCAPE
        val normal = if (landscape) ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
            else ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        val reverse = if (landscape) ActivityInfo.SCREEN_ORIENTATION_REVERSE_LANDSCAPE
            else ActivityInfo.SCREEN_ORIENTATION_REVERSE_PORTRAIT
        val reverseRotation = if (landscape) {
            if (naturalLandscapeDisplay) Surface.ROTATION_180 else Surface.ROTATION_270
        } else {
            if (naturalLandscapeDisplay) Surface.ROTATION_270 else Surface.ROTATION_180
        }
        return if (rotation == reverseRotation) reverse else normal
    }

    fun setScreenOrientationLocked(locked: Boolean) {
        val act = activity ?: return
        if (locked) {
            if (landscapeFullscreenBeforeOrientationLock != null) return
            landscapeFullscreenBeforeOrientationLock = landscapeFullscreen
            cancelPendingLandscapeChange()
            landscapeFullscreen = false
            act.requestedOrientation = orientationForWindow(
                windowOrientation(act),
                act.window.decorView.display?.rotation,
            )
            return
        }
        val resumeLandscapeFullscreen = landscapeFullscreenBeforeOrientationLock ?: return
        landscapeFullscreenBeforeOrientationLock = null
        landscapeFullscreen = resumeLandscapeFullscreen
        orientationChangeAllowedAt = SystemClock.uptimeMillis() + 600L
    }

    /** 原生页面的横向姿态稳定后翻向；退出/离房的方向恢复由 NativePlayerHost 单独负责。 */
    fun setScreenOrientation(mode: String?) {
        val act = activity ?: return
        landscapeFullscreenBeforeOrientationLock = null
        cancelPendingLandscapeChange()
        landscapeFullscreen = mode == "landscape"
        orientationChangeAllowedAt = SystemClock.uptimeMillis() + 600L
        act.requestedOrientation = if (landscapeFullscreen) {
            landscapeOrientationForDevice(deviceOrientation)
                ?: if (windowOrientation(act) == Configuration.ORIENTATION_LANDSCAPE) {
                    orientationForWindow(Configuration.ORIENTATION_LANDSCAPE, act.window.decorView.display?.rotation)
                } else ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
        } else ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
    }

    /** 引擎已销毁：把所有与引擎绑定的引用清空 */
    fun detachEngine() {
        // 播放页由宿主解绑，小窗输出不属于 FlutterEngine，不能在此清掉。
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        eventSink = null
        engine = null
        attachedEngine = null
    }

    // ---------------------------------------------------------------- Channel

    private fun handleMethodCall(method: String, arguments: Any?, result: MethodChannel.Result) {
        when (method) {
            "open" -> {
                val args = arguments as? Map<*, *>
                if (args == null) {
                    result.error("bad_args", "参数缺失", null)
                    return
                }
                val url = args["url"] as? String
                if (url.isNullOrEmpty()) {
                    result.error("bad_args", "播放地址为空", null)
                    return
                }
                val headers = (args["headers"] as? Map<*, *>)?.entries
                    ?.associate { it.key.toString() to it.value.toString() }
                if (!bindPlaybackRoom(args)) {
                    result.error("bad_args", "直播间信息为空", null)
                    return
                }
                open(url, headers, args["forceReload"] == true)
                result.success(true)
            }

            "play" -> {
                player?.playWhenReady = true
                result.success(true)
            }

            // 无缝换源：保持播放器实例、Surface、解码器不变，只替换媒体源。
            // 用于直播地址签名过期后的续播——不重建播放器就不会出现黑屏加载。
            "switchSource" -> {
                val args = arguments as? Map<*, *>
                val url = args?.get("url") as? String
                if (url.isNullOrEmpty()) {
                    result.error("bad_args", "播放地址为空", null)
                    return
                }
                val headers = (args["headers"] as? Map<*, *>)?.entries
                    ?.associate { it.key.toString() to it.value.toString() }
                if (player == null) {
                    result.error("no_player", "播放器已关闭", null)
                    return
                }
                if (!bindPlaybackRoom(args)) {
                    result.error("bad_args", "直播间信息为空", null)
                    return
                }
                switchSource(url, headers)
                result.success(true)
            }

            // 换房保留小窗和 Surface，只停止、清空旧房间的媒体源。
            "selectFloatingRoom" -> {
                val args = arguments as? Map<*, *>
                val siteId = args?.get("siteId") as? String
                val roomId = args?.get("roomId") as? String
                if (siteId.isNullOrEmpty() || roomId.isNullOrEmpty()) {
                    result.error("bad_args", "直播间信息为空", null)
                    return
                }
                if (returningFromFloating || (!isFloatingVisible() &&
                    (args?.get("createIfNeeded") != true || !enterFloating(240, 135)))) {
                    result.success(null)
                    return
                }
                floatingWindow?.expandForRoomSelection()
                if (args?.get("keepCurrent") == true && floatingSiteId == siteId &&
                    floatingRoomId == roomId && hasActiveStream()) {
                    result.success(-1)
                    return
                }
                pendingFloatingTap = false
                floatingRoomRevision++
                stop()
                floatingWindow?.clearDanmaku()
                floatingWindow?.setLoading(true)
                floatingSiteId = siteId
                floatingRoomId = roomId
                result.success(floatingRoomRevision)
            }

            "finishFloatingRoomLoading" -> {
                val args = arguments as? Map<*, *>
                val revision = (args?.get("revision") as? Number)?.toInt()
                if (revision == floatingRoomRevision) floatingWindow?.setLoading(false)
                result.success(true)
            }

            "openFloatingRoom" -> {
                val args = arguments as? Map<*, *>
                val revision = (args?.get("revision") as? Number)?.toInt()
                if (revision != floatingRoomRevision || !isFloatingVisible() || returningFromFloating) {
                    result.success(false)
                    return
                }
                val url = args?.get("url") as? String
                if (url.isNullOrEmpty()) {
                    result.error("bad_args", "播放地址为空", null)
                    return
                }
                val headers = (args?.get("headers") as? Map<*, *>)?.entries
                    ?.associate { it.key.toString() to it.value.toString() }
                open(url, headers, forceReload = true)
                result.success(true)
            }

            // 原生播放器当前是否还有可用的流（用于判断能否直接接管而不是重新取流）
            "hasActiveStream" -> {
                val args = arguments as? Map<*, *>
                result.success(hasActiveStream(requireReady = args?.get("requireReady") == true))
            }

            // 小窗里正在播的房间。Dart 启动时读回，用于恢复 FloatingSession。
            "getFloatingRoom" -> {
                if (!isFloating || floatingSiteId == null || floatingRoomId == null) {
                    result.success(null)
                } else {
                    result.success(
                        mapOf(
                            "siteId" to floatingSiteId,
                            "roomId" to floatingRoomId,
                        )
                    )
                }
            }

            "setFloatingRoom" -> {
                val args = arguments as? Map<*, *>
                val siteId = args?.get("siteId") as? String
                val roomId = args?.get("roomId") as? String
                if (siteId != floatingSiteId || roomId != floatingRoomId) {
                    floatingWindow?.clearDanmaku()
                }
                floatingSiteId = siteId
                floatingRoomId = roomId
                result.success(true)
            }

            // ------------------------------------------------------ 小窗弹幕
            //
            // 小窗是系统悬浮窗，进小窗时 Flutter 渲染树已经销毁，
            // 弹幕只能由原生绘制。这三个方法负责把「是否显示」「样式」「内容」
            // 从小窗播放期间仍存活的 Dart 侧（FloatingSession）送进来。
            "setFloatingDanmakuEnabled" -> {
                val args = arguments as? Map<*, *>
                val enabled = args?.get("enabled") as? Boolean ?: false
                val applied = floatingWindow?.setDanmakuEnabled(enabled) ?: false
                result.success(applied)
            }

            "setFloatingDanmakuOptions" -> {
                val args = arguments as? Map<*, *>
                val window = floatingWindow
                if (window == null) {
                    // 小窗还没建：静默成功，等窗口建好 Dart 侧会再同步一次
                    result.success(true)
                } else {
                    window.updateDanmakuOptions(
                        fontSize = (args?.get("fontSize") as? Number)?.toFloat() ?: 16f,
                        fontWeight = (args?.get("fontWeight") as? Number)?.toInt() ?: 4,
                        strokeWidth = (args?.get("strokeWidth") as? Number)?.toFloat() ?: 1.5f,
                        opacity = (args?.get("opacity") as? Number)?.toFloat() ?: 1f,
                        area = (args?.get("area") as? Number)?.toFloat() ?: 0.8f,
                        duration = (args?.get("duration") as? Number)?.toInt() ?: 10,
                        topMargin = (args?.get("topMargin") as? Number)?.toFloat() ?: 0f,
                        bottomMargin = (args?.get("bottomMargin") as? Number)?.toFloat() ?: 0f,
                        maxConcurrent = (args?.get("maxConcurrent") as? Number)?.toInt() ?: 8,
                        dedupWindowSeconds = (args?.get("dedupWindowSeconds") as? Number)?.toInt() ?: 0,
                    )
                    result.success(true)
                }
            }

            "addFloatingDanmaku" -> {
                val args = arguments as? Map<*, *>
                val window = floatingWindow
                if (window != null) {
                    // 一次可以送多条：直播弹幕是批量的，
                    // 每条一次 channel 往返会明显增加主线程开销。
                    val items = args?.get("items") as? List<*>
                    if (items != null) {
                        window.addDanmaku(items, floatingSiteId.orEmpty())
                    } else {
                        val text = args?.get("text") as? String
                        if (!text.isNullOrEmpty()) {
                            val color = (args?.get("color") as? Number)?.toInt()
                                ?: android.graphics.Color.WHITE
                            window.addDanmaku(text, color, args?.get("siteId")?.toString() ?: floatingSiteId.orEmpty())
                        }
                    }
                }
                result.success(true)
            }

            "clearFloatingDanmaku" -> {
                floatingWindow?.clearDanmaku()
                result.success(true)
            }

            "pause" -> {
                player?.playWhenReady = false
                result.success(true)
            }

            "startBackgroundPlayback" -> {
                startBackgroundPlayback(arguments as? Map<*, *> ?: emptyMap<Any, Any>(), result)
            }

            "getPlaybackRoom" -> {
                result.success(if (currentUrl.isNullOrEmpty()) null else mapOf(
                    "siteId" to playbackSiteId, "roomId" to playbackRoomId,
                ))
            }

            // 初始方向由点击决定，后续翻向由稳定的物理姿态决定。
            // arguments: "landscape" / "portrait" / "restore" / "auto"
            "setScreenOrientation" -> {
                setScreenOrientation(arguments as? String)
                result.success(true)
            }

            "stop" -> {
                stop()
                result.success(true)
            }

            "release" -> {
                release()
                result.success(true)
            }

            "releaseAll" -> {
                releaseAll()
                result.success(true)
            }

            "setVolume" -> {
                val volume = (arguments as? Number)?.toFloat() ?: 1f
                setPlaybackVolume(volume)
                result.success(true)
            }

            "getSystemVolumeState" -> {
                handleSystemVolume(null, result)
            }

            "setSystemVolumeIndex" -> {
                val index = arguments as? Int
                if (index == null) {
                    result.error("bad_args", "系统音量档位必须为整数", null)
                    return
                }
                handleSystemVolume(index, result)
            }

            "isPlaying" -> result.success(player?.isPlaying == true)

            // 当前正在播放的地址（播放信息面板展示、排障用）
            "getCurrentUrl" -> result.success(currentUrl)

            // 当前视频真实分辨率。
            //
            // videoSize 事件只在尺寸「变化」时发射，复用播放器
            // （小窗回页面、再次进同一主播）时新页面收不到事件，
            // 必须能被主动查询一次，否则 videoAspectRatio / isVertical
            // 会停在默认值，表现为「横屏视频双击全屏不转横屏」。
            "getVideoSize" -> {
                val size = displayVideoSize
                if (size == null) {
                    result.success(null)
                } else {
                    result.success(
                        mapOf(
                            "width" to size.width,
                            "height" to size.height,
                            // 带上 SAR 修正后的真实宽高比，Dart 侧优先用它
                            // 参与布局，不要自己拿 width/height 相除。
                            "aspectRatio" to videoAspect,
                        )
                    )
                }
            }

            // 开关播放参数采集。
            //
            // 面板打开时传 true，原生侧开始采集并通过 EventChannel 推
            // "metrics" 事件；关闭时传 false，采集逻辑全部短路，
            // 不再有任何计算和回调（需求要求「关闭后不在后台继续监听」）。
            "setMetricsListening" -> {
                val listening = arguments as? Boolean ?: false
                setMetricsListening(listening)
                result.success(true)
            }

            // 主动读一次播放参数（面板刚打开、或事件还没到时用）
            "getPlaybackMetrics" -> result.success(readPlaybackMetrics())

            "setFloatingWindowSettings" -> {
                val args = arguments as? Map<*, *>
                floatingWindowEnabled = args?.get("enabled") as? Boolean ?: true
                val onLeave = floatingWindowEnabled && args?.get("onLeave") == true && !isTvDevice()
                if (onLeave != floatingOnLeaveEnabled) {
                    floatingOnLeaveEnabled = onLeave
                    // 强制小窗允许与其他应用同时播放，避免对方先取得焦点导致停播。
                    player?.setAudioAttributes(mediaAudioAttributes, !onLeave)
                }
                floatingWindowReturnInSystemWindow =
                    args?.get("returnInSystemWindow") as? Boolean ?: false
                val radius = (args?.get("cornerRadius") as? Number)?.toFloat() ?: 0f
                floatingWindowCornerRadius = if (radius.isFinite()) radius.coerceIn(0f, 16f) else 0f
                floatingWindowDockEnabled = args?.get("dockEnabled") as? Boolean ?: true
                // 百分比优先；兼容旧开关参数，100%时贴边也保持原音量。
                floatingWindowDockVolumePercent = (args?.get("dockVolumePercent") as? Number)
                    ?.toInt()?.coerceIn(10, 100)
                    ?: if (args?.get("dockVolumeEnabled") == false) 100 else 30
                floatingWindow?.updateSettings(
                    floatingWindowCornerRadius,
                    floatingWindowDockEnabled
                )
                updateFloatingVolumeGain()
                // 关闭正在播放的小窗时由现有会话回到直播页，不销毁播放器或断流。
                if (!floatingWindowEnabled && isFloating) {
                    onFloatingTap(allowSystemWindow = false)
                }
                result.success(true)
            }

            "enterFloating" -> {
                val args = arguments as? Map<*, *>
                val width = (args?.get("width") as? Number)?.toInt() ?: 480
                val height = (args?.get("height") as? Number)?.toInt() ?: 270
                enterFloatingFromPage(width, height) { result.success(it) }
            }

            "exitFloating" -> {
                val handover = (arguments as? Map<*, *>)?.get("handoverToPage") == true
                exitFloating(handover) { result.success(true) }
            }

            "isFloating" -> result.success(isFloating)

            "hasOverlayPermission" -> result.success(hasOverlayPermission())

            "requestOverlayPermission" -> {
                requestOverlayPermission()
                result.success(true)
            }

            "isTvDevice" -> result.success(isTvDevice())

            "bringToFront" -> {
                bringAppToFront()
                result.success(true)
            }

            "moveToBack" -> {
                moveTaskToBack()
                result.success(true)
            }

            else -> result.notImplemented()
        }
    }

    /** 系统媒体音量与 ExoPlayer 增益独立；读取不创建或启动播放器。 */
    private fun handleSystemVolume(index: Int?, result: MethodChannel.Result) {
        val audioManager = appContext
            ?.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        if (audioManager == null) {
            result.error("system_volume_unavailable", "系统音量服务不可用", null)
            return
        }
        try {
            val stream = AudioManager.STREAM_MUSIC
            var maxIndex = audioManager.getStreamMaxVolume(stream).coerceAtLeast(0)
            if (index != null) {
                val target = index.coerceIn(0, maxIndex)
                if (audioManager.getStreamVolume(stream) != target) {
                    audioManager.setStreamVolume(stream, target, 0)
                }
                // 输出设备可能发生变化，或音量被系统安全策略限制。
                maxIndex = audioManager.getStreamMaxVolume(stream).coerceAtLeast(0)
            }
            val currentIndex = audioManager.getStreamVolume(stream).coerceIn(0, maxIndex)
            result.success(mapOf("currentIndex" to currentIndex, "maxIndex" to maxIndex))
        } catch (e: Exception) {
            Log.w(TAG, "system volume failed: $e")
            result.error("system_volume_error", "无法读取或设置系统音量", null)
        }
    }

    private fun emit(type: String, payload: Map<String, Any?> = emptyMap()) {
        val sourceSequence = videoSourceSequence
        mainHandler.post {
            if (type == "videoSize" && sourceSequence != videoSourceSequence) return@post
            val sink = eventSink
            // 双保险：sink 可能属于已经销毁的引擎。
            // （normal 路径由 detachEngine 清干净，这里防的是漏清理的情况，
            //  或 post 到主线程执行前引擎刚好被销毁的竞态）
            if (sink == null || engine == null) return@post
            if (type == "floatingTap" && !beginFloatingReturn()) return@post
            val data = HashMap<String, Any?>(payload)
            data["type"] = type
            try {
                sink.success(data)
            } catch (e: Exception) {
                // 引擎销毁过程中发送会抛，不能让它把进程带崩
                Log.w(TAG, "emit $type failed: $e")
                eventSink = null
                if (type == "floatingTap") {
                    pendingFloatingTap = true
                }
            }
        }
    }

    // ---------------------------------------------------------------- 播放控制

    private fun ensurePlayer(): ExoPlayer? {
        val context = appContext ?: return null
        player?.let { return it }

        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                3000,   // minBufferMs：直播不必囤太多，压低首开延迟
                15000,  // maxBufferMs
                800,    // bufferForPlaybackMs
                1200    // bufferForPlaybackAfterRebufferMs
            )
            .build()

        val exoPlayer = ExoPlayer.Builder(context)
            .setLoadControl(loadControl)
            .setAudioAttributes(mediaAudioAttributes, !floatingOnLeaveEnabled)
            .setHandleAudioBecomingNoisy(true)
            .setWakeMode(C.WAKE_MODE_LOCAL)
            .build()

        exoPlayer.addListener(object : Player.Listener {
            override fun onEvents(player: Player, events: Player.Events) {
                syncPlaybackService()
            }

            override fun onPlaybackStateChanged(playbackState: Int) {
                when (playbackState) {
                    Player.STATE_BUFFERING -> {
                        floatingWindow?.setLoading(true)
                        emit("buffering", mapOf("value" to true))
                    }
                    Player.STATE_READY -> {
                        floatingWindow?.setLoading(false)
                        emit("buffering", mapOf("value" to false))
                        emit("playing", mapOf("value" to exoPlayer.isPlaying))
                    }
                    Player.STATE_ENDED -> {
                        floatingWindow?.setLoading(false)
                        emit("completed")
                    }
                    Player.STATE_IDLE -> {}
                }
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                emit("playing", mapOf("value" to isPlaying))
            }

            override fun onPlayerError(error: PlaybackException) {
                hasError = true
                floatingWindow?.setLoading(false)
                emit(
                    "error",
                    mapOf("value" to (error.errorCodeName + ": " + (error.message ?: "")))
                )
            }


        })

        // 采集真实播放参数。
        //
        // 只用 Player.Listener 拿不到 Format；但拿到 Format 也没用——
        // 直播流的 bitrate / frameRate 绝大多数是 -1/0（未知）。
        // 所以这里分两路：
        // 1) Format 只用来取 codecs / 分辨率 / 声道这些**静态**信息；
        // 2) 码率、帧率一律靠实测（见 TransferListener 与 onRenderedFirstFrame）。
        exoPlayer.addAnalyticsListener(object : AnalyticsListener {
            override fun onVideoInputFormatChanged(
                eventTime: AnalyticsListener.EventTime,
                format: Format,
                decoderReuseEvaluation: androidx.media3.exoplayer.DecoderReuseEvaluation?
            ) {
                if (!metricsListening) {
                    return
                }
                videoCodec = format.codecs ?: format.sampleMimeType ?: ""
                // 标称值仅作兜底参考，实测值优先
                declaredBitrate = if (format.bitrate > 0) format.bitrate else 0
                declaredFrameRate = if (format.frameRate > 0f) format.frameRate else 0f
                if (format.width > 0 && format.height > 0) {
                    // ⚠️ 只写 metrics 专用的字段，**绝不能**碰 videoWidth/videoHeight。
                    // Format 里是编码尺寸（1080p = 1920×1088，按宏块对齐），
                    // 而布局要用的是 VideoSize 给的裁切后显示尺寸（1920×1080）。
                    // 写混了会让画面宽高比偏一点点，表现为「用一段时间后画面拉伸」。
                    metricsWidth = format.width
                    metricsHeight = format.height
                }
                emitMetrics()
            }

            override fun onAudioInputFormatChanged(
                eventTime: AnalyticsListener.EventTime,
                format: Format,
                decoderReuseEvaluation: androidx.media3.exoplayer.DecoderReuseEvaluation?
            ) {
                if (!metricsListening) {
                    return
                }
                audioCodec = format.codecs ?: format.sampleMimeType ?: ""
                audioChannels = format.channelCount
                audioSampleRate = format.sampleRate
                emitMetrics()
            }

            override fun onRenderedFirstFrame(
                eventTime: AnalyticsListener.EventTime,
                output: Any,
                renderTimeMs: Long
            ) {
                if (!isCurrentVideoSource(eventTime)) return
                videoSizeReadyForSource = true
                // 相同尺寸换源可能不再发尺寸变化事件，首帧时同步当前源的显示尺寸。
                onVideoSizeChanged(eventTime, exoPlayer.videoSize)
                if (videoWidth > 0 && videoHeight > 0) {
                    emit("videoSize", mapOf(
                        "width" to videoWidth,
                        "height" to videoHeight,
                        "aspectRatio" to videoAspect,
                    ))
                }
            }

            override fun onVideoSizeChanged(
                eventTime: AnalyticsListener.EventTime,
                videoSize: VideoSize
            ) {
                if (!isCurrentVideoSource(eventTime) || videoSize.width <= 0 || videoSize.height <= 0) {
                    return
                }
                // 显示宽高比要带上 SAR：横屏变形宽银幕流（pixelWidthHeightRatio != 1）
                // 直接用 width/height 相除会明显偏窄或偏宽。
                val sarRaw = videoSize.pixelWidthHeightRatio.toDouble()
                // SAR 可能是脏数据（某些转码流会给出 0、负数、NaN 或大得离谱的值），
                // 直接乘上去会把 aspect 放大几十倍，Dart 侧按 `1000 / aspect`
                // 算高度就成了「一条线」。这里先自己挡一道：只接受
                // 0.5~2.0 这个合理区间，其余一律当 1 处理。
                //
                // Dart 侧还会用 w/h 做交叉验证，两层校验各管一段，
                // 因为「脏数据从哪来」不确定，不能只靠一边。
                val sar = if (sarRaw.isFinite() && sarRaw in 0.5..2.0) sarRaw else 1.0
                val newAspect = videoSize.width * sar / videoSize.height

                val sizeChanged =
                    videoWidth != videoSize.width || videoHeight != videoSize.height
                val aspectChanged = kotlin.math.abs(videoAspect - newAspect) > 0.0001

                videoWidth = videoSize.width
                videoHeight = videoSize.height
                videoAspect = newAspect.toDouble()

                // 小窗视频直接铺满输出 View，必须同步窗口比例；首帧回查尺寸时也要执行，
                // 因为新源尺寸可能已在首帧之前缓存，此时 sizeChanged 已经是 false。
                if (videoSizeReadyForSource) {
                    floatingWindow?.updateVideoAspectRatio(newAspect)
                }
                if (videoSizeReadyForSource && (sizeChanged || aspectChanged)) {
                    // Media3 自行布局原生 PlayerView；尺寸变化不手动重绑输出。
                    emit(
                        "videoSize",
                        mapOf(
                            "width" to videoSize.width,
                            "height" to videoSize.height,
                            // Dart 侧优先用这个值算宽高比，避免自己相除时
                            // 忽略 SAR 与旋转。
                            "aspectRatio" to newAspect.toDouble(),
                        )
                    )
                }
                if (metricsListening) emitMetrics()
            }
        })

        player = exoPlayer
        exoPlayer.trackSelectionParameters = exoPlayer.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, backgroundAudioOnly).build()
        applyPlaybackVolume()
        boundSurface = null
        applySurface()
        return exoPlayer
    }

    /** 把当前实测到的播放参数推给 Dart 侧 */
    private fun emitMetrics() {
        if (!metricsListening) {
            return
        }
        sampleRenderedFrameRate()
        // 码率优先用实测值；实测还没出来时才退回标称值
        val bitrate = if (measuredBitrate > 0) measuredBitrate else declaredBitrate.toLong()
        // 帧率同理
        val frameRate = if (frameRateSampled) measuredFrameRate else declaredFrameRate
        val displaySize = displayVideoSize
        emit("metrics", mapOf(
            // 优先展示 VideoSize 的实际画面尺寸，Format 编码尺寸只在首帧前兜底。
            "width" to (displaySize?.width ?: metricsWidth),
            "height" to (displaySize?.height ?: metricsHeight),
            "aspectRatio" to videoAspect,
            // videoBitrate 是**整条流**的实测码率（音视频合计，含容器开销），
            // 这正是用户在播放器里看到的那个数字
            "videoBitrate" to bitrate,
            "frameRate" to frameRate,
            "videoCodec" to videoCodec,
            "audioCodec" to audioCodec,
            "audioChannels" to audioChannels,
            "audioSampleRate" to audioSampleRate,
            // 实测还是标称，UI 上要能区分，否则数字来源不明
            "bitrateMeasured" to (measuredBitrate > 0),
            "frameRateMeasured" to frameRateSampled,
            "url" to (currentUrl ?: ""),
        ))
    }

    /**
     * 统计真实下载速率。
     *
     * 这是「码率」的可靠来源：直播流不断有新的媒体包进来，
     * 按「累计字节 / 累计时长」算出来的就是当前实际消费的带宽，
     * 也就是这条视频流真实的码率（含容器与音频开销）。
     *
     * 每次 onLoadCompleted 后重置基准，避免长时间播放后
     * 早期的高码率把当前值拉高（比如起播时缓冲了几十秒）。
     */
    private inner class BitrateTransferListener : TransferListener {
        override fun onTransferInitializing(
            source: DataSource,
            dataSpec: DataSpec,
            isNetwork: Boolean
        ) {}

        override fun onTransferStart(
            source: DataSource,
            dataSpec: DataSpec,
            isNetwork: Boolean
        ) {
            if (!metricsListening) {
                return
            }
            if (loadStartTime == 0L) {
                loadStartTime = System.currentTimeMillis()
                loadStartBytes = totalLoadedBytes
            }
        }

        override fun onBytesTransferred(
            source: DataSource,
            dataSpec: DataSpec,
            isNetwork: Boolean,
            bytesTransferred: Int
        ) {
            if (!metricsListening || !isNetwork) {
                return
            }
            totalLoadedBytes += bytesTransferred
            val now = System.currentTimeMillis()
            if (loadStartTime == 0L) {
                loadStartTime = now
                loadStartBytes = totalLoadedBytes
                return
            }
            val elapsed = now - loadStartTime
            // 采样窗口至少 2 秒：短窗口会把突发流量算成极高的码率
            if (elapsed >= 2000) {
                val bytes = totalLoadedBytes - loadStartBytes
                measuredBitrate = bytes * 8 * 1000 / elapsed
            }
        }

        override fun onTransferEnd(
            source: DataSource,
            dataSpec: DataSpec,
            isNetwork: Boolean
        ) {}
    }

    fun readPlaybackMetrics(): Map<String, Any> {
        reloadMetricsFromTracks()
        sampleRenderedFrameRate()
        val displaySize = displayVideoSize
        return mapOf(
            "width" to (displaySize?.width ?: metricsWidth),
            "height" to (displaySize?.height ?: metricsHeight),
            "aspectRatio" to videoAspect,
            "videoBitrate" to if (measuredBitrate > 0) measuredBitrate else declaredBitrate.toLong(),
            "frameRate" to if (frameRateSampled) measuredFrameRate else declaredFrameRate,
            "videoCodec" to videoCodec, "audioCodec" to audioCodec,
            "audioChannels" to audioChannels, "audioSampleRate" to audioSampleRate,
            "bitrateMeasured" to (measuredBitrate > 0),
            "frameRateMeasured" to frameRateSampled,
            "url" to (currentUrl ?: ""),
        )
    }

    /** 开/关播放参数采集。关闭后不再采集也不再回调 Dart。 */
    fun setMetricsListening(listening: Boolean) {
        metricsListening = listening
        if (listening) {
            // 重新开始测量：清掉上一次打开面板时的累计值，
            // 否则「关掉再打开」会立刻显示一个旧的、与当前流无关的码率。
            resetMetricsSampling()
            reloadMetricsFromTracks()
            emitMetrics()
        } else {
            videoCodec = ""
            measuredBitrate = 0
            measuredFrameRate = 0f
            declaredBitrate = 0
            declaredFrameRate = 0f
            audioCodec = ""
            audioChannels = 0
            audioSampleRate = 0
            resetMetricsSampling()
        }
    }

    private fun resetMetricsSampling() {
        loadStartBytes = totalLoadedBytes
        loadStartTime = System.currentTimeMillis()
        measuredBitrate = 0
        resetFrameRateSampling()
    }

    /** 帧率按解码器实际渲染的输出帧数采样，调用方每秒读取一次即可。 */
    private fun sampleRenderedFrameRate() {
        if (!metricsListening) return
        val counters = player?.videoDecoderCounters
        if (counters == null) {
            resetFrameRateSampling()
            return
        }
        counters.ensureUpdated()
        val renderedFrames = counters.renderedOutputBufferCount
        val now = SystemClock.elapsedRealtime()
        if (frameRateCounters !== counters || now <= frameRateSampleTime || renderedFrames < frameCounterBaseline) {
            frameRateCounters = counters
            frameCounterBaseline = renderedFrames
            frameRateSampleTime = now
            measuredFrameRate = 0f
            frameRateSampled = false
            return
        }
        val elapsed = now - frameRateSampleTime
        if (elapsed >= 1000L) {
            measuredFrameRate = (renderedFrames - frameCounterBaseline) * 1000f / elapsed
            frameRateSampled = true
            frameCounterBaseline = renderedFrames
            frameRateSampleTime = now
        }
    }

    private fun resetFrameRateSampling() {
        frameRateCounters = null
        frameCounterBaseline = 0
        frameRateSampleTime = 0L
        measuredFrameRate = 0f
        frameRateSampled = false
    }

    /**
     * 从当前已解码的轨道信息里读取**静态**参数（编码、分辨率、声道）。
     *
     * 用户打开面板时流往往已经播了很久，onVideoInputFormatChanged
     * 早就回调完了，必须回读一次 currentTracks，
     * 否则编码/分辨率会显示「未知」。
     *
     * 注意：这里**不**读 bitrate / frameRate —— 直播流的这两个字段
     * 绝大多数是 -1/0，读出来只会得到一个假的「未知」，
     * 真实的码率/帧率由 TransferListener 与帧计数实测得到。
     */
    private fun reloadMetricsFromTracks() {
        try {
            val tracks = player?.currentTracks ?: return
            // 视频分辨率取到一条就够了。用标记位而不是 return：
            // 视频组通常排在音频组前面，直接返回会把声道/采样率一起跳过。
            var videoResolved = false
            for (group in tracks.groups) {
                for (i in 0 until group.length) {
                    // 只看**当前选中**的轨。
                    // 不判断的话，HLS 多码率轨或切清晰度后残留的旧轨
                    // 会一起被遍历，最后一条覆盖前面的，
                    // 面板就显示成「非当前播放轨」的分辨率。
                    if (!group.isTrackSelected(i)) continue
                    val format = group.getTrackFormat(i) ?: continue
                    when (group.type) {
                        C.TRACK_TYPE_VIDEO -> {
                            if (videoResolved) continue
                            if (videoCodec.isEmpty()) {
                                videoCodec = format.codecs ?: format.sampleMimeType ?: ""
                            }
                            // 标称值只做兜底，实测值优先
                            if (declaredBitrate <= 0 && format.bitrate > 0) {
                                declaredBitrate = format.bitrate
                            }
                            if (declaredFrameRate <= 0f && format.frameRate > 0f) {
                                declaredFrameRate = format.frameRate
                            }
                            if (format.width > 0 && format.height > 0) {
                                // 这里的宽高是**编码**尺寸（1080p = 1920×1088），
                                // 只在首帧提供 VideoSize 前作为信息显示的兜底。
                                metricsWidth = format.width
                                metricsHeight = format.height
                                videoResolved = true
                            }
                        }
                        C.TRACK_TYPE_AUDIO -> {
                            audioCodec = format.codecs ?: format.sampleMimeType ?: ""
                            if (format.channelCount > 0) audioChannels = format.channelCount
                            if (format.sampleRate > 0) audioSampleRate = format.sampleRate
                        }
                    }
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "reloadMetricsFromTracks failed: $e")
        }
    }

    private fun isCurrentVideoSource(eventTime: AnalyticsListener.EventTime): Boolean {
        val timeline = eventTime.timeline
        if (timeline.isEmpty || eventTime.windowIndex !in 0 until timeline.windowCount) return false
        val mediaId = timeline.getWindow(eventTime.windowIndex, Timeline.Window()).mediaItem.mediaId
        return currentUrl != null && mediaId == videoSourceSequence.toString()
    }

    private fun resetVideoSizeForSourceChange() {
        videoSourceSequence++
        floatingEntryFrame = null
        floatingReturnFrame = null
        videoWidth = 0
        videoHeight = 0
        videoAspect = 0.0
        videoSizeReadyForSource = false
        metricsWidth = 0
        metricsHeight = 0
        resetFrameRateSampling()
    }

    private fun playbackUserAgent(headers: Map<String, String>?): String {
        // 部分 CDN 的签名绑定取流 UA；Media3 的 setUserAgent 会覆盖请求头中的值。
        return headers?.entries
            ?.firstOrNull { it.key.equals("User-Agent", ignoreCase = true) }
            ?.value
            ?.takeIf { it.isNotBlank() }
            ?: ("Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 " +
                "(KHTML, like Gecko) Chrome/114.0.0.0 Mobile Safari/537.36")
    }

    @SuppressLint("UnsafeOptInUsageError")
    fun open(url: String, headers: Map<String, String>?, forceReload: Boolean = false) {
        val exoPlayer = ensurePlayer() ?: return
        updateBackgroundVideoMode()

        // ENDED 必须重新 prepare；停滞恢复也必须能强制重载同一个地址。
        if (!forceReload && url == currentUrl && !hasError &&
            (exoPlayer.playbackState == Player.STATE_READY ||
                exoPlayer.playbackState == Player.STATE_BUFFERING)) {
            if (!backgroundPlaybackRequested) exoPlayer.playWhenReady = true
            return
        }

        currentUrl = url
        hasError = false
        resetVideoSizeForSourceChange()

        val context = appContext ?: return

        val httpFactory = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(15000)
            .setReadTimeoutMs(15000)
            // 真实码率只能靠统计网络字节拿到，Format.bitrate 对直播流无效
            .setTransferListener(BitrateTransferListener())
            .setUserAgent(playbackUserAgent(headers))

        if (!headers.isNullOrEmpty()) {
            httpFactory.setDefaultRequestProperties(headers)
        }

        val dataSourceFactory = DefaultDataSource.Factory(context, httpFactory)
        val mediaSource = DefaultMediaSourceFactory(dataSourceFactory, NativeColorExtractorsFactory())
            .createMediaSource(MediaItem.Builder().setUri(Uri.parse(url))
                .setMediaId(videoSourceSequence.toString()).build())

        exoPlayer.setMediaSource(mediaSource)
        prepareSource(exoPlayer)
        if (!backgroundPlaybackRequested) exoPlayer.playWhenReady = true
        syncPlaybackService()
    }

    fun reload(url: String, headers: Map<String, String>?) {
        currentUrl = null
        hasError = false
        open(url, headers)
    }

    /**
     * 无缝换源：只替换媒体源，不销毁播放器、不重建 Surface。
     *
     * 保留 PlayerView 与输出绑定。换源仍需要重新缓冲，
     * PlayerView 在此期间保留上一帧，直到新源开始输出。
     *
     * 直播平台（斗鱼 wsSecret/wsTime、虎牙 txSecret 等）的取流地址带时效签名，
     * 播放十几分钟后地址失效，此时播放器既不报错也不 ended，只是卡住。
     * 上层重新取到新地址后应调本方法续播，而不是重新 open。
     */
    @SuppressLint("UnsafeOptInUsageError")
    fun switchSource(url: String, headers: Map<String, String>?) {
        val exoPlayer = player ?: return
        val context = appContext ?: return

        currentUrl = url
        hasError = false
        resetVideoSizeForSourceChange()

        val httpFactory = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(15000)
            .setReadTimeoutMs(15000)
            // 真实码率只能靠统计网络字节拿到，Format.bitrate 对直播流无效
            .setTransferListener(BitrateTransferListener())
            .setUserAgent(playbackUserAgent(headers))

        if (!headers.isNullOrEmpty()) {
            httpFactory.setDefaultRequestProperties(headers)
        }

        val dataSourceFactory = DefaultDataSource.Factory(context, httpFactory)
        val mediaSource = DefaultMediaSourceFactory(dataSourceFactory, NativeColorExtractorsFactory())
            .createMediaSource(MediaItem.Builder().setUri(Uri.parse(url))
                .setMediaId(videoSourceSequence.toString()).build())

        // 换源：setMediaSource + prepare 会重新缓冲，但不释放解码器与 Surface。
        exoPlayer.setMediaSource(mediaSource)
        prepareSource(exoPlayer)
        if (!backgroundPlaybackRequested) exoPlayer.playWhenReady = true

        // Surface 可能因为在换源期间被重建过，重新确认一次绑定
        boundSurface = null
        applySurface()
    }

    /**
     * 原生播放器里是否还有一条「活着」的流。
     *
     * 用于「点小窗/点同一主播回到播放页」时判断：
     * 播放器还在跑就直接接管画面，不必重新取流，
     * 否则才会走完整的取流流程。
     */
    fun hasActiveStream(requireReady: Boolean = false): Boolean {
        val exoPlayer = player ?: return false
        if (currentUrl.isNullOrEmpty() || hasError) {
            return false
        }
        return when (exoPlayer.playbackState) {
            Player.STATE_READY -> true
            Player.STATE_BUFFERING -> !requireReady
            else -> false
        }
    }

    private fun stop() {
        suspendedForLock = false
        backgroundPlaybackRequested = false
        playbackAvatarUrl = ""
        playbackSiteId = null
        playbackRoomId = null
        floatingWindow?.setLoading(false)
        floatingWindow?.clearHeldFrame()
        // 明确停止/换房才清旧画面，普通切线仍保留当前帧。
        fullscreenView?.setKeepContentOnPlayerReset(false)
        player?.stop()
        player?.clearMediaItems()
        fullscreenView?.setKeepContentOnPlayerReset(true)
        currentUrl = null
        hasError = false
        resetVideoSizeForSourceChange()
        syncPlaybackService()
    }

    fun release() {
        PlatformEmotes.clearCache()
        pendingFloatingTap = false
        restoreFloatingOnResume = false
        suspendedForLock = false
        pendingFloatingExit?.let { finishFloatingExit(it, null) }
        surfaceBindingRevision++
        floatingReturnFrame = null
        floatingRoomRevision++
        floatingWindow?.setLoading(false)
        floatingWindow?.clearHeldFrame()
        onFloatingDockStateChanged(false, animate = false)
        playbackVolume = 1f
        returningFromFloating = false
        hasError = false
        currentUrl = null
        resetVideoSizeForSourceChange()
        boundSurface = null
        floatingVideoOutput = null
        // 播放器都释放了，小窗房间信息也没有意义了
        floatingSiteId = null
        floatingRoomId = null
        stoppedPageInBackground = false
        backgroundPlaybackRequested = false
        playbackAvatarUrl = ""
        playbackSiteId = null
        playbackRoomId = null
        pendingPlaybackNotificationTap = false
        player?.release()
        player = null
        syncPlaybackService()
    }

    /** 关闭小窗时结束播放。 */
    fun releaseAll() {
        release()
    }

    // ---------------------------------------------------------------- Surface 调度

    fun attachFloatingSurface(surface: Surface, onFrameCaptured: (android.graphics.Bitmap?) -> Unit) {
        floatingVideoOutput = FloatingVideoOutput(surface, onFrameCaptured)
        applySurface()
    }

    fun detachFloatingSurface(surface: Surface) {
        if (floatingVideoOutput?.surface !== surface) {
            return
        }
        floatingVideoOutput = null
        applySurface()
    }

    /**
     * 按优先级选出输出目标并绑定。
     * 优先级：悬浮窗 > 原生播放页。
     * 这样「页面销毁」或「小窗关闭」任一事件发生时，输出都会自动落到另一方。
     */
    private fun applySurface() {
        val revision = ++surfaceBindingRevision
        val exoPlayer = player ?: return
        val fullscreen = fullscreenView
        if (backgroundAudioOnly) {
            fullscreen?.player = null
            exoPlayer.clearVideoSurface()
            boundSurface = null
            return
        }
        val floatingOutput = floatingVideoOutput
        if (fullscreen != null && (floatingOutput == null || returningFromFloating)) {
            boundSurface = null
            if (fullscreen.player !== exoPlayer) fullscreen.player = exoPlayer
            return
        }
        val target = floatingOutput?.surface
        val entryFrame = floatingEntryFrame
        floatingEntryFrame = null
        fun bindOutput() {
            if (target === boundSurface) return
            boundSurface = target
            if (target == null) exoPlayer.clearVideoSurface()
            else exoPlayer.setVideoSurface(target)
        }
        if (fullscreen?.player != null) {
            fun handOver(frame: Bitmap?) {
                onHoldFullscreenFrame?.invoke(frame)
                floatingOutput?.onFrameCaptured?.invoke(frame)
                fullscreen.player = null
                bindOutput()
            }
            if (entryFrame != null) {
                handOver(entryFrame)
                return
            }
            val sourceSequence = videoSourceSequence
            fullscreen.captureFrame { bitmap ->
                // 截图等待期间可能已返回、换页或释放，旧回调不能再抢输出。
                if (revision == surfaceBindingRevision && player === exoPlayer &&
                    fullscreenView === fullscreen && floatingVideoOutput === floatingOutput) {
                    handOver(bitmap.takeIf { sourceSequence == videoSourceSequence })
                }
            }
        } else {
            bindOutput()
        }
    }

    // ---------------------------------------------------------------- 悬浮窗

    /** 播放页完全不可见时同步开窗，失败时复用听播服务，保留当前流。 */
    fun enterFloatingOnLeave(page: Map<*, *>): Boolean {
        val source = player ?: return false
        if (!floatingOnLeaveEnabled || backgroundPlaybackRequested || screenLocked() ||
            isFloating || isFloatingVisible() || returningFromFloating ||
            fullscreenView == null || !source.playWhenReady || !hasActiveStream() ||
            page["siteId"] != playbackSiteId || page["roomId"] != playbackRoomId) return false
        val ratio = videoAspect.takeIf { it.isFinite() && it > 0 } ?: (16.0 / 9)
        if (!enterFloating(240, (240 / ratio).roundToInt(), fromPlaybackPage = true)) {
            val context = appContext ?: return false
            val artist = listOfNotNull(page["userName"], page["siteName"]).joinToString(" · ")
            requestBackgroundAudio(page["title"] as? String, artist, page["avatar"] as? String, manual = false)
            NativePlaybackService.start(context) { ready ->
                if (!ready && player === source && needsPlaybackService()) {
                    if (activityVisible) backgroundPlaybackRequested = false
                    else stopPlaybackFromNotification()
                }
            }
            return false
        }
        floatingRoomRevision++
        floatingSiteId = playbackSiteId
        floatingRoomId = playbackRoomId
        restoreFloatingOnResume = true
        return true
    }

    private fun enterFloatingFromPage(width: Int, height: Int, onCompleted: (Boolean) -> Unit) {
        val fullscreen = fullscreenView
        val sourcePlayer = player
        if (isFloatingVisible() || !floatingWindowEnabled || isTvDevice() || !hasOverlayPermission() ||
            fullscreen == null || sourcePlayer == null || fullscreen.player !== sourcePlayer ||
            currentUrl == null) {
            onCompleted(enterFloating(width, height))
            return
        }
        val roomRevision = floatingRoomRevision
        val siteId = playbackSiteId
        val roomId = playbackRoomId
        val sourceSequence = videoSourceSequence
        // 小窗挂载前备好首张画面，Dart 收到成功后就可以关闭播放页。
        fullscreen.captureFrame { bitmap ->
            if (fullscreenView !== fullscreen || player !== sourcePlayer ||
                floatingRoomRevision != roomRevision || playbackSiteId != siteId ||
                playbackRoomId != roomId || currentUrl == null) {
                onCompleted(false)
            } else {
                val frame = bitmap.takeIf { sourceSequence == videoSourceSequence }
                onCompleted(enterFloating(width, height, frame, fromPlaybackPage = true))
            }
        }
    }

    private fun enterFloating(
        width: Int, height: Int, initialFrame: Bitmap? = null, fromPlaybackPage: Boolean = false
    ): Boolean {
        if (!floatingWindowEnabled || isTvDevice()) {
            return false
        }
        if (!hasOverlayPermission()) {
            return false
        }
        val context = appContext ?: return false
        // 新一轮进入先结束上轮退出，迟到的截图不能再隐藏重新打开的窗口。
        pendingFloatingExit?.let { finishFloatingExit(it, null) }
        floatingReturnFrame = null
        returningFromFloating = false
        val window = floatingWindow ?: FloatingPlayerWindow(context, this).also { floatingWindow = it }
        window.updateSettings(floatingWindowCornerRadius, floatingWindowDockEnabled)
        if (!window.isWindowShowing()) floatingEntryFrame = initialFrame
        val shown = window.show(width, height, initialFrame, fromPlaybackPage)
        if (!shown) floatingEntryFrame = null
        if (shown) {
            isFloating = true
            backgroundPlaybackRequested = false
            updateBackgroundVideoMode()
            syncPlaybackService()
        }
        return shown
    }

    private fun exitFloating(handoverToPage: Boolean = false, onCompleted: () -> Unit) {
        pendingFloatingTap = false
        restoreFloatingOnResume = false
        pendingFloatingExit?.let { it.completions.add(onCompleted); return }
        floatingEntryFrame = null
        floatingRoomRevision++
        val window = floatingWindow
        if (window == null || !window.isWindowShowing()) {
            isFloating = false
            onCompleted()
            return
        }
        val request = FloatingExitRequest(window, mutableListOf(onCompleted))
        pendingFloatingExit = request
        returningFromFloating = true
        if (!handoverToPage) {
            finishFloatingExit(request, null)
            return
        }
        floatingReturnFrame = null
        val sourcePlayer = player
        val sourceSequence = videoSourceSequence
        window.captureFrame { bitmap ->
            if (pendingFloatingExit !== request) return@captureFrame
            val frame = bitmap.takeIf { player === sourcePlayer &&
                sourceSequence == videoSourceSequence && floatingWindow === window }
            finishFloatingExit(request, frame)
        }
    }

    private fun finishFloatingExit(request: FloatingExitRequest, frame: android.graphics.Bitmap?) {
        if (pendingFloatingExit !== request) return
        pendingFloatingExit = null
        frame?.takeIf { fullscreenView?.player !== player }?.let {
            // 新页面可能尚未创建，保留快照直到它挂载。
            floatingReturnFrame = it
            // 页面已经接管输出时不再保存或盖回旧截图，避免遮住已显示的首帧。
            runCatching { onHoldFullscreenFrame?.invoke(it) }
                .onFailure { error -> Log.w(TAG, "Unable to hold floating return frame", error) }
        }
        // 交还输出必须独立于新流是否出帧。缓冲/停流时可能永远没有首帧，
        // 读取当前 Texture 快照后就移除窗口，完成 Dart 正在等待的交接，不等待新流首帧。
        try {
            request.window.hide()
        } finally {
            returningFromFloating = false
            isFloating = false
            updateBackgroundVideoMode()
            syncPlaybackService()
            try {
                applySurface()
            } finally {
                request.completions.forEach { completion ->
                    runCatching { completion() }.onFailure { Log.w(TAG, "Unable to finish floating exit", it) }
                }
            }
        }
    }

    fun hasOverlayPermission(): Boolean {
        val context = appContext ?: return false
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Settings.canDrawOverlays(context)
        } else {
            true
        }
    }

    private fun requestOverlayPermission() {
        val context = activity ?: appContext ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val intent = Intent(
                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:" + context.packageName)
            )
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            try {
                context.startActivity(intent)
            } catch (_: Exception) {
            }
        }
    }

    /** 把 App 拉回前台。只做这一步，画面接管由 Dart 侧复用已有页面实例完成。 */
    private fun bringAppToFront(openInSystemWindow: Boolean = false) {
        val context = appContext ?: return
        try {
            val intent = context.packageManager.getLaunchIntentForPackage(context.packageName)
                ?: return
            intent.addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP
            )
            // 不要加 FLAG_ACTIVITY_RESET_TASK_IF_NEEDED：
            // 它会在需要时把任务栈清回初始状态，直播页被弹掉，
            // 用户看到的就是「点小窗只打开了 App 首页」。
            if (openInSystemWindow && SystemFloatingWindowLauncher.tryLaunch(context, intent)) {
                return
            }
            context.startActivity(intent)
        } catch (error: Exception) {
            Log.w(TAG, "Unable to bring app to front", error)
        }
    }

    /** 把 App 退到后台。
     *
     * 与「销毁直播页」不同：Activity 与 Flutter 引擎都保留，
     * 直播页的控制器实例、播放器实例全部存活，只是界面不可见。
     * 这样点击小窗回到前台时，原页面原样恢复，无需重建。
     */
    private fun moveTaskToBack() {
        val act = activity ?: return
        mainHandler.post {
            try {
                act.moveTaskToBack(true)
            } catch (_: Exception) {
            }
        }
    }

    /** 点击悬浮窗时记录返回请求，后台拉起期间继续由小窗播放。 */
    fun onFloatingTap(allowSystemWindow: Boolean = true) {
        // 在通知 Dart 接管前记录状态；App 已可见时保持其现有窗口形态。
        val openInSystemWindow = allowSystemWindow && floatingWindowReturnInSystemWindow &&
            !activityVisible && isFloatingVisible()
        requestFloatingReturn()
        bringAppToFront(openInSystemWindow)
    }

    private fun requestFloatingReturn() {
        if (!isFloating || returningFromFloating) return
        restoreFloatingOnResume = false
        pendingFloatingTap = true
        dispatchPendingFloatingTap()
    }

    private fun dispatchPendingFloatingTap() {
        // 若在 onStart 前就让 Dart 关闭小窗，后台策略会先禁用视频轨，
        // 回前台重新选轨产生的缓冲又会让页面误判旧流不可接管。
        if (pendingFloatingTap && activityVisible && eventSink != null) emit("floatingTap")
    }

    private fun beginFloatingReturn(): Boolean {
        // 主线程消息排队期间可能再次退到后台、关闭小窗或收到重复点击。
        if (!pendingFloatingTap || !activityVisible || !isFloating || returningFromFloating) return false
        pendingFloatingTap = false
        // 等待前台期间允许小窗正常加载，交接开始后拒绝迟到的换房结果。
        floatingRoomRevision++
        floatingWindow?.setLoading(false)
        onPrepareFloatingReturn?.invoke()
        return true
    }

    fun onFloatingClosed() {
        isFloating = false
        // 小窗没了，房间信息一起清掉，避免下次进 App 误以为还在小窗播放
        floatingSiteId = null
        floatingRoomId = null
        releaseAll()
        emit("floatingClosed")
    }

    fun isTvDevice(): Boolean {
        val context = appContext ?: return false
        val pm = context.packageManager
        val leanback = pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        val television = pm.hasSystemFeature(PackageManager.FEATURE_TELEVISION)
        val noTouch = !pm.hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN)
        return leanback || television || noTouch
    }
}
