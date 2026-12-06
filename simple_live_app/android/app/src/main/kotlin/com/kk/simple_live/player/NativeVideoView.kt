package com.kk.simple_live.player

import android.content.Context
import android.graphics.Bitmap
import android.os.Handler
import android.os.Looper
import android.util.AttributeSet
import android.view.PixelCopy
import android.view.SurfaceView
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView

/** 视频由独立 Surface 交给系统显示；横竖屏复用同一个输出 View。 */
class NativeVideoView(context: Context, attrs: AttributeSet? = null) : PlayerView(context, attrs) {
    private var forcedAspect = 0f
    private var contentAspect = 0f
    private val captureHandler = Handler(Looper.getMainLooper())
    private var pendingCapture: MutableList<(Bitmap?) -> Unit>? = null

    init {
        useController = false
        isClickable = false
        isFocusable = false
        setShowBuffering(SHOW_BUFFERING_NEVER)
        setKeepContentOnPlayerReset(true)
    }

    /** 只在交接/离房时保帧，异步读取 Surface，最多等待 200ms，不阻塞主线程。 */
    fun captureFrame(onCaptured: (Bitmap?) -> Unit) {
        pendingCapture?.let { it.add(onCaptured); return }
        val sourcePlayer = player
        val sourceMediaId = sourcePlayer?.currentMediaItem?.mediaId
        val surface = videoSurfaceView as? SurfaceView
        if (surface == null || !surface.isAttachedToWindow || !surface.holder.surface.isValid ||
            surface.width <= 0 || surface.height <= 0) {
            onCaptured(null)
            return
        }
        // 转场不需要保存超高分辨率，限制临时位图内存，不改变实际播放分辨率。
        val scale = minOf(1f, 1920f / maxOf(surface.width, surface.height))
        val bitmap = runCatching { Bitmap.createBitmap(
            (surface.width * scale).toInt().coerceAtLeast(1),
            (surface.height * scale).toInt().coerceAtLeast(1), Bitmap.Config.ARGB_8888)
        }.getOrNull()
        if (bitmap == null) { onCaptured(null); return }
        val callbacks = mutableListOf(onCaptured)
        pendingCapture = callbacks
        var completed = false
        lateinit var timeout: Runnable
        fun complete(frame: Bitmap?) {
            if (completed) return
            completed = true
            captureHandler.removeCallbacks(timeout)
            if (pendingCapture === callbacks) pendingCapture = null
            // 合并的请求也属于实际截图发起时的源，不能把换源前的位图交给新源。
            val currentFrame = if (player === sourcePlayer &&
                sourcePlayer?.currentMediaItem?.mediaId == sourceMediaId) frame
            else { frame?.recycle(); null }
            callbacks.forEach { it(currentFrame) }
        }
        timeout = Runnable { complete(null) }
        captureHandler.postDelayed(timeout, 200L)
        try {
            PixelCopy.request(surface, bitmap, { result ->
                if (completed) {
                    // 超时后 PixelCopy 仍可能写入位图，只能在它回调后回收。
                    bitmap.recycle()
                } else if (result == PixelCopy.SUCCESS) complete(bitmap)
                else { bitmap.recycle(); complete(null) }
            }, captureHandler)
        } catch (_: IllegalArgumentException) {
            bitmap.recycle()
            complete(null)
        }
    }

    override fun onContentAspectRatioChanged(frame: AspectRatioFrameLayout?, ratio: Float) {
        // 换线/换画质时 Media3 会先发 UNKNOWN 尺寸（比例 0）。
        // 旧画面仍在显示，不能把容器比例清零，否则旧画面会先被拉满再恢复。
        // 只接受新源有效比例；不是永久锁死旧源比例。
        if (ratio.isFinite() && ratio in 0.2f..4f) contentAspect = ratio
        super.onContentAspectRatioChanged(frame, if (forcedAspect > 0f) forcedAspect else contentAspect)
    }

    fun setScaleMode(mode: Int) {
        forcedAspect = when (mode) {
            3 -> 16f / 9f
            4 -> 4f / 3f
            else -> 0f
        }
        resizeMode = when (mode) {
            1 -> AspectRatioFrameLayout.RESIZE_MODE_FILL
            2 -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
            else -> AspectRatioFrameLayout.RESIZE_MODE_FIT
        }
        // UI 同步不读取瞬时 player.videoSize，统一复用最近有效比例。
        // 从固定比例切回自适应时，也立即恢复真实视频比例。
        val frame = findViewById<AspectRatioFrameLayout>(androidx.media3.ui.R.id.exo_content_frame)
        super.onContentAspectRatioChanged(frame, if (forcedAspect > 0f) forcedAspect else contentAspect)
    }
}
