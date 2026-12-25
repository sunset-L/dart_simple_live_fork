package com.kk.simple_live.player

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.LruCache
import android.view.View
import android.widget.ImageView
import java.io.ByteArrayOutputStream
import java.io.File
import java.lang.ref.WeakReference
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** 共享页面与播放通知的头像缓存；离房后不把结果写回旧页面或通知。 */
object NativeAvatar {
    private const val MAX_BYTES = 1024 * 1024
    private const val TIMEOUT_MS = 4000
    private val cache = object : LruCache<String, Bitmap>(2 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.byteCount
    }
    private var placeholder: Bitmap? = null
    private val disk = workers(1)
    private val network = workers(3)
    private val main = Handler(Looper.getMainLooper())
    // 仅在主线程登记和分发，同一地址的页面、列表和通知共用一次加载。
    private val pending = mutableMapOf<String, Load>()

    private fun workers(count: Int) = ThreadPoolExecutor(
        count, count, 30L, TimeUnit.SECONDS, ArrayBlockingQueue(64),
    ).apply { allowCoreThreadTimeOut(true) }

    class Request internal constructor(private val url: String, callback: (Bitmap?) -> Unit) {
        private var callback: ((Bitmap?) -> Unit)? = callback
        fun cancel() {
            callback = null
            val load = pending[url] ?: return
            if (!load.requests.remove(this) || load.requests.isNotEmpty()) return
            // ListView 刷新时会先回收再重新绑定同一批行，等本轮绑定结束再取消。
            main.post {
                if (pending[url] === load && load.requests.isEmpty()) {
                    pending.remove(url)
                    load.cancel()
                }
            }
        }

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

    private class Binding(val url: String) : View.OnAttachStateChangeListener {
        private var request: Request? = null

        override fun onViewAttachedToWindow(view: View) {
            val target = WeakReference(view as ImageView)
            request = loadBitmap(view.context, url) { bitmap ->
                val current = target.get()?.takeIf { it.tag === this } ?: return@loadBitmap
                request = null
                current.removeOnAttachStateChangeListener(this)
                if (bitmap != null) current.setImageBitmap(bitmap)
                else if (current.drawable == null) current.setImageBitmap(placeholder(current.context))
            }
        }

        override fun onViewDetachedFromWindow(view: View) {
            request?.cancel()
            request = null
        }

        fun unbind(view: ImageView) {
            view.removeOnAttachStateChangeListener(this)
            onViewDetachedFromWindow(view)
        }
    }

    fun clear(view: ImageView) {
        (view.tag as? Binding)?.unbind(view)
        view.tag = null
        view.setImageDrawable(null)
    }

    fun load(view: ImageView, source: String, keepCurrent: Boolean = false) {
        val url = normalize(source)
        val previous = view.tag as? Binding
        if (previous?.url == url) return
        previous?.unbind(view)
        val binding = Binding(url)
        view.tag = binding
        cache.get(url)?.let { view.setImageBitmap(it); return }
        if (!keepCurrent) view.setImageDrawable(null)
        // 只为真正挂载的头像发请求。弹窗关闭或 SC 移除时自动退订。
        view.addOnAttachStateChangeListener(binding)
        if (view.isAttachedToWindow) binding.onViewAttachedToWindow(view)
    }

    /** 回调总在主线程异步执行；取消后释放回调，避免通知服务被网络请求持有。 */
    fun loadBitmap(context: Context, source: String, onLoaded: (Bitmap?) -> Unit): Request {
        val url = normalize(source)
        val request = Request(url, onLoaded)
        if (!url.startsWith("https://") && !url.startsWith("http://")) {
            main.post { request.deliver(null) }
            return request
        }
        cache.get(url)?.let { bitmap ->
            main.post { request.deliver(bitmap) }
            return request
        }
        val load = pending.getOrPut(url) { Load(url, context.applicationContext).also { it.start() } }
        load.requests.add(request)
        return request
    }

    private class Load(val url: String, private val app: Context) {
        val requests = mutableSetOf<Request>()
        @Volatile var cancelled = false
            private set
        private var file: File? = null

        private val fetch = Runnable {
            if (!cancelled) finish(runCatching { download(this, file) }.getOrNull())
        }

        private val read = Runnable {
            if (cancelled) return@Runnable
            // 与 extended_image 共用 cacheimage/<完整 URL 的 UTF-8 MD5> 和原始图片数据。
            val cached = runCatching {
                val key = MessageDigest.getInstance("MD5").digest(url.toByteArray()).toHexString()
                val image = File(app.cacheDir, "cacheimage/$key")
                file = image
                if (image.length() !in 1..MAX_BYTES.toLong()) return@runCatching null
                val bytes = image.readBytes()
                if (cancelled) null else decode(bytes)
            }.getOrNull()
            if (cached != null) finish(cached) else enqueue(network, fetch)
        }

        fun start() = enqueue(disk, read)

        private fun enqueue(pool: ThreadPoolExecutor, task: Runnable) {
            if (cancelled) return
            try {
                pool.execute(task)
            } catch (_: RejectedExecutionException) {
                // 队列满时走常规失败回调，不能占用调用线程执行图片 I/O。
                finish(null)
            }
        }

        fun cancel() {
            cancelled = true
            disk.remove(read)
            network.remove(fetch)
        }

        private fun finish(bitmap: Bitmap?) {
            main.post {
                // 取消后可能已有同地址的新任务，旧结果只属于本次订阅者。
                if (pending[url] !== this) return@post
                pending.remove(url)
                if (bitmap != null) cache.put(url, bitmap)
                requests.forEach { it.deliver(bitmap) }
            }
        }
    }

    // 解码和落盘直接读取同一缓冲区，避免每路下载再复制一份原图。
    private class ImageBuffer(size: Int) : ByteArrayOutputStream(size) {
        fun decode() = NativeAvatar.decode(buf, count)
    }

    private fun download(load: Load, file: File?): Bitmap? {
        val connection = URL(load.url).openConnection() as HttpURLConnection
        val deadline = SystemClock.elapsedRealtime() + 2L * TIMEOUT_MS
        val image = try {
            connection.connectTimeout = TIMEOUT_MS
            connection.readTimeout = TIMEOUT_MS
            connection.inputStream.use { stream ->
                val length = connection.contentLength
                if (load.cancelled || length > MAX_BYTES) return null
                val output = ImageBuffer(if (length > 0) length else 8192)
                val buffer = ByteArray(4096)
                while (true) {
                    if (load.cancelled || SystemClock.elapsedRealtime() >= deadline) return null
                    val count = stream.read(buffer)
                    if (count < 0) break
                    if (output.size() + count > MAX_BYTES) return null
                    output.write(buffer, 0, count)
                }
                output
            }
        } finally {
            connection.disconnect()
        }
        if (load.cancelled) return null
        val bitmap = image.decode() ?: return null
        // 解码通过再原子替换，清理缓存或写入失败也能显示本次下载的头像。
        if (file != null && !load.cancelled) runCatching {
            val directory = requireNotNull(file.parentFile)
            directory.mkdirs()
            val temp = File.createTempFile("avatar-", ".tmp", directory)
            try {
                temp.outputStream().use { image.writeTo(it) }
                if (!load.cancelled) temp.renameTo(file)
            } finally {
                temp.delete()
            }
        }
        return bitmap
    }

    private fun decode(bytes: ByteArray, size: Int = bytes.size): Bitmap? {
        val info = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, size, info)
        if (info.outWidth <= 0 || info.outHeight <= 0) return null
        val options = BitmapFactory.Options().apply {
            inSampleSize = maxOf(info.outWidth, info.outHeight).div(128).coerceAtLeast(1)
        }
        return BitmapFactory.decodeByteArray(bytes, 0, size, options)
    }
}
