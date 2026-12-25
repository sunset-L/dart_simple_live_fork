package com.kk.simple_live.player

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import android.util.LruCache
import android.widget.ImageView
import java.io.ByteArrayOutputStream
import java.io.File
import java.lang.ref.WeakReference
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.Executors

/** 共享页面与播放通知的头像缓存；离房后不把结果写回旧页面或通知。 */
object NativeAvatar {
    private const val MAX_BYTES = 1024 * 1024
    private val cache = object : LruCache<String, Bitmap>(2 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.byteCount
    }
    private var placeholder: Bitmap? = null
    private val disk = Executors.newSingleThreadExecutor()
    private val network = Executors.newFixedThreadPool(3)
    private val main = Handler(Looper.getMainLooper())
    // 仅在主线程登记和分发，同一地址的页面、列表和通知共用一次加载。
    private val pending = mutableMapOf<String, MutableList<Request>>()

    class Request internal constructor(callback: (Bitmap?) -> Unit) {
        private var callback: ((Bitmap?) -> Unit)? = callback
        fun cancel() { callback = null }
        internal fun deliver(bitmap: Bitmap?) {
            val result = callback ?: return
            callback = null
            result(bitmap)
        }
    }

    fun placeholder(context: Context): Bitmap? {
        if (placeholder == null) placeholder = runCatching {
            context.assets.open("flutter_assets/assets/images/logo.png").use { decode(it.readBytes()) }
        }.getOrNull()
        return placeholder
    }

    private fun normalize(source: String): String = source.trim().let {
        if (it.startsWith("//")) "https:$it" else it
    }

    fun clear(view: ImageView) { view.tag = null; view.setImageDrawable(null) }
    fun load(view: ImageView, source: String, keepCurrent: Boolean = false) {
        val url = normalize(source)
        if (view.tag == url) return
        view.tag = url
        cache.get(url)?.let { view.setImageBitmap(it); return }
        if (!keepCurrent) view.setImageDrawable(null)
        val target = WeakReference(view)
        loadBitmap(view.context, url) { bitmap ->
            val current = target.get()?.takeIf { it.tag == url } ?: return@loadBitmap
            if (bitmap != null) current.setImageBitmap(bitmap)
            else if (current.drawable == null) current.setImageBitmap(placeholder(current.context))
        }
    }

    /** 回调总在主线程异步执行；取消后释放回调，避免通知服务被网络请求持有。 */
    fun loadBitmap(context: Context, source: String, onLoaded: (Bitmap?) -> Unit): Request {
        val request = Request(onLoaded)
        val url = normalize(source)
        if (!url.startsWith("https://") && !url.startsWith("http://")) {
            main.post { request.deliver(null) }
            return request
        }
        cache.get(url)?.let { bitmap ->
            main.post { request.deliver(bitmap) }
            return request
        }
        val requests = pending.getOrPut(url) { mutableListOf() }
        requests.add(request)
        if (requests.size > 1) return request

        val app = context.applicationContext
        disk.execute {
            // 与 extended_image 共用 cacheimage/<完整 URL 的 UTF-8 MD5> 和原始图片数据。
            val file = runCatching {
                val key = MessageDigest.getInstance("MD5").digest(url.toByteArray()).toHexString()
                File(app.cacheDir, "cacheimage/$key")
            }.getOrNull()
            val cached = runCatching {
                if (file != null && file.length() in 1..MAX_BYTES.toLong()) decode(file.readBytes()) else null
            }.getOrNull()
            if (cached != null) {
                finish(url, cached)
            } else {
                // 网络超时不能阻塞后续头像的磁盘命中。
                network.execute { finish(url, runCatching { download(url, file) }.getOrNull()) }
            }
        }
        return request
    }

    private fun finish(url: String, bitmap: Bitmap?) {
        main.post {
            if (bitmap != null) cache.put(url, bitmap)
            pending.remove(url)?.forEach { it.deliver(bitmap) }
        }
    }

    private fun download(url: String, file: File?): Bitmap? {
        val connection = URL(url).openConnection() as HttpURLConnection
        val bytes = try {
            connection.connectTimeout = 4000
            connection.readTimeout = 4000
            connection.inputStream.use { stream ->
                val output = ByteArrayOutputStream()
                val buffer = ByteArray(4096)
                while (true) {
                    val count = stream.read(buffer)
                    if (count < 0) break
                    if (output.size() + count > MAX_BYTES) return null
                    output.write(buffer, 0, count)
                }
                output.toByteArray()
            }
        } finally {
            connection.disconnect()
        }
        val bitmap = decode(bytes) ?: return null
        // 解码通过再原子替换，清理缓存或写入失败也能显示本次下载的头像。
        if (file != null) runCatching {
            val directory = requireNotNull(file.parentFile)
            directory.mkdirs()
            val temp = File.createTempFile("avatar-", ".tmp", directory)
            try {
                temp.writeBytes(bytes)
                temp.renameTo(file)
            } finally {
                temp.delete()
            }
        }
        return bitmap
    }

    private fun decode(bytes: ByteArray): Bitmap? {
        val info = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, info)
        if (info.outWidth <= 0 || info.outHeight <= 0) return null
        val options = BitmapFactory.Options().apply {
            inSampleSize = maxOf(info.outWidth, info.outHeight).div(128).coerceAtLeast(1)
        }
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
    }
}
