package com.kk.simple_live.player

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import android.util.Xml
import org.xmlpull.v1.XmlPullParser
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.Proxy
import java.net.SocketTimeoutException
import java.net.URI
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** 只发送局域网 DLNA 播放指令；电视直接拉取当前直播地址，不依赖手机中转或保活。 */
class DlnaCastController(private val context: Context) {
    data class Source(val url: String, val title: String) {
        val mime: String get() = mimeForUrl(url)
    }
    data class Device(val id: String, val name: String, val control: URI,
        val service: String, val network: Network, val address: InetAddress)
    private val main = Handler(Looper.getMainLooper())
    private val commands = Executors.newSingleThreadExecutor { r -> Thread(r, "dlna-commands").apply { isDaemon = true } }
    private val connecting = AtomicBoolean()
    val isConnecting: Boolean get() = connecting.get()

    /** 每次面板关闭都会取消发现并释放组播锁，不保留 Activity。 */
    fun discover(onDevice: (Device) -> Unit, onDone: (String?) -> Unit): () -> Unit {
        val cancelled = AtomicBoolean()
        val socket = DatagramSocket().apply { soTimeout = 500 }
        val activeConnection = AtomicReference<HttpURLConnection?>()
        val multicastLock = AtomicReference<WifiManager.MulticastLock?>()
        fun releaseMulticastLock() {
            multicastLock.getAndSet(null)?.let { if (it.isHeld) it.release() }
        }
        val worker = Thread({
            var error: String? = null
            try {
                val connectivity = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
                // 默认网络可能是 VPN；发现时枚举物理局域网，避免把 SSDP 发进 VPN。
                @Suppress("DEPRECATION")
                val network = connectivity.allNetworks.firstOrNull { candidate ->
                    connectivity.getNetworkCapabilities(candidate)?.let {
                        it.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || it.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
                    } == true
                } ?: throw IllegalStateException("请连接与电视相同的 Wi-Fi 或有线局域网")
                network.bindSocket(socket)
                val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                multicastLock.set(wifi?.createMulticastLock("simple-live-dlna")?.apply { setReferenceCounted(false); acquire() })
                if (cancelled.get()) return@Thread
                val seen = HashSet<String>()
                val locations = LinkedHashMap<String, InetAddress>()
                val deadline = android.os.SystemClock.elapsedRealtime() + 5500
                var nextSearch = 0L
                val buffer = ByteArray(8192)
                while (!cancelled.get() && android.os.SystemClock.elapsedRealtime() < deadline) {
                    val now = android.os.SystemClock.elapsedRealtime()
                    if (now >= nextSearch) {
                        for (target in listOf("urn:schemas-upnp-org:device:MediaRenderer:1", "urn:schemas-upnp-org:service:AVTransport:1")) {
                            val request = ("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\n" +
                                "MAN: \"ssdp:discover\"\r\nMX: 2\r\nST: $target\r\n\r\n").toByteArray(Charsets.US_ASCII)
                            socket.send(DatagramPacket(request, request.size, InetAddress.getByName("239.255.255.250"), 1900))
                        }
                        nextSearch = now + 2500
                    }
                    try {
                        val packet = DatagramPacket(buffer, buffer.size)
                        socket.receive(packet)
                        val response = String(packet.data, packet.offset, packet.length, Charsets.UTF_8)
                        if (!response.startsWith("HTTP/1.1 200", true)) continue
                        val location = response.lineSequence().firstOrNull { it.startsWith("location:", true) }
                            ?.substringAfter(':')?.trim() ?: continue
                        if (locations.size < 32) locations.putIfAbsent(location, packet.address)
                    } catch (_: SocketTimeoutException) { }
                }
                releaseMulticastLock()
                // 先完整接收 SSDP 应答，再读取描述文件，避免慢设备阻塞 UDP 接收。
                for ((location, address) in locations) {
                    if (cancelled.get()) break
                    try {
                        val device = describe(URI(location), address, network, cancelled, activeConnection) ?: continue
                        if (seen.add(device.id)) main.post { if (!cancelled.get()) onDevice(device) }
                    } catch (_: Exception) { /* 单台设备描述不兼容不影响其他电视。 */ }
                }
            } catch (_: Exception) {
                error = "搜索失败，请检查 Wi-Fi、局域网权限及电视投屏开关后重试"
            } finally {
                socket.close()
                releaseMulticastLock()
                val result = error
                main.post { if (!cancelled.get()) onDone(result) }
            }
        }, "dlna-discovery").apply { isDaemon = true; start() }
        return {
            cancelled.set(true)
            socket.close()
            activeConnection.getAndSet(null)?.disconnect()
            releaseMulticastLock()
            worker.interrupt()
        }
    }

    /** 交付直播 URL 后即完成操作；离房、后台、释放播放器均不向电视发送停止指令。 */
    fun cast(device: Device, source: Source, urls: List<String>, requireHls: Boolean,
        platform: String, isSourceCurrent: () -> Boolean, onResult: (String?) -> Unit): () -> Unit {
        if (!connecting.compareAndSet(false, true)) {
            onResult("正在向电视发送播放指令，请稍后重试")
            return {}
        }
        val cancelled = AtomicBoolean()
        val dispatchLock = Any()
        var dispatched = false
        val probe = if (requireHls) CastSourceProbe(device.network) { cancelled.get() } else null
        commands.execute {
            var error: String? = null
            try {
                val resolved = if (probe != null) probe.resolve(urls)
                    // FLV 使用为接收端单独准备的新地址，不复用本机已连接的地址，也不预读消耗它。
                    else {
                        val url = urls.firstOrNull()
                            ?: throw CastSourceProbe.Failure("\u672a\u53d6\u5f97\u53ef\u7528\u7684\u76f4\u64ad\u5730\u5740")
                        CastSourceProbe.Resolved(url, mimeForUrl(url))
                    }
                if (cancelled.get()) return@execute
                if (!isSourceCurrent()) throw CastSourceProbe.Failure("播放线路已变化，请重新投屏")
                val streamUri = URI(resolved.url)
                require(streamUri.scheme in listOf("http", "https") && streamUri.host != null)
                val metadata = "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" " +
                    "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">" +
                    "<item id=\"0\" parentID=\"-1\" restricted=\"1\"><dc:title>${escape(source.title)}</dc:title>" +
                    "<upnp:class>object.item.videoItem.videoBroadcast</upnp:class>" +
                    "<res protocolInfo=\"http-get:*:${resolved.mime}:*\">${escape(resolved.url)}</res></item></DIDL-Lite>"
                val deliver = synchronized(dispatchLock) {
                    if (cancelled.get()) false else { dispatched = true; true }
                }
                if (!deliver) return@execute
                soap(device, "SetAVTransportURI", "<InstanceID>0</InstanceID><CurrentURI>${escape(resolved.url)}</CurrentURI>" +
                    "<CurrentURIMetaData>${escape(metadata)}</CurrentURIMetaData>")
                // 已交付 URI 后完成 Play，不因面板关闭再发送 Stop 或把电视留在半完成状态。
                soap(device, "Play", "<InstanceID>0</InstanceID><Speed>1</Speed>")
            } catch (failure: CastSourceProbe.Failure) {
                val siteName = when (platform) { "bilibili" -> "B站"; "douyu" -> "斗鱼"; else -> "当前直播" }
                error = "$siteName 暂无已验证可直投的地址：${failure.message}。手机播放不受影响。"
            } catch (_: Exception) {
                error = "电视未接受播放指令，请确认投屏功能已开启后重试"
            } finally {
                val result = error
                main.post {
                    connecting.set(false)
                    if (!cancelled.get()) onResult(result)
                }
            }
        }
        return {
            val cancelProbe = synchronized(dispatchLock) { cancelled.set(true); !dispatched }
            if (cancelProbe) probe?.cancel()
        }
    }

    private fun describe(location: URI, address: InetAddress, network: Network,
        cancelled: AtomicBoolean, activeConnection: AtomicReference<HttpURLConnection?>): Device? {
        // 描述与控制只访问应答设备本机，避免跟随外部地址或重定向。
        if (cancelled.get()) return null
        require(location.scheme == "http" && InetAddress.getByName(location.host) == address)
        if (cancelled.get()) return null
        val connection = network.openConnection(location.toURL(), Proxy.NO_PROXY) as HttpURLConnection
        activeConnection.set(connection)
        val xml = try {
            if (cancelled.get()) return null
            connection.connectTimeout = 2000; connection.readTimeout = 2000; connection.instanceFollowRedirects = false
            require(connection.responseCode == 200)
            connection.inputStream.use { readLimited(it, 256 * 1024) }.toString(Charsets.UTF_8)
        } finally { activeConnection.compareAndSet(connection, null); connection.disconnect() }
        if (cancelled.get()) return null
        val parser = Xml.newPullParser().apply { setFeature(XmlPullParser.FEATURE_PROCESS_NAMESPACES, true); setInput(xml.reader()) }
        var name = "电视"
        var id = location.toString()
        var base = location
        var service = ""
        var control = ""
        var transport: Pair<String, String>? = null
        while (parser.eventType != XmlPullParser.END_DOCUMENT) {
            when (parser.eventType) {
                XmlPullParser.START_TAG -> when (parser.name) {
                    "friendlyName" -> if (name == "电视") name = parser.nextText().take(100)
                    "UDN" -> id = parser.nextText()
                    "URLBase" -> base = location.resolve(parser.nextText().trim())
                    "service" -> { service = ""; control = "" }
                    "serviceType" -> service = parser.nextText().trim()
                    "controlURL" -> control = parser.nextText().trim()
                }
                XmlPullParser.END_TAG -> if (parser.name == "service" && service.startsWith("urn:schemas-upnp-org:service:AVTransport:") && control.isNotEmpty()) transport = service to control
            }
            parser.next()
        }
        val (type, path) = transport ?: return null
        require(type.matches(Regex("urn:schemas-upnp-org:service:AVTransport:[0-9]+")))
        val controlUri = base.resolve(path)
        require(controlUri.scheme == "http" && InetAddress.getByName(controlUri.host) == address)
        return Device(id, name, controlUri, type, network, address)
    }

    private fun soap(device: Device, action: String, arguments: String) {
        val body = ("<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
            "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">" +
            "<s:Body><u:$action xmlns:u=\"${device.service}\">$arguments</u:$action></s:Body></s:Envelope>").toByteArray(Charsets.UTF_8)
        val connection = device.network.openConnection(device.control.toURL(), Proxy.NO_PROXY) as HttpURLConnection
        try {
            connection.requestMethod = "POST"; connection.connectTimeout = 4000; connection.readTimeout = 5000
            connection.instanceFollowRedirects = false; connection.doOutput = true
            connection.setRequestProperty("Content-Type", "text/xml; charset=\"utf-8\"")
            connection.setRequestProperty("SOAPAction", "\"${device.service}#$action\"")
            connection.setFixedLengthStreamingMode(body.size)
            connection.outputStream.use { it.write(body) }
            require(connection.responseCode in 200..299)
            val response = connection.inputStream.use { readLimited(it, 256 * 1024) }.toString(Charsets.UTF_8)
            require(!response.contains("<s:Fault") && !response.contains("<UPnPError"))
        } finally { connection.disconnect() }
    }

    companion object {
        fun escape(value: String): String = value.replace("&", "&amp;").replace("<", "&lt;")
            .replace(">", "&gt;").replace("\"", "&quot;").replace("'", "&apos;")
        fun readLimited(input: InputStream, limit: Int): ByteArray {
            val output = ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            while (true) {
                val length = input.read(buffer)
                if (length < 0) return output.toByteArray()
                require(output.size() + length <= limit)
                output.write(buffer, 0, length)
            }
        }
    }
}

private fun mimeForUrl(url: String): String = when {
    URI(url).path.orEmpty().endsWith(".m3u8", true) -> "application/vnd.apple.mpegurl"
    URI(url).path.orEmpty().endsWith(".flv", true) -> "video/x-flv"
    else -> "video/mp2t"
}
