# Android 平台表情

Android App 与 Web 共用 EmojiAll 抖音文章列出的 141 个中括号表情。Android 使用无损 WebP，Web 使用原始 PNG。普通 Unicode 表情仍使用 Android 系统字体。来源及 Unicode 处理说明见 [Web 表情文档](../../simple_live_web/docs/emotes.md)。

Android 图片位于 `android/app/src/main/assets/emotes/douyin/`，名称映射位于相邻的 `douyin.json`。聊天区、播放器和悬浮小窗共用这份原生离线资源。逐张对比确认，转换后的 141 张图片保留了原始宽高、单帧和全部 RGBA 像素。图片总大小从 2,218,979 字节减至 1,563,446 字节。

`PlatformEmotes` 按平台登记表情库，已预留 bilibili、douyu、huya 的入口。新增平台时放入 `emotes/<siteId>.json` 和对应图片目录，再注册路径；需要其他名称语法时为该平台扩展解析规则。同名表情不跨平台替换，未知名称及图片加载失败均保留原文。

直播聊天及全屏、小窗弹幕的 Dart 到 Android 消息带 `siteId`。聊天区用 `ReplacementSpan` 显示 1.4 倍字号的图片，按文字度量居中并扩展行高；用户名和系统消息不替换，长按复制及屏蔽操作仍使用原始文本。

主画面及悬浮小窗的 `DanmakuOverlayView` 在入队时解析并测量文字/图片分段，图片占一个字号宽度并保持比例，轨道使用实际内容宽度。逐帧只绘制已布局的分段，不重复解析、测量或读取图片；字号、字重或描边改变时沿用现有的重排流程。图片透明度跟随弹幕透明度，描边只应用到文字，关闭弹幕后不为新消息解析或解码图片。

词表按需读取，三处共享 4 MiB 的图片 LRU 缓存，不保留 Activity 引用。被淘汰的图片不会立即 recycle，确保在场弹幕和聊天 Span 继续持有图片时仍可绘制；缓存限制不等于整个渲染层的内存上限。

此实现仅影响手机项目的 Android 原生播放路径，TV 项目及其他平台客户端不随本次修改。验证采用 Dart 格式化、静态分析、代码逻辑审查和 ARM64 Release 编译；实际表情显示及交互由用户验收，不自动运行测试。
