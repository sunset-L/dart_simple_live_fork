package com.kk.simple_live.player

import android.net.Network
import android.os.SystemClock
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URI
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** 仅在交付地址前检查清单和媒体分片；不代理、不改写清单，也不保持播放连接。 */
internal class CastSourceProbe(private val network: Network, private val cancelled: () -> Boolean) {
    class Failure(message: String) : IOException(message)
    data class Resolved(val url: String, val mime: String)
    private data class Response(val uri: URI, val bytes: ByteArray)
    private val deadline = SystemClock.elapsedRealtime() + 25000
    private val stopped = AtomicBoolean()
    private val activeConnection = AtomicReference<HttpURLConnection?>()

    fun cancel() {
        stopped.set(true)
        activeConnection.getAndSet(null)?.disconnect()
    }

    fun resolve(urls: List<String>): Resolved {
        var reason = "没有可用的 HLS 直播地址"
        for (url in urls.distinct().take(6)) {
            checkActive()
            try {
                return playlist(URI(url), 0, emptySet())
            } catch (error: IOException) {
                reason = if (error is Failure) error.message ?: reason else "直播源连接失败或超时"
            } catch (_: IllegalArgumentException) {
                reason = "直播地址格式无效"
            }
            if (SystemClock.elapsedRealtime() >= deadline) break
        }
        throw Failure(reason)
    }

    private fun playlist(uri: URI, depth: Int, visited: Set<URI>): Resolved {
        checkActive()
        if (depth > 3 || uri in visited) throw Failure("HLS 清单嵌套异常")
        val response = fetch(uri, 512 * 1024)
        val text = response.bytes.toString(Charsets.UTF_8).removePrefix("\uFEFF").trim()
        if (!text.startsWith("#EXTM3U")) throw Failure("直播地址未返回 HLS 清单")
        val lines = text.lineSequence().map { it.trim() }.filter { it.isNotEmpty() }.toList()
        if (lines.any { it == "#EXT-X-ENDLIST" }) throw Failure("HLS 已结束，需重新获取直播地址")
        // 只解析标准完整分片，不把低延迟 PART / 预加载提示当成已可播放分片。
        val media = lines.filter { !it.startsWith('#') }
        if (media.isEmpty()) throw Failure("HLS 没有可播放的媒体分片")
        if (lines.any { it.startsWith("#EXT-X-STREAM-INF:") }) {
            var reason = "HLS 子清单不可用"
            for (child in media.take(3)) {
                try {
                    return playlist(response.uri.resolve(child), depth + 1, visited + uri)
                } catch (error: IOException) {
                    reason = if (error is Failure) error.message ?: reason else "直播源连接失败或超时"
                }
            }
            throw Failure(reason)
        }
        val key = lines.lastOrNull { it.startsWith("#EXT-X-KEY:") }
        val encrypted = key != null && !key.contains("METHOD=NONE")
        if (encrypted) {
            if (!key!!.contains("METHOD=AES-128") || key.contains("KEYFORMAT=")) {
                throw Failure("该 HLS 加密格式不适合普通电视直投")
            }
            val keyUri = attributeUri(key) ?: throw Failure("HLS 缺少密钥地址")
            if (fetch(response.uri.resolve(keyUri), 32).bytes.size != 16) throw Failure("HLS 密钥无法直接获取")
        }
        val init = lines.lastOrNull { it.startsWith("#EXT-X-MAP:") }
        if (init != null) {
            val initUri = attributeUri(init) ?: throw Failure("HLS 缺少初始化片段")
            if (fetch(response.uri.resolve(initUri), 4096).bytes.isEmpty()) throw Failure("HLS 初始化片段为空")
        }
        // 主清单 200 不代表可播：同时检查最新两个完整分片，保留标准相对 URL 语义。
        for (segment in media.takeLast(2)) {
            val bytes = fetch(response.uri.resolve(segment), 4096).bytes
            if (bytes.isEmpty()) throw Failure("HLS 媒体分片为空")
            if (!encrypted && init == null && !isTransportStream(bytes)) {
                throw Failure("HLS 未返回可识别的 TS 媒体分片")
            }
        }
        return Resolved(response.uri.toASCIIString(), "application/vnd.apple.mpegurl")
    }

    private fun attributeUri(line: String): String? = Regex("(?:^|,)URI=\"([^\"]+)\"")
        .find(line.substringAfter(':'))?.groupValues?.get(1)

    private fun isTransportStream(bytes: ByteArray): Boolean =
        (0 until minOf(188, bytes.size - 188)).any { offset ->
            bytes[offset] == 0x47.toByte() && bytes[offset + 188] == 0x47.toByte()
        }

    private fun fetch(uri: URI, limit: Int): Response {
        var target = uri
        repeat(5) {
            checkActive()
            require(target.scheme in listOf("http", "https") && target.host != null && target.userInfo == null)
            // 使用电视所在的物理网络，避免手机默认 VPN 路由掩盖电视无法直连的问题。
            val connection = network.openConnection(target.toURL(), Proxy.NO_PROXY) as HttpURLConnection
            activeConnection.set(connection)
            try {
                checkActive()
                val remaining = (deadline - SystemClock.elapsedRealtime()).coerceIn(1, 4000).toInt()
                connection.connectTimeout = remaining
                connection.readTimeout = remaining
                connection.instanceFollowRedirects = false
                connection.setRequestProperty("Accept-Encoding", "identity")
                val status = connection.responseCode
                if (status in listOf(301, 302, 303, 307, 308)) {
                    val location = connection.getHeaderField("Location") ?: throw Failure("直播地址重定向无效")
                    target = target.resolve(location)
                } else {
                    if (status !in 200..299) throw Failure("直播源返回 HTTP $status")
                    val output = ByteArrayOutputStream()
                    connection.inputStream.use { input ->
                        val buffer = ByteArray(4096)
                        while (output.size() < limit) {
                            checkActive()
                            val count = input.read(buffer, 0, minOf(buffer.size, limit - output.size()))
                            if (count < 0) break
                            output.write(buffer, 0, count)
                        }
                    }
                    return Response(target, output.toByteArray())
                }
            } finally {
                activeConnection.compareAndSet(connection, null)
                connection.disconnect()
            }
        }
        throw Failure("直播地址重定向次数过多")
    }

    private fun checkActive() {
        if (stopped.get() || cancelled()) throw Failure("已取消投屏")
        if (SystemClock.elapsedRealtime() >= deadline) throw Failure("检查直播源超时，请稍后重试")
    }
}
