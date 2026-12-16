package com.kk.simple_live.player

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.icu.lang.UCharacter
import android.icu.lang.UProperty
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.text.Spannable
import android.text.SpannableStringBuilder
import android.text.style.ReplacementSpan
import android.util.LruCache
import android.widget.TextView
import org.json.JSONObject
import java.lang.ref.WeakReference
import java.util.WeakHashMap
import java.util.concurrent.Executors
import kotlin.math.roundToInt

/** 聊天区、主画面和悬浮小窗共用平台词表；资源只在收到表情时加载。 */
internal object PlatformEmotes {
    // 各平台独立登记，避免同名表情串用；新增平台时补充自己的映射及图片目录。
    private val packs = mapOf(
        "douyin" to "emotes/douyin",
        "bilibili" to null,
        "douyu" to null,
        "huya" to null,
    )
    private val tokenPattern = Regex("\\[[^\\[\\]\\r\\n]+\\]")
    private val main = Handler(Looper.getMainLooper())
    private val decoder = Executors.newSingleThreadExecutor { job -> Thread(job, "platform-emotes") }
    // 仅主线程访问集合。任务按内置词表里的路径去重，数量不会随消息数增长。
    private val mappings = mutableMapOf<String, Map<String, String>?>()
    private val loading = mutableMapOf<String, Image>()
    private val missingImages = mutableSetOf<String>()
    // 在场弹幕和聊天 Span 仍持有图片时可以复用，弱引用不延长其生命周期。
    private val decoded = mutableMapOf<String, WeakReference<Image>>()
    private var cacheRevision = 0
    private val bitmaps = object : LruCache<String, Image>(2 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Image) = value.bitmap!!.allocationByteCount
    }

    fun clearCache() {
        cacheRevision++
        bitmaps.evictAll()
        decoded.clear()
    }

    private class Image {
        var bitmap: Bitmap? = null
        private var targets: WeakHashMap<TextView, Unit>? = null

        fun watch(view: TextView) {
            if (bitmap != null) return
            val views = targets ?: WeakHashMap<TextView, Unit>().also { targets = it }
            views[view] = Unit
        }

        fun finish(result: Bitmap?) {
            bitmap = result
            // 聊天行可能已经复用，只请求重绘。滚动弹幕自行逐帧绘制。
            targets?.keys?.forEach { it.invalidate() }
            targets = null
        }
    }

    fun prepare(context: Context, siteId: String) {
        val basePath = packs[siteId] ?: return
        if (mappings.containsKey(basePath)) return
        mappings[basePath] = null
        val assets = context.applicationContext.assets
        decoder.execute {
            val images = runCatching {
                val json = assets.open("$basePath.json").bufferedReader().use {
                    JSONObject(it.readText())
                }
                json.keys().asSequence().associateWith { "$basePath/" + json.getString(it) }
            }.getOrDefault(emptyMap())
            main.post { mappings[basePath] = images }
        }
    }

    private fun image(context: Context, path: String): Image {
        bitmaps.get(path)?.let { return it }
        decoded[path]?.get()?.let {
            bitmaps.put(path, it)
            return it
        }
        loading[path]?.let { return it }
        val image = Image()
        if (path in missingImages) return image
        loading[path] = image
        val revision = cacheRevision
        val assets = context.applicationContext.assets
        decoder.execute {
            val bitmap = runCatching {
                assets.open(path).use { stream ->
                    BitmapFactory.decodeStream(stream, null, BitmapFactory.Options().apply {
                        inScaled = false
                    })
                }
            }.getOrNull()
            main.post {
                loading.remove(path)
                image.finish(bitmap)
                // 淘汰缓存时不 recycle，在场弹幕及聊天 Span 可能仍持有图片。
                if (bitmap == null) missingImages.add(path)
                else if (revision == cacheRevision) {
                    decoded[path] = WeakReference(image)
                    bitmaps.put(path, image)
                }
            }
        }
        return image
    }

    /** 预留固定宽度，异步加载时临时缩放原文，图片到达后不用重新排轨。 */
    private class Icon(
        private val image: Image,
        private val name: String,
        private val size: Float,
        private val x: Float,
        private val top: Float,
    ) {
        private var bounds: RectF? = null
        private var textScale = 0f
        val ready: Boolean get() = image.bitmap != null

        fun draw(canvas: Canvas, text: Paint, paint: Paint, baseline: Float = 0f) {
            val bitmap = image.bitmap
            if (bitmap == null) {
                if (textScale == 0f) textScale = minOf(1f, size / text.measureText(name))
                val saved = canvas.save()
                canvas.scale(textScale, 1f, x, baseline)
                canvas.drawText(name, x, baseline, text)
                canvas.restoreToCount(saved)
                return
            }
            val rect = bounds ?: imageBounds(bitmap, size).also {
                it.offset(x, top)
                bounds = it
            }
            canvas.drawBitmap(bitmap, null, rect, paint)
        }
    }

    sealed class Part(val text: String) {
        class Text(text: String) : Part(text) {
            override fun equals(other: Any?) = other is Text && text == other.text
            override fun hashCode() = text.hashCode()
        }

        class Emote(text: String, val assetPath: String) : Part(text) {
            // 同一张表情可能有多个别名，缓存淘汰后也会产生新的 Bitmap 实例。
            override fun equals(other: Any?) = other is Emote && assetPath == other.assetPath
            override fun hashCode() = assetPath.hashCode()
        }
    }

    /** 纯文字直接使用原字符串。这里只解析合并所需的路径，实际排版时才请求图片。 */
    fun parse(context: Context, siteId: String, text: String): List<Part>? {
        if ('[' !in text) return null
        val basePath = packs[siteId] ?: return null
        val images = mappings[basePath] ?: run {
            prepare(context, siteId)
            return null
        }
        var parts: MutableList<Part>? = null
        var start = 0
        for (match in tokenPattern.findAll(text)) {
            val assetPath = images[match.value] ?: continue
            if (assetPath in missingImages) continue
            if (parts == null) parts = mutableListOf()
            if (match.range.first > start)
                parts.add(Part.Text(text.substring(start, match.range.first)))
            parts.add(Part.Emote(match.value, assetPath))
            start = match.range.last + 1
        }
        if (parts == null) return null
        if (start < text.length) parts.add(Part.Text(text.substring(start)))
        return parts
    }

    // 只在入场测量时识别系统表情。普通数字、# 和 * 仅在组成键帽时免描边。
    private fun isEmoji(text: String, index: Int, code: Int): Boolean {
        if (code < 0xA9) {
            if (code !in 48..57 && code != 35 && code != 42) return false
            val mark = if (text.getOrNull(index + 1) == '\uFE0F') index + 2 else index + 1
            return text.getOrNull(mark) == '\u20E3'
        }
        // 跳过常见中日韩字符及其他明显不含表情的区段。
        if (code in 0x3300..0xFDFF || code in 0xFE10..0x1EFFF || code > 0x1FAFF) return false
        val next = text.getOrNull(index + Character.charCount(code))
        if (next == '\uFE0E') return false
        if (next == '\uFE0F') return true
        if (code in 0x1F1E6..0x1F1FF || code in 0x1F300..0x1F6FF ||
            code in 0x1F900..0x1FAFF) return true
        if (Build.VERSION.SDK_INT >= 28) return UCharacter.hasBinaryProperty(code, UProperty.EMOJI)
        return code in 0x2600..0x27BF || code in 0x1F000..0x1F2FF ||
            code in 0x23E9..0x23FA || code in 0x2B1B..0x2B1C || code == 0x2B50 || code == 0x2B55
    }

    // 只对纯系统表情省去整次描边。普通消息通常检查首字符就能返回。
    fun isEmojiOnly(text: String): Boolean {
        var index = 0
        while (index < text.length) {
            val code = text.codePointAt(index)
            val continuation = index > 0 && (code == 0xFE0F || code == 0x200D ||
                code == 0x20E3 || code in 0xE0020..0xE007F || code == 32)
            if (!continuation && !isEmoji(text, index, code)) return false
            index += Character.charCount(code)
        }
        return index > 0
    }

    private class Run(val part: Part, val x: Float, val icon: Icon?)

    class Layout private constructor(val width: Float, private val runs: List<Run>) {
        // 占位文字不能写入持久的绘制指令，否则解码完成后仍会显示原文。
        fun readyToRecord(): Boolean {
            for (i in runs.indices) if (runs[i].icon?.ready == false) return false
            return true
        }

        fun draw(canvas: Canvas, x: Float, baseline: Float, fill: Paint,
            stroke: Paint, imagePaint: Paint) {
            val saved = canvas.save()
            canvas.translate(x, baseline)
            for (i in runs.indices) {
                val run = runs[i]
                when (val part = run.part) {
                    is Part.Text -> {
                        if (stroke.strokeWidth > 0f) canvas.drawText(part.text, run.x, 0f, stroke)
                        canvas.drawText(part.text, run.x, 0f, fill)
                    }
                    is Part.Emote -> run.icon!!.draw(canvas, fill, imagePaint)
                }
            }
            canvas.restoreToCount(saved)
        }

        companion object {
            fun measure(context: Context, parts: List<Part>, paint: Paint): Layout {
                var width = 0f
                val size = paint.textSize
                val metrics = paint.fontMetrics
                val top = (metrics.ascent + metrics.descent - size) / 2f
                val runs = parts.map { part ->
                    val xOffset = width
                    val icon = if (part is Part.Emote) {
                        width += size
                        Icon(image(context, part.assetPath), part.text, size, xOffset, top)
                    } else {
                        width += paint.measureText(part.text)
                        null
                    }
                    Run(part, xOffset, icon)
                }
                return Layout(width, runs)
            }
        }
    }

    private fun imageBounds(bitmap: Bitmap, size: Float): RectF {
        val scale = size / maxOf(bitmap.width, bitmap.height)
        val width = bitmap.width * scale
        val height = bitmap.height * scale
        return RectF((size - width) / 2f, (size - height) / 2f,
            (size + width) / 2f, (size + height) / 2f)
    }

    /** Span 内保留原始名称，长按复制与屏蔽词操作仍得到原文。 */
    fun chatText(view: TextView, siteId: String, text: String, sizePx: Float): CharSequence {
        val parts = parse(view.context, siteId, text) ?: return text
        val size = sizePx.roundToInt().coerceAtLeast(1)
        return SpannableStringBuilder().apply {
            for (part in parts) {
                val start = length
                append(part.text)
                if (part is Part.Emote) {
                    val image = image(view.context, part.assetPath)
                    image.watch(view)
                    val icon = Icon(image, part.text, size.toFloat(), 0f, 0f)
                    setSpan(EmoteSpan(icon, size), start, length, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
            }
        }
    }

    private class EmoteSpan(private val icon: Icon, private val size: Int) : ReplacementSpan() {
        private val imagePaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        override fun getSize(paint: Paint, text: CharSequence, start: Int, end: Int,
            fm: Paint.FontMetricsInt?): Int {
            if (fm != null) {
                val metrics = paint.fontMetricsInt
                val top = (metrics.ascent + metrics.descent - size) / 2
                fm.ascent = minOf(metrics.ascent, top)
                fm.descent = maxOf(metrics.descent, top + size)
                fm.top = minOf(metrics.top, fm.ascent)
                fm.bottom = maxOf(metrics.bottom, fm.descent)
                fm.leading = metrics.leading
            }
            return size
        }

        override fun draw(canvas: Canvas, text: CharSequence, start: Int, end: Int,
            x: Float, top: Int, y: Int, bottom: Int, paint: Paint) {
            val metrics = paint.fontMetrics
            val saved = canvas.save()
            val offset = (metrics.ascent + metrics.descent - size) / 2f
            canvas.translate(x, y + offset)
            imagePaint.alpha = paint.alpha
            icon.draw(canvas, paint, imagePaint, -offset)
            canvas.restoreToCount(saved)
        }
    }
}
