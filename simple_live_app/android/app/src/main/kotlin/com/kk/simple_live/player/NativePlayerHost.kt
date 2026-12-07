package com.kk.simple_live.player

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.app.Activity
import android.content.pm.ActivityInfo
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewTreeObserver
import android.view.animation.LinearInterpolator
import android.widget.FrameLayout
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
    private var exitListener: FlutterUiDisplayListener? = null
    private var background = false
    private var brightnessNeedsReset = false
    private var entryCover: android.widget.ImageView? = null
    // 保留进房前的返回页快照，退出时直接复用，避免恢复 Surface 后再同步截图。
    private var navigationBitmap: android.graphics.Bitmap? = null
    private var exitAnimationFinished = false
    private var exitFlutterReady = false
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

    private fun finishExitIfReady() {
        if (exitListener != null && exitAnimationFinished && exitFlutterReady) dispose()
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
                    if (entering) finishNavigation()
                    else {
                        exitAnimationFinished = true
                        finishExitIfReady()
                    }
                }
            }
        })
        val listener = object : ViewTreeObserver.OnPreDrawListener {
            override fun onPreDraw(): Boolean {
                if (page !== roomPage || navigationAnimator !== animator) return true
                if (content.width <= 0 || roomPage.isLayoutRequested) return true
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
    private var pendingFullscreen: Pair<Boolean, Boolean>? = null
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
        navigationBitmap = runCatching { renderer.bitmap }.getOrNull()
        showNavigationCover()
    }
    private fun showNavigationCover() {
        val bitmap = navigationBitmap ?: return
        entryCover = android.widget.ImageView(activity).apply {
            scaleType = android.widget.ImageView.ScaleType.FIT_XY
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
    fun onConfigurationChanged(configuration: android.content.res.Configuration) {
        val pending = pendingFullscreen ?: return
        if ((configuration.orientation == android.content.res.Configuration.ORIENTATION_LANDSCAPE) != pending.second) return
        pendingFullscreen = null
        page?.setFullscreen(pending.first)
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
        prepareEntry()
        originalOrientation = activity.requestedOrientation
        manager.clearFullscreenOrientation()
        activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        flutter = flutterView
        val roomPage = NativeLiveRoomPage(activity, player, onAction)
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
        val targetLandscape = value && landscape
        val currentLandscape = activity.resources.configuration.orientation == android.content.res.Configuration.ORIENTATION_LANDSCAPE
        pendingFullscreen = if (currentLandscape != targetLandscape) Pair(value, targetLandscape) else null
        if (pendingFullscreen == null) roomPage.setFullscreen(value)
        onBars(value)
        requestFullscreenOrientation(value, landscape)
        result.success(null)
    }

    private fun requestFullscreenOrientation(value: Boolean, landscape: Boolean) {
        if (value) manager.setScreenOrientation(if (landscape) "landscape" else "portrait")
        else {
            manager.clearFullscreenOrientation()
            activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        }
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
        exitAnimationFinished = false
        exitFlutterReady = false
        showNavigationCover()
        val listener = object : FlutterUiDisplayListener {
            override fun onFlutterUiDisplayed() {
                // 快照负责推出期间的底层；真实返回页恢复与动画并行。
                // 两者都完成后才撤掉覆盖层，避免未出帧时露出空白。
                content.post {
                    if (exitListener !== this || page !== roomPage) return@post
                    renderer.removeIsDisplayingFlutterUiListener(this)
                    exitFlutterReady = true
                    if (background) dispose()
                    else if (navigationAnimator == null) {
                        // 没有可复用快照时，等真实返回页出帧后直接作为底层。
                        animateNavigation(roomPage, entering = false)
                    } else finishExitIfReady()
                }
            }
            override fun onFlutterUiNoLongerDisplayed() = Unit
        }
        exitListener = listener
        renderer.addIsDisplayingFlutterUiListener(listener)
        onBars(false)
        flutterView.visibility = View.VISIBLE
        flutterView.requestLayout()
        if (entryCover != null && !background) animateNavigation(roomPage, entering = false)
    }
    fun waitUntilClosed(result: MethodChannel.Result) {
        if (!closing) result.success(null) else closeWaiters.add(result)
    }

    fun onBackground() {
        if (page == null) return
        page?.setMenuActionsEnabled(false)
        // 小窗交接时也记住待同步状态，不改变原有暂停和后台事件行为。
        brightnessNeedsReset = true
        // 退出中退到后台时 Flutter 不一定再出帧；即使已经交接小窗，也要
        // 结束原生页与关闭等待，不能把释放流程挂到下次回前台。
        if (closing) { dispose(); return }
        if (background || manager.isFloating) return
        background = true
        finishNavigation()
        page?.video?.suspendPlaybackUi()
        onAction("background", null)
    }

    fun onForeground() {
        val roomPage = page ?: return
        if (brightnessNeedsReset) {
            roomPage.video.resetBrightnessFromSystem()
            brightnessNeedsReset = false
        }
        roomPage.setMenuActionsEnabled(!closing)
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
    fun addDanmaku(items: List<*>) { page?.video?.addDanmaku(items) }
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
        exitAnimationFinished = false
        exitFlutterReady = false
        pendingFullscreen = null
        manager.onHoldFullscreenFrame = null
        exitListener?.let { renderer.removeIsDisplayingFlutterUiListener(it) }; exitListener = null
        page?.let {
            manager.detachFullscreenView(it.video.video)
            it.dispose()
            content.removeView(it)
        }
        page = null
        background = false
        brightnessNeedsReset = false
        flutter?.visibility = View.VISIBLE
        flutter = null
        manager.clearFullscreenOrientation()
        originalOrientation?.let { activity.requestedOrientation = it }
        originalOrientation = null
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
