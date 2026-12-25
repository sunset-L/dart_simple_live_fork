package com.kk.simple_live.player

import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.graphics.ColorUtils
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.roundToInt

private fun Map<*, *>.superChatColor(): Int = runCatching { Color.parseColor(get("color")?.toString()) }
    .getOrDefault(0xFF70BDE0.toInt()) or 0xFF000000.toInt()

private fun Map<*, *>.senderName() = get("userName")?.toString()?.takeIf { it.isNotBlank() } ?: "醒目留言"

private fun Map<*, *>.priceText() = (get("price") as? Number)?.let { "¥${it.toInt()}" } ?: "SC"

/** 列表可回看完整留言，复用行时按当前主题重新配色。 */
internal class NativeSuperChatRow(context: Context) : FrameLayout(context) {
    private val card = LinearLayout(context)
    private val avatar = ImageView(context)
    private val name = TextView(context)
    private val time = TextView(context)
    private val price = TextView(context)
    private val message = TextView(context)
    private val timeFormat = SimpleDateFormat("HH:mm:ss", Locale.getDefault())

    init {
        card.orientation = LinearLayout.VERTICAL
        card.setPadding(dp(12), dp(12), dp(12), dp(12))
        addView(card, LayoutParams(-1, -2))
        val header = LinearLayout(context).apply { gravity = Gravity.CENTER_VERTICAL }
        avatar.apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            background = NativeIcons.background(0x1F808080, dp(16).toFloat())
            clipToOutline = true
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        header.addView(avatar, LinearLayout.LayoutParams(dp(32), dp(32)))
        val sender = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(10), 0, dp(8), 0)
        }
        name.apply {
            setTypeface(null, Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            includeFontPadding = false
        }
        time.apply {
            textSize = 11f
            includeFontPadding = false
            setPadding(0, dp(2), 0, 0)
        }
        sender.addView(name)
        sender.addView(time)
        header.addView(sender, LinearLayout.LayoutParams(0, -2, 1f))
        price.apply {
            setTypeface(null, Typeface.BOLD)
            includeFontPadding = false
            maxLines = 1
            setPadding(dp(10), dp(4), dp(10), dp(4))
        }
        header.addView(price, LinearLayout.LayoutParams(-2, -2))
        card.addView(header, LinearLayout.LayoutParams(-1, -2))
        message.setLineSpacing(dp(3).toFloat(), 1f)
        message.setPadding(0, dp(8), 0, 0)
        card.addView(message, LinearLayout.LayoutParams(-1, -2))
    }

    fun bind(item: Map<*, *>, style: NativePlayerStyle, size: Float, gap: Int) {
        val spacing = dp(gap.coerceAtLeast(4))
        setPadding(dp(12), spacing, dp(12), spacing)
        val accent = item.superChatColor()
        val fill = ColorUtils.blendARGB(style.surface, accent, if (style.dark) .12f else .16f)
        card.background = NativeIcons.background(fill, dp(14).toFloat())
        NativeAvatar.load(avatar, item["face"]?.toString().orEmpty())
        name.text = item.senderName()
        name.textSize = size
        name.setTextColor(style.foreground)
        val start = (item["startTime"] as? Number)?.toLong() ?: 0L
        time.text = if (start > 0L) timeFormat.format(Date(start)) else ""
        time.visibility = if (start > 0L) VISIBLE else GONE
        time.setTextColor(ColorUtils.blendARGB(fill, style.foreground, .72f))
        price.text = item.priceText()
        price.textSize = size.coerceIn(13f, 18f)
        val badge = ColorUtils.setAlphaComponent(ColorUtils.blendARGB(fill, accent, .6f), 255)
        price.background = NativeIcons.background(badge, dp(16).toFloat())
        price.setTextColor(if (ColorUtils.calculateContrast(Color.WHITE, badge) >= 4.5) Color.WHITE else Color.BLACK)
        message.text = item["message"]?.toString().orEmpty()
        message.textSize = size + 1f
        message.setTextColor(style.foreground)
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt()
}

/** 视频上的醒目留言使用固定深色底，避免平台浅色等级背景配白字时失去对比度。 */
internal class NativeSuperChatCard(
    context: Context,
    item: Map<*, *>,
    onClose: () -> Unit,
) : LinearLayout(context) {
    private val countdown = TextView(context)
    private val progress = View(context)
    private var countdownSeconds = -1L

    init {
        orientation = VERTICAL
        val sourceColor = item.superChatColor()
        val base = 0xFF18232F.toInt()
        val headerColor = ColorUtils.blendARGB(base, sourceColor, .15f)
        val softened = ColorUtils.blendARGB(sourceColor, Color.WHITE, .35f)
        val accent = if (ColorUtils.calculateContrast(softened, headerColor) >= 4.5) softened
            else ColorUtils.blendARGB(softened, Color.WHITE, .5f)
        background = NativeIcons.background(base, dp(12).toFloat())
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
            text = item.senderName()
            textSize = 14f
            setTextColor(Color.WHITE)
            setTypeface(null, Typeface.BOLD)
            includeFontPadding = false
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }, LayoutParams(0, -2, 1f))
        header.addView(TextView(context).apply {
            text = item.priceText()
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
            text = item["message"]?.toString().orEmpty()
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
        progress.pivotX = 0f
        progress.setBackgroundColor(accent)
        addView(progress, LayoutParams(-1, dp(3)))
    }

    fun updateRemaining(remainingMs: Long, durationMs: Long) {
        val seconds = (remainingMs + 999L) / 1000L
        if (seconds != countdownSeconds) {
            countdownSeconds = seconds
            countdown.text = "${seconds}秒后关闭"
        }
        progress.scaleX = (remainingMs.toFloat() / durationMs).coerceIn(0f, 1f)
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt()
}
