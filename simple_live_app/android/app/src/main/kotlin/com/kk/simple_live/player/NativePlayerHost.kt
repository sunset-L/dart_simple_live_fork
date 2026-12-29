package com.kk.simple_live.player

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.app.Activity
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.graphics.Canvas
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewTreeObserver
import android.view.animation.LinearInterpolator
import android.widget.FrameLayout
import android.widget.ImageView
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.renderer.FlutterRenderer
import io.flutter.embedding.engine.renderer.FlutterUiDisplayListener
import io.flutter.plugin.common.MethodChannel

/** 进房到离房只有一个原生页面、一个 PlayerView。横竖屏不切换 Flutter Surface 或视频输出。 */
class NativePlayerHost(
    private val activity: Activity,
    private val renderer: FlutterRenderer,
    private val onBars: (Boolean) -> Unit,
    private val onAction: (String, Any?) -> Unit,
) {
    private val manager = NativePlayerManager.instance
    private val content = activity.findViewById<FrameLayout>(android.R.id.content)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var flutter: FlutterView? = null
    private var page: NativeLiveRoomPage? = null
    private var originalOrientation: Int? = null
    private var fullscreenChangesActivityOrientation = false
    private var pendingFullscreenOrientation: Int? = null
    private data class OrientationRestore(val windowOrientation: Int, val followOrientation: Int)
    private var orientationRestore: OrientationRestore? = null
    private val orientationRestoreTimeout = Runnable { finishOrientationRestore() }
    private val orientationRestoreLayoutListener = View.OnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
        finishOrientationRestoreIfReady()
    }
    private var exitListener: FlutterUiDisplayListener? = null
    private var background = false
    private var brightnessNeedsReset = false
    private var entryCover: ImageView? = null
    // 窗口尺寸一致时复用进房前的快照，避免返回时同步截图。
    private var navigationBitmap: android.graphics.Bitmap? = null
    private var closing = false
    private var closeRequest: MethodChannel.Result? = null
    private val closeWaiters = mutableListOf<MethodChannel.Result>()
    private var pageData: Map<*, *> = emptyMap<Any, Any>()
    private var pendingPageData: Map<*, *>? = null
    private var navigationAnimator: ValueAnimator? = null
    private var navigationPreDraw: ViewTreeObserver.OnPreDrawListener? = null

    /** 路由进出动画与横竖屏旋转独立；取消后不能让旧回调移除新页面。 */
    private fun finishNavigation() {
        navigationPreDraw?.let {
            if (content.viewTreeObserver.isAlive) content.viewTreeObserver.removeOnPreDrawListener(it)
        }
        navigationPreDraw = null
        navigationAnimator?.let {
            it.removeAllListeners()
            it.removeAllUpdateListeners()
            it.cancel()
        }
        navigationAnimator = null
        page?.translationX = 0f
        clearEntryCover()
        val pending = pendingPageData
        pendingPageData = null
        if (!closing && pending != null) page?.update(pending)
    }

    private fun isReturnPageReady(): Boolean {
        val flutterView = flutter ?: return false
        return orientationRestore == null && flutterView.hasRenderedFirstFrame() && !flutterView.isLayoutRequested &&
            flutterView.width == content.width && flutterView.height == content.height
    }

    private fun animateNavigation(roomPage: NativeLiveRoomPage, entering: Boolean) {
        val cover = entryCover
        val animator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = NativePlayerNavigationMotion.DURATION_MS
            // 使用原始时间分别计算主页面/底层页的 Cupertino 曲线，不做对称慢进慢出。
            interpolator = LinearInterpolator()
            addUpdateListener { animation ->
                val time = animation.animatedValue as Float
                val progress = NativePlayerNavigationMotion.pageProgress(entering, time)
                // 每帧按当前宽度计算，配置变化时不留下旧屏幕宽度的偏移。
                val width = content.width.toFloat()
                roomPage.translationX = width * if (entering) 1f - progress else progress
                cover?.translationX = -width * NativePlayerNavigationMotion.PARALLAX *
                    NativePlayerNavigationMotion.coveredProgress(entering, time)
            }
        }
        navigationAnimator = animator
        animator.addListener(object : AnimatorListenerAdapter() {
            override fun onAnimationEnd(animation: Animator) {
                // 不在 View 绘制遍历中移除层级；同时检查动画和页面归属。
                content.post {
                    if (navigationAnimator !== animator || page !== roomPage) return@post
                    when {
                        entering -> finishNavigation()
                        isReturnPageReady() -> dispose()
                        else -> restartExitNavigation(roomPage)
                    }
                }
            }
        })
        val listener = object : ViewTreeObserver.OnPreDrawListener {
            override fun onPreDraw(): Boolean {
                if (page !== roomPage || navigationAnimator !== animator) return true
                if (content.width <= 0 || content.height <= 0 || roomPage.isLayoutRequested) return true
                if (!entering && !isReturnPageReady()) return true
                content.viewTreeObserver.removeOnPreDrawListener(this)
                navigationPreDraw = null
                if (entering) roomPage.translationX = content.width.toFloat()
                else cover?.translationX = -content.width * NativePlayerNavigationMotion.PARALLAX
                animator.start()
                return true
            }
        }
        navigationPreDraw = listener
        content.viewTreeObserver.addOnPreDrawListener(listener)
        content.invalidate()
    }
    /** 小窗点击发生于路由跳转前，保留当前 Flutter 页面，挡住业务占位页的空白帧。 */
    fun prepareEntry(onReady: (() -> Unit)? = null) {
        val roomPage = page
        if (roomPage != null) {
            if (!closing && manager.isFloating) {
                // 小窗可直接交还旧页；同步后消费标记，避免紧接着 onForeground 重读。
                roomPage.video.resetBrightnessFromSystem()
                brightnessNeedsReset = false
            }
            onReady?.invoke()
            return
        }
        if (entryCover == null) captureNavigationCover()
        waitForEntryCoverFrame(onReady)
    }

    /**
     * Flutter 收到 MethodChannel 返回后会立即推进业务路由。等覆盖图至少完成一次
     * Android View 绘制，避免新路由的占位背景抢在原生推入动画前短暂露出。
     */
    private fun waitForEntryCoverFrame(onReady: (() -> Unit)?) {
        if (onReady == null) return
        val cover = entryCover
        if (cover == null) {
            onReady()
            return
        }

        var completed = false
        var timeout: Runnable? = null
        val complete = {
            if (!completed) {
                completed = true
                timeout?.let(mainHandler::removeCallbacks)
                onReady()
            }
        }
        timeout = Runnable { complete() }
        mainHandler.postDelayed(timeout!!, 250L)
        content.postOnAnimation {
            if (entryCover !== cover) {
                complete()
            } else {
                // postOnAnimation 在下一帧绘制前运行；再等一帧，确保当前帧已提交。
                content.postOnAnimation { complete() }
            }
        }
    }

    private fun captureNavigationCover() {
        // 进房前截取上一页，避免把业务路由的空白占位页保存为返回快照。
        navigationBitmap = if (renderer.isDisplayingFlutterUi) {
            runCatching { renderer.bitmap }.getOrNull()
        } else null
        showNavigationCover()
    }
    private fun showNavigationCover() {
        val bitmap = navigationBitmap ?: return
        if (bitmap.width != content.width || bitmap.height != content.height) return
        entryCover = object : ImageView(activity) {
            override fun onDraw(canvas: Canvas) {
                // 活动窗口可能在动画期间旋转或从系统小窗扩展。
                if (navigationBitmap === bitmap && width == bitmap.width && height == bitmap.height) {
                    super.onDraw(canvas)
                }
            }
        }.apply {
            scaleType = ImageView.ScaleType.FIT_CENTER
            setImageBitmap(bitmap)
            // 退出时截图放在原生页下面；移动截图，不移动 Flutter Surface。
            val index = page?.let { content.indexOfChild(it) } ?: content.childCount
            content.addView(this, index, FrameLayout.LayoutParams(-1, -1))
        }
    }
    fun cancelEntry() {
        if (page == null) {
            clearEntryCover()
            navigationBitmap = null
        }
    }
    private fun clearEntryCover() {
        entryCover?.let { content.removeView(it); it.setImageDrawable(null) }
        entryCover = null
    }
    fun onConfigurationChanged(configuration: Configuration) {
        finishOrientationRestoreIfReady()
        if (!closing && entryCover != null) finishNavigation()
        val roomPage = page ?: return
        if (pendingFullscreenOrientation == configuration.orientation) {
            pendingFullscreenOrientation = null
            roomPage.setFullscreen(true)
        }
        roomPage.onWindowChanged()
        if (closing && navigationAnimator?.isStarted == true) restartExitNavigation(roomPage)
    }

    fun onMultiWindowModeChanged() {
        navigationBitmap = null
        page?.onWindowChanged()
    }

    val fullscreen: Boolean get() = page?.fullscreen == true

    fun open(data: Map<*, *>, result: MethodChannel.Result) {
        if (closing) dispose()
        if (page != null) { update(data); result.success(null); return }
        val flutterView = (0 until content.childCount).map { content.getChildAt(it) }
            .filterIsInstance<FlutterView>().singleOrNull()
        val player = manager.fullscreenPlayer()
        if (flutterView == null || player == null) {
            clearEntryCover()
            result.error("PLAYER_UNAVAILABLE", "原生播放页尚未就绪", null); return
        }
        finishOrientationRestore()
        originalOrientation = activity.requestedOrientation
        manager.clearFullscreenOrientation()
        if (!SystemFloatingWindowLauncher.isWindowed(activity)) {
            activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_USER
        }
        flutter = flutterView
        val roomPage = NativeLiveRoomPage(activity, player, onAction) { locked ->
            manager.setScreenOrientationLocked(locked)
        }
        page = roomPage
        pageData = data
        roomPage.update(data)
        roomPage.video.holdFrame(manager.floatingFrameForReturn())
        manager.onHoldFullscreenFrame = { bitmap -> roomPage.video.holdFrame(bitmap) }
        // 截图只作返回页的短暂底层，真实原生播放页从右侧进入。
        // 首帧不可用时直接展示页面，不在被隐藏的 Flutter Surface 上露空白。
        if (entryCover != null) roomPage.translationX = content.width.toFloat()
        content.addView(roomPage, FrameLayout.LayoutParams(-1, -1))
        manager.attachFullscreenView(roomPage.video.video)
        // 播放期间隔离 Flutter Surface，只在真正离房时恢复。
        // 视频由独立 Surface 输出，原生控件覆盖在视频上方。
        flutterView.visibility = View.GONE
        onBars(false)
        roomPage.requestFocus()
        if (entryCover != null && !background) animateNavigation(roomPage, entering = true)
        else clearEntryCover()
        result.success(null)
    }

    fun setFullscreen(value: Boolean, landscape: Boolean, result: MethodChannel.Result) {
        val roomPage = page
        if (roomPage == null) { result.error("PLAYER_UNAVAILABLE", "播放页已关闭", null); return }
        if (closing) { result.success(null); return }
        finishNavigation()
        if (value) finishOrientationRestore()
        val leavingFullscreen = !value && (roomPage.fullscreen || fullscreenChangesActivityOrientation)
        if (value && !roomPage.fullscreen && pendingFullscreenOrientation == null) {
            // 系统小窗由 ROM 管理尺寸，播放器在现有窗口内全屏，避免改变小窗方向。
            fullscreenChangesActivityOrientation = !SystemFloatingWindowLauncher.isWindowed(activity)
        }
        val targetOrientation = if (landscape) Configuration.ORIENTATION_LANDSCAPE
            else Configuration.ORIENTATION_PORTRAIT
        val currentOrientation = activity.resources.configuration.orientation
        pendingFullscreenOrientation = targetOrientation.takeIf {
            value && fullscreenChangesActivityOrientation && it != currentOrientation
        }
        if (pendingFullscreenOrientation == null) roomPage.setFullscreen(value)
        onBars(value)
        if (value && fullscreenChangesActivityOrientation) {
            manager.setScreenOrientation(if (landscape) "landscape" else "portrait")
        } else if (!value) {
            manager.clearFullscreenOrientation()
            if (leavingFullscreen) {
                val followOrientation = if (fullscreenChangesActivityOrientation) ActivityInfo.SCREEN_ORIENTATION_USER
                else activity.requestedOrientation
                requestSystemOrientation(followOrientation)
            }
            fullscreenChangesActivityOrientation = false
        }
        result.success(null)
    }

    fun close(result: MethodChannel.Result) {
        val flutterView = flutter
        val roomPage = page
        if (roomPage == null || flutterView == null || background) { dispose(); result.success(null); return }
        if (closing) { result.success(null); return }
        finishNavigation()
        closing = true
        roomPage.setMenuActionsEnabled(false)
        closeRequest = result
        roomPage.video.suspendPlaybackUi()
        // 先完成异步保帧再移动页面；小窗交接已有快照时直接复用。
        roomPage.video.captureFrame { frame ->
            if (page === roomPage && flutter === flutterView && closing) {
                roomPage.video.freezeForExit(frame)
                beginExit(roomPage, flutterView)
                // Dart 收到确认后才强制提交返回页；此时 Flutter 必须已恢复可见。
                val request = closeRequest
                closeRequest = null
                request?.success(null)
            }
        }
    }

    private fun beginExit(roomPage: NativeLiveRoomPage, flutterView: FlutterView) {
        restoreOriginalOrientation()
        showNavigationCover()
        // 保留原生页覆盖，等 Flutter 按当前窗口出帧后再开始推出。
        val listener = object : FlutterUiDisplayListener {
            override fun onFlutterUiDisplayed() {
                content.invalidate()
            }
            override fun onFlutterUiNoLongerDisplayed() {
                content.post {
                    if (exitListener === this && page === roomPage &&
                        navigationAnimator?.isStarted == true && !isReturnPageReady()) {
                        restartExitNavigation(roomPage)
                    }
                }
            }
        }
        exitListener = listener
        flutterView.addOnFirstFrameRenderedListener(listener)
        onBars(false)
        flutterView.visibility = View.VISIBLE
        flutterView.requestLayout()
        animateNavigation(roomPage, entering = false)
    }

    private fun restartExitNavigation(roomPage: NativeLiveRoomPage) {
        finishNavigation()
        animateNavigation(roomPage, entering = false)
    }

    private fun restoreOriginalOrientation() {
        val leavingFullscreen = fullscreen || fullscreenChangesActivityOrientation
        pendingFullscreenOrientation = null
        fullscreenChangesActivityOrientation = false
        manager.clearFullscreenOrientation()
        val original = originalOrientation ?: return
        originalOrientation = null
        val restoring = orientationRestore
        when {
            restoring != null -> orientationRestore = restoring.copy(followOrientation = original)
            leavingFullscreen -> requestSystemOrientation(original)
            else -> requestOrientation(original)
        }
    }

    private fun requestSystemOrientation(followOrientation: Int) {
        if (activity.isFinishing || activity.isDestroyed) return
        val systemOrientation = SystemFloatingWindowLauncher.systemOrientation(activity)
        if (systemOrientation == null || windowMatchesOrientation(systemOrientation)) {
            requestOrientation(followOrientation)
            return
        }

        // 小窗可能保留上一次显式请求的方向。先提交当前系统方向，等窗口完成重排后恢复跟随策略。
        orientationRestore = OrientationRestore(systemOrientation, followOrientation)
        content.addOnLayoutChangeListener(orientationRestoreLayoutListener)
        mainHandler.postDelayed(orientationRestoreTimeout, 1200L)
        requestOrientation(if (systemOrientation == Configuration.ORIENTATION_LANDSCAPE) {
            ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
        } else ActivityInfo.SCREEN_ORIENTATION_PORTRAIT)
    }

    private fun finishOrientationRestoreIfReady() {
        val restore = orientationRestore ?: return
        if (windowMatchesOrientation(restore.windowOrientation)) finishOrientationRestore()
    }

    private fun windowMatchesOrientation(orientation: Int): Boolean =
        activity.resources.configuration.orientation == orientation &&
            content.width > 0 && content.height > 0 &&
            (content.width > content.height) == (orientation == Configuration.ORIENTATION_LANDSCAPE)

    private fun finishOrientationRestore() {
        val restore = orientationRestore ?: return
        orientationRestore = null
        mainHandler.removeCallbacks(orientationRestoreTimeout)
        content.removeOnLayoutChangeListener(orientationRestoreLayoutListener)
        requestOrientation(restore.followOrientation)
        content.invalidate()
    }

    private fun requestOrientation(orientation: Int) {
        if (!activity.isFinishing && !activity.isDestroyed && activity.requestedOrientation != orientation) {
            activity.requestedOrientation = orientation
        }
    }
    fun waitUntilClosed(result: MethodChannel.Result) {
        if (!closing) result.success(null) else closeWaiters.add(result)
    }

    val waitForWindowHidden: Boolean
        get() = page != null && !closing && !background && manager.floatingOnLeaveEnabled

    fun tryFloatingOnLeave() {
        if (!manager.enterFloatingOnLeave(pageData)) return
        // 退到桌面后 Flutter 可能不再出帧，关闭原生页时跳过退出动画。
        background = true
        onAction("floatingOnLeave", mapOf("siteId" to pageData["siteId"], "roomId" to pageData["roomId"]))
    }

    fun onBackground() {
        if (page == null) return
        page?.setMenuActionsEnabled(false)
        // 小窗交接时也记住待同步状态，不改变原有暂停和后台事件行为。
        brightnessNeedsReset = true
        // 退出中退到后台时 Flutter 不一定再出帧；即使已经交接小窗，也要
        // 结束原生页与关闭等待，不能把释放流程挂到下次回前台。
        if (closing) { dispose(); return }
        // 自动开窗已先置 background；仍须同步停掉旧页的逐帧动画与 UI 更新，
        // 不依赖后台 Dart 回调，也不改变正在交接的播放器或 Surface。
        finishNavigation()
        page?.video?.suspendPlaybackUi()
        if (background || manager.isFloating) return
        background = true
        onAction("background", manager.needsPlaybackService())
    }

    fun onForeground() {
        val roomPage = page ?: return
        if (brightnessNeedsReset) {
            roomPage.video.resetBrightnessFromSystem()
            brightnessNeedsReset = false
        }
        roomPage.setMenuActionsEnabled(!closing)
        if (!closing) roomPage.video.resumePlaybackUi()
        if (!background) return
        background = false
        onAction("foreground", null)
    }

    fun dismissOverlay(): Boolean = page?.dismissOverlay() == true

    fun update(data: Map<*, *>) {
        if (page == null || closing) return
        // Dart 仅发送变化字段，在这里合并为页面组件使用的完整状态。
        val merged = HashMap<Any?, Any?>(pageData).apply { putAll(data) }
        if (merged == pageData) return
        pageData = merged
        // 推入期间合并频繁的房间/列表刷新，避免每帧重新布局整页。
        if (navigationAnimator != null) pendingPageData = merged else page?.update(merged)
    }
    fun replaceMessages(items: List<*>) { page?.clearMessages(); page?.addMessages(items) }
    fun addMessages(items: List<*>) { page?.addMessages(items) }
    fun addDanmaku(items: List<*>, agesMs: List<*>? = null) {
        page?.video?.addDanmaku(items, agesMs)
    }
    fun clearDanmaku() { page?.video?.clearDanmaku() }
    fun showDialog(kind: String, data: Map<*, *>, result: MethodChannel.Result) {
        val roomPage = page
        if (roomPage == null) { result.error("PLAYER_UNAVAILABLE", "播放页已关闭", null); return }
        roomPage.showDialog(kind, data, result)
    }

    fun dispose() {
        closing = false
        pageData = emptyMap<Any, Any>()
        pendingPageData = null
        finishNavigation()
        navigationBitmap = null
        manager.onHoldFullscreenFrame = null
        exitListener?.let { flutter?.removeOnFirstFrameRenderedListener(it) }
        exitListener = null
        page?.let {
            manager.detachFullscreenView(it.video.video)
            it.dispose()
            content.removeView(it)
        }
        restoreOriginalOrientation()
        page = null
        background = false
        brightnessNeedsReset = false
        flutter?.visibility = View.VISIBLE
        flutter = null
        onBars(false)
        // 推出与返回页首帧都完成后，再允许 Dart 释放播放器，避免解码器
        // 的同步销毁阻塞转场；若新页面已接管，Dart 会按会话所有权跳过释放。
        val waiters = closeWaiters.toList()
        closeWaiters.clear()
        waiters.forEach { it.success(null) }
        val request = closeRequest
        closeRequest = null
        request?.success(null)
    }
}
