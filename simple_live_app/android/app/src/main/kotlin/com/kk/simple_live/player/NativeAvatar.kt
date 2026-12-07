package com.kk.simple_live.player

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import android.util.LruCache
import android.widget.ImageView
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

/** 共享页面与播放通知的头像缓存；离房后不把结果写回旧页面或通知。 */
object NativeAvatar {
    private val cache = object : LruCache<String, Bitmap>(2 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.byteCount
    }
    private var placeholder: Bitmap? = null
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    class Request internal constructor(callback: (Bitmap) -> Unit) {
        @Volatile private var callback: ((Bitmap) -> Unit)? = callback
        internal val isCancelled get() = callback == null
        fun cancel() { callback = null }
        internal fun deliver(bitmap: Bitmap) {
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
    fun load(view: ImageView, source: String) {
        val url = normalize(source)
        if (view.tag == url) return
        view.tag = url
        view.setImageBitmap(placeholder(view.context))
        cache.get(url)?.let { view.setImageBitmap(it); return }
        val target = java.lang.ref.WeakReference(view)
        loadBitmap(url) { bitmap -> target.get()?.takeIf { it.tag == url }?.setImageBitmap(bitmap) }
    }

    /** 回调总在主线程异步执行；取消后释放回调，避免通知服务被网络请求持有。 */
    fun loadBitmap(source: String, onLoaded: (Bitmap) -> Unit): Request {
        val request = Request(onLoaded)
        val url = normalize(source)
        if (!url.startsWith("https://") && !url.startsWith("http://")) {
            request.cancel()
            return request
        }
        cache.get(url)?.let { bitmap ->
            main.post { request.deliver(bitmap) }
            return request
        }
        io.execute {
            if (request.isCancelled) return@execute
            cache.get(url)?.let { bitmap ->
                main.post { request.deliver(bitmap) }
                return@execute
            }
            val bitmap = runCatching {
                val connection = URL(url).openConnection() as HttpURLConnection
                try {
                    connection.connectTimeout = 4000; connection.readTimeout = 4000
                    connection.inputStream.use { stream ->
                        val output = java.io.ByteArrayOutputStream()
                        val buffer = ByteArray(4096)
                        while (output.size() <= 1024 * 1024) {
                            val count = stream.read(buffer)
                            if (count < 0) break
                            output.write(buffer, 0, count)
                        }
                        val bytes = output.toByteArray()
                        if (bytes.size > 1024 * 1024) null else decode(bytes)
                    }
                } finally { connection.disconnect() }
            }.getOrNull()
            if (bitmap != null) {
                cache.put(url, bitmap)
                main.post { request.deliver(bitmap) }
            } else request.cancel()
        }
        return request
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
