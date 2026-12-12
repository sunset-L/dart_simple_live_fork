package com.kk.simple_live.player

import android.app.Activity
import android.app.ActivityOptions
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Point
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.os.Build
import android.provider.Settings
import android.util.DisplayMetrics
import android.util.Log
import android.view.Display
import android.view.Surface
import android.view.WindowManager

/** 系统小窗仅作兼容性请求；ROM 仍可忽略参数，不依赖隐藏方法、Root 或额外权限。 */
internal object SystemFloatingWindowLauncher {
    private const val TAG = "SystemFloatingWindow"
    private const val KEY_WINDOWING_MODE = "android.activity.windowingMode"

    fun isWindowed(activity: Activity): Boolean =
        activity.isInMultiWindowMode || isFloatingWindow(activity)

    fun systemOrientation(activity: Activity): Int? {
        // 从应用级服务读取显示屏方向，Activity 的配置可能已被视频全屏改变。
        val displays = activity.applicationContext.getSystemService(DisplayManager::class.java)
        val displayId = activity.window.decorView.display?.displayId ?: Display.DEFAULT_DISPLAY
        val display = displays?.getDisplay(displayId) ?: return null
        val resolver = activity.contentResolver
        val rotation = if (displayId == Display.DEFAULT_DISPLAY &&
            Settings.System.getInt(resolver, Settings.System.ACCELEROMETER_ROTATION, 1) == 0
        ) {
            Settings.System.getInt(resolver, Settings.System.USER_ROTATION, display.rotation)
        } else display.rotation
        val mode = display.mode
        val naturalLandscape = mode.physicalWidth > mode.physicalHeight
        val quarterTurn = rotation == Surface.ROTATION_90 || rotation == Surface.ROTATION_270
        return if (naturalLandscape != quarterTurn) Configuration.ORIENTATION_LANDSCAPE
        else Configuration.ORIENTATION_PORTRAIT
    }

    @Suppress("DEPRECATION")
    fun isFloatingWindow(activity: Activity): Boolean {
        if (activity.isInPictureInPictureMode) return false
        // 厂商小窗也可能只调整窗口尺寸。用窗口与显示区域的尺寸补充系统状态。
        val windowManager = activity.windowManager
        val windowWidth: Int
        val windowHeight: Int
        val displayWidth: Int
        val displayHeight: Int
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val window = windowManager.currentWindowMetrics.bounds
            val display = windowManager.maximumWindowMetrics.bounds
            windowWidth = window.width()
            windowHeight = window.height()
            displayWidth = display.width()
            displayHeight = display.height()
        } else {
            val window = activity.window.decorView
            val displaySize = Point()
            windowManager.defaultDisplay.getRealSize(displaySize)
            windowWidth = window.width
            windowHeight = window.height
            displayWidth = displaySize.x
            displayHeight = displaySize.y
        }
        if (windowWidth <= 0 || windowHeight <= 0) return false
        val narrower = windowWidth < displayWidth
        val shorter = windowHeight < displayHeight
        // 分屏通常占满屏幕的一条边。部分厂商小窗会上报缩放前的窗口尺寸。
        val splitScreen = (narrower && windowHeight == displayHeight) ||
            (shorter && windowWidth == displayWidth)
        if (narrower && shorter) return true
        if (activity.isInMultiWindowMode) return !splitScreen

        // 部分 ROM 会把应用可用的小窗区域同时作为最大窗口尺寸上报。
        val displays = activity.applicationContext.getSystemService(DisplayManager::class.java)
        val displayId = activity.window.decorView.display?.displayId ?: Display.DEFAULT_DISPLAY
        val systemDisplay = displays?.getDisplay(displayId) ?: return false
        val screen = Point()
        systemDisplay.getRealSize(screen)
        return minOf(windowWidth, windowHeight) < minOf(screen.x, screen.y) &&
            maxOf(windowWidth, windowHeight) < maxOf(screen.x, screen.y)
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
