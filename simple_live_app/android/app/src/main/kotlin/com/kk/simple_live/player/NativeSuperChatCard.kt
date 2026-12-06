package com.kk.simple_live.player

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import androidx.core.graphics.ColorUtils
import kotlin.math.roundToInt

/** 视频上的醒目留言使用固定深色底，避免平台浅色等级背景配白字时失去对比度。 */
internal class NativeSuperChatCard(
    context: Context,
    item: Map<*, *>,
    onClose: () -> Unit,
) : LinearLayout(context) {
    private val countdown = TextView(context)
    private val progress = ProgressBar(context, null, android.R.attr.progressBarStyleHorizontal)

    init {
        orientation = VERTICAL
        val sourceColor = runCatching { Color.parseColor(item["color"]?.toString()) }
            .getOrDefault(0xFF70BDE0.toInt()) or 0xFF000000.toInt()
        val base = 0xFF18232F.toInt()
        val headerColor = ColorUtils.blendARGB(base, sourceColor, .15f)
        val softened = ColorUtils.blendARGB(sourceColor, Color.WHITE, .35f)
        val accent = if (ColorUtils.calculateContrast(softened, headerColor) >= 4.5) softened
            else ColorUtils.blendARGB(softened, Color.WHITE, .5f)
        background = NativeIcons.background(base, dp(12).toFloat()).apply {
            setStroke(dp(1), ColorUtils.setAlphaComponent(accent, 110))
        }
        clipToOutline = true
        elevation = dp(3).toFloat()

        val header = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), dp(6), dp(4), dp(6))
            setBackgroundColor(headerColor)
        }
        val avatar = ImageView(context).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            background = NativeIcons.background(0xFF425365.toInt(), dp(16).toFloat())
            clipToOutline = true
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        NativeAvatar.load(avatar, item["face"]?.toString() ?: "")
        header.addView(avatar, LayoutParams(dp(28), dp(28)).apply { rightMargin = dp(8) })
        header.addView(TextView(context).apply {
            text = item["userName"]?.toString()?.takeIf { it.isNotBlank() } ?: "醒目留言"
            textSize = 14f
            setTextColor(Color.WHITE)
            setTypeface(null, Typeface.BOLD)
            includeFontPadding = false
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }, LayoutParams(0, -2, 1f))
        header.addView(TextView(context).apply {
            text = (item["price"] as? Number)?.let { "¥${it.toInt()}" } ?: "SC"
            textSize = 13f
            setTextColor(accent)
            setTypeface(null, Typeface.BOLD)
            includeFontPadding = false
            maxLines = 1
            maxWidth = dp(76)
            ellipsize = TextUtils.TruncateAt.END
        }, LayoutParams(-2, -2).apply { leftMargin = dp(8) })
        header.addView(NativeIcons.button(context, "close", "关闭这条醒目留言", onClose).apply {
            setPadding(dp(11), dp(11), dp(11), dp(11))
        }, LayoutParams(dp(40), dp(40)))
        addView(header, LayoutParams(-1, -2))

        addView(TextView(context).apply {
            text = item["message"]?.toString() ?: item["text"]?.toString() ?: ""
            textSize = 15f
            setTextColor(0xFFF5F7FA.toInt())
            includeFontPadding = false
            setLineSpacing(dp(2).toFloat(), 1f)
            maxLines = 4
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(12), dp(10), dp(12), dp(6))
        }, LayoutParams(-1, -2))
        val footer = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), 0, dp(12), dp(10))
        }
        footer.addView(TextView(context).apply {
            text = "醒目留言"
            textSize = 11f
            setTextColor(accent)
            includeFontPadding = false
        }, LayoutParams(0, -2, 1f))
        countdown.apply {
            textSize = 11f
            setTextColor(0xFFD4DEE8.toInt())
            includeFontPadding = false
        }
        footer.addView(countdown, LayoutParams(-2, -2))
        addView(footer, LayoutParams(-1, -2))
        progress.apply {
            max = 1000
            progressTintList = ColorStateList.valueOf(accent)
            progressBackgroundTintList = ColorStateList.valueOf(0xFF344456.toInt())
        }
        addView(progress, LayoutParams(-1, dp(2)))
    }

    fun updateRemaining(remainingMs: Long, durationMs: Long) {
        val seconds = (remainingMs + 999L) / 1000L
        countdown.text = "${seconds}秒后关闭"
        progress.progress = ((remainingMs * 1000L) / durationMs.coerceAtLeast(1L)).toInt()
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt()
}
