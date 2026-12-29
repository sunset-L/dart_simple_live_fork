package com.kk.simple_live.player

import android.app.Activity
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Build
import android.os.Looper
import android.os.MessageQueue
import android.text.SpannableStringBuilder
import android.text.TextUtils
import android.text.style.ForegroundColorSpan
import android.view.*
import android.widget.*
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.media3.exoplayer.ExoPlayer
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin

/** 播放页仍是完整 Android View；视觉与交互遵循重构前的 Flutter 页面。 */
class NativeLiveRoomPage(private val activity: Activity, private val player: ExoPlayer,
    private val onAction: (String, Any?) -> Unit,
    onLockChanged: (Boolean) -> Unit) : FrameLayout(activity) {
    private var data: Map<*, *> = emptyMap<Any, Any>()
    private var style = NativePlayerStyle(activity, data)
    val video = NativePlayerView(activity, player, onAction, onLockChanged)
    var fullscreen = false; private set
    private val header = LinearLayout(activity)
    private val title = TextView(activity)
    private val back = NativeIcons.button(activity, "back", "返回") { onAction("back", null) }
    private val menu = NativeIcons.button(activity, "more", "更多") { showPanel("more") }
    private val profile = LinearLayout(activity)
    private val avatar = ImageView(activity)
    private val user = TextView(activity)
    private val siteName = TextView(activity)
    private val siteLogo = ImageView(activity)
    private val popularity = TextView(activity)
    private val fire = ImageView(activity)
    private var tabPosition = 0f
    private val tabPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
    private val tabIndicatorPath = Path()
    private var tabMotionFrom = 0f
    private var tabMotionTarget = 0
    private var tabMotionStart = RectF()
    private var tabMotionColors = IntArray(0)
    private val tabs = object : LinearLayout(activity) {
        override fun dispatchDraw(canvas: android.graphics.Canvas) {
            super.dispatchDraw(canvas)
            if (childCount == 0) return
            if (!isLandscape) {
                tabPaint.color = style.tabDivider
                canvas.drawRect(0f, height - dp(1).toFloat(), width.toFloat(), height.toFloat(), tabPaint)
            }
            val bounds = tabIndicatorBounds(tabPosition)
            bounds.top = height - dp(3).toFloat(); bounds.bottom = height.toFloat()
            tabPaint.color = style.primary
            val radius = dp(3).toFloat()
            tabIndicatorPath.reset()
            tabIndicatorPath.addRoundRect(bounds,
                floatArrayOf(radius, radius, radius, radius, 0f, 0f, 0f, 0f), Path.Direction.CW)
            canvas.drawPath(tabIndicatorPath, tabPaint)
        }
    }
    private val pager = NativePlayerPager(activity).apply {
        settleDurationMs = 300L
        // 首页 TabController.animateTo 默认 300ms / Curves.ease。
        settleInterpolator = android.view.animation.PathInterpolator(.25f, .1f, .25f, 1f)
    }
    private val bottom = LinearLayout(activity)
    private val follow = NativePlayerAction(activity)
    private val latest = TextView(activity)
    private val chat = ArrayDeque<Map<*, *>>(200)
    // 阅读旧消息时冻结显示列表，新消息另存为有界队列，避免截断旧消息挤动视口。
    private val unreadChat = ArrayDeque<Map<*, *>>()
    private var chatStyleRevision = 0
    private class ChatBinding(var item: Map<*, *>, var revision: Int)
    // 第 0 行为直播间标题。ListView 在主线程按位置读取，避免每批复制全部记录。
    private val chatRows = object : AbstractList<Map<*, *>>() {
        override val size get() = chat.size + 1
        override fun get(index: Int): Map<*, *> =
            if (index == 0) emptyMap<Any, Any>() else chat[index - 1]
    }
    private var chatScrollState = AbsListView.OnScrollListener.SCROLL_STATE_IDLE
    private val lists = LinkedHashMap<String, ListView>()
    private val adapters = LinkedHashMap<String, RoomAdapter>()
    private val positions = HashMap<String, Pair<Int, Int>>()
    private var tabNames: List<String> = emptyList()
    private var activeTab = "聊天"
    private var autoScroll = true
    private var sheet: NativePlayerSheet? = null
    private var durationDialog: android.app.Dialog? = null
    private var autoExitDialog: NativeAutoExitDialog? = null
    private var autoExitResult: MethodChannel.Result? = null
    private var sheetResult: MethodChannel.Result? = null
    private var sheetRefresh: (() -> Unit)? = null
    private var roomPager: NativePlayerPager? = null
    private var followRefresh: NativePlayerRefresh? = null
    private val logoBitmaps = mutableMapOf<String, Bitmap>()
    private var cancelCastDiscovery: (() -> Unit)? = null
    private var cancelCastRequest: (() -> Unit)? = null
    private var disposed = false
    private var menuActionsEnabled = true
    private var safeLeft = 0; private var safeTop = 0; private var safeRight = 0; private var safeBottom = 0
    // 分开保存页面收到的边距与本次布局采用的 safeBottom，避免重复分发时覆盖测量结果。
    private var viewBottomInset = 0
    private var gestureBottomInset = 0
    private var imeVisible = false
    private var portraitSystemBottom = 0
    private var floatingBarFallback = 0
    private var windowContentBottom = 0
    private val visibleFrame = Rect()
    private val pageLocation = IntArray(2)
    private var portraitBottomInsetDirty = true

    init {
        isFocusableInTouchMode = true
        // 挂载前就用宿主的真实系统栏边距，不能先绘制零边距再跳到正确位置。
        ViewCompat.getRootWindowInsets(activity.window.decorView)?.let { updateInsets(it) }
        header.gravity = Gravity.CENTER_VERTICAL
        header.addView(back, LinearLayout.LayoutParams(dp(48), -1))
        title.gravity = Gravity.CENTER; title.textSize = 16f; title.maxLines = 1; title.ellipsize = TextUtils.TruncateAt.END
        header.addView(title, LinearLayout.LayoutParams(0, -1, 1f))
        header.addView(menu, LinearLayout.LayoutParams(dp(48), -1)); addView(header)
        addView(video); video.onShowPanel = { showPanel(it) }
        video.onLongPressRooms = { side ->
            onAction("rooms", side?.let { mapOf("side" to it) })
        }
        profile.gravity = Gravity.CENTER_VERTICAL; profile.setPadding(dp(12), dp(8), dp(12), dp(8))
        avatar.scaleType = ImageView.ScaleType.CENTER_CROP; avatar.clipToOutline = true
        avatar.background = NativeIcons.background(0x199E9E9E, dp(24).toFloat())
        profile.addView(avatar, LinearLayout.LayoutParams(dp(48), dp(48)))
        val names = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(12), 0, dp(8), 0) }
        user.textSize = 16f; user.maxLines = 1; user.ellipsize = TextUtils.TruncateAt.END
        names.addView(user, LinearLayout.LayoutParams(-1, dp(24)))
        val site = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL }
        site.addView(siteLogo, LinearLayout.LayoutParams(dp(20), dp(20)).apply { rightMargin = dp(4) })
        siteName.textSize = 12f; siteName.setTextColor(Color.GRAY); site.addView(siteName)
        names.addView(site, LinearLayout.LayoutParams(-1, dp(20)))
        profile.addView(names, LinearLayout.LayoutParams(0, -2, 1f))
        fire.setImageDrawable(NativeIcons.drawable("fire", 0xFFFF9800.toInt()))
        profile.addView(fire, LinearLayout.LayoutParams(dp(20), dp(20)).apply { rightMargin = dp(4) })
        popularity.textSize = 14f; profile.addView(popularity); addView(profile)
        addView(tabs); addView(pager)
        pager.onScrollPosition = { position ->
            tabPosition = position; paintTabColors(); tabs.invalidate()
            // 拖动时让相邻页有内容，不能等松手选中后才绑定空列表。
            if (!fullscreen) for (index in listOf(kotlin.math.floor(position).toInt(), kotlin.math.ceil(position).toInt()).distinct()) {
                val name = tabNames.getOrNull(index) ?: continue
                val list = lists[name] ?: continue
                if (list.adapter == null) {
                    adapters[name]?.refresh(); list.adapter = adapters[name]
                    positions[name]?.let { list.setSelectionFromTop(it.first, it.second) }
                }
            }
        }
        pager.onSelected = { index ->
            // 连续点击从当前实际形状接续，跨两个 Tab 不在中间标签处突然收缩。
            tabMotionStart = tabIndicatorBounds(tabPosition)
            tabMotionColors = IntArray(tabs.childCount) {
                ((tabs.getChildAt(it) as FrameLayout).getChildAt(0) as TextView).currentTextColor
            }
            tabMotionFrom = tabPosition; tabMotionTarget = index
            tabNames.getOrNull(index)?.let { activeTab = it; bindVisibleList(); paintTabs() }
        }
        bottom.gravity = Gravity.CENTER_VERTICAL
        for (button in listOf(follow, action("refresh", "刷新") { onAction("refresh", null) }, action("share", "分享") { onAction("share", null) })) bottom.addView(button, LinearLayout.LayoutParams(0, -1, 1f))
        style.click(follow) { if (data["followed"] == true) confirmUnfollow() else onAction("follow", null) }; addView(bottom)
        latest.text = "最新消息"; latest.textSize = 12f; latest.gravity = Gravity.CENTER; latest.visibility = GONE
        latest.setOnClickListener { autoScroll = true; scrollLatest() }; addView(latest)
        ViewCompat.setOnApplyWindowInsetsListener(this) { _, insets -> updateInsets(insets); insets }
    }
    private fun updateInsets(insets: WindowInsetsCompat) {
        val cutout = insets.getInsets(WindowInsetsCompat.Type.displayCutout())
        // 使用最终系统栏占位，不跟随显示/隐藏动画的中间值重排底栏。
        val system = insets.getInsetsIgnoringVisibility(WindowInsetsCompat.Type.systemBars())
        val left = maxOf(cutout.left, if (fullscreen) 0 else system.left)
        val top = maxOf(cutout.top, if (fullscreen) 0 else system.top)
        val right = maxOf(cutout.right, if (fullscreen) 0 else system.right)
        val bottom = maxOf(cutout.bottom, if (fullscreen) 0 else system.bottom)
        val gesture = insets.getInsetsIgnoringVisibility(WindowInsetsCompat.Type.systemGestures() or
            WindowInsetsCompat.Type.mandatorySystemGestures()).bottom
        val ime = insets.isVisible(WindowInsetsCompat.Type.ime())
        val bottomChanged = viewBottomInset != bottom || gestureBottomInset != gesture || imeVisible != ime
        val changed = safeLeft != left || safeTop != top || safeRight != right || bottomChanged
        if (changed) portraitBottomInsetDirty = true
        viewBottomInset = bottom; gestureBottomInset = gesture; imeVisible = ime
        safeLeft = left; safeTop = top; safeRight = right
        video.setSafeInsets(cutout.left, cutout.top, cutout.right, cutout.bottom)
        if (changed) requestLayout()
    }

    fun onWindowChanged() {
        portraitBottomInsetDirty = true
        requestLayout()
        ViewCompat.requestApplyInsets(this)
    }

    private fun syncBottomInset(width: Int, height: Int) {
        if (fullscreen || isLandscape || width <= 0 || height < width) {
            safeBottom = viewBottomInset
            portraitBottomInsetDirty = true
            return
        }
        if (!portraitBottomInsetDirty && width == this.width && height == this.height) return
        val inset = portraitBottomInset(width, height)
        portraitSystemBottom = inset ?: viewBottomInset
        safeBottom = if (portraitSystemBottom > 0) portraitSystemBottom else floatingBarFallback
        portraitBottomInsetDirty = inset == null
    }

    // 小米文档中的 freeform 标记只用于补充识别，不依赖隐藏 API，也不改变播放器的方向策略。
    private fun configuredWindowMode(config: String): String = config
        .substringAfter("mWindowingMode=", "").takeWhile { it.isLetterOrDigit() || it == '-' }

    private fun isFloatingLayout(config: String): Boolean {
        if (activity.isInPictureInPictureMode) return false
        val mode = configuredWindowMode(config)
        return mode.equals("freeform", ignoreCase = true) ||
            (mode == "11" && (Build.MANUFACTURER.equals("meizu", true) || Build.BRAND.equals("meizu", true))) ||
            SystemFloatingWindowLauncher.isFloatingWindow(activity)
    }

    // 配置字符串不是稳定接口，字段缺失或格式不符时仅使用 Android 的窗口 API。
    private fun configBounds(config: String, key: String): Rect? {
        val value = config.substringAfter("$key=Rect(", "").substringBefore(')')
        val edges = value.split(", ", " - ")
        if (edges.size != 4) return null
        val (left, top, right, bottom) = edges.map { it.toIntOrNull() ?: return null }
        return Rect(left, top, right, bottom).takeUnless { it.isEmpty }
    }

    private fun portraitBottomInset(width: Int, height: Int): Int? {
        val config = resources.configuration.toString()
        val floating = isFloatingLayout(config)
        val windowed = floating || activity.isInMultiWindowMode
        floatingBarFallback = 0
        val bars = WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout()
        val types = if (windowed) bars or WindowInsetsCompat.Type.systemGestures() or
            WindowInsetsCompat.Type.mandatorySystemGestures() else bars
        val root = ViewCompat.getRootWindowInsets(this)
        windowContentBottom = 0
        val insets = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val metrics = activity.windowManager.currentWindowMetrics
            val bounds = metrics.bounds
            // 同宽的竖屏窗口可能比 MATCH_PARENT 页面更短，按窗口内坐标裁切。
            // 不拿旋转前的横屏边界或旧方向的系统栏覆盖本次测量。
            if (bounds.width() == width && bounds.height() in width until height) {
                val barBottom = metrics.windowInsets.getInsetsIgnoringVisibility(types).bottom
                windowContentBottom = bounds.height() - barBottom
            }
            if (bounds.width() == width && bounds.height() == height) {
                WindowInsetsCompat.toWindowInsetsCompat(metrics.windowInsets)
            } else null
        } else root
        val stable = insets?.getInsetsIgnoringVisibility(types)?.bottom
        if (!windowed) return stable

        // 一些 ROM 单独给出任务和应用边界。只比较同一配置内、与本次测量匹配的矩形，
        // 先减去任务原点，避免小窗拖动时把屏幕偏移算成遮挡。
        val task = configBounds(config, "mBounds")
        val app = configBounds(config, "mAppBounds")
        if (task != null && app != null && task.width() == width && task.height() == height &&
            task.contains(app) && app.bottom < task.bottom) {
            windowContentBottom = app.bottom - task.top
        }
        // 窗口装饰栏的边距可能在分发给子页面前被消费，同时核对根窗口和页面。
        val systemBottom = maxOf(viewBottomInset, gestureBottomInset, stable ?: 0,
            root?.getInsetsIgnoringVisibility(types)?.bottom ?: 0)
        if (floating && systemBottom == 0 && windowContentBottom == 0) {
            // 只在小窗没有可用边距和裁切数据时使用 ROM 配置的导航栏高度。
            val id = resources.getIdentifier("navigation_bar_height", "dimen", "android")
            if (id != 0) floatingBarFallback = resources.getDimensionPixelSize(id)
        }
        return systemBottom
    }

    private fun visibleBottomInset(): Int {
        // 父容器已定位。即使 ROM 未标记多窗口，也要检查页面实际可见的下边界。
        var clipped = if (getLocalVisibleRect(visibleFrame)) height - visibleFrame.bottom else 0
        if (windowContentBottom > 0) {
            getLocationInWindow(pageLocation)
            val bottomInPage = windowContentBottom - pageLocation[1]
            if (bottomInPage in 1 until height) clipped = maxOf(clipped, height - bottomInPage)
        }
        if (!imeVisible) {
            getWindowVisibleDisplayFrame(visibleFrame)
            getLocationOnScreen(pageLocation)
            val bottomInPage = visibleFrame.bottom - pageLocation[1]
            // 排除旋转中尚未同步的横屏区域。键盘由输入面板单独处理。
            if (visibleFrame.width() == width && visibleFrame.height() >= width &&
                bottomInPage in 1 until height) {
                clipped = maxOf(clipped, height - bottomInPage)
            }
        }
        val inset = maxOf(clipped, portraitSystemBottom)
        return if (inset > 0) inset else floatingBarFallback
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt()
    private fun action(icon: String, label: String, clicked: () -> Unit) = NativePlayerAction(activity).apply {
        bind(icon, label, style.primary)
        style.click(this, clicked)
    }
    private val isLandscape: Boolean
        get() = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE

    private fun updateProfileLayout(height: Int, landscape: Boolean) {
        val horizontalPadding = dp(if (landscape) 8 else 12)
        val verticalPadding = if (landscape) {
            minOf(dp(4), (height - dp(24) - dp(20)).coerceAtLeast(0) / 2)
        } else dp(8)
        if (profile.paddingLeft != horizontalPadding || profile.paddingTop != verticalPadding) {
            profile.setPadding(horizontalPadding, verticalPadding, horizontalPadding, verticalPadding)
        }
        val avatarSize = if (landscape) minOf(dp(44), height - 2 * verticalPadding) else dp(48)
        val avatarParams = avatar.layoutParams
        if (avatarParams.width != avatarSize) {
            avatarParams.width = avatarSize
            avatarParams.height = avatarSize
            avatar.layoutParams = avatarParams
        }
    }

    private fun measure(view: View, vw: Int, vh: Int) = view.measure(
        MeasureSpec.makeMeasureSpec(vw.coerceAtLeast(0), MeasureSpec.EXACTLY),
        MeasureSpec.makeMeasureSpec(vh.coerceAtLeast(0), MeasureSpec.EXACTLY))

    override fun onMeasure(w: Int, h: Int) {
        val width = MeasureSpec.getSize(w); val height = MeasureSpec.getSize(h); setMeasuredDimension(width, height)
        syncBottomInset(width, height)
        if (fullscreen) {
            measure(video, width, height)
        } else if (isLandscape) {
            val availableWidth = (width - safeLeft - safeRight).coerceAtLeast(0)
            val availableHeight = (height - safeTop - safeBottom).coerceAtLeast(0)
            val videoColumnWidth = (availableWidth * .64).roundToInt()
            val rightColumnWidth = availableWidth - videoColumnWidth
            val headerHeight = minOf(dp(56), availableHeight / 3)
            val bottomHeight = minOf(dp(48), availableHeight / 4)
            val contentHeight = availableHeight - headerHeight - bottomHeight
            updateProfileLayout(headerHeight, landscape = true)
            measure(header, videoColumnWidth, headerHeight)
            measure(video, videoColumnWidth, contentHeight)
            measure(bottom, videoColumnWidth, bottomHeight)
            measure(profile, rightColumnWidth, headerHeight)
            measure(pager, rightColumnWidth, contentHeight)
            measure(tabs, rightColumnWidth, bottomHeight)
            measure(latest, minOf(dp(112), rightColumnWidth), minOf(dp(36), pager.measuredHeight))
        } else {
            measurePortrait(width, height)
        }
        sheet?.let { measure(it, width, height) }
    }

    private fun measurePortrait(width: Int, height: Int) {
        val availableWidth = (width - safeLeft - safeRight).coerceAtLeast(0)
        val availableHeight = (height - safeTop - safeBottom).coerceAtLeast(0)
        val ratio = (data["aspectRatio"] as? Number)?.toDouble()?.takeIf { it.isFinite() && it in .2..4.0 } ?: 16.0 / 9
        updateProfileLayout(dp(65), landscape = false)
        measure(header, availableWidth, dp(56)); measure(profile, availableWidth, dp(65))
        measure(tabs, availableWidth, dp(48)); measure(bottom, availableWidth, dp(48))
        val fixedHeight = header.measuredHeight + profile.measuredHeight + tabs.measuredHeight + bottom.measuredHeight
        val remaining = (availableHeight - fixedHeight).coerceAtLeast(0)
        val videoHeight = minOf((availableWidth / ratio).roundToInt(), (availableHeight * .44).roundToInt(), remaining)
        measure(video, availableWidth, videoHeight)
        measure(pager, availableWidth, remaining - videoHeight)
        measure(latest, dp(112), dp(36))
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        if (fullscreen) {
            video.layout(0, 0, width, height)
        } else if (isLandscape) {
            fun layout(view: View, left: Int, top: Int) {
                view.layout(left, top, left + view.measuredWidth, top + view.measuredHeight)
            }
            layout(header, safeLeft, safeTop)
            layout(video, safeLeft, header.bottom)
            layout(bottom, safeLeft, video.bottom)
            val rightColumnLeft = video.right
            layout(profile, rightColumnLeft, safeTop)
            layout(pager, rightColumnLeft, header.bottom)
            layout(tabs, rightColumnLeft, bottom.top)
            layout(latest, (pager.right - dp(16) - latest.measuredWidth).coerceAtLeast(pager.left),
                (pager.bottom - dp(16) - latest.measuredHeight).coerceAtLeast(pager.top))
        } else {
            // 首次挂载或缩放后，测量时还没有最终屏幕坐标。在同一帧内修正，避免再排版跳动。
            if (width > 0 && height >= width) {
                val inset = visibleBottomInset()
                if (inset != safeBottom) {
                    safeBottom = inset
                    measurePortrait(width, height)
                }
            }
            var y = safeTop
            for (view in listOf(header, video, profile, tabs)) { view.layout(safeLeft, y, width - safeRight, y + view.measuredHeight); y += view.measuredHeight }
            // 底部操作栏锚定页面安全区底部，不能随聊天页/播放器测量高度累加漂移。
            val bottomEdge = height - safeBottom
            val bottomTop = bottomEdge - bottom.measuredHeight
            bottom.layout(safeLeft, bottomTop, width - safeRight, bottomEdge)
            pager.layout(safeLeft, y, width - safeRight, bottomTop.coerceAtLeast(y))
            latest.layout(width - safeRight - dp(128), pager.bottom - dp(52), width - safeRight - dp(16), pager.bottom - dp(16))
        }
        sheet?.layout(0, 0, width, height)
    }
    fun setFullscreen(value: Boolean) {
        if (fullscreen == value) return
        savePositions(); fullscreen = value; video.setFullscreen(value)
        for (view in listOf(header, profile, tabs, pager, bottom)) view.visibility = if (value) GONE else VISIBLE
        latest.visibility = GONE; bindVisibleList()
        if (!value) paintTabs()
        ViewCompat.getRootWindowInsets(this)?.let { updateInsets(it) }
        onWindowChanged()
    }
    fun update(values: Map<*, *>) {
        val previous = data
        fun changed(vararg keys: String) = previous.isEmpty() || keys.any { previous[it] != values[it] }
        val changedRoom = changed("roomKey")
        val themeChanged = changed("dark", "backgroundColor", "cardColor", "sheetColor", "foregroundColor",
            "primaryColor", "tabInactiveColor", "tabDividerColor", "dialogColor", "inputColor",
            "primaryContainerColor", "onPrimaryContainerColor", "errorColor")
        data = values
        if (themeChanged || changed("chatSize", "chatGap", "chatBubble")) chatStyleRevision++
        if (themeChanged) {
            style = NativePlayerStyle(activity, data)
            danmakuSettings = null
            scheduleSettingsWarmup()
        }
        if (changedRoom) {
            if (sheet?.tag in listOf("directLinkQuality", "cast")) clearSheet()
            chat.clear(); unreadChat.clear(); positions.clear(); autoScroll = true
        }
        if (themeChanged) {
            setBackgroundColor(style.background); header.setBackgroundColor(style.background); profile.setBackgroundColor(style.surface)
            title.setTextColor(style.foreground); user.setTextColor(style.foreground); popularity.setTextColor(style.foreground)
            back.setImageDrawable(NativeIcons.drawable("back", style.foreground)); menu.setImageDrawable(NativeIcons.drawable("more", style.foreground))
            for (i in 0 until bottom.childCount) (bottom.getChildAt(i) as NativePlayerAction).setColor(style.primary)
            bottom.setBackgroundColor(style.surface)
            latest.setTextColor(style.primary)
            latest.background = NativeIcons.background(
                androidx.core.graphics.ColorUtils.blendARGB(style.surface, style.primary, .16f), dp(18).toFloat()).apply {
                setStroke(dp(1), (style.primary and 0x00FFFFFF) or 0x88000000.toInt())
            }
            val latestArrow = NativeIcons.drawable("arrowDown", style.primary).apply { setBounds(0, 0, dp(18), dp(18)) }
            latest.setCompoundDrawables(latestArrow, null, null, null)
            latest.compoundDrawablePadding = dp(4); latest.setPadding(dp(10), 0, dp(10), 0)
        }
        if (changed("title")) title.text = values["title"]?.toString() ?: "直播间"
        if (changed("userName")) user.text = values["userName"]?.toString() ?: "直播间"
        if (changed("siteName")) siteName.text = values["siteName"]?.toString() ?: ""
        if (changed("siteLogo")) loadLogo(siteLogo, values["siteLogo"]?.toString() ?: "")
        if (changed("popularity")) popularity.text = values["popularity"]?.toString() ?: "0"
        if (changedRoom || changed("avatar")) {
            // null 表示还在等房间资料。同一房间换地址时保留已显示的头像。
            val url = values["avatar"] as? String
            if (url == null) NativeAvatar.clear(avatar)
            else NativeAvatar.load(avatar, url, keepCurrent = !changedRoom)
        }
        if (themeChanged || changed("followed")) follow.bind(
            if (values["followed"] == true) "followFilled" else "follow",
            if (values["followed"] == true) "取消关注" else "关注", style.primary)
        video.update(values)
        val names = listOf("聊天") + (if (values["hasSC"] == true) listOf("SC") else emptyList()) + listOf("关注", "设置")
        if (names != tabNames) buildTabs(names)
        if (!fullscreen) {
            for ((name, adapter) in adapters) {
                val listChanged = themeChanged || when (name) {
                    "聊天" -> changed("roomKey", "title", "userName", "siteName", "siteLogo", "chatSize", "chatGap", "chatBubble")
                    "SC" -> changed("superChats", "chatSize", "chatGap")
                    "关注" -> changed("follows", "roomKey")
                    else -> changed("autoExitEnabled", "chatSize", "chatGap", "chatBubble", "superChatEnabled")
                }
                if (listChanged) adapter.refresh()
            }
            if (changed("autoExitCountdown")) {
                lists["设置"]?.findViewWithTag<TextView>("autoExitCountdown")?.text = autoExitCountdownText()
            }
            if (themeChanged || changed("superChats")) paintTabs()
        }
        if (changed("followRefreshing", "roomRefreshRevision")) followRefresh?.setRefreshing(values["followRefreshing"] == true)
        if (themeChanged || changed("follows", "history", "roomKey", "followRefreshing", "historyRefreshing", "roomRefreshRevision")) sheetRefresh?.invoke()
        if (changed("lineCount", "lineLabels")) sheetItemsRefresh?.invoke()
        if (changed("lineIndex", "qualityIndex")) sheetSelectionRefresh?.invoke()
        if (changed("aspectRatio", "hasSC")) requestLayout()
    }
    private fun autoExitCountdownText(): String {
        val seconds = (data["autoExitCountdown"] as? Number)?.toInt() ?: 0
        return "${seconds / 60}分钟${seconds % 60}秒后自动关闭"
    }
    private fun buildTabs(names: List<String>) {
        pager.dispose(); pager.removeAllViews(); tabs.removeAllViews(); followRefresh = null; lists.clear(); adapters.clear(); tabNames = names
        if (activeTab !in names) activeTab = "聊天"
        for (name in names) {
            val cell = FrameLayout(activity); cell.addView(style.text(name).apply {
                gravity = Gravity.CENTER; typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            }, FrameLayout.LayoutParams(-1, -1))
            style.click(cell) { savePositions(); pager.select(names.indexOf(name)) }
            tabs.addView(cell, LinearLayout.LayoutParams(0, -1, 1f))
            val list = if (name == "关注") newRoomList() else newList()
            val adapter = RoomAdapter(name); lists[name] = list; adapters[name] = adapter
            if (name == "聊天") list.setOnScrollListener(object : AbsListView.OnScrollListener {
                override fun onScrollStateChanged(v: AbsListView, state: Int) {
                    val wasScrolling = chatScrollState != AbsListView.OnScrollListener.SCROLL_STATE_IDLE
                    chatScrollState = state
                    if (state != AbsListView.OnScrollListener.SCROLL_STATE_IDLE) {
                        autoScroll = false
                    } else if (wasScrolling && !fullscreen && activeTab == "聊天" && list.adapter != null && list.childCount > 0) {
                        autoScroll = !list.canScrollVertically(1)
                        if (autoScroll) scrollLatest()
                    }
                    updateLatestButton()
                }
                override fun onScroll(v: AbsListView, first: Int, visible: Int, total: Int) {
                    // 不能在手指刚开始滑动、仍暂处底部时重新打开自动跟随。
                    updateLatestButton()
                }
            })
            list.setOnItemClickListener { _, _, index, _ -> adapter.items.getOrNull(index)?.let { item ->
                if (name == "关注") onAction("openRoom", item) else if (name == "设置") settingsAction(item["action"].toString())
            } }
            list.setOnItemLongClickListener { _, _, index, _ -> if (name == "聊天" && index > 0) {
                adapter.items.getOrNull(index)?.get("message")?.toString()?.let { text -> showMessageActions(text) }; true
            } else false }
            if (name == "关注") {
                followRefresh = NativePlayerRefresh(activity, list, style,
                    listWithEmpty(list, "暂无直播中的关注")) { onAction("reloadFollow", null) }
                pager.addView(followRefresh)
            } else if (name == "SC") {
                list.setPadding(0, dp(6), 0, dp(6))
                pager.addView(listWithEmpty(list, "暂无醒目留言"))
            } else pager.addView(list)
        }
        pager.select(names.indexOf(activeTab), false); paintTabs()
    }
    private fun paintTabs() {
        tabs.setBackgroundColor(style.surface); tabs.invalidate()
        for (i in tabNames.indices) {
            val cell = tabs.getChildAt(i) as FrameLayout; val label = cell.getChildAt(0) as TextView
            val count = (data["superChats"] as? List<*>)?.size ?: 0
            label.text = if (tabNames[i] == "SC" && count > 0) "SC($count)" else tabNames[i]
        }
        paintTabColors()
    }
    private fun paintTabColors() {
        val settling = !pager.isDragging && pager.isSettling &&
            tabMotionFrom != tabMotionTarget.toFloat() && tabMotionColors.size == tabs.childCount
        val progress = if (settling)
            ((tabPosition - tabMotionFrom) / (tabMotionTarget - tabMotionFrom)).coerceIn(0f, 1f) else 0f
        for (i in 0 until tabs.childCount) {
            val label = (tabs.getChildAt(i) as FrameLayout).getChildAt(0) as TextView
            val color = if (settling) {
                // 点击跨页只淡出原标签、淡入目标；中间标签不闪成选中状态。
                androidx.core.graphics.ColorUtils.blendARGB(tabMotionColors[i],
                    if (i == tabMotionTarget) style.primary else style.tabInactive, progress)
            } else {
                val selected = (1f - abs(tabPosition - i)).coerceIn(0f, 1f)
                androidx.core.graphics.ColorUtils.blendARGB(style.tabInactive, style.primary, selected)
            }
            label.setTextColor(color)
        }
    }
    private fun tabLabelBounds(index: Int): RectF {
        if (tabs.childCount == 0 || tabs.width <= 0) return RectF()
        val cell = tabs.getChildAt(index.coerceIn(0, tabs.childCount - 1)) as FrameLayout
        val label = cell.getChildAt(0) as TextView
        val labelWidth = label.paint.measureText(label.text.toString())
            .coerceAtMost((cell.width - dp(16)).coerceAtLeast(0).toFloat())
        val center = (cell.left + cell.right) / 2f
        return RectF(center - labelWidth / 2f, 0f, center + labelWidth / 2f, 0f)
    }
    private fun tabIndicatorBounds(position: Float): RectF {
        if (tabs.childCount == 0) return RectF()
        val from: RectF; val to: RectF; val progress: Float; val movingRight: Boolean
        if (!pager.isDragging && pager.isSettling && tabMotionFrom != tabMotionTarget.toFloat()) {
            from = tabMotionStart; to = tabLabelBounds(tabMotionTarget)
            progress = ((position - tabMotionFrom) / (tabMotionTarget - tabMotionFrom)).coerceIn(0f, 1f)
            movingRight = tabMotionTarget > tabMotionFrom
        } else {
            val current = position.coerceIn(0f, (tabs.childCount - 1).toFloat())
            val lower = kotlin.math.floor(current).toInt()
            from = tabLabelBounds(lower); to = tabLabelBounds((lower + 1).coerceAtMost(tabs.childCount - 1))
            progress = current - lower; movingRight = true
        }
        // 与首页 Material 3 label indicator 同源：前缘 sin，后缘 1-cos，先伸再收。
        val accelerate = (1 - cos(progress * Math.PI / 2)).toFloat()
        val decelerate = sin(progress * Math.PI / 2).toFloat()
        val leftProgress = if (movingRight) accelerate else decelerate
        val rightProgress = if (movingRight) decelerate else accelerate
        return RectF(from.left + (to.left - from.left) * leftProgress, 0f,
            from.right + (to.right - from.right) * rightProgress, 0f)
    }
    private fun listWithEmpty(list: ListView, message: String): FrameLayout {
        val content = FrameLayout(activity).apply { isClickable = true }
        content.addView(list, FrameLayout.LayoutParams(-1, -1))
        val empty = style.text(message, 14f, style.secondary).apply {
            gravity = Gravity.CENTER; setPadding(dp(16), dp(24), dp(16), dp(24))
        }
        content.addView(empty, FrameLayout.LayoutParams(-1, -1))
        list.emptyView = empty
        return content
    }
    private fun newList() = ListView(activity).apply { setSelector(android.graphics.drawable.ColorDrawable(Color.TRANSPARENT)); divider = null; isVerticalScrollBarEnabled = false; isHorizontalScrollBarEnabled = false; overScrollMode = OVER_SCROLL_NEVER; clipToPadding = false }
    private fun newRoomList() = newList().apply {
        // ListView 暂存离屏行时可能只做临时分离，不触发头像的窗口分离回调。
        setRecyclerListener { row ->
            NativeAvatar.clear((row as LinearLayout).getChildAt(0) as ImageView)
        }
    }
    private fun savePositions() { for ((name, list) in lists) if (list.adapter != null) positions[name] = Pair(list.firstVisiblePosition, list.getChildAt(0)?.top ?: 0) }
    private fun bindVisibleList() {
        for ((name, list) in lists) {
            if (fullscreen) {
                if (list.adapter != null) {
                    positions[name] = Pair(list.firstVisiblePosition, list.getChildAt(0)?.top ?: 0)
                    list.adapter = null
                }
                continue
            }
            // 初次停在聊天页时不加载关注头像。横向拖动由 onScrollPosition 提前绑定。
            if (name == "关注" && name != activeTab) continue
            if (name == activeTab || list.adapter == null) adapters[name]?.refresh()
            if (list.adapter == null) {
                list.adapter = adapters[name]
                positions[name]?.let { list.setSelectionFromTop(it.first, it.second) }
            }
        }
        updateLatestButton()
        if (!fullscreen && activeTab == "聊天" && autoScroll) scrollLatest()
    }
    private fun updateLatestButton() {
        latest.visibility = if (!fullscreen && activeTab == "聊天" && !autoScroll) VISIBLE else GONE
    }
    private fun appendChat(queue: ArrayDeque<Map<*, *>>, item: Map<*, *>) {
        if (queue.size == 200) queue.removeFirst()
        queue.addLast(item)
    }
    fun addMessages(items: List<*>) {
        if (disposed || fullscreen || items.isEmpty()) return
        // 列表仍绑定在其他标签页后面，未通知 ListView 时不能改变它看到的行数。
        val visible = autoScroll && activeTab == "聊天"
        val queue = if (visible) chat else unreadChat
        for (item in items) if (item is Map<*, *>) appendChat(queue, item)
        if (visible) {
            adapters["聊天"]?.refresh()
            scrollLatest()
        }
    }
    fun clearMessages() { chat.clear(); unreadChat.clear(); if (!fullscreen) adapters["聊天"]?.refresh() }
    private fun scrollLatest() {
        if (unreadChat.isNotEmpty()) {
            while (unreadChat.isNotEmpty()) appendChat(chat, unreadChat.removeFirst())
            adapters["聊天"]?.refresh()
        }
        latest.visibility = GONE
        lists["聊天"]?.post { if (!fullscreen && activeTab == "聊天" && autoScroll) lists["聊天"]?.setSelection((adapters["聊天"]?.count ?: 1) - 1) }
    }
    private fun maps(key: String) = (data[key] as? List<*>)?.filterIsInstance<Map<*, *>>() ?: emptyList()
    private fun loadLogo(view: ImageView, path: String) {
        if (view.tag == path) return
        view.tag = path
        val bitmap = logoBitmaps[path] ?: runCatching {
            activity.assets.open("flutter_assets/$path").use { BitmapFactory.decodeStream(it) }
        }.getOrNull()?.also { logoBitmaps[path] = it }
        view.setImageBitmap(bitmap)
    }
    // 整行保留长按区域，只有包裹文字的内层视图绘制气泡。
    private inner class ChatBubbleRow : FrameLayout(activity) {
        private val fill = NativeIcons.background(Color.TRANSPARENT).apply {
            val small = dp(4).toFloat()
            val large = dp(14).toFloat()
            cornerRadii = floatArrayOf(small, small, large, large, large, large, large, large)
        }
        val message = style.text("").apply {
            background = fill
            setPadding(dp(11), dp(6), dp(11), dp(6))
            setLineSpacing(dp(2).toFloat(), 1f)
        }
        init {
            addView(message, FrameLayout.LayoutParams(-2, -2, Gravity.START))
        }
        fun bind(gap: Int) {
            setPaddingRelative(dp(12), dp(gap), dp(28), dp(gap))
            fill.setColor(style.chatBubbleColor)
        }
    }
    private inner class RoomAdapter(val mode: String) : BaseAdapter() {
        var items: List<Map<*, *>> = emptyList()
        fun refresh() {
            items = when (mode) {
                "聊天" -> chatRows
                "SC" -> maps("superChats").asReversed()
                "关注" -> maps("follows"); "历史" -> maps("history")
                else -> (if (data["autoExitEnabled"] == true) listOf(mapOf("action" to "countdown")) else emptyList()) + listOf(
                    mapOf("text" to "聊天区", "action" to "heading"), mapOf("action" to "chatGroup"),
                    mapOf("text" to "更多设置", "action" to "heading"), mapOf("action" to "moreGroup"))
            }; notifyDataSetChanged()
        }
        override fun getCount() = items.size
        override fun getItem(position: Int) = items[position]
        override fun getItemId(position: Int) = position.toLong()
        override fun getViewTypeCount() = if (mode == "聊天") 3 else 1
        override fun getItemViewType(position: Int) = when {
            mode != "聊天" -> 0
            position == 0 -> 1
            data["chatBubble"] == true && items[position]["userName"] != "LiveSysMessage" -> 2
            else -> 0
        }
        override fun getView(position: Int, recycled: View?, parent: ViewGroup): View {
            val item = items[position]
            if (mode == "关注" || mode == "历史") return roomRow(item, recycled)
            if (mode == "设置") return settingsItem(item)
            val size = (data["chatSize"] as? Number)?.toFloat() ?: 14f
            if (mode == "聊天" && position == 0) {
                return LinearLayout(activity).apply {
                    orientation = LinearLayout.VERTICAL; setPadding(dp(12), dp(12), dp(12), 0)
                    addView(style.text(data["title"]?.toString() ?: "直播间", size + 2).apply { setTypeface(null, Typeface.BOLD) })
                    val info = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL; setPadding(0, dp(4), 0, dp(8)) }
                    info.addView(ImageView(activity).apply { loadLogo(this, data["siteLogo"]?.toString() ?: "") }, LinearLayout.LayoutParams(dp(14), dp(14)).apply { rightMargin = dp(4) })
                    info.addView(style.text("${data["userName"] ?: ""} · ${data["siteName"] ?: ""}", size - 2, Color.GRAY))
                    addView(info); addView(style.line().apply { (layoutParams as LinearLayout.LayoutParams).bottomMargin = dp(8) })
                }
            }
            val gap = (data["chatGap"] as? Number)?.toInt() ?: 4
            if (mode == "SC") {
                return (recycled as? NativeSuperChatRow ?: NativeSuperChatRow(activity)).apply {
                    bind(item, style, size, gap)
                }
            }
            val oldText = if (recycled is ChatBubbleRow) recycled.message else recycled as? TextView
            val bound = oldText?.tag as? ChatBinding
            if (recycled != null && bound != null && bound.item === item &&
                bound.revision == chatStyleRevision) return recycled
            val bubble = if (getItemViewType(position) == 2) {
                (recycled as? ChatBubbleRow ?: ChatBubbleRow()).apply { bind(gap) }
            } else null
            val text = bubble?.message ?: (recycled as? TextView ?: style.text(""))
            text.setTextColor(style.foreground)
            text.textSize = size
            if (bound == null) text.tag = ChatBinding(item, chatStyleRevision)
            else { bound.item = item; bound.revision = chatStyleRevision }
            if (bubble == null) text.setPadding(dp(12), dp(gap), dp(12), dp(gap))
            val name = item["userName"]?.toString() ?: ""; val prefix = if (name.isEmpty() || name == "LiveSysMessage") "" else "$name："
            val content = item["message"]?.toString() ?: ""
            val siteId = item["siteId"]?.toString() ?: data["siteId"]?.toString().orEmpty()
            val rendered = if (name == "LiveSysMessage") content else
                PlatformEmotes.chatText(text, siteId, content, text.textSize * 1.4f)
            text.text = if (prefix.isEmpty()) rendered else SpannableStringBuilder(prefix).apply {
                append(rendered)
                val color = if (bubble == null) Color.GRAY else style.chatNicknameColor
                setSpan(ForegroundColorSpan(color), 0, prefix.length, 0)
            }
            if (name == "LiveSysMessage") text.setTextColor(Color.GRAY)
            return bubble ?: text
        }
    }
    private fun roomRow(item: Map<*, *>, recycled: View?): View {
        val row = (recycled as? LinearLayout)?.takeIf { it.tag == "room" } ?: LinearLayout(activity).apply {
            tag = "room"; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(16), dp(12), dp(12), dp(12))
            addView(ImageView(activity).apply { scaleType = ImageView.ScaleType.CENTER_CROP; background = NativeIcons.background(style.divider, dp(24).toFloat()); clipToOutline = true }, LinearLayout.LayoutParams(dp(48), dp(48)))
            val labels = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(16), 0, 0, 0) }
            val heading = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL }
            heading.addView(style.text("", 16f), LinearLayout.LayoutParams(-2, -2)); heading.addView(style.text("", 12f))
            labels.addView(heading)
            val info = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL; setPadding(0, dp(4), 0, 0) }
            info.addView(ImageView(activity), LinearLayout.LayoutParams(dp(20), dp(20)).apply { rightMargin = dp(4) })
            info.addView(style.text("", 12f, Color.GRAY)); info.addView(style.text("", 12f, Color.GRAY), LinearLayout.LayoutParams(0, -2, 1f).apply { leftMargin = dp(8) })
            labels.addView(info); addView(labels, LinearLayout.LayoutParams(0, -2, 1f))
            addView(ImageView(activity), LinearLayout.LayoutParams(dp(24), dp(24)))
        }
        NativeAvatar.load(row.getChildAt(0) as ImageView, item["avatar"]?.toString() ?: "")
        val playing = item["roomId"] == data["roomId"] && item["siteId"] == data["siteId"]
        val labels = row.getChildAt(1) as LinearLayout; val heading = labels.getChildAt(0) as LinearLayout
        (heading.getChildAt(0) as TextView).apply { text = item["userName"]?.toString() ?: ""; setTextColor(style.foreground); maxLines = 1; maxWidth = dp(if (fullscreen) 200 else 160); ellipsize = TextUtils.TruncateAt.END }
        (heading.getChildAt(1) as TextView).apply {
            visibility = if (item["status"] != null && (!fullscreen || item.containsKey("liveStartTime").not())) VISIBLE else GONE
            text = SpannableStringBuilder("  ● ${item["status"]}").apply { setSpan(ForegroundColorSpan(if (item["status"] == "直播中") 0xFF4CAF50.toInt() else Color.GRAY), 2, 3, 0) }; setTextColor(style.foreground)
        }
        val info = labels.getChildAt(1) as LinearLayout
        loadLogo(info.getChildAt(0) as ImageView, item["siteLogo"]?.toString() ?: "")
        (info.getChildAt(1) as TextView).apply { text = item["siteName"]?.toString() ?: ""; setTextColor(Color.GRAY) }
        val start = item["liveStartTime"]?.toString()?.toLongOrNull() ?: 0L
        val elapsed = if (start > 0) ((System.currentTimeMillis() / 1000 - start) / 60).coerceAtLeast(0) else -1L
        (info.getChildAt(2) as TextView).apply {
            text = if (playing) "正在观看" else if (elapsed < 0) "" else if (elapsed == 0L) "开播不足1分钟" else "开播了${if (elapsed >= 60) "${elapsed / 60}小时" else ""}${if (elapsed % 60 > 0) "${elapsed % 60}分钟" else ""}"
            setTextColor(if (playing) style.primary else Color.GRAY); setTypeface(null, if (playing) Typeface.BOLD else Typeface.NORMAL)
        }
        (row.getChildAt(2) as ImageView).apply { visibility = if (playing) VISIBLE else GONE; setImageDrawable(NativeIcons.drawable("play", style.foreground)) }
        return row
    }
    private fun settingsItem(item: Map<*, *>): View {
        val action = item["action"]?.toString() ?: ""
        if (action == "heading") return style.text(item["text"].toString(), 14f).apply { setPadding(dp(24), dp(16), dp(12), dp(12)); setTypeface(null, Typeface.BOLD) }
        if (action == "countdown") {
            return style.text(autoExitCountdownText(), 16f).apply { tag = "autoExitCountdown"; setPadding(dp(24), dp(8), dp(12), dp(8)); val icon = NativeIcons.drawable("timer", style.foreground); icon.setBounds(0, 0, dp(24), dp(24)); setCompoundDrawables(icon, null, null, null); compoundDrawablePadding = dp(12) }
        }
        val entries = if (action == "chatGroup") listOf("文字大小" to "chatSize", "上下间隔" to "chatGap", "气泡样式" to "chatBubble", "播放器中显示SC" to "showSC")
            else listOf("关键词屏蔽" to "shieldSettings", "弹幕设置" to "danmakuSettings", "定时关闭" to "autoExitSettings", "画面尺寸" to "playerSettings")
        val wrapper = FrameLayout(activity).apply { setPadding(dp(12), 0, dp(12), 0) }
        val card = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL; clipToOutline = true; background = NativeIcons.background(if (style.dark) 0x329E9E9E else 0xB3FFFFFF.toInt(), dp(8).toFloat()).apply { setStroke(dp(1), style.divider) } }
        for ((index, entry) in entries.withIndex()) {
            val row = settingRow(mapOf("text" to entry.first, "action" to entry.second)); style.click(row) { settingsAction(entry.second) }; card.addView(row)
            if (index < entries.lastIndex) card.addView(style.line(), LinearLayout.LayoutParams(-1, dp(1)).apply { leftMargin = dp(16); rightMargin = dp(16) })
        }
        wrapper.addView(card); return wrapper
    }
    private fun settingRow(item: Map<*, *>): View {
        val name = item["action"]?.toString() ?: ""
        if (name == "heading") return style.text(item["text"].toString(), 14f).apply { setPadding(dp(24), dp(20), dp(12), dp(12)); setTypeface(null, Typeface.BOLD) }
        val row = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL; setPadding(dp(16), 0, dp(12), 0); minimumHeight = dp(56) }
        row.addView(style.text(item["text"].toString(), 16f), LinearLayout.LayoutParams(0, -2, 1f))
        if (name == "chatBubble" || name == "showSC") {
            val toggle = NativePlayerSwitch(activity, style).apply { isChecked = data[if (name == "showSC") "superChatEnabled" else "chatBubble"] == true; contentDescription = item["text"].toString() }
            toggle.setOnCheckedChangeListener { _, checked -> onAction(if (name == "showSC") "showSC" else "chatBubble", checked) }; row.addView(toggle)
        } else if (name == "chatSize" || name == "chatGap") {
            val value = (data[name] as? Number)?.toInt() ?: if (name == "chatSize") 14 else 4
            val number = LinearLayout(activity).apply { gravity = Gravity.CENTER; background = NativeIcons.background(0x199E9E9E, dp(24).toFloat()) }
            number.addView(action("", "−") { onAction(name, (value - 1).coerceAtLeast(if (name == "chatSize") 8 else 0)) }, LinearLayout.LayoutParams(dp(40), dp(44)))
            number.addView(style.text(value.toString(), 14f, Color.GRAY).apply { gravity = Gravity.CENTER }, LinearLayout.LayoutParams(dp(32), dp(44)))
            number.addView(action("", "+") { onAction(name, (value + 1).coerceAtMost(if (name == "chatSize") 36 else 12)) }, LinearLayout.LayoutParams(dp(40), dp(36)))
            row.addView(number, LinearLayout.LayoutParams(-2, dp(36)))
        } else row.addView(ImageView(activity).apply { setImageDrawable(NativeIcons.drawable("chevron", Color.GRAY)) }, LinearLayout.LayoutParams(dp(24), dp(24)))
        return row
    }
    private fun settingsAction(name: String) { when (name) { "heading", "chatGroup", "moreGroup", "countdown", "chatSize", "chatGap", "chatBubble", "showSC" -> Unit; "playerSettings", "danmakuSettings" -> showPanel(name); else -> onAction(name, null) } }
    private fun enableDoubleTapToTop(view: View, onDoubleTap: () -> Unit) {
        val configuration = ViewConfiguration.get(activity)
        val touchSlop = configuration.scaledTouchSlop.toFloat()
        val doubleTapSlop = configuration.scaledDoubleTapSlop.toFloat()
        val doubleTapTimeout = ViewConfiguration.getDoubleTapTimeout().toLong()
        val longPressTimeout = ViewConfiguration.getLongPressTimeout().toLong()
        var tapStarted = false
        var downX = 0f; var downY = 0f
        var lastTapUp = -1L
        var lastTapX = 0f; var lastTapY = 0f
        view.setOnTouchListener { _, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    tapStarted = event.pointerCount == 1
                    downX = event.rawX; downY = event.rawY
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = event.rawX - downX; val dy = event.rawY - downY
                    if (dx * dx + dy * dy > touchSlop * touchSlop) {
                        tapStarted = false; lastTapUp = -1L
                    }
                }
                MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_CANCEL -> {
                    tapStarted = false; lastTapUp = -1L
                }
                MotionEvent.ACTION_UP -> {
                    val dx = downX - lastTapX; val dy = downY - lastTapY
                    val tapDx = event.rawX - downX; val tapDy = event.rawY - downY
                    val isTap = tapStarted && event.eventTime - event.downTime < longPressTimeout &&
                        tapDx * tapDx + tapDy * tapDy <= touchSlop * touchSlop
                    val isDoubleTap = isTap && lastTapUp >= 0L &&
                        event.downTime - lastTapUp in 0L..doubleTapTimeout &&
                        dx * dx + dy * dy <= doubleTapSlop * doubleTapSlop
                    if (isDoubleTap) onDoubleTap()
                    lastTapUp = if (isTap && !isDoubleTap) event.eventTime else -1L
                    lastTapX = downX; lastTapY = downY
                    tapStarted = false
                }
            }
            // 只旁听触摸，单击切换、长按及原有滑动事件继续交给 View。
            false
        }
    }
    private fun scrollListToTop(list: ListView) {
        if (list.count == 0) return
        list.smoothScrollBy(0, 0)
        list.setSelectionFromTop(0, 0)
    }
    private fun beginSheet(title: String, side: Boolean = fullscreen && width > height, leftSide: Boolean = false, panelWidth: Int = 320,
        heightPx: Int = ((height - safeTop) * .56).toInt(), header: Boolean = true): NativePlayerSheet {
        clearSheet()
        lateinit var popup: NativePlayerSheet
        popup = NativePlayerSheet(activity, style, side, leftSide, panelWidth, heightPx) { if (sheet === popup) clearSheet() }
        sheet = popup; popup.panel.setPadding(if (side && leftSide) safeLeft else 0, if (side) safeTop else 0, if (side && !leftSide) safeRight else 0, safeBottom)
        if (header) {
            val label = popup.header(title)
            label.isClickable = true
            enableDoubleTapToTop(label) {
                if (sheet === popup) {
                    for (i in 0 until popup.panel.childCount) {
                        when (val content = popup.panel.getChildAt(i)) {
                            is ListView -> scrollListToTop(content)
                            is ScrollView -> content.smoothScrollTo(0, 0)
                        }
                    }
                }
            }
        }
        addView(popup, LayoutParams(-1, -1)); requestLayout(); popup.enter(); return popup
    }
    private fun cancelCastOperations() {
        val discovery = cancelCastDiscovery; cancelCastDiscovery = null
        val request = cancelCastRequest; cancelCastRequest = null
        discovery?.invoke(); request?.invoke()
    }
    private fun clearSheet() {
        cancelCastOperations()
        durationDialog?.dismiss(); durationDialog = null
        sheetRefresh = null; sheetSelectionRefresh = null; sheetItemsRefresh = null; roomPager?.dispose(); roomPager = null; sheet?.dispose(); sheet = null
        val result = sheetResult; sheetResult = null; result?.success(null)
    }
    fun dismissOverlay(): Boolean {
        // 到期提示与旧版 PopScope 一样，返回键不能跳过自动关闭。
        if (autoExitDialog?.isShowing == true) return true
        durationDialog?.let { it.dismiss(); return true }
        val popup = sheet ?: return false
        popup.dismiss(); return true
    }
    private fun answer(value: Any?) { val result = sheetResult; sheetResult = null; result?.success(value); sheet?.dismiss() }
    fun showDialog(kind: String, values: Map<*, *>, result: MethodChannel.Result) {
        when (kind) {
            "playbackInfo" -> { showPlaybackInfo(); result.success(null) }
            "directLinkQuality" -> {
                val labels = (values["items"] as? List<*>)?.filterIsInstance<String>().orEmpty()
                val popup = beginSheet("获取斗鱼播放直链", side = false,
                    heightPx = (dp(56 + 48 * labels.size.coerceIn(1, 5)) + safeBottom).coerceAtMost((height * .85).toInt()))
                popup.tag = kind
                sheetResult = result
                val options = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
                labels.forEachIndexed { index, label ->
                    options.addView(action("copy", label) { answer(index) }, LinearLayout.LayoutParams(-1, dp(48)))
                }
                popup.panel.addView(ScrollView(activity).apply { addView(options) }, LinearLayout.LayoutParams(-1, 0, 1f))
            }
            "dismissDirectLinkQuality" -> {
                if (sheet?.tag == "directLinkQuality") clearSheet()
                result.success(null)
            }
            "rooms" -> { showRooms(values["side"]?.toString()); result.success(null) }
            "autoExit" -> showAutoExitPrompt(result)
            "autoExitSettings" -> showAutoExitSettings(values, result)
            "shield" -> {
                val popup = beginSheet("关键词屏蔽", side = false, heightPx = dp(340) + safeBottom)
                popup.enableKeyboardAvoidance()
                sheetResult = result
                val input = NativePlayerInput(activity, style).apply {
                    setText((values["keywords"] as? List<*>)?.joinToString("\n") ?: "")
                    hint = "每行一个关键词，正则使用 /表达式/"
                    inputType = android.text.InputType.TYPE_CLASS_TEXT or android.text.InputType.TYPE_TEXT_FLAG_MULTI_LINE
                    imeOptions = android.view.inputmethod.EditorInfo.IME_FLAG_NO_EXTRACT_UI or
                        android.view.inputmethod.EditorInfo.IME_FLAG_NO_FULLSCREEN
                    textSize = 14f; gravity = Gravity.TOP
                }
                popup.panel.addView(input, LinearLayout.LayoutParams(-1, 0, 1f).apply { setMargins(dp(16), dp(12), dp(16), dp(8)) })
                popup.panel.addView(action("", "保存") {
                    answer(input.text.toString().lines().map { it.trim() }.filter { it.isNotEmpty() })
                }, LinearLayout.LayoutParams(-1, dp(48)))
            }
            else -> { showPanel(kind); result.success(null) }
        }
    }
    private fun showAutoExitSettings(values: Map<*, *>, result: MethodChannel.Result) {
        // 旧 Utils.showBottomSheet 是约半屏的底部面板，不是 180dp 的紧凑弹层。
        val popup = beginSheet("定时关闭", side = false)
        sheetResult = result
        (popup.panel.getChildAt(0) as? ViewGroup)?.let { header ->
            header.setPadding(dp(12), 0, dp(4), 0)
            (header.getChildAt(0) as? TextView)?.setTypeface(null, Typeface.NORMAL)
        }
        var enabled = values["enabled"] == true
        var minutes = (values["minutes"] as? Number)?.toInt()?.coerceIn(1, 1439) ?: 60
        val row = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL; setPadding(dp(16), 0, dp(16), 0) }
        row.addView(style.text("启用定时关闭", 16f), LinearLayout.LayoutParams(0, -2, 1f))
        val toggle = NativePlayerSwitch(activity, style).apply { isChecked = enabled; contentDescription = "启用定时关闭" }
        row.addView(toggle)
        popup.panel.addView(row, LinearLayout.LayoutParams(-1, dp(56)))
        val timeRow = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL; setPadding(dp(16), 0, dp(16), 0) }
        val time = style.text("", 16f)
        timeRow.addView(time, LinearLayout.LayoutParams(0, -2, 1f))
        timeRow.addView(ImageView(activity).apply { setImageDrawable(NativeIcons.drawable("chevron", style.foreground)) },
            LinearLayout.LayoutParams(dp(24), dp(24)))
        fun refreshTime() {
            time.text = "自动关闭时间：${minutes / 60}小时${minutes % 60}分钟"
            timeRow.isEnabled = enabled; timeRow.alpha = if (enabled) 1f else .38f
        }
        fun changed(durationSelected: Boolean = false) {
            refreshTime()
            onAction("autoExitChanged", mapOf("enabled" to enabled, "minutes" to minutes,
                "durationSelected" to durationSelected))
        }
        toggle.setOnCheckedChangeListener { _, checked -> enabled = checked; changed() }
        style.click(row) { toggle.isChecked = !toggle.isChecked }
        style.click(timeRow) {
            if (enabled) showDurationInput(minutes) { minutes = it; changed(true) }
        }
        popup.panel.addView(timeRow, LinearLayout.LayoutParams(-1, dp(56)))
        refreshTime()
    }
    private fun showDurationInput(minutes: Int, selected: (Int) -> Unit) {
        durationDialog?.dismiss()
        val popup = NativePlayerDurationDialog(activity, style, minutes, selected)
        durationDialog = popup
        popup.setOnDismissListener { if (durationDialog === popup) durationDialog = null }
        popup.show()
    }
    private fun clearAutoExitPrompt() {
        val popup = autoExitDialog; autoExitDialog = null
        val result = autoExitResult; autoExitResult = null
        popup?.dismiss(); result?.success(null)
    }
    private fun showAutoExitPrompt(result: MethodChannel.Result) {
        clearSheet(); clearAutoExitPrompt()
        lateinit var popup: NativeAutoExitDialog
        popup = NativeAutoExitDialog(activity, style) { action ->
            if (autoExitDialog === popup) {
                autoExitDialog = null
                val response = autoExitResult; autoExitResult = null
                response?.success(action)
            }
        }
        autoExitDialog = popup; autoExitResult = result
        popup.setOnDismissListener {
            if (autoExitDialog === popup) clearAutoExitPrompt()
        }
        popup.show()
    }
    private var sheetSelectionRefresh: (() -> Unit)? = null
    private var sheetItemsRefresh: (() -> Unit)? = null
    private fun lineLabels(): List<String> {
        val count = ((data["lineCount"] as? Number)?.toInt() ?: 0).coerceIn(0, 100)
        val labels = data["lineLabels"] as? List<*>
        return List(count) { index ->
            (labels?.getOrNull(index) as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: "线路 ${index + 1}"
        }
    }
    private fun choose(title: String, items: List<String>, selected: Int, selectionKey: String? = null,
        itemsProvider: (() -> List<String>)? = null, clicked: (Int) -> Unit) {
        fun panelHeight(count: Int) = (dp(56 + count.coerceIn(1, 4) * 48) + safeBottom).coerceAtMost((height * .85).toInt())
        val popup = beginSheet(title, side = false, heightPx = panelHeight(items.size))
        val box = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        var shownItems = items
        var shownSelection = selected
        fun renderItems() {
            box.removeAllViews()
            if (shownItems.isEmpty()) box.addView(style.text("暂无$title，请刷新直播间").apply { setPadding(dp(16), dp(16), dp(16), dp(16)) })
            for ((index, label) in shownItems.withIndex()) {
                val row = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL; setPadding(dp(32), 0, dp(24), 0); isSelected = index == shownSelection }
                row.addView(ImageView(activity).apply { setImageDrawable(NativeIcons.drawable(if (index == shownSelection) "radioChecked" else "radioUnchecked", if (index == shownSelection) style.primary else style.foreground)) }, LinearLayout.LayoutParams(dp(24), dp(24)).apply { rightMargin = dp(24) })
                row.addView(style.text(label, 16f), LinearLayout.LayoutParams(0, -2, 1f))
                row.accessibilityDelegate = object : View.AccessibilityDelegate() {
                    override fun onInitializeAccessibilityNodeInfo(host: View, info: android.view.accessibility.AccessibilityNodeInfo) { super.onInitializeAccessibilityNodeInfo(host, info); info.className = "android.widget.RadioButton"; info.isCheckable = true; info.isChecked = host.isSelected; info.text = label }
                }
                style.click(row) { clicked(index); popup.dismiss() }; box.addView(row, LinearLayout.LayoutParams(-1, dp(48)))
            }
        }
        renderItems()
        if (itemsProvider != null) {
            sheetItemsRefresh = {
                val currentItems = itemsProvider()
                if (sheet === popup && currentItems != shownItems) {
                    shownItems = currentItems
                    shownSelection = if (selectionKey != null) (data[selectionKey] as? Number)?.toInt() ?: -1 else selected
                    // 线路异步到达时局部刷新，不重新打开面板或改变点击后的选中规则。
                    renderItems()
                    popup.panel.layoutParams = popup.panel.layoutParams.apply { height = panelHeight(shownItems.size) }
                }
            }
        }
        if (selectionKey != null) {
            sheetSelectionRefresh = {
                val current = (data[selectionKey] as? Number)?.toInt() ?: -1
                if (current != shownSelection) {
                    shownSelection = current
                    for (index in shownItems.indices) {
                        val row = box.getChildAt(index) as LinearLayout
                        row.isSelected = index == current
                        (row.getChildAt(0) as ImageView).setImageDrawable(NativeIcons.drawable(
                            if (row.isSelected) "radioChecked" else "radioUnchecked",
                            if (row.isSelected) style.primary else style.foreground))
                    }
                }
            }
        }
        popup.panel.addView(ScrollView(activity).apply { isVerticalScrollBarEnabled = false; addView(box) }, LinearLayout.LayoutParams(-1, 0, 1f))
    }
    fun showPanel(kind: String) { when (kind) {
        "rooms" -> showRooms(); "more" -> showMore(); "cast" -> showCast()
        "quality" -> choose("切换清晰度", (data["qualities"] as? List<*>)?.map { it.toString() } ?: emptyList(), (data["qualityIndex"] as? Number)?.toInt() ?: -1, selectionKey = "qualityIndex") { onAction("quality", it) }
        "line" -> choose("切换线路", lineLabels(), (data["lineIndex"] as? Number)?.toInt() ?: -1, selectionKey = "lineIndex", itemsProvider = ::lineLabels) { onAction("line", it) }
        "metrics" -> video.showMetrics()
        "settings", "playerSettings" -> choose("画面尺寸", listOf("适应", "拉伸", "铺满", "16:9", "4:3"), (data["scaleMode"] as? Number)?.toInt() ?: 0) { onAction("scale", it) }
        "danmakuSettings" -> showDanmakuSettings()
    } }

    private fun showPlaybackInfo() {
        val popup = beginSheet("播放信息", heightPx = ((height - safeTop) * .72).toInt())
        val copy = action("copy", "获取播放直链") { onAction("copyStream", null) }
        val info = NativePlaybackInfo(style, player, copy)
        popup.onDismissStarted = { info.dispose() }
        popup.panel.addView(ScrollView(activity).apply {
            isVerticalScrollBarEnabled = false
            addView(info)
        }, LinearLayout.LayoutParams(-1, 0, 1f))
    }

    private class DanmakuSettings(
        val content: ScrollView,
        val buildNext: () -> Boolean,
        val bind: () -> Unit,
    )
    private var danmakuSettings: DanmakuSettings? = null
    // 进房动画结束后，每次主线程空闲只准备一行，避免集中创建所有滑块。
    private val prepareSettingsRow = MessageQueue.IdleHandler {
        if (disposed || !isShown || windowVisibility != VISIBLE) false
        else settingsPanel().buildNext()
    }
    private val startSettingsWarmup = Runnable {
        Looper.myQueue().addIdleHandler(prepareSettingsRow)
    }

    private fun settingsPanel(): DanmakuSettings =
        danmakuSettings ?: createDanmakuSettings().also { danmakuSettings = it }

    private fun stopSettingsWarmup() {
        removeCallbacks(startSettingsWarmup)
        Looper.myQueue().removeIdleHandler(prepareSettingsRow)
    }

    private fun scheduleSettingsWarmup() {
        if (disposed || !isAttachedToWindow) return
        stopSettingsWarmup()
        postDelayed(startSettingsWarmup, 600L)
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        scheduleSettingsWarmup()
    }

    override fun onDetachedFromWindow() {
        stopSettingsWarmup()
        super.onDetachedFromWindow()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        danmakuSettings = null
        scheduleSettingsWarmup()
    }

    private fun showDanmakuSettings() {
        stopSettingsWarmup()
        val settings = settingsPanel()
        // 提前打开时同步补齐余下的行，再开始弹窗入场动画。
        while (settings.buildNext()) { }
        val popup = beginSheet("弹幕设置")
        val content = settings.content
        (content.parent as? ViewGroup)?.removeView(content)
        settings.bind()
        content.scrollTo(0, 0)
        popup.panel.addView(content, LinearLayout.LayoutParams(-1, 0, 1f))
    }

    private fun createDanmakuSettings(): DanmakuSettings {
        val binders = mutableListOf<() -> Unit>()
        var binding = false
        val box = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        val dedupToggle = NativePlayerSwitch(activity, style).apply {
            isChecked = data["dedupEnabled"] == true
            contentDescription = "合并重复弹幕"
        }
        val dedupRow = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(16), 0, dp(16), 0)
            addView(style.text("合并重复弹幕", 16f), LinearLayout.LayoutParams(0, -2, 1f))
            addView(dedupToggle)
        }
        style.click(dedupRow) { dedupToggle.toggle() }
        box.addView(dedupRow, LinearLayout.LayoutParams(-1, dp(48)))

        val dedupTime = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            visibility = if (dedupToggle.isChecked) VISIBLE else GONE
        }
        box.addView(dedupTime)
        dedupToggle.setOnCheckedChangeListener { _, checked ->
            dedupTime.visibility = if (checked) VISIBLE else GONE
            if (!binding) onAction("dedupEnabled", checked)
        }
        val entries = listOf(
            Triple("合并时间", "dedupWindowSeconds", 1..10),
            Triple("字号", "fontSize", 12..32), Triple("字重", "fontWeight", 1..9),
            Triple("描边粗细", "strokeWidth", 0..50), Triple("不透明度", "opacity", 2..20),
            Triple("显示区域", "area", 2..20), Triple("滚动时长", "duration", 5..15),
            Triple("顶部边距", "topMargin", 0..72), Triple("底部边距", "bottomMargin", 0..72),
        )
        val remaining = entries.iterator()
        fun buildNext(): Boolean {
            if (!remaining.hasNext()) return false
            val (label, key, range) = remaining.next()
            val target = if (key == "dedupWindowSeconds") dedupTime else box
            val percent = key == "opacity" || key == "area"
            val scale = when (key) { "strokeWidth" -> 10.0; "opacity", "area" -> 20.0; else -> 1.0 }
            val fallback = when (key) {
                "dedupWindowSeconds" -> 3.0
                "strokeWidth" -> 1.5
                else -> range.first / scale
            }
            fun displayValue(step: Int) = when {
                key == "dedupWindowSeconds" -> "$step 秒"
                key == "strokeWidth" -> "${step / 10}.${step % 10} dp"
                percent -> "${step * 5}%"
                else -> step.toString()
            }
            val header = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL; setPadding(dp(16), dp(12), dp(16), 0) }
            header.addView(style.text(label, 16f), LinearLayout.LayoutParams(0, -2, 1f))
            // 数值变化只更新文字，避免滑动时整张面板反复测量。
            val heading = style.text("", 16f).apply {
                gravity = Gravity.END or Gravity.CENTER_VERTICAL
                maxLines = 1
            }
            val valueWidth = heading.paint.measureText(displayValue(range.last)).roundToInt() + dp(8)
            header.addView(heading, LinearLayout.LayoutParams(valueWidth, heading.lineHeight))
            target.addView(header)
            val slider = NativePlayerSlider(activity, style).apply {
                contentDescription = label
                max = range.last - range.first
            }
            binders.add {
                val value = (data[key] as? Number)?.toDouble() ?: fallback
                val step = (value * scale - range.first).roundToInt().coerceIn(0, slider.max)
                if (slider.progress != step || heading.text.isEmpty()) {
                    slider.progress = step
                    heading.text = displayValue(step + range.first)
                }
            }
            slider.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(s: SeekBar, p: Int, user: Boolean) {
                    if (!binding) heading.text = displayValue(p + range.first)
                }
                override fun onStartTrackingTouch(s: SeekBar) = Unit
                override fun onStopTrackingTouch(s: SeekBar) { onAction(key, if (scale != 1.0) (s.progress + range.first) / scale else s.progress + range.first) }
            }); target.addView(slider, LinearLayout.LayoutParams(-1, dp(40)))
            if (remaining.hasNext()) return true
            box.addView(action("settings", "关键词屏蔽") { onAction("shieldSettings", null) }, LinearLayout.LayoutParams(-1, dp(48)))
            return false
        }
        val content = ScrollView(activity).apply { isVerticalScrollBarEnabled = false; addView(box) }
        return DanmakuSettings(content, ::buildNext) {
            binding = true
            dedupToggle.isChecked = data["dedupEnabled"] == true
            for (bind in binders) bind()
            binding = false
        }
    }
    private fun showCast() {
        val manager = NativePlayerManager.instance
        val controller = manager.casting() ?: return
        val popup = beginSheet("投屏", side = false, heightPx = ViewGroup.LayoutParams.WRAP_CONTENT)
        popup.tag = "cast"
        var panelActive = true
        fun isPanelActive() = panelActive && !disposed && sheet === popup
        popup.onDismissStarted = { panelActive = false; cancelCastOperations() }
        val box = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        box.addView(style.text("手机与电视连接同一局域网，并开启电视的 DLNA 投屏功能。", 13f, style.secondary).apply {
            setPadding(dp(16), dp(12), dp(16), dp(12))
        })
        var originalStream = true
        var originalToggle: NativePlayerSwitch? = null
        if (data["roomKey"]?.toString()?.startsWith("douyu_") == true) {
            val toggle = NativePlayerSwitch(activity, style).apply { isChecked = true }
            originalToggle = toggle
            val description = style.text("需要有效授权，接收设备需支持 FLV。", 12f, style.secondary)
            val labels = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(0, 0, dp(12), 0)
                addView(style.text("斗鱼最高画质", 14f).apply { setTypeface(null, Typeface.BOLD) })
                addView(description, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
            }
            val row = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL; setPadding(dp(16), dp(4), dp(16), dp(12)) }
            row.addView(labels, LinearLayout.LayoutParams(0, -2, 1f))
            row.addView(toggle)
            style.click(row) { if (isPanelActive() && toggle.isEnabled) toggle.toggle() }
            toggle.setOnCheckedChangeListener { _, checked ->
                originalStream = checked
                description.text = if (checked) "需要有效授权，接收设备需支持 FLV。" else "使用 HLS 兼容画质，清晰度由斗鱼提供。"
            }
            box.addView(row)
        }
        box.addView(style.line())
        val heading = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL; setPadding(dp(16), 0, dp(4), 0) }
        heading.addView(style.text("选择设备", 15f).apply { setTypeface(null, Typeface.BOLD) }, LinearLayout.LayoutParams(0, -2, 1f))
        box.addView(heading)
        val status = style.text("正在搜索电视…", 14f, style.primary).apply {
            setPadding(dp(16), dp(8), dp(16), dp(12))
        }
        box.addView(status)
        fun updateStatus(message: String, failed: Boolean = false) {
            status.text = message
            status.setTextColor(if (failed) style.error else style.primary)
        }
        val devices = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        box.addView(devices)
        box.addView(style.line())
        val notes = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(16), dp(12), dp(16), dp(16)) }
        notes.addView(style.text("出画后可锁屏或关闭 App", 14f).apply { setTypeface(null, Typeface.BOLD) })
        notes.addView(style.text("电视直接播放直播，停止播放请在电视端操作。", 13f, style.secondary),
            LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(6) })
        notes.addView(style.text("接收设备需支持直播格式，地址失效后请重新投屏。", 12f, style.secondary),
            LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(6) })
        box.addView(notes)
        val scroll = object : ScrollView(activity) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                val contentLimit = (((this@NativeLiveRoomPage.measuredHeight - safeTop) * .85).toInt() - dp(49) - safeBottom).coerceAtLeast(0)
                val available = if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.UNSPECIFIED) contentLimit
                    else minOf(contentLimit, MeasureSpec.getSize(heightMeasureSpec))
                super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(available, MeasureSpec.AT_MOST))
            }
        }.apply { isFillViewport = false; addView(box) }
        popup.panel.addView(scroll, LinearLayout.LayoutParams(-1, -2))
        var busy = false
        val deviceButtons = ArrayList<View>()
        lateinit var scan: () -> Unit
        val refresh = action("refresh", "重新搜索") { if (!busy) scan() }
        heading.addView(refresh, LinearLayout.LayoutParams(-2, dp(48)))
        fun updateButtons() {
            refresh.isEnabled = !busy
            refresh.alpha = if (busy) .5f else 1f
            originalToggle?.isEnabled = !busy
            originalToggle?.alpha = if (busy) .5f else 1f
            deviceButtons.forEach { it.isEnabled = !busy; it.alpha = if (busy) .5f else 1f }
        }
        scan = scan@{
            if (!isPanelActive()) return@scan
            cancelCastDiscovery?.invoke(); cancelCastDiscovery = null
            devices.removeAllViews(); deviceButtons.clear()
            updateStatus("正在搜索电视…")
            var count = 0
            try {
                cancelCastDiscovery = controller.discover({ device ->
                    if (isPanelActive()) {
                        count++
                        val button = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL; setPadding(dp(16), dp(10), dp(16), dp(10)) }
                        button.addView(ImageView(activity).apply { setImageDrawable(NativeIcons.drawable("cast", style.primary)) },
                            LinearLayout.LayoutParams(dp(24), dp(24)).apply { rightMargin = dp(12) })
                        val labels = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
                        labels.addView(style.text(device.name, 15f).apply {
                            setTypeface(null, Typeface.BOLD); maxLines = 1; ellipsize = TextUtils.TruncateAt.END
                        }, LinearLayout.LayoutParams(-1, -2))
                        labels.addView(style.text(device.address.hostAddress.orEmpty(), 12f, style.secondary),
                            LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
                        button.addView(labels, LinearLayout.LayoutParams(0, -2, 1f))
                        style.click(button) {
                            if (!isPanelActive()) return@click
                            if (controller.isConnecting) {
                                updateStatus("正在向电视发送播放指令，请稍后重试")
                            } else if (!busy) {
                                val source = manager.castSource(data["title"]?.toString() ?: "Simple Live 直播")
                                if (source == null) {
                                    updateStatus("尚未取得直播地址，请等待直播开始播放后重试", true)
                                } else {
                                    busy = true; updateStatus("正在准备投屏地址…"); updateButtons()
                                    cancelCastDiscovery?.invoke(); cancelCastDiscovery = null
                                    val roomKey = data["roomKey"]?.toString().orEmpty()
                                    cancelCastRequest = manager.resolveCastSources(source, roomKey, originalStream) { prepared ->
                                        if (!isPanelActive()) return@resolveCastSources
                                        cancelCastRequest = null
                                        val error = prepared["error"] as? String
                                        val urls = (prepared["urls"] as? List<*>)?.filterIsInstance<String>().orEmpty()
                                        if (error != null || urls.isEmpty()) {
                                            busy = false; updateStatus(error ?: "未取得可用的投屏地址", true); updateButtons()
                                        } else {
                                            updateStatus(if (prepared["requireHls"] == true)
                                                "正在检查直播分片并连接 ${device.name}…" else "正在连接 ${device.name}…")
                                            cancelCastRequest = controller.cast(device, source, urls,
                                                prepared["requireHls"] == true, prepared["platform"]?.toString().orEmpty(),
                                                { isPanelActive() && manager.castSource(source.title)?.url == source.url }) { castError ->
                                                if (isPanelActive()) {
                                                    cancelCastRequest = null
                                                    busy = false
                                                    updateStatus(castError ?: "已向 ${device.name} 发送播放指令，请在电视确认画面。", castError != null)
                                                    updateButtons()
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        devices.addView(button, LinearLayout.LayoutParams(-1, -2))
                        deviceButtons.add(button); updateButtons()
                    }
                }, { error ->
                    if (isPanelActive() && !busy) {
                        updateStatus(error ?: if (count == 0) "未找到设备，请检查电视投屏开关后重新搜索。" else "找到 $count 台设备，点击即可投屏", error != null)
                    }
                })
            } catch (_: Exception) { updateStatus("无法搜索设备，请检查网络及局域网权限后重试", true) }
        }
        scan()
    }

    fun setMenuActionsEnabled(enabled: Boolean) {
        menuActionsEnabled = enabled && !disposed
        if (!menuActionsEnabled) sheet?.cancelPendingDismissAction()
    }
    private fun showMore() {
        val entries = mutableListOf(Triple("quality", "清晰度", "quality"), Triple("aspect", "画面尺寸", "playerSettings"))
        entries.addAll(listOf(Triple("cast", "投屏", "cast"), Triple("timer", "定时关闭", "autoExitSettings"), Triple("share", "复制链接", "copyRoom"), Triple("backgroundAudio", "后台听播", "backgroundAudio"), Triple("openApp", "APP中打开", "openApp"), Triple("info", "播放信息", "playbackInfo")))
        val columns = ((minOf(width, dp(600)) - dp(16)) / dp(76)).coerceAtLeast(2); val rows = (entries.size + columns - 1) / columns
        val popup = beginSheet("更多操作", side = false, heightPx = dp(56 + rows * 84 + 16) + safeBottom)
        val grid = GridLayout(activity).apply { columnCount = columns; setPadding(dp(8), 0, dp(8), dp(8)) }
        for ((icon, label, key) in entries) {
            val cell = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER }
            cell.addView(ImageView(activity).apply { setPadding(dp(12), dp(12), dp(12), dp(12)); setImageDrawable(NativeIcons.drawable(icon, style.foreground)); background = NativeIcons.background(0x199E9E9E, dp(12).toFloat()) }, LinearLayout.LayoutParams(dp(42), dp(42)))
            cell.addView(style.text(label, 12f).apply { gravity = Gravity.CENTER }, LinearLayout.LayoutParams(-1, dp(28)))
            style.click(cell) {
                if (!menuActionsEnabled || disposed) return@click
                // 等旧面板真正关闭并清理状态，不按固定延时猜测动画是否完成。
                popup.dismiss {
                    if (!menuActionsEnabled || disposed || !isAttachedToWindow || sheet != null) return@dismiss
                    if (key in listOf("quality", "playerSettings", "metrics", "cast")) showPanel(key)
                    else onAction(key, null)
                }
            }
            grid.addView(cell, GridLayout.LayoutParams().apply { width = 0; height = dp(84); columnSpec = GridLayout.spec(GridLayout.UNDEFINED, 1f) })
        }; popup.panel.addView(grid)
    }
    private fun showRooms(preferredSide: String? = null) {
        val side = fullscreen && width > height
        val leftSide = side && preferredSide == "left"
        val sideInset = if (leftSide) safeLeft else safeRight
        val popup = beginSheet(
            "\u5173\u6ce8 / \u5386\u53f2",
            side = side,
            leftSide = leftSide,
            panelWidth = 360 + (sideInset / resources.displayMetrics.density).roundToInt(),
            header = false,
        )
        popup.panel.layoutDirection = if (leftSide) View.LAYOUT_DIRECTION_RTL else View.LAYOUT_DIRECTION_LTR
        val headings = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(if (leftSide) 0 else dp(8), 0, if (leftSide) dp(8) else 0, 0)
        }
        val pages = NativePlayerPager(activity).apply { panelOpensLeft = leftSide }
        roomPager = pages
        pages.onPanelDrag = popup::drag
        val followList = newRoomList()
        val historyList = newRoomList()
        val followAdapter = RoomAdapter("\u5173\u6ce8")
        val historyAdapter = RoomAdapter("\u5386\u53f2")
        followList.adapter = followAdapter
        // 弹窗默认展示关注，开始切向历史时才绑定历史行，兼容从左右两侧打开。
        val followIndex = if (leftSide) 1 else 0
        val historyIndex = if (leftSide) 0 else 1
        pages.onScrollPosition = { position ->
            if (historyList.adapter == null && position != followIndex.toFloat()) {
                historyList.adapter = historyAdapter
            }
        }
        val followPull = NativePlayerRefresh(activity, followList, style,
            listWithEmpty(followList, "\u6682\u65e0\u76f4\u64ad\u4e2d\u7684\u5173\u6ce8")) { onAction("reloadFollow", null) }
        val historyPull = NativePlayerRefresh(activity, historyList, style,
            listWithEmpty(historyList, "\u6682\u65e0\u89c2\u770b\u5386\u53f2")) { onAction("reloadHistory", null) }
        if (leftSide) {
            pages.addView(historyPull)
            pages.addView(followPull)
        } else {
            pages.addView(followPull)
            pages.addView(historyPull)
        }
        var locked = data["roomListLocked"] != false
        val followTab = action("followTab", "\u5173\u6ce8") { pages.select(followIndex) }
        val historyTab = action("history", "\u5386\u53f2") { pages.select(historyIndex) }
        enableDoubleTapToTop(followTab) {
            if (sheet === popup && pages.index == followIndex) {
                scrollListToTop(followList)
            }
        }
        enableDoubleTapToTop(historyTab) {
            if (sheet === popup && pages.index == historyIndex) {
                scrollListToTop(historyList)
            }
        }
        val lock = NativeIcons.button(activity, if (locked) "lock" else "unlock", "\u5207\u623f\u540e\u4fdd\u6301\u9762\u677f") {
            locked = !locked
            onAction("roomListLocked", locked)
            val lockIndex = if (leftSide) 0 else 2
            (headings.getChildAt(lockIndex) as ImageView).setImageDrawable(
                NativeIcons.drawable(if (locked) "lock" else "unlock", style.foreground),
            )
        }
        lock.setImageDrawable(NativeIcons.drawable(if (locked) "lock" else "unlock", style.foreground))
        // ?? 48dp ????????????????????????
        lock.setPadding(dp(14), dp(14), dp(14), dp(14))
        lock.scaleType = ImageView.ScaleType.FIT_CENTER
        if (leftSide) {
            headings.addView(lock, LinearLayout.LayoutParams(dp(48), dp(48)).apply { gravity = Gravity.CENTER_VERTICAL })
            headings.addView(historyTab, LinearLayout.LayoutParams(0, dp(48), 1f))
            headings.addView(followTab, LinearLayout.LayoutParams(0, dp(48), 1f))
        } else {
            headings.addView(followTab, LinearLayout.LayoutParams(0, dp(48), 1f))
            headings.addView(historyTab, LinearLayout.LayoutParams(0, dp(48), 1f))
            headings.addView(lock, LinearLayout.LayoutParams(dp(48), dp(48)).apply { gravity = Gravity.CENTER_VERTICAL })
        }
        val pageTabs = if (leftSide) listOf(historyTab, followTab) else listOf(followTab, historyTab)
        pages.onSelected = { selected ->
            pageTabs.forEachIndexed { index, tab ->
                tab.setColor(if (index == selected) style.primary else Color.GRAY)
                tab.setSelectedStyle(index == selected)
            }
        }
        popup.panel.addView(headings, LinearLayout.LayoutParams(-1, dp(48)))
        popup.panel.addView(style.line())
        popup.panel.addView(pages, LinearLayout.LayoutParams(-1, 0, 1f))
        for ((list, adapter) in listOf(followList to followAdapter, historyList to historyAdapter)) {
            list.setOnItemClickListener { _, _, i, _ ->
                adapter.items.getOrNull(i)?.let {
                    onAction("openRoom", it)
                    if (!locked) popup.dismiss()
                }
            }
        }
        sheetRefresh = {
            followAdapter.refresh()
            historyAdapter.refresh()
            followPull.setRefreshing(data["followRefreshing"] == true)
            historyPull.setRefreshing(data["historyRefreshing"] == true)
        }
        sheetRefresh?.invoke()
        pages.select(followIndex, false)
    }
    private fun confirmUnfollow() {
        val popup = beginSheet("取消关注", side = false, heightPx = dp(164) + safeBottom)
        popup.panel.addView(style.text("确定要取消关注该主播吗？").apply { setPadding(dp(16), dp(12), dp(16), dp(12)) })
        popup.panel.addView(action("followFilled", "确定取消") { onAction("unfollow", null); popup.dismiss() }, LinearLayout.LayoutParams(-1, dp(48)))
    }
    private fun showMessageActions(text: String) { choose("弹幕操作", listOf("复制", "屏蔽该关键词"), -1) { onAction(if (it == 0) "copyMessage" else "addShield", text) } }
    fun dispose() {
        disposed = true
        stopSettingsWarmup()
        danmakuSettings = null
        clearAutoExitPrompt()
        clearSheet()
        pager.dispose()
        lists.values.forEach { it.adapter = null }
        chat.clear()
        unreadChat.clear()
        NativeAvatar.clear(avatar)
        video.dispose()
    }
}
