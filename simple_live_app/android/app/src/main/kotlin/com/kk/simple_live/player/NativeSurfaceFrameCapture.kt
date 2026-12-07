package com.kk.simple_live.player

import android.graphics.Bitmap
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.PixelCopy
import android.view.SurfaceView

/** 异步读取 Surface；合并同一画面来源的请求，每次读取最多等待 200ms。 */
class NativeSurfaceFrameCapture {
    private class CaptureRequest(
        val surface: SurfaceView,
        val isCurrent: () -> Boolean,
        val callbacks: MutableList<(Bitmap?) -> Unit>
    )

    private val captureHandler = Handler(Looper.getMainLooper())
    private var pendingCapture: CaptureRequest? = null

    fun capture(
        surface: SurfaceView?,
        isCurrent: () -> Boolean,
        onCaptured: (Bitmap?) -> Unit
    ) {
        if (surface == null || !surface.isAttachedToWindow || !surface.holder.surface.isValid ||
            surface.width <= 0 || surface.height <= 0) {
            onCaptured(null)
            return
        }
        val pending = pendingCapture
        // 换源时发起新请求，旧截图仍由原请求的回调负责清理。
        if (pending != null && pending.surface === surface && pending.isCurrent()) {
            pending.callbacks.add(onCaptured)
            return
        }
        // 转场不需要保存超高分辨率，限制临时位图内存，不改变实际播放分辨率。
        val scale = minOf(1f, 1920f / maxOf(surface.width, surface.height))
        val bitmap = runCatching {
            Bitmap.createBitmap(
                (surface.width * scale).toInt().coerceAtLeast(1),
                (surface.height * scale).toInt().coerceAtLeast(1),
                Bitmap.Config.ARGB_8888
            )
        }.getOrNull()
        if (bitmap == null) { onCaptured(null); return }
        val request = CaptureRequest(surface, isCurrent, mutableListOf(onCaptured))
        pendingCapture = request
        var completed = false
        lateinit var timeout: Runnable
        fun complete(frame: Bitmap?) {
            if (completed) return
            completed = true
            captureHandler.removeCallbacks(timeout)
            if (pendingCapture === request) pendingCapture = null
            // 向所有合并回调分发前只统一校验一次，旧源截图不能交给新源。
            val currentFrame = if (request.isCurrent()) frame
            else { frame?.recycle(); null }
            request.callbacks.forEach { callback ->
                runCatching { callback(currentFrame) }
                    .onFailure { Log.w("NativeSurfaceCapture", "Unable to deliver frame", it) }
            }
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
}
