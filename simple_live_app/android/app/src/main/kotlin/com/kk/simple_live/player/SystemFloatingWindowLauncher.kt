package com.kk.simple_live.player

import android.app.Activity
import android.app.ActivityOptions
import android.content.Context
import android.content.Intent
import android.graphics.Point
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.os.Build
import android.util.DisplayMetrics
import android.util.Log
import android.view.Display
import android.view.WindowManager

/** 系统小窗仅作兼容性请求；ROM 仍可忽略参数，不依赖隐藏方法、Root 或额外权限。 */
internal object SystemFloatingWindowLauncher {
    private const val TAG = "SystemFloatingWindow"
    private const val KEY_WINDOWING_MODE = "android.activity.windowingMode"

    @Suppress("DEPRECATION")
    fun isWindowed(activity: Activity): Boolean {
        if (activity.isInMultiWindowMode) return true

        // 厂商小窗也可能只调整窗口尺寸。用窗口与显示区域的尺寸补充系统状态。
        val windowManager = activity.windowManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val window = windowManager.currentWindowMetrics.bounds
            val display = windowManager.maximumWindowMetrics.bounds
            return window.width() in 1 until display.width() &&
                window.height() in 1 until display.height()
        }
        val window = activity.window.decorView
        val displaySize = Point()
        windowManager.defaultDisplay.getRealSize(displaySize)
        return window.width in 1 until displaySize.x && window.height in 1 until displaySize.y
    }

    /** true 只表示启动请求已提交，不表示系统一定采用了小窗模式。 */
    fun tryLaunch(context: Context, intent: Intent): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return false
        val mode = windowingMode() ?: return false
        return try {
            val options = ActivityOptions.makeBasic().apply {
                setLaunchBounds(launchBounds(context))
            }.toBundle().apply {
                // ActivityOptions 的序列化字段，避免反射受限制的 setLaunchWindowingMode。
                putInt(KEY_WINDOWING_MODE, mode)
            }
            // 沿用普通返回的 Intent / task，不创建独立任务，不清空直播页。
            context.startActivity(intent, options)
            Log.d(TAG, "System window requested: mode=$mode, brand=${Build.BRAND}")
            true
        } catch (error: Exception) {
            Log.w(TAG, "System window request rejected, returning normally", error)
            false
        }
    }

    private fun windowingMode(): Int? {
        val names = listOf(Build.MANUFACTURER, Build.BRAND)
        return when {
            names.any { it.equals("meizu", ignoreCase = true) } -> 11 // Flyme
            names.any { name ->
                listOf("xiaomi", "redmi", "poco").any { name.equals(it, ignoreCase = true) }
            } -> 5 // MIUI / HyperOS freeform
            else -> null
        }
    }

    @Suppress("DEPRECATION")
    private fun launchBounds(context: Context): Rect {
        val windowManager = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val displayManager = context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        val metrics = DisplayMetrics()
        (displayManager.getDisplay(Display.DEFAULT_DISPLAY) ?: windowManager.defaultDisplay)
            .getRealMetrics(metrics)
        val screen = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Rect(windowManager.maximumWindowMetrics.bounds)
        } else {
            Rect(0, 0, metrics.widthPixels, metrics.heightPixels)
        }
        // 后台 Activity 可能仍保留旧方向；用实际显示尺寸判断横竖屏，兼容横屏平板。
        val landscape = metrics.widthPixels > metrics.heightPixels
        val shortSide = minOf(screen.width(), screen.height()).coerceAtLeast(1)
        val longSide = maxOf(screen.width(), screen.height()).coerceAtLeast(1)
        val screenWidth = if (landscape) longSide else shortSide
        val screenHeight = if (landscape) shortSide else longSide
        val width = minOf(
            shortSide * 0.85f,
            420f * context.resources.displayMetrics.density,
            screenHeight * 0.78f * 9f / 16f,
        ).toInt().coerceIn(1, screenWidth)
        val height = (width * 16f / 9f).toInt().coerceIn(1, screenHeight)
        val left = (screenWidth - width) / 2
        val top = (screenHeight - height) / 2
        return Rect(left, top, left + width, top + height)
    }
}
