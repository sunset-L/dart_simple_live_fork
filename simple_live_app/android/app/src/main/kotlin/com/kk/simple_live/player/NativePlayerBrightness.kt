package com.kk.simple_live.player

import android.content.Context
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.util.TypedValue
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.sqrt

/** 窗口背光值与手势提示刻度分别保存，统一在此处转换。 */
internal class NativePlayerBrightness(private val context: Context) {
    private val integerMaximum: Float by lazy {
        runCatching {
            PowerManager::class.java.getDeclaredField("BRIGHTNESS_ON").apply {
                isAccessible = true
            }.getInt(null).toFloat()
        }.getOrNull()?.takeIf { it > 1f }
            ?: integerResource("config_screenBrightnessSettingMaximum")?.toFloat()?.takeIf { it > 1f }
            ?: 255f
    }
    private val linearRange: Pair<Float, Float> by lazy {
        val floatMinimum = floatResource("config_screenBrightnessSettingMinimumFloat")
        val floatMaximum = floatResource("config_screenBrightnessSettingMaximumFloat")
        if (floatMinimum != null && floatMaximum != null && floatMinimum < floatMaximum) {
            floatMinimum to floatMaximum
        } else {
            // 浮点边界未配置时成对回退，整数 maximum 可能低于协议满量程。
            val maximum = integerResource("config_screenBrightnessSettingMaximum")
                ?.let { integerToLinear(it) }?.takeIf { it > 0f } ?: 1f
            val minimum = integerResource("config_screenBrightnessSettingMinimum")
                ?.let { integerToLinear(it) } ?: 0f
            (minimum.takeIf { it < maximum } ?: 0f) to maximum
        }
    }

    fun readSystemBrightness(): Float = runCatching {
        integerToLinear(Settings.System.getInt(context.contentResolver, Settings.System.SCREEN_BRIGHTNESS))
    }.getOrElse { levelToLinear(.5f) }

    fun linearToLevel(brightness: Float): Float {
        val (minimum, maximum) = linearRange
        val normalized = ((brightness - minimum) / (maximum - minimum)).coerceIn(0f, 1f)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return normalized.coerceIn(.01f, 1f)
        // Android 9 起与 SystemUI BrightnessUtils 使用相同的 HLG 感知亮度曲线。
        val scaled = normalized * 12f
        return (if (scaled <= 1f) sqrt(scaled) * .5f
            else .17883277f * ln(scaled - .28466892f) + .55991073f).coerceIn(.01f, 1f)
    }

    fun levelToLinear(level: Float): Float {
        val value = level.coerceIn(0f, 1f)
        val normalized = if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) value else {
            val scaled = if (value <= .5f) {
                val doubled = value * 2f
                doubled * doubled
            } else exp((value - .55991073f) / .17883277f) + .28466892f
            (scaled / 12f).coerceIn(0f, 1f)
        }
        val (minimum, maximum) = linearRange
        return (minimum + (maximum - minimum) * normalized).coerceIn(minimum, maximum)
    }

    private fun integerToLinear(value: Int): Float {
        // Android 12 起整数 1 对应浮点 0；0 是熄屏哨兵值。
        val minimum = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) 1f else 0f
        return ((value - minimum) / (integerMaximum - minimum)).coerceIn(0f, 1f)
    }

    private fun integerResource(name: String): Int? = runCatching {
        val id = context.resources.getIdentifier(name, "integer", "android")
        context.resources.getInteger(id).takeIf { it >= 0 }
    }.getOrNull()

    private fun floatResource(name: String): Float? = runCatching {
        val id = context.resources.getIdentifier(name, "dimen", "android")
        val value = TypedValue()
        context.resources.getValue(id, value, true)
        if (value.type == TypedValue.TYPE_FLOAT) value.float.takeIf { it.isFinite() && it in 0f..1f }
        else null
    }.getOrNull()
}
