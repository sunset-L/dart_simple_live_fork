package com.kk.simple_live.player

import android.os.Looper
import android.os.Process
import android.os.SystemClock
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * 只在本应用进程确实读到 SurfaceFlinger 的 170M-as-sRGB 策略时启用兼容。
 * getprop 继承应用 UID，不借助 adb、su 或隐藏的 SystemProperties API。
 */
internal object AvcSrgbDevicePolicy {
    private const val PROPERTY = "debug.sf.treat_170m_as_sRGB"
    private const val TIMEOUT_MS = 500L
    private val lock = Any()
    private val completed = CountDownLatch(1)

    @Volatile private var status = "not_started"
    @Volatile private var process: java.lang.Process? = null
    private var propertyValue: String? = null
    private var attempts = 0
    private var startedAtMs = 0L
    private var elapsedMs = 0L
    private var readThreadName: String? = null
    private var readOnMainThread: Boolean? = null
    private var failure: String? = null

    /** 每个应用进程最多读取一次；主线程只启动后台预读，不等待子进程。 */
    @JvmStatic
    fun preload() {
        synchronized(lock) {
            if (status != "not_started") return
            status = "pending"
            startedAtMs = SystemClock.elapsedRealtime()
            try {
                Thread({ readProperty() }, "avc-srgb-policy").apply { isDaemon = true }.start()
            } catch (error: Exception) {
                finish("unavailable", error = error.javaClass.simpleName)
            }
        }
    }

    fun isEnabled(): Boolean {
        preload()
        if (status == "pending" && Looper.myLooper() != Looper.getMainLooper()) {
            try {
                val remainingMs = synchronized(lock) {
                    (TIMEOUT_MS - (SystemClock.elapsedRealtime() - startedAtMs)).coerceAtLeast(0L)
                }
                if (!completed.await(remainingMs, TimeUnit.MILLISECONDS)) {
                    finish("timed_out")
                    runCatching { process?.destroy() }
                }
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                return false
            }
        }
        return status == "enabled"
    }

    /** 供独立诊断 Activity 证明实际应用进程的读取结果，不包含媒体地址。 */
    @JvmStatic
    fun diagnosticSnapshot(): Map<String, Any?> = synchronized(lock) {
        mapOf(
            "property" to PROPERTY,
            "status" to status,
            "propertyValue" to propertyValue,
            "attempts" to attempts,
            "appUid" to Process.myUid(),
            "appPid" to Process.myPid(),
            "readThreadName" to readThreadName,
            "readOnMainThread" to readOnMainThread,
            "timeoutMs" to TIMEOUT_MS,
            "elapsedMs" to elapsedMs,
            "failure" to failure
        )
    }

    private fun readProperty() {
        var child: java.lang.Process? = null
        try {
            synchronized(lock) {
                if (status != "pending") return
                attempts++
                readThreadName = Thread.currentThread().name
                readOnMainThread = Looper.myLooper() == Looper.getMainLooper()
            }
            child = ProcessBuilder("/system/bin/getprop", PROPERTY).redirectErrorStream(true).start()
            process = child
            while (status == "pending") {
                if (SystemClock.elapsedRealtime() - startedAtMs >= TIMEOUT_MS) {
                    finish("timed_out")
                    return
                }
                val exitCode = try { child.exitValue() } catch (_: IllegalThreadStateException) { null }
                if (exitCode != null) {
                    if (exitCode != 0) {
                        finish("unavailable", error = "exit_$exitCode")
                        return
                    }
                    // 单一 getprop 的正常输出远小于此上限；拒绝额外输出或错误文本。
                    val bytes = ByteArray(128)
                    var count = 0
                    while (count < bytes.size) {
                        val read = child.inputStream.read(bytes, count, bytes.size - count)
                        if (read < 0) break
                        count += read
                    }
                    if (count == bytes.size || count == 0) {
                        finish("unknown")
                        return
                    }
                    val value = String(bytes, 0, count, Charsets.UTF_8).trim()
                    val result = when (value) {
                        "1" -> "enabled"
                        "0" -> "disabled"
                        else -> "unknown"
                    }
                    finish(result, value = value.takeIf { it == "0" || it == "1" })
                    return
                }
                Thread.sleep(10L)
            }
        } catch (error: Exception) {
            if (error is InterruptedException) Thread.currentThread().interrupt()
            finish("unavailable", error = error.javaClass.simpleName)
        } finally {
            runCatching { child?.destroy() }
            runCatching { child?.inputStream?.close() }
            runCatching { child?.errorStream?.close() }
            runCatching { child?.outputStream?.close() }
            process = null
        }
    }

    private fun finish(result: String, value: String? = null, error: String? = null) {
        synchronized(lock) {
            // 超时/失败以后不允许晚到的成功重新启用。
            if (status != "pending") return
            elapsedMs = SystemClock.elapsedRealtime() - startedAtMs
            val expired = elapsedMs >= TIMEOUT_MS
            status = if (expired) "timed_out" else result
            propertyValue = if (expired) null else value
            failure = error
            completed.countDown()
        }
    }
}
