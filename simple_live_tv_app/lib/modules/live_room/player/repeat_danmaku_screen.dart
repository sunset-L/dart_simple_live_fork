import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

class RepeatDanmakuScreen extends StatefulWidget {
  final DanmakuOption option;
  final double strokeWidth;
  // 0 表示普通滚动，不预留合并计数的位置。
  final int windowSeconds;
  final bool enabled;
  final ValueChanged<DanmakuController> createdController;

  const RepeatDanmakuScreen({
    required this.option,
    this.strokeWidth = 2,
    required this.windowSeconds,
    required this.enabled,
    required this.createdController,
    super.key,
  });

  @override
  State<RepeatDanmakuScreen> createState() => _RepeatDanmakuScreenState();
}

class _RepeatDanmakuScreenState extends State<RepeatDanmakuScreen>
    with SingleTickerProviderStateMixin {
  static const _maxMergedMessages = 120;
  bool get _merge => widget.windowSeconds > 0;
  final _frame = ValueNotifier(0);
  late final _painter = _DanmakuPainter(this);
  final _textCache = _DanmakuTextCache();
  final _sprites = _DanmakuSprites();
  Paint? _stroke;
  final _messages = <_ScrollingDanmaku>[];
  final _groups = <String, _ScrollingDanmaku>{};
  List<_ScrollingDanmaku?> _trackTails = [];

  late final Ticker _ticker;
  late final DanmakuController _controller;
  late DanmakuOption _option;
  Size _viewport = Size.zero;
  double _pixelRatio = 1;
  double _lineHeight = 0;
  double _countGap = 0;
  double _countReserve = 0;
  int _lastTickUs = 0;
  int get _frameTime => _lastTickUs ~/ Duration.microsecondsPerMillisecond;

  @override
  void initState() {
    super.initState();
    _option = widget.option;
    _updateStroke();
    _ticker = createTicker(_advanceFrame);
    _controller = DanmakuController(
      onAddDanmaku: _addDanmaku,
      onUpdateOption: (option) {
        if (mounted) setState(() => _updateOption(option));
      },
      onPause: () => _setRunning(false),
      onResume: () => _setRunning(true),
      onClear: _clear,
    )..option = _option;
    widget.createdController(_controller);
  }

  @override
  void didUpdateWidget(covariant RepeatDanmakuScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final modeChanged = (oldWidget.windowSeconds > 0) != _merge;
    if (oldWidget.windowSeconds != widget.windowSeconds) _groups.clear();
    _updateOption(widget.option, modeChanged: modeChanged);
    if (!widget.enabled && oldWidget.enabled) _clear();
  }

  void _setRunning(bool running) {
    if (!mounted) return;
    _controller.running = running;
    if (!running) _clear();
  }

  void _addDanmaku(DanmakuContentItem content) {
    if (!mounted ||
        !_controller.running ||
        !widget.enabled ||
        _trackTails.isEmpty ||
        _option.hideScroll ||
        content.type != DanmakuItemType.scroll ||
        content.text.trim().isEmpty) {
      return;
    }
    final now = _frameTime;
    if (_merge) {
      final repeat = _groups[content.text];
      if (repeat != null &&
          now - repeat.receivedAt < widget.windowSeconds * 1000 &&
          repeat.x + repeat.body.width > 0) {
        repeat.count++;
        repeat.pulsePending = true;
        return;
      }
      if (_messages.length >= _maxMergedMessages) return;
    }

    // 尾部尚未完全入屏的轨道无需测量新文字。描边只为能入场的消息排版。
    final screenWidth = _viewport.width;
    if (screenWidth <= 0) return;
    _DanmakuText? body;
    var width = 0.0;
    for (var track = 0; track < _trackTails.length; track++) {
      final tail = _trackTails[track];
      final right = tail == null ? 0.0 : tail.x + tail.width;
      if (right > screenWidth) continue;
      if (body == null) {
        body = _textCache.acquire(content.text, content.color, _option);
        if (body.width <= 0) {
          body.release();
          return;
        }
        width = body.width + _countGap + _countReserve;
      }
      // 较长的弹幕速度更快，确保前一条离屏前不会被追上。
      if (tail != null &&
          width > tail.width &&
          right * (screenWidth + width) >
              screenWidth * (screenWidth + tail.width)) {
        continue;
      }
      final message = _ScrollingDanmaku(
        content: content,
        body: body,
        width: width,
        track: track,
        receivedAt: now,
        x: screenWidth,
      );
      _messages.add(message);
      _sprites.retain(body);
      if (_merge) _groups[content.text] = message;
      _trackTails[track] = message;
      if (!_ticker.isActive) _ticker.start();
      return;
    }
    body?.release();
  }

  // 使用屏幕帧时间，避免主线程回调早晚造成相邻两帧的位移忽大忽小。
  void _advanceFrame(Duration elapsed) {
    final tick = elapsed.inMicroseconds;
    final progress = (tick - _lastTickUs) /
        (math.max(1, _option.duration) * Duration.microsecondsPerSecond);
    _lastTickUs = tick;
    final screenWidth = _viewport.width;
    var kept = 0;
    for (var i = 0; i < _messages.length; i++) {
      final message = _messages[i];
      message.x -= (screenWidth + message.width) * progress;
      if (message.x + message.width <= 0) {
        // 合并时效在收消息时检查。旧消息离场不能删除同文的新分组。
        if (_merge && identical(_groups[message.content.text], message)) {
          _groups.remove(message.content.text);
        }
        if (identical(_trackTails[message.track], message)) {
          _trackTails[message.track] = null;
        }
        _sprites.release(message.body);
        message.dispose();
      } else {
        if (kept != i) _messages[kept] = message;
        kept++;
      }
    }
    if (kept < _messages.length) _messages.removeRange(kept, _messages.length);
    if (kept == 0) _stopTicker();
    _frame.value++;
  }

  void _stopTicker() {
    _ticker.stop();
    _lastTickUs = 0;
  }

  void _clear({bool repaint = true}) {
    if (!mounted) return;
    // 即使最后一条弹幕已离场，切房、暂停或更改排版也要释放缓存。
    _textCache.clear();
    if (_messages.isEmpty) return;
    _stopTicker();
    _sprites.clear();
    for (final message in _messages) {
      message.dispose();
    }
    _messages.clear();
    _groups.clear();
    _trackTails.fillRange(0, _trackTails.length, null);
    if (repaint) _frame.value++;
  }

  void _updateStroke() {
    final width = _option.showStroke ? widget.strokeWidth : 0.0;
    if ((_stroke?.strokeWidth ?? 0.0) == width) return;
    _stroke = width > 0
        ? (Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..color = Colors.black)
        : null;
    if (_messages.isNotEmpty) {
      _sprites.invalidate();
      _frame.value++;
    }
  }

  void _updateOption(DanmakuOption option, {bool modeChanged = false}) {
    final layoutChanged = modeChanged ||
        option.fontSize != _option.fontSize ||
        option.fontWeight != _option.fontWeight ||
        option.area != _option.area ||
        option.safeArea != _option.safeArea ||
        option.hideScroll != _option.hideScroll;
    if (layoutChanged) _clear();
    _option = option;
    _updateStroke();
    _controller.option = option;
    if (layoutChanged) _measureTracks();
  }

  void _measureTracks() {
    if (_merge) {
      final probe = _DanmakuText('×9999', Colors.white, _option);
      _lineHeight = probe.fill.height * _ScrollingDanmaku.peakScale;
      _countGap = _option.fontSize * 0.18;
      _countReserve = probe.width * _ScrollingDanmaku.peakScale;
      probe.release();
    } else {
      // 普通模式沿用原来按“弹幕”两字测量的行高。
      final probe = TextPainter(
        text:
            TextSpan(text: '弹幕', style: TextStyle(fontSize: _option.fontSize)),
        textDirection: TextDirection.ltr,
      )..layout();
      _lineHeight = probe.height;
      _countGap = _countReserve = 0;
      probe.dispose();
    }
    var count = (_viewport.height * _option.area / _lineHeight).floor();
    if (_option.safeArea && _option.area == 1) count--;
    _trackTails = List.filled(math.max(0, count), null);
  }

  void _paint(Canvas canvas, Size size) {
    final now = _frameTime;
    _sprites.beginFrame();
    for (final message in _messages) {
      final x = message.x;
      final y = _merge
          ? (message.track + 1) * _lineHeight - message.body.fill.height
          : message.track * _lineHeight;
      if (x + message.body.width > 0) {
        _sprites.paint(canvas, message.body, x, y, _pixelRatio, _stroke);
      }
      if (message.count == 1) continue;
      final countX = x + message.body.width + _countGap;
      if (countX >= size.width || countX + _countReserve <= 0) continue;
      final badge = message.countText(_option, _textCache);
      final fitting = math.min(
        1.0,
        _countReserve / (badge.width * _ScrollingDanmaku.peakScale),
      );
      if (message.pulsePending &&
          countX + badge.width * fitting * _ScrollingDanmaku.peakScale <=
              size.width) {
        message.startPulse(now);
      }
      canvas.save();
      canvas.translate(countX, y + message.body.baseline);
      canvas.scale(fitting * message.scaleAt(now));
      badge.paint(canvas, Offset(0, -badge.baseline), _stroke);
      canvas.restore();
    }
  }

  @override
  Widget build(BuildContext context) {
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(builder: (context, constraints) {
      final size = constraints.biggest;
      if (size != _viewport || pixelRatio != _pixelRatio) {
        _clear();
        _viewport = size;
        _pixelRatio = pixelRatio;
        _measureTracks();
      }
      return ClipRect(
        child: IgnorePointer(
          child: Opacity(
            opacity: _option.opacity,
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _painter,
                willChange: true,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
    });
  }

  @override
  void dispose() {
    _controller.running = false;
    _clear(repaint: false);
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }
}

class _DanmakuPainter extends CustomPainter {
  final _RepeatDanmakuScreenState screen;

  _DanmakuPainter(this.screen) : super(repaint: screen._frame);

  @override
  void paint(Canvas canvas, Size size) => screen._paint(canvas, size);

  @override
  bool shouldRepaint(covariant _DanmakuPainter oldDelegate) =>
      oldDelegate.screen != screen;
}

// 只在正文滚动期间复用其像素。排版缓存可以更早淘汰，也可以保留更久。
class _DanmakuSprites {
  static const _maxPixels = 2 * 1024 * 1024; // RGBA 约 8 MiB
  static const _maxSide = 2048;
  final _entries = <_DanmakuText, _DanmakuSprite>{};
  final _paint = Paint()..filterQuality = FilterQuality.low;
  int _pixels = 0;
  bool _canCreate = true;

  void retain(_DanmakuText body) {
    (_entries[body] ??= _DanmakuSprite()).users++;
  }

  void release(_DanmakuText body) {
    final entry = _entries[body]!;
    if (--entry.users > 0) return;
    _entries.remove(body);
    _pixels -= entry.reset();
  }

  void invalidate() {
    for (final entry in _entries.values) {
      entry.reset();
    }
    _pixels = 0;
  }

  void clear() {
    invalidate();
    _entries.clear();
  }

  // 消息集中入场、切换描边时，每帧最多新建一张，其余先沿用段落绘制。
  void beginFrame() => _canCreate = true;

  void paint(Canvas canvas, _DanmakuText body, double x, double y, double ratio,
      Paint? stroke) {
    final entry = _entries[body]!;
    if (_canCreate && entry.image == null && !entry.fallback) {
      // 描边和字形可能超出排版框，边缘还要留出线性采样的透明像素。
      final pad =
          (((stroke?.strokeWidth ?? 0) + body.fill.height * 0.15) * ratio)
                  .ceil() +
              1;
      final width = (body.width * ratio).ceil() + pad * 2;
      final height = (body.fill.height * ratio).ceil() + pad * 2;
      if (width > _maxSide ||
          height > _maxSide ||
          _pixels + width * height > _maxPixels) {
        entry.fallback = true;
      } else {
        _canCreate = false;
        final recorder = ui.PictureRecorder();
        final surface = Canvas(recorder)..scale(ratio);
        final inset = pad / ratio;
        body.paint(surface, Offset(inset, inset), stroke);
        final picture = recorder.endRecording();
        try {
          entry.image = picture.toImageSync(width, height);
          entry.source =
              Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
          entry.bounds =
              Rect.fromLTWH(-inset, -inset, width / ratio, height / ratio);
          _pixels += width * height;
        } on ui.PictureRasterizationException {
          entry.fallback = true;
        } finally {
          picture.dispose();
        }
      }
    }

    final image = entry.image;
    if (image != null) {
      // 纵向对齐物理像素保持清晰，横向保留完整小数位移，让整行字一起插值。
      final offset = Offset(x, (y * ratio).roundToDouble() / ratio);
      try {
        canvas.drawImageRect(
            image, entry.source, entry.bounds.shift(offset), _paint);
        return;
      } on ui.PictureRasterizationException {
        // toImageSync 的异步栅格化错误可能到绘制时才报告。
        _pixels -= entry.reset();
        entry.fallback = true;
      }
    }
    body.paint(canvas, Offset(x, y), stroke);
  }
}

class _DanmakuSprite {
  int users = 0;
  bool fallback = false;
  ui.Image? image;
  late Rect source;
  late Rect bounds;

  int reset() {
    fallback = false;
    final previous = image;
    if (previous == null) return 0;
    image = null;
    final pixels = previous.width * previous.height;
    previous.dispose();
    return pixels;
  }
}

class _ScrollingDanmaku {
  static const peakScale = 1.28;
  static const _pulseMs = 280;
  static const _pulsePeak = 0.3;

  final DanmakuContentItem content;
  final _DanmakuText body;
  final double width;
  final int track;
  final int receivedAt;
  double x;

  int count = 1;
  bool pulsePending = false;
  int? _pulseStartedAt;
  double _pulseFrom = 1;
  int _measuredCount = 1;
  _DanmakuText? _badge;

  _ScrollingDanmaku({
    required this.content,
    required this.body,
    required this.width,
    required this.track,
    required this.receivedAt,
    required this.x,
  });

  _DanmakuText countText(DanmakuOption option, _DanmakuTextCache cache) {
    if (_measuredCount != count) {
      _badge?.release();
      _badge = cache.acquire('×$count', content.color, option);
      _measuredCount = count;
    }
    return _badge!;
  }

  void startPulse(int now) {
    _pulseFrom = scaleAt(now);
    _pulseStartedAt = now;
    pulsePending = false;
  }

  double scaleAt(int now) {
    final start = _pulseStartedAt;
    if (start == null || now - start >= _pulseMs) return 1;
    final progress = (now - start) / _pulseMs;
    if (progress < _pulsePeak) {
      final remaining = 1 - progress / _pulsePeak;
      return peakScale - (peakScale - _pulseFrom) * remaining * remaining;
    }
    final remaining = (1 - progress) / (1 - _pulsePeak);
    return 1 + (peakScale - 1) * remaining * remaining;
  }

  void dispose() {
    body.release();
    _badge?.release();
  }
}

// 每个弹幕层独立缓存。字号或字重变化时由 _clear 清空。
class _DanmakuTextCache {
  static const _capacity = 48;
  static const _maxLength = 64;
  final _entries = <(String, Color), _DanmakuText>{};

  _DanmakuText acquire(String text, Color color, DanmakuOption option) {
    if (text.length > _maxLength) return _DanmakuText(text, color, option);
    final key = (text, color);
    final layout = _entries.remove(key) ?? _DanmakuText(text, color, option);
    _entries[key] = layout;
    if (_entries.length > _capacity) {
      _entries.remove(_entries.keys.first)!.release();
    }
    return layout.retain();
  }

  void clear() {
    for (final layout in _entries.values) {
      layout.release();
    }
    _entries.clear();
  }
}

class _DanmakuText {
  static const _unbounded = ui.ParagraphConstraints(width: double.infinity);
  // 只跳过整条都是表情的消息，混排仍用同一段落，避免拆字和额外测量。
  static final _emojiOnly = RegExp(
    r'^(?:[\u{1F000}-\u{1FAFF}\u2600-\u27BF]|[0-9#*]\uFE0F?\u20E3)'
    r'(?:[\u{1F000}-\u{1FAFF}\u2600-\u27BF\uFE0F\u200D\u{E0020}-\u{E007F}\s]|[0-9#*]\uFE0F?\u20E3)*$',
    unicode: true,
  );

  final String _text;
  final ui.ParagraphStyle _style;
  late final ui.Paragraph fill;
  ui.Paragraph? _outline;
  Paint? _lastStroke;
  // 缓存和每个使用者各持一份引用，淘汰缓存时在场弹幕仍可绘制。
  int _references = 1;

  _DanmakuText(this._text, Color color, DanmakuOption option)
      : _style = ui.ParagraphStyle(
          textAlign: TextAlign.left,
          textDirection: TextDirection.ltr,
          fontSize: option.fontSize,
          fontWeight: FontWeight.values[option.fontWeight],
          maxLines: 1,
        ) {
    // 普通模式沿用 canvas_danmaku 的 Paragraph 字体设置和直接绘制方式。
    final builder = ui.ParagraphBuilder(_style)
      ..pushStyle(ui.TextStyle(color: color))
      ..addText(_text);
    fill = builder.build()..layout(_unbounded);
  }

  late final double width = fill.maxIntrinsicWidth;
  late final double baseline = fill.alphabeticBaseline;

  ui.Paragraph? _buildOutline(Paint stroke) {
    final first = _text.codeUnitAt(0);
    if ((first >= 0xd800 && first <= 0xd83e ||
            first >= 0x2600 && first <= 0x27bf ||
            first <= 0x39 && _text.contains('\u20e3')) &&
        _emojiOnly.hasMatch(_text)) {
      return null;
    }
    final builder = ui.ParagraphBuilder(_style)
      ..pushStyle(ui.TextStyle(foreground: stroke))
      ..addText(_text);
    return builder.build()..layout(_unbounded);
  }

  void paint(Canvas canvas, Offset offset, Paint? stroke) {
    if (!identical(_lastStroke, stroke)) {
      _lastStroke = stroke;
      _outline?.dispose();
      _outline = stroke == null ? null : _buildOutline(stroke);
    }
    final outline = _outline;
    if (outline != null) canvas.drawParagraph(outline, offset);
    canvas.drawParagraph(fill, offset);
  }

  _DanmakuText retain() {
    assert(_references > 0);
    _references++;
    return this;
  }

  void release() {
    assert(_references > 0);
    if (--_references != 0) return;
    fill.dispose();
    _outline?.dispose();
  }
}
