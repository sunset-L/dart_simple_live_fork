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
import java.util.concurrent.atomic.AtomicInteger

/** 只处理局域网 DLNA；直播地址和播放请求头来自当前 ExoPlayer 媒体源。 */
class DlnaCastController(private val context: Context) {
    data class Source(val url: String, val headers: Map<String, String>, val title: String) {
        val mime: String get() = when {
            URI(url).path.orEmpty().endsWith(".m3u8", true) -> "application/vnd.apple.mpegurl"
            URI(url).path.orEmpty().endsWith(".flv", true) -> "video/x-flv"
            else -> "video/mp2t"
        }
    }
    data class Device(val id: String, val name: String, val control: URI,
        val service: String, val network: Network, val address: InetAddress)
    private data class Session(val device: Device, val proxy: CastStreamProxy?)

    private val main = Handler(Looper.getMainLooper())
    private val commands = Executors.newSingleThreadExecutor { r -> Thread(r, "dlna-commands").apply { isDaemon = true } }
    private val revision = AtomicInteger()
    @Volatile private var session: Session? = null
    @Volatile private var connecting = false
    val deviceName: String? get() = session?.device?.name
    val isConnecting: Boolean get() = connecting

    /** 每次面板关闭都会取消发现并释放组播锁，不保留 Activity。 */
    fun discover(onDevice: (Device) -> Unit, onDone: (String?) -> Unit): () -> Unit {
        val cancelled = AtomicBoolean()
        val socket = DatagramSocket().apply { soTimeout = 500 }
        val worker = Thread({
            var lock: WifiManager.MulticastLock? = null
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
                lock = wifi?.createMulticastLock("simple-live-dlna")?.apply { setReferenceCounted(false); acquire() }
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
                // 先完整接收 SSDP 应答，再读取描述文件，避免慢设备阻塞 UDP 接收。
                for ((location, address) in locations) {
                    if (cancelled.get()) break
                    try {
                        val device = describe(URI(location), address, network) ?: continue
                        if (seen.add(device.id)) main.post { if (!cancelled.get()) onDevice(device) }
                    } catch (_: Exception) { /* 单台设备描述不兼容不影响其他电视。 */ }
                }
            } catch (_: Exception) {
                error = "搜索失败，请检查 Wi-Fi、局域网权限及电视投屏开关后重试"
            } finally {
                socket.close()
                if (lock?.isHeld == true) lock.release()
                val result = error
                main.post { if (!cancelled.get()) onDone(result) }
            }
        }, "dlna-discovery").apply { isDaemon = true; start() }
        return { cancelled.set(true); socket.close(); worker.interrupt() }
    }

    fun cast(device: Device, source: Source, onResult: (String?) -> Unit) {
        if (connecting) return
        val generation = revision.incrementAndGet()
        connecting = true
        commands.execute {
            var proxy: CastStreamProxy? = null
            try {
                if (revision.get() != generation) return@execute
                session?.let { previous ->
                    soap(previous.device, "Stop", "<InstanceID>0</InstanceID>")
                    previous.proxy?.close()
                    session = null
                }
                if (revision.get() != generation) return@execute
                val streamUri = URI(source.url)
                require(streamUri.scheme in listOf("http", "https") && streamUri.host != null)
                val url = if (source.headers.isNotEmpty()) {
                    proxy = CastStreamProxy(source, device.address, localAddress(device))
                    proxy!!.url
                } else source.url
                val metadata = "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" " +
                    "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">" +
                    "<item id=\"0\" parentID=\"-1\" restricted=\"1\"><dc:title>${escape(source.title)}</dc:title>" +
                    "<upnp:class>object.item.videoItem.videoBroadcast</upnp:class>" +
                    "<res protocolInfo=\"http-get:*:${source.mime}:*\">${escape(url)}</res></item></DIDL-Lite>"
                soap(device, "SetAVTransportURI", "<InstanceID>0</InstanceID><CurrentURI>${escape(url)}</CurrentURI>" +
                    "<CurrentURIMetaData>${escape(metadata)}</CurrentURIMetaData>")
                if (revision.get() != generation) {
                    runCatching { soap(device, "Stop", "<InstanceID>0</InstanceID>") }
                    return@execute
                }
                soap(device, "Play", "<InstanceID>0</InstanceID><Speed>1</Speed>")
                if (revision.get() != generation) {
                    runCatching { soap(device, "Stop", "<InstanceID>0</InstanceID>") }
                    return@execute
                }
                session = Session(device, proxy)
                connecting = false
                proxy = null // 所有权交给 Session。
                main.post { if (revision.get() == generation) onResult(null) }
            } catch (_: Exception) {
                if (revision.get() == generation) connecting = false
                main.post { if (revision.get() == generation) onResult("电视未接受播放指令，请确认投屏功能已开启，或切换直播线路后重试") }
            } finally {
                proxy?.close()
                if (revision.get() == generation) connecting = false
            }
        }
    }

    fun stop(onResult: (String?) -> Unit) {
        val generation = revision.incrementAndGet()
        connecting = false
        commands.execute {
            val previous = session
            var error: String? = null
            try {
                if (previous != null) soap(previous.device, "Stop", "<InstanceID>0</InstanceID>")
                previous?.proxy?.close()
                session = null
            } catch (_: Exception) {
                error = "电视未确认停止，请重试或在电视上停止播放"
            }
            val result = error
            main.post { if (revision.get() == generation) onResult(result) }
        }
    }

    /** 离房或释放播放器时，即使电视离线也必须关闭手机的转发端口。 */
    fun close() {
        revision.incrementAndGet()
        connecting = false
        commands.execute {
            val previous = session
            session = null
            previous?.proxy?.close()
            if (previous != null) runCatching { soap(previous.device, "Stop", "<InstanceID>0</InstanceID>") }
        }
    }

    private fun localAddress(device: Device): InetAddress = DatagramSocket().use {
        device.network.bindSocket(it)
        it.connect(device.address, device.control.port.takeIf { port -> port > 0 } ?: 80)
        it.localAddress
    }

    private fun describe(location: URI, address: InetAddress, network: Network): Device? {
        // 描述与控制只访问应答设备本机，避免跟随外部地址或重定向。
        require(location.scheme == "http" && InetAddress.getByName(location.host) == address)
        val connection = network.openConnection(location.toURL(), Proxy.NO_PROXY) as HttpURLConnection
        val xml = try {
            connection.connectTimeout = 2000; connection.readTimeout = 2000; connection.instanceFollowRedirects = false
            require(connection.responseCode == 200)
            connection.inputStream.use { readLimited(it, 256 * 1024) }.toString(Charsets.UTF_8)
        } finally { connection.disconnect() }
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