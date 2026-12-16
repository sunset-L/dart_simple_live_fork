package com.kk.simple_live.player

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RenderNode
import android.graphics.Typeface
import android.os.Build
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import java.util.ArrayDeque
import kotlin.math.abs
import kotlin.math.max

internal const val FULLSCREEN_DANMAKU_PENDING_MAX_AGE_MS = 250L

/**
 * 播放器全屏与悬浮小窗的滚动弹幕渲染层。
 *
 * 为什么要在原生侧重写一遍，而不是复用 Flutter 的 `canvas_danmaku`：
 * 小窗是**系统级悬浮窗**（`TYPE_APPLICATION_OVERLAY`）里的 `SurfaceView`，
 * 靠 `WindowManager` 直接贴在视频画面上。进小窗时直播页会被 pop，
 * 整棵 Flutter 渲染树（包括弹幕层）都没了，没有任何 Canvas 可以借用。
 *
 * 全屏与小窗各用独立的视觉配置，共用重复弹幕合并设置。
 *
 * 只做**滚动弹幕**：小窗面积很小，顶部/底部固定弹幕会直接糊住画面，
 * 而直播弹幕绝大多数是滚动类型，这个取舍对观感几乎没有影响。
 *
 * 性能（用户明确要求关闭时不能有弹幕数据开销）：
 * - 关闭时这层是 `GONE` 且不请求任何帧，`onDraw` 根本不执行；
 * - 仅队首尝试入场时测量一次，后续帧复用宽度和图文排版；
 * - 同屏条数有硬上限（弹幕量设置），达到上限后新弹幕直接丢弃，
 *   既不叠轨也不无限排队——小窗轨道少，叠轨才是观感杀手。
 */
class DanmakuOverlayView(context: Context) : View(context) {

    companion object {
        /** 行高与字号的比值，行与行之间留一点呼吸 */
        private const val LINE_HEIGHT_RATIO = 1.55f

        /**
         * 尺寸变化超过这个比例才认为是「结构变化」并清空重排。
         *
         * 双指缩放每帧只改几个像素，属于连续变化，不该清屏；
         * 「横向占满」切换、旋转屏幕这类是一次跳变，必须重建轨道。
         */
        private const val RESIZE_CLEAR_RATIO = 0.3f
        private const val COUNT_PULSE_MS = 280L
        private const val COUNT_PEAK_SCALE = 1.28f
    }

    /** 一条弹幕的运行状态 */
    private class Item(
        val color: Int,
        val text: String,
        val unparsedSiteId: String?,
        val parts: List<PlatformEmotes.Part>?,
        val receivedAt: Long,
        var expiresAt: Long? = null,
    ) {
        // 纯文字直接以原文为键，图文仍按资源路径合并别名。
        val mergeKey: Any get() = parts ?: text
        var layout: PlatformEmotes.Layout? = null
        var outlineText = false
        var drawing: BodyDrawing? = null
        var textWidth = 0f
        var bodyWidth = -1f

        /** 当前左上角 x，每帧按速度推进 */
        var x: Float = 0f

        /** 所在轨道序号，入轨时赋值 */
        var track: Int = -1

        var canMerge = false
        var count = 1L
        var measuredCount = 1L
        var countLabel: String? = null
        var countWidth = 0f
        val width: Float get() = bodyWidth + countWidth

        var pulsePending = false
        private var pulseStart = 0L
        private var pulseStartScale = 1f

        fun countScale(now: Long): Float {
            if (pulseStart == 0L || now - pulseStart >= COUNT_PULSE_MS) return 1f
            val progress = (now - pulseStart).toFloat() / COUNT_PULSE_MS
            if (progress < 0.3f) {
                val remaining = 1f - progress / 0.3f
                return COUNT_PEAK_SCALE - (COUNT_PEAK_SCALE - pulseStartScale) * remaining * remaining
            }
            val remaining = (1f - progress) / 0.7f
            return 1f + (COUNT_PEAK_SCALE - 1f) * remaining * remaining
        }

        fun startPulse(now: Long) {
            pulseStartScale = countScale(now)
            pulseStart = now
            pulsePending = false
        }
    }

    // 将 API 29 的类型隔离在此类中。只记录静态正文，合并计数独立绘制。
    @android.annotation.TargetApi(29)
    private class BodyDrawing {
        val node = RenderNode("Danmaku").apply { setClipToBounds(false) }
        var alpha = -1
        fun release() = node.discardDisplayList()
    }

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
        textAlign = Paint.Align.LEFT
    }

    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        textAlign = Paint.Align.LEFT
        strokeJoin = Paint.Join.ROUND
        color = Color.rgb(66, 66, 66)
    }
    private val imagePaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)

    // ------------------------------------------------------------------ 样式参数

    /**
     * 字号换算用的缩放密度。
     *
     * 用 `displayMetrics.scaledDensity`（已含用户在系统里调的字号倍率），
     * 与 Flutter 的 sp 语义一致，这样小窗和播放器弹幕看起来一样大。
     */
    @Suppress("DEPRECATION")
    private val scaledDensity: Float
        get() = resources.displayMetrics.scaledDensity

    private var fontSizePx: Float = 16f * scaledDensity

    private var fontWeight: Int = 4
    private var opacity: Float = 1f
    private var area: Float = 0.8f
    private var durationSec: Int = 10
    private var topMarginDp: Float = 0f
    private var bottomMarginDp: Float = 0f
    private var dedupWindowMs = 0L
    private var countReserveWidth = 0f

    /**
     * 弹幕量：同屏最多同时出现的条数。
     *
     * 小窗轨道本来就少（240dp 宽、显示区域 50%、20 号字只有三四轨），
     * 条数一多就只能往同一轨上叠，观感是两行字压在一起。
     *
     * 这里严格按条数封顶：达到上限后**新弹幕直接丢弃**，
     * 既不叠轨也不无限排队——小窗是副屏场景，少几条不影响，
     * 糊住画面才是真的影响。
     */
    private var maxConcurrent: Int = 8
        set(value) {
            field = value.coerceIn(1, 60)
            // 调小后立刻生效：把超出上限的在场弹幕收掉，
            // 否则要等它们各自滚出屏幕才看得出变化
            if (running.size > field) {
                while (running.size > field) {
                    val removed = running.removeAt(running.size - 1)
                    removed.drawing?.release()
                    forgetMerge(removed)
                    if (removed.track in trackTails.indices &&
                        trackTails[removed.track] === removed
                    ) {
                        trackTails[removed.track] = null
                    }
                }
            }
            // 排队区上限随弹幕量一起缩放：小窗不需要长队列
            val limit = pendingLimit()
            while (pending.size > limit) {
                forgetMerge(pending.removeFirst())
            }
        }

    /** 排队区上限：与弹幕量挂钩，避免条数调小后队列还在空转 */
    private fun pendingLimit(): Int = (maxConcurrent * 2).coerceAtLeast(4)

    // ------------------------------------------------------------------ 运行状态

    /** 屏幕上正在跑的弹幕 */
    private val running = mutableListOf<Item>()

    /** 还没入场的弹幕（轨道都忙时先排队） */
    private val pending = ArrayDeque<Item>()

    /** 每种屏显内容在当前时间窗内只索引一条排队或正在播放的弹幕。 */
    private val mergeable = mutableMapOf<Any, Item>()

    /** 每条轨道最后入场的那条，用于判断能否接着插入而不追尾 */
    private val trackTails = mutableListOf<Item?>()

    private var lastFrameTime = 0L

    // ------------------------------------------------------------------ 外部设置

    /**
     * 同步当前弹幕层的样式及合并时间，零秒表示关闭合并。
     */
    fun applyOptions(
        fontSizeSp: Float,
        fontWeightValue: Int,
        opacityValue: Float,
        areaValue: Float,
        durationValueSec: Int,
        topMargin: Float,
        bottomMargin: Float,
        maxConcurrentValue: Int,
        strokeWidthDp: Float = 1.5f,
        dedupWindowSeconds: Int = 0,
    ) {
        val newSizePx = max(6f, fontSizeSp * scaledDensity)
        // 描边只按屏幕密度换算固定 dp，不跟随字号或系统字体缩放。
        val strokeDp = if (strokeWidthDp.isFinite()) strokeWidthDp.coerceIn(0f, 5f) else 1.5f
        val newStrokeWidth = strokeDp * resources.displayMetrics.density
        val newWeight = fontWeightValue.coerceIn(1, 9)
        // 字号、字重或描边改变时统一重新测量；只改透明度等参数不清空在场弹幕。
        if (paint.textSize != newSizePx || strokePaint.strokeWidth != newStrokeWidth || newWeight != fontWeight) {
            fontSizePx = newSizePx
            fontWeight = newWeight
            paint.textSize = newSizePx
            strokePaint.textSize = newSizePx
            strokePaint.strokeWidth = newStrokeWidth
            paint.typeface = typefaceFor(newWeight)
            strokePaint.typeface = paint.typeface
            resetMeasurements()
        }
        opacity = opacityValue.coerceIn(0.05f, 1f)
        area = areaValue.coerceIn(0.1f, 1f)
        durationSec = durationValueSec.coerceAtLeast(1)
        topMarginDp = topMargin
        bottomMarginDp = bottomMargin
        maxConcurrent = maxConcurrentValue
        val nextWindowMs = dedupWindowSeconds.coerceIn(0, 10) * 1000L
        if (dedupWindowMs != nextWindowMs) {
            clearMergeable()
            dedupWindowMs = nextWindowMs
        }
        countReserveWidth = if (dedupWindowMs > 0L) measureCount("×9999") else 0f
        resizeTracks()
        invalidate()
    }

    /**
     * Flutter 的 `fontWeight` 是 1~9 的档位，Android 是 100~900，
     * 一一映射即可。
     */
    private fun typefaceFor(weight: Int): Typeface {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            Typeface.create(Typeface.DEFAULT, weight * 100, false)
        } else {
            // P 以下没有可变字重，只能粗/常二选一
            if (weight >= 6) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
        }
    }

    // ------------------------------------------------------------------ 弹幕数据

    /**
     * 追加一条弹幕。
     *
     * @param text 文本
     * @param color 文字颜色（ARGB）
     * @param siteId 消息来源平台，用于选择独立的表情词表
     */
    fun addDanmaku(text: String, color: Int, siteId: String = "") {
        val now = SystemClock.uptimeMillis()
        if (enqueueDanmaku(text, color, siteId, 1, now, now = now)) invalidate()
    }

    /** 紧凑批次为 [平台, 文本, 颜色, 连续次数, ...]，保留旧版逐条 Map 的入口。 */
    fun addDanmaku(
        items: List<*>,
        fallbackSite: String,
        agesMs: List<*>? = null,
        pendingMaxAgeMs: Long? = null,
    ) {
        val now = SystemClock.uptimeMillis()
        var changed = pruneExpiredPending(now)
        if (width == 0 || (dedupWindowMs == 0L && running.size >= maxConcurrent)) {
            if (changed) invalidate()
            return
        }
        var ageIndex = 0
        fun nextReceivedAt(): Long {
            val ageMs = (agesMs?.getOrNull(ageIndex++) as? Number)
                ?.toLong()
                ?.coerceAtLeast(0L) ?: 0L
            return now - ageMs
        }

        val siteId = items.firstOrNull() as? String
        if (siteId != null) {
            var i = 1
            while (i + 2 < items.size) {
                val text = items[i] as? String
                val color = (items[i + 1] as? Number)?.toInt() ?: Color.WHITE
                val copies = (items[i + 2] as? Number)?.toInt() ?: 1
                if (text != null && copies > 0) {
                    if (agesMs == null || pendingMaxAgeMs == null) {
                        changed = enqueueDanmaku(text, color, siteId, copies, now, now = now) || changed
                    } else {
                        repeat(copies) {
                            val receivedAt = nextReceivedAt()
                            val expiresAt = receivedAt + pendingMaxAgeMs
                            if (expiresAt > now) {
                                changed = enqueueDanmaku(
                                    text,
                                    color,
                                    siteId,
                                    1,
                                    receivedAt,
                                    expiresAt,
                                    now,
                                ) || changed
                            }
                        }
                    }
                }
                i += 3
            }
        } else {
            for (entry in items) {
                val item = entry as? Map<*, *> ?: continue
                val text = item["text"] as? String ?: continue
                val color = (item["color"] as? Number)?.toInt() ?: Color.WHITE
                val site = item["siteId"] as? String ?: fallbackSite
                val receivedAt = if (agesMs == null || pendingMaxAgeMs == null) {
                    now
                } else {
                    nextReceivedAt()
                }
                val expiresAt = pendingMaxAgeMs?.let { receivedAt + it }
                if (expiresAt == null || expiresAt > now) {
                    changed = enqueueDanmaku(
                        text,
                        color,
                        site,
                        1,
                        receivedAt,
                        expiresAt,
                        now,
                    ) || changed
                }
            }
        }
        if (changed) invalidate()
    }

    private fun enqueueDanmaku(
        text: String,
        color: Int,
        siteId: String,
        copies: Int,
        receivedAt: Long,
        expiresAt: Long? = null,
        now: Long = SystemClock.uptimeMillis(),
    ): Boolean {
        // 窗口还没测量出宽高时入队会让轨道计算全错，直接丢掉
        if (text.isEmpty() || width == 0) {
            return false
        }
        if (expiresAt != null && expiresAt <= now) return false
        val canMerge = dedupWindowMs > 0L
        if (!canMerge && running.size >= maxConcurrent) return false
        val parts = if (canMerge) PlatformEmotes.parse(context, siteId, text) else null
        if (canMerge) {
            val existing = mergeable[parts ?: text]
            if (existing != null) {
                if (now - existing.receivedAt < dedupWindowMs) {
                    existing.count += copies
                    existing.pulsePending = true
                    if (existing.track < 0 && expiresAt != null) {
                        existing.expiresAt = existing.expiresAt?.let { maxOf(it, expiresAt) }
                            ?: expiresAt
                    }
                    return true
                }
                forgetMerge(existing)
            }
        }
        if (running.size >= maxConcurrent) return false
        val limit = pendingLimit()
        // 关闭合并时保留每条弹幕，连续数量超过排队容量时仅构造最终能留在队列里的部分。
        val additions = if (canMerge) 1 else minOf(copies, limit)
        while (pending.size + additions > limit) {
            forgetMerge(pending.removeFirst())
        }
        repeat(additions) {
            val item = Item(color, text, if (canMerge) null else siteId, parts, receivedAt, expiresAt)
            pending.addLast(item)
            if (canMerge) {
                item.count = copies.toLong()
                item.pulsePending = copies > 1
                item.canMerge = true
                mergeable[item.mergeKey] = item
            }
        }
        return true
    }

    private fun countGap(): Float = fontSizePx * 0.18f

    private fun measureCount(label: String): Float =
        countGap() + paint.measureText(label) * COUNT_PEAK_SCALE

    private fun updateCountLayout(item: Item) {
        if (item.count == item.measuredCount) return
        val label = "×${item.count}"
        item.countLabel = label
        item.countWidth = measureCount(label)
        item.measuredCount = item.count
    }

    private fun forgetMerge(item: Item) {
        if (!item.canMerge) return
        mergeable.remove(item.mergeKey)
        item.canMerge = false
    }

    private fun clearMergeable() {
        for (item in mergeable.values) item.canMerge = false
        mergeable.clear()
    }

    private fun pruneExpiredPending(now: Long): Boolean {
        var changed = false
        val iterator = pending.iterator()
        while (iterator.hasNext()) {
            val item = iterator.next()
            if (item.expiresAt?.let { now >= it } == true) {
                iterator.remove()
                item.drawing?.release()
                forgetMerge(item)
                changed = true
            }
        }
        return changed
    }

    /** 清空所有弹幕：切换房间、关闭弹幕、窗口尺寸变化时调用 */
    fun clearAll() {
        clearMergeable()
        for (item in running) item.drawing?.release()
        running.clear()
        pending.clear()
        for (i in trackTails.indices) {
            trackTails[i] = null
        }
        lastFrameTime = 0L
        invalidate()
    }

    /** 仅队首可能已测量。样式改变时保留排队顺序，下一次入场前按新样式测量。 */
    private fun resetMeasurements() {
        pending.peekFirst()?.let { item ->
            item.layout = null
            item.bodyWidth = -1f
            item.countWidth = item.countLabel?.let(::measureCount) ?: 0f
        }
        for (item in running) {
            item.drawing?.release()
            forgetMerge(item)
        }
        running.clear()
        for (i in trackTails.indices) {
            trackTails[i] = null
        }
        invalidate()
    }

    private fun measureBody(item: Item) {
        // 关闭合并时，排队中被替换的弹幕不必解析表情或测量文字。
        val parts = item.unparsedSiteId?.let { PlatformEmotes.parse(context, it, item.text) }
            ?: item.parts
        val layout = parts?.let { PlatformEmotes.Layout.measure(context, it, paint) }
        item.layout = layout
        item.outlineText = layout == null && strokePaint.strokeWidth > 0f &&
            !PlatformEmotes.isEmojiOnly(item.text)
        item.textWidth = layout?.width ?: paint.measureText(item.text)
        item.bodyWidth = item.textWidth + strokePaint.strokeWidth * 2
    }

    // ------------------------------------------------------------------ 轨道计算

    private fun lineHeight(): Float = fontSizePx * LINE_HEIGHT_RATIO

    /** 弹幕可用高度：受「显示区域」与上下边距共同约束 */
    private fun usableHeight(): Float {
        val density = resources.displayMetrics.density
        val content = height - topMarginDp * density - bottomMarginDp * density
        if (content <= 0f) {
            return height.toFloat()
        }
        return content * area
    }

    private fun resizeTracks() {
        val count = max(1, (usableHeight() / lineHeight()).toInt())
        while (trackTails.size < count) trackTails.add(null)
        while (trackTails.size > count) trackTails.removeAt(trackTails.lastIndex)
    }

    /**
     * 给一条弹幕分配轨道。
     *
     * 规则与播放器弹幕引擎一致：**优先选最靠上的空闲轨道**，
     * 并保证不与前一条追尾——前一条的尾部已经完全进入屏幕，
     * 且两者速度相同，只要那时右边缘离屏有「一条弹幕宽」就不会撞上。
     *
     * @return 轨道序号；没有可用轨道时返回 **-1**，由调用方决定排队还是丢弃。
     *   这里刻意不再「复用最后一轨」：那是重叠的直接来源，
     *   而小窗现在有独立的弹幕量上限，宁可少显示也不要两行字压在一起。
     */
    private fun assignTrack(next: Item): Int {
        for (i in trackTails.indices) {
            val tail = trackTails[i]
            if (tail != null) {
                // 尾部尚未进入屏幕，或没有留足计数动画空间时，无需测量队首。
                val right = tail.x + tail.width
                if (right >= width || (tail.canMerge &&
                        right + (countReserveWidth - tail.countWidth).coerceAtLeast(0f) >= width)) continue
            }
            if (next.bodyWidth < 0f) measureBody(next)
            updateCountLayout(next)
            if (tail == null || tail.x + tail.width + next.width < width) return i
        }
        // 全忙：交由调用方排队
        return -1
    }

    // ------------------------------------------------------------------ 绘制

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        resizeTracks()
        // 双指缩放会**每一帧**都改窗口尺寸。若每帧都 clearAll()，
        // 整个缩放过程弹幕层始终是空的，还白做一遍列表清空与重绘请求。
        // 只有大幅跳变（「横向占满」这类模式切换，尺寸变化超过 30%）
        // 才重建轨道；小步缩放让现有弹幕继续滚即可 ——
        // 它们的 x 是像素绝对坐标，缩小后只是从屏幕外滚进来，不会错位。
        val structural = oldw <= 0 || abs(w - oldw) > oldw * RESIZE_CLEAR_RATIO
        if (structural) {
            clearAll()
        } else {
            invalidate()
        }
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)

        val now = SystemClock.uptimeMillis()
        val dt = if (lastFrameTime == 0L) 0f else (now - lastFrameTime) / 1000f
        lastFrameTime = now

        val density = resources.displayMetrics.density
        val topBase = topMarginDp * density
        val lh = lineHeight()
        // 速度按「穿过整屏 + 自身宽度」均摊到滚动时长上
        val speed = (width + fontSizePx * 4) / durationSec.coerceAtLeast(1)

        // 1) 推进在场弹幕，移出左边界的回收
        // 同一帧多条离场时按原顺序一次压紧，再从尾部释放引用。
        var kept = 0
        for (index in running.indices) {
            val item = running[index]
            updateCountLayout(item)
            item.x -= speed * dt
            if (item.canMerge && now - item.receivedAt >= dedupWindowMs) forgetMerge(item)
            if (item.x + item.width < 0) {
                item.drawing?.release()
                forgetMerge(item)
                if (item.track in trackTails.indices &&
                    trackTails[item.track] === item
                ) {
                    trackTails[item.track] = null
                }
            } else {
                if (kept != index) running[kept] = item
                kept++
            }
        }
        while (running.size > kept) running.removeAt(running.lastIndex)

        // 2) 排队弹幕尝试入场：
        //    同时受「弹幕量」与「空闲轨道」两个约束，
        //    任一不满足就留在队列里等下一帧——不叠轨，这是不重叠的关键
        pruneExpiredPending(now)
        while (pending.isNotEmpty() && running.size < maxConcurrent) {
            val next = pending.peekFirst()!!
            val track = assignTrack(next)
            if (track < 0) {
                break
            }
            pending.pollFirst()
            if (next.canMerge && now - next.receivedAt >= dedupWindowMs) forgetMerge(next)
            next.track = track
            next.x = width.toFloat()
            running.add(next)
            trackTails[track] = next
        }

        // 3) 绘制
        val alpha = (opacity * 255).toInt().coerceIn(0, 255)
        strokePaint.alpha = alpha
        imagePaint.alpha = alpha
        for (i in running.indices) {
            val item = running[i]
            if (item.x > width || item.x + item.width < 0) {
                continue
            }
            val y = topBase + (item.track + 1) * lh
            if (y > height) {
                continue
            }
            // 透明度作用在文字颜色上，而不是 View 的 alpha：
            // View 级 alpha 会触发整层重新合成，代价高得多
            if (Build.VERSION.SDK_INT >= 29 && canvas.isHardwareAccelerated &&
                (item.drawing != null || item.layout?.readyToRecord() != false)
            ) {
                drawRecordedBody(canvas, item, y, alpha)
            } else {
                drawBody(canvas, item, item.x, y, alpha)
            }
            if (item.countLabel != null) {
                paint.color = item.color
                paint.alpha = alpha
                drawCount(canvas, item, y, now)
            }
        }

        // 4) 还有内容就继续请求下一帧，否则停下来（零开销）
        if (running.isNotEmpty() || pending.isNotEmpty()) {
            postInvalidateOnAnimation()
        } else {
            lastFrameTime = 0L
        }
    }

    private fun drawBody(canvas: Canvas, item: Item, x: Float, baseline: Float, alpha: Int) {
        paint.color = item.color
        paint.alpha = alpha
        val layout = item.layout
        if (layout == null) {
            if (item.outlineText) canvas.drawText(item.text, x, baseline, strokePaint)
            canvas.drawText(item.text, x, baseline, paint)
        } else {
            layout.draw(canvas, x, baseline, paint, strokePaint, imagePaint)
        }
    }

    @android.annotation.TargetApi(29)
    private fun drawRecordedBody(canvas: Canvas, item: Item, baseline: Float, alpha: Int) {
        val drawing = item.drawing ?: BodyDrawing().also { item.drawing = it }
        val node = drawing.node
        if (drawing.alpha != alpha || !node.hasDisplayList()) {
            node.setPosition(0, 0, item.bodyWidth.toInt() + 1, lineHeight().toInt() + 1)
            val recording = node.beginRecording()
            try {
                drawBody(recording, item, 0f, fontSizePx, alpha)
            } finally {
                node.endRecording()
            }
            drawing.alpha = alpha
        }
        node.setTranslationX(item.x)
        node.setTranslationY(baseline - fontSizePx)
        canvas.drawRenderNode(node)
    }

    private fun drawCount(canvas: Canvas, item: Item, baseline: Float, now: Long) {
        val label = item.countLabel ?: return
        val x = item.x + item.textWidth + countGap()
        if (x >= width) return
        // 计数整体滚进画面后再跳动，右侧为放大后的宽度留出空间。
        val countRight = item.x + item.width
        if (item.pulsePending && (countRight <= width || x <= 0f)) item.startPulse(now)
        val scale = item.countScale(now)
        val saved = if (scale > 1f) canvas.save() else 0
        if (saved != 0) canvas.scale(scale, scale, x, baseline)
        if (strokePaint.strokeWidth > 0f) canvas.drawText(label, x, baseline, strokePaint)
        canvas.drawText(label, x, baseline, paint)
        if (saved != 0) canvas.restoreToCount(saved)
    }

    /**
     * 弹幕层不接收触摸。
     *
     * 拖动 / 双击 / 单击全部由外层 container 处理，
     * 这层必须对事件完全透明，否则会抢走拖动。
     */
    override fun onTouchEvent(event: MotionEvent): Boolean = false

    override fun onDetachedFromWindow() {
        clearAll()
        super.onDetachedFromWindow()
    }
}
