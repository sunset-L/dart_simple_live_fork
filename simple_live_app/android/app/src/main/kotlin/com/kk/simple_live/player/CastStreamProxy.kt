package com.kk.simple_live.player

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.Closeable
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URI
import java.security.MessageDigest
import java.util.Collections
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** 会话级转发：仅所选电视可读，账号请求头留在手机，HLS 清单中的分片和密钥也经过转发。 */
class CastStreamProxy(private val source: DlnaCastController.Source,
    private val receiver: InetAddress, localAddress: InetAddress) : Closeable {
    private data class Resource(val uri: URI)
    private val token = UUID.randomUUID().toString()
    private val server = ServerSocket(0, 16, localAddress)
    private val sockets = Collections.synchronizedSet(HashSet<Socket>())
    private val connections = Collections.synchronizedSet(HashSet<HttpURLConnection>())
    private val resources = object : LinkedHashMap<String, Resource>(128, .75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Resource>?) = size > 4096
    }
    private val executor = ThreadPoolExecutor(8, 8, 30, TimeUnit.SECONDS, ArrayBlockingQueue(16),
        { runnable -> Thread(runnable, "cast-http").apply { isDaemon = true } })
    private val root = "/$token/live" + if (source.mime.contains("mpegurl")) ".m3u8" else if (source.mime == "video/x-flv") ".flv" else ".ts"
    private val origin = "http://${if (localAddress.hostAddress!!.contains(':')) "[${localAddress.hostAddress}]" else localAddress.hostAddress}:${server.localPort}"
    val url: String get() = origin + root
    @Volatile private var closed = false

    init {
        Thread({
            while (!closed) {
                val socket = try { server.accept() } catch (_: IOException) { break }
                if (closed || socket.inetAddress != receiver) { socket.close(); continue }
                sockets.add(socket)
                try { executor.execute { serve(socket) } } catch (_: Exception) {
                    sockets.remove(socket); socket.close()
                }
            }
        }, "cast-http-accept").apply { isDaemon = true; start() }
    }

    private fun serve(socket: Socket) {
        var connection: HttpURLConnection? = null
        var sentHeaders = false
        try {
            socket.soTimeout = 15000
            val input = BufferedInputStream(socket.getInputStream())
            val output = BufferedOutputStream(socket.getOutputStream())
            val request = readLine(input)?.split(' ') ?: return
            if (request.size < 2 || request[0] !in listOf("GET", "HEAD")) {
                writeHeaders(output, 405, emptyMap()); output.flush(); return
            }
            val headers = LinkedHashMap<String, String>()
            var headerBytes = 0
            while (true) {
                val line = readLine(input) ?: return
                headerBytes += line.length
                require(headerBytes <= 32768)
                if (line.isEmpty()) break
                val separator = line.indexOf(':')
                if (separator > 0) headers[line.substring(0, separator).lowercase(java.util.Locale.ROOT)] = line.substring(separator + 1).trim()
            }
            val path = URI(request[1]).path
            val resource = if (path == root) Resource(URI(source.url)) else synchronized(resources) { resources[path] }
            if (resource == null) {
                writeHeaders(output, 404, emptyMap()); output.flush(); return
            }
            val playlistHint = resource.uri.path.orEmpty().endsWith(".m3u8", true) || (path == root && source.mime.contains("mpegurl"))
            val head = request[0] == "HEAD"
            connection = upstream(resource.uri, if (head && !playlistHint) "HEAD" else "GET", if (playlistHint) null else headers["range"])
            val status = connection.responseCode
            if (status !in listOf(200, 206)) {
                writeHeaders(output, if (status == 416) 416 else 502,
                    connection.getHeaderField("Content-Range")?.let { mapOf("Content-Range" to it) } ?: emptyMap())
                output.flush(); return
            }
            val type = connection.contentType.orEmpty()
            val upstreamInput = BufferedInputStream(connection.inputStream)
            val playlist = playlistHint || type.contains("mpegurl", true) || (!head && isPlaylist(upstreamInput))
            val responseHeaders = linkedMapOf("Cache-Control" to "no-store", "transferMode.dlna.org" to "Streaming",
                "contentFeatures.dlna.org" to "DLNA.ORG_OP=00;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000")
            if (playlist) {
                val body = DlnaCastController.readLimited(upstreamInput, 2 * 1024 * 1024).toString(Charsets.UTF_8)
                require(body.trimStart('\uFEFF', ' ', '\r', '\n').startsWith("#EXTM3U"))
                val rewritten = rewritePlaylist(body.removePrefix("\uFEFF"), connection.url.toURI()).toByteArray(Charsets.UTF_8)
                responseHeaders["Content-Type"] = "application/vnd.apple.mpegurl"
                responseHeaders["Content-Length"] = rewritten.size.toString()
                writeHeaders(output, 200, responseHeaders); sentHeaders = true
                if (!head) output.write(rewritten)
            } else {
                responseHeaders["Content-Type"] = if (path == root) source.mime else type.ifEmpty { "application/octet-stream" }
                for (name in listOf("Content-Length", "Content-Range", "Accept-Ranges")) {
                    connection.getHeaderField(name)?.let { responseHeaders[name] = it }
                }
                writeHeaders(output, status, responseHeaders); sentHeaders = true
                // 先发响应头；直播 FLV 是持续流，不能等到流结束才 flush。
                output.flush()
                if (!head) {
                    val buffer = ByteArray(32768)
                    while (!closed) {
                        val count = upstreamInput.read(buffer)
                        if (count < 0) break
                        output.write(buffer, 0, count); output.flush()
                    }
                }
            }
            output.flush()
        } catch (_: Exception) {
            if (!sentHeaders && !closed) runCatching {
                socket.getOutputStream().apply { write("HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".toByteArray(Charsets.US_ASCII)); flush() }
            }
        } finally {
            connection?.let { connections.remove(it); it.disconnect() }
            sockets.remove(socket)
            runCatching { socket.close() }
        }
    }

    private fun upstream(uri: URI, method: String, range: String?): HttpURLConnection {
        var target = uri
        repeat(6) {
            check(!closed)
            require(target.scheme in listOf("http", "https") && target.host != null && target.userInfo == null)
            // 直播 CDN 使用手机正常的联网路由；局域网控制连接另外绑定电视所在 Network。
            val connection = target.toURL().openConnection() as HttpURLConnection
            connections.add(connection)
            try {
                check(!closed)
                connection.connectTimeout = 10000; connection.readTimeout = 15000
                connection.instanceFollowRedirects = false; connection.requestMethod = method
                connection.setRequestProperty("Accept-Encoding", "identity")
                for ((name, value) in source.headers) {
                    if (name.lowercase(java.util.Locale.ROOT) !in listOf("host", "connection", "content-length", "accept-encoding", "range")) connection.setRequestProperty(name, value)
                }
                if (range != null) connection.setRequestProperty("Range", range)
                if (connection.responseCode !in listOf(301, 302, 303, 307, 308)) return connection
                val location = connection.getHeaderField("Location") ?: throw IOException("Missing redirect")
                target = target.resolve(location)
            } catch (error: Exception) {
                connections.remove(connection); connection.disconnect(); throw error
            }
            connections.remove(connection); connection.disconnect()
        }
        throw IOException("Too many redirects")
    }

    private fun rewritePlaylist(body: String, base: URI): String = body.lineSequence().joinToString("\n") { line ->
        when {
            line.isBlank() -> line
            line.startsWith('#') -> Regex("URI=\"([^\"]+)\"").replace(line) { match -> "URI=\"${resourceUrl(base.resolve(match.groupValues[1]))}\"" }
            else -> resourceUrl(base.resolve(line.trim()))
        }
    }

    private fun resourceUrl(uri: URI): String {
        if (uri.scheme !in listOf("http", "https")) return uri.toString()
        val digest = MessageDigest.getInstance("SHA-256").digest(uri.toASCIIString().toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it.toInt() and 255) }
        val extension = uri.path.orEmpty().substringAfterLast('.', "bin").takeIf { it.matches(Regex("[a-zA-Z0-9]{1,6}")) } ?: "bin"
        val path = "/$token/$digest.$extension"
        synchronized(resources) { resources[path] = Resource(uri) }
        return origin + path
    }

    private fun isPlaylist(input: BufferedInputStream): Boolean {
        input.mark(16)
        val bytes = ByteArray(7)
        var length = 0
        while (length < bytes.size) {
            val count = input.read(bytes, length, bytes.size - length)
            if (count < 0) break
            length += count
        }
        input.reset()
        return String(bytes, 0, length, Charsets.US_ASCII) == "#EXTM3U"
    }

    private fun readLine(input: InputStream): String? {
        val value = StringBuilder()
        while (value.length < 8192) {
            val byte = input.read()
            if (byte < 0) return null
            if (byte == 10) return value.toString().removeSuffix("\r")
            value.append(byte.toChar())
        }
        throw IOException("Header too long")
    }

    private fun writeHeaders(output: java.io.OutputStream, status: Int, headers: Map<String, String>) {
        val reason = when (status) { 200 -> "OK"; 206 -> "Partial Content"; 404 -> "Not Found"; 405 -> "Method Not Allowed"; 416 -> "Range Not Satisfiable"; else -> "Bad Gateway" }
        val text = StringBuilder("HTTP/1.1 $status $reason\r\nConnection: close\r\n")
        if (headers.keys.none { it.equals("Content-Length", true) } && status >= 400) text.append("Content-Length: 0\r\n")
        for ((name, value) in headers) if (!value.contains('\r') && !value.contains('\n')) text.append("$name: $value\r\n")
        text.append("\r\n"); output.write(text.toString().toByteArray(Charsets.US_ASCII))
    }

    override fun close() {
        if (closed) return
        closed = true
        runCatching { server.close() }
        synchronized(sockets) { sockets.toList() }.forEach { runCatching { it.close() } }
        synchronized(connections) { connections.toList() }.forEach { runCatching { it.disconnect() } }
        executor.shutdownNow()
        synchronized(resources) { resources.clear() }
    }
}