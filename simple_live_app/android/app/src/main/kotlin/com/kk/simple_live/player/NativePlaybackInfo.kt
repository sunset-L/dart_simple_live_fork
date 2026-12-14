package com.kk.simple_live.player

import android.annotation.SuppressLint
import android.os.SystemClock
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView
import androidx.media3.exoplayer.DecoderCounters
import androidx.media3.exoplayer.ExoPlayer
import java.util.Locale

/** 只在详情面板可见时读取播放器现成的计数器，不启用全局码率采集或注册播放器监听。 */
@SuppressLint("UnsafeOptInUsageError")
internal class NativePlaybackInfo(
    private val style: NativePlayerStyle,
    private val player: ExoPlayer,
    private val copy: View,
) : LinearLayout(style.context), Runnable {
    private val manager = NativePlayerManager.instance
    private val resolution: TextView
    private val codec: TextView
    private val frameRate: TextView
    private val dropped: TextView
    private val buffered: TextView
    private val address = style.text("", 12f, style.secondary)
    private var displayedUrl: String? = null
    private var previousCounters: DecoderCounters? = null
    private var previousFrames = 0
    private var previousTime = 0L
    private var disposed = false

    init {
        orientation = VERTICAL
        resolution = field("实际分辨率")
        codec = field("视频编码")
        frameRate = field("渲染帧率")
        dropped = field("累计丢帧")
        buffered = field("已缓冲时长")
        field("播放器").text = "ExoPlayer"
        addView(style.line())
        addView(style.text("播放地址", 15f).apply { setPadding(dp(16), dp(12), dp(16), dp(8)) })
        address.setPadding(dp(16), 0, dp(16), dp(12))
        addView(address)
        addView(copy, LayoutParams(-1, dp(48)))
    }

    private fun dp(value: Int) = style.dp(value)

    private fun field(label: String): TextView {
        val row = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(16), dp(10), dp(16), dp(10))
        }
        val value = style.text("—", 14f, style.secondary).apply { gravity = Gravity.END }
        row.addView(style.text(label, 15f).apply { setPadding(0, 0, dp(12), 0) })
        row.addView(value, LayoutParams(0, -2, 1f))
        addView(row)
        return value
    }

    private fun TextView.update(value: String) {
        if (text != value) text = value
    }

    override fun run() {
        if (disposed || !isAttachedToWindow || !isShown || windowVisibility != VISIBLE) return
        val url = manager.currentUrl.orEmpty()
        if (displayedUrl != url) {
            displayedUrl = url
            address.setTextIsSelectable(url.isNotEmpty())
            address.text = url.ifEmpty { "暂无（尚未取流）" }
            copy.visibility = if (url.isEmpty()) GONE else VISIBLE
            previousCounters = null
        }
        val size = manager.displayVideoSize
        resolution.update(when {
            size != null -> "${size.width} × ${size.height}"
            url.isEmpty() -> "—"
            else -> "等待首帧"
        })
        val format = if (size != null) player.videoFormat else null
        codec.update(when (val mime = format?.sampleMimeType) {
            "video/avc" -> "H.264 (AVC)"
            "video/hevc" -> "H.265 (HEVC)"
            "video/av01" -> "AV1"
            "video/x-vnd.on2.vp9" -> "VP9"
            "video/x-vnd.on2.vp8" -> "VP8"
            else -> format?.codecs ?: mime?.removePrefix("video/") ?: "—"
        })
        buffered.update(if (url.isEmpty()) "—" else
            String.format(Locale.ROOT, "%.1f 秒", player.totalBufferedDuration / 1000.0))
        val counters = if (size != null) player.videoDecoderCounters else null
        counters?.ensureUpdated()
        dropped.update(if (counters == null) "—" else "${counters.droppedBufferCount} 帧")
        val now = SystemClock.elapsedRealtime()
        val frames = counters?.renderedOutputBufferCount ?: 0
        val playing = player.isPlaying && counters != null
        frameRate.update(when {
            !playing -> "—"
            counters !== previousCounters || frames < previousFrames || now <= previousTime -> "采样中…"
            else -> String.format(Locale.ROOT, "%.1f fps", (frames - previousFrames) * 1000.0 / (now - previousTime))
        })
        previousCounters = if (playing) counters else null
        previousTime = now
        previousFrames = frames
        postDelayed(this, 1000L)
    }

    private fun stopRefreshing() {
        removeCallbacks(this)
        previousCounters = null
    }

    override fun onVisibilityAggregated(visible: Boolean) {
        super.onVisibilityAggregated(visible)
        stopRefreshing()
        if (visible && !disposed) run()
    }

    override fun onDetachedFromWindow() {
        stopRefreshing()
        super.onDetachedFromWindow()
    }

    fun dispose() {
        disposed = true
        stopRefreshing()
    }
}
