package com.kk.simple_live.player

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.text.Spannable
import android.text.SpannableStringBuilder
import android.text.style.ReplacementSpan
import android.util.LruCache
import org.json.JSONObject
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
    private val mappings = mutableMapOf<String, Map<String, String>>()
    private val missingImages = mutableSetOf<String>()
    private val bitmaps = object : LruCache<String, Bitmap>(4 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.allocationByteCount
    }

    sealed class Part(val text: String) {
        class Text(text: String) : Part(text) {
            override fun equals(other: Any?) = other is Text && text == other.text
            override fun hashCode() = text.hashCode()
        }

        class Emote(text: String, val bitmap: Bitmap, private val assetPath: String) : Part(text) {
            // 同一张表情可能有多个别名，缓存淘汰后也会产生新的 Bitmap 实例。
            override fun equals(other: Any?) = other is Emote && assetPath == other.assetPath
            override fun hashCode() = assetPath.hashCode()
        }
    }

    private fun mapping(context: Context, basePath: String): Map<String, String> =
        mappings.getOrPut(basePath) {
            runCatching {
                val json = context.assets.open("$basePath.json").bufferedReader().use {
                    JSONObject(it.readText())
                }
                json.keys().asSequence().associateWith { json.getString(it) }
            }.getOrDefault(emptyMap())
        }

    private fun bitmap(context: Context, path: String): Bitmap? {
        bitmaps.get(path)?.let { return it }
        if (path in missingImages) return null
        val image = runCatching {
            context.assets.open(path).use { stream ->
                BitmapFactory.decodeStream(stream, null, BitmapFactory.Options().apply {
                    inScaled = false
                })
            }
        }.getOrNull()
        if (image == null) missingImages.add(path) else bitmaps.put(path, image)
        // 淘汰缓存时不 recycle：在场弹幕或聊天 Span 可能仍持有该图片。
        return image
    }

    fun parse(context: Context, siteId: String, text: String): List<Part> {
        val basePath = packs[siteId]
        if (basePath == null || '[' !in text) return listOf(Part.Text(text))
        val images = mapping(context, basePath)
        val parts = mutableListOf<Part>()
        var start = 0
        for (match in tokenPattern.findAll(text)) {
            val name = images[match.value] ?: continue
            val assetPath = "$basePath/$name"
            val image = bitmap(context, assetPath) ?: continue
            if (match.range.first > start)
                parts.add(Part.Text(text.substring(start, match.range.first)))
            parts.add(Part.Emote(match.value, image, assetPath))
            start = match.range.last + 1
        }
        if (start < text.length) parts.add(Part.Text(text.substring(start)))
        return parts
    }

    private class Run(val part: Part, val x: Float, val bounds: RectF?)

    class Layout private constructor(val width: Float, private val runs: List<Run>) {
        fun draw(canvas: Canvas, x: Float, baseline: Float, fill: Paint,
            stroke: Paint, imagePaint: Paint) {
            val saved = canvas.save()
            canvas.translate(x, baseline)
            for (run in runs) {
                when (val part = run.part) {
                    is Part.Text -> {
                        if (stroke.strokeWidth > 0f) canvas.drawText(part.text, run.x, 0f, stroke)
                        canvas.drawText(part.text, run.x, 0f, fill)
                    }
                    is Part.Emote -> canvas.drawBitmap(part.bitmap, null, run.bounds!!, imagePaint)
                }
            }
            canvas.restoreToCount(saved)
        }

        companion object {
            fun measure(parts: List<Part>, paint: Paint): Layout {
                var width = 0f
                val size = paint.textSize
                val metrics = paint.fontMetrics
                val top = (metrics.ascent + metrics.descent - size) / 2f
                val runs = parts.map { part ->
                    val xOffset = width
                    val bounds = if (part is Part.Emote) {
                        width += size
                        imageBounds(part.bitmap, size).apply { offset(xOffset, top) }
                    } else {
                        width += paint.measureText(part.text)
                        null
                    }
                    Run(part, xOffset, bounds)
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
    fun chatText(context: Context, siteId: String, text: String, sizePx: Float): CharSequence {
        val parts = parse(context, siteId, text)
        if (parts.none { it is Part.Emote }) return text
        return SpannableStringBuilder().apply {
            for (part in parts) {
                val start = length
                append(part.text)
                if (part is Part.Emote) setSpan(EmoteSpan(part.bitmap, sizePx.roundToInt().coerceAtLeast(1)),
                    start, length, Spannable.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
        }
    }

    private class EmoteSpan(private val bitmap: Bitmap, private val size: Int) : ReplacementSpan() {
        private val bounds = imageBounds(bitmap, size.toFloat())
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
            canvas.translate(x, y + (metrics.ascent + metrics.descent - size) / 2f)
            imagePaint.alpha = paint.alpha
            canvas.drawBitmap(bitmap, null, bounds, imagePaint)
            canvas.restoreToCount(saved)
        }
    }
}
