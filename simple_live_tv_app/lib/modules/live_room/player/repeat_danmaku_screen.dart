import 'dart:math' as math;

import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

class RepeatDanmakuScreen extends StatefulWidget {
  final DanmakuOption option;
  // 0 表示普通滚动，不预留合并计数的位置。
  final int windowSeconds;
  final bool enabled;
  final ValueChanged<DanmakuController> createdController;

  const RepeatDanmakuScreen({
    required this.option,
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
  final _clock = Stopwatch()..start();
  final _frame = ValueNotifier(0);
  late final _painter = _DanmakuPainter(this);
  final _textCache = _DanmakuTextCache();
  final _layerPaint = Paint();
  int _alpha = 255;
  final _messages = <_ScrollingDanmaku>[];
  final _groups = <String, _ScrollingDanmaku>{};
  List<_ScrollingDanmaku?> _trackTails = [];

  late final Ticker _ticker;
  late final DanmakuController _controller;
  late DanmakuOption _option;
  Size _viewport = Size.zero;
  double _lineHeight = 0;
  double _countGap = 0;
  double _countReserve = 0;
  int _frameTime = 0;

  @override
  void initState() {
    super.initState();
    _option = widget.option;
    _setOpacity(_option.opacity);
    _ticker = createTicker((_) {
      _frameTime = _clock.elapsedMilliseconds;
      _advanceFrame(_frameTime);
      if (_messages.isEmpty) _ticker.stop();
      _frame.value++;
    });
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
    final now = _clock.elapsedMilliseconds;
    if (_merge) {
      final repeat = _groups[content.text];
      if (repeat != null &&
          now - repeat.receivedAt < widget.windowSeconds * 1000 &&
          repeat.positionAt(now) + repeat.body.width > 0) {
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
      final right = tail == null ? 0.0 : tail.positionAt(now) + tail.width;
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
        startX: screenWidth,
        speed: _speedFor(width, _option.duration),
      );
      _messages.add(message);
      if (_merge) _groups[content.text] = message;
      _trackTails[track] = message;
      if (!_ticker.isActive) _ticker.start();
      return;
    }
    body?.release();
  }

  double _speedFor(double width, int seconds) =>
      (_viewport.width + width) / (math.max(1, seconds) * 1000);

  // 每帧只算一次坐标，按原顺序压紧列表，避免每条新消息扫描整屏。
  void _advanceFrame(int now) {
    var kept = 0;
    for (var i = 0; i < _messages.length; i++) {
      final message = _messages[i];
      final x = message.positionAt(now);
      message.x = x;
      if (x + message.width <= 0) {
        // 合并时效在收消息时检查。旧消息离场不能删除同文的新分组。
        if (_merge && identical(_groups[message.content.text], message)) {
          _groups.remove(message.content.text);
        }
        if (identical(_trackTails[message.track], message)) {
          _trackTails[message.track] = null;
        }
        message.dispose();
      } else {
        if (kept != i) _messages[kept] = message;
        kept++;
      }
    }
    if (kept < _messages.length) _messages.removeRange(kept, _messages.length);
  }

  void _clear({bool repaint = true}) {
    if (!mounted) return;
    // 即使最后一条弹幕已离场，切房、暂停或更改排版也要释放缓存。
    _textCache.clear();
    if (_messages.isEmpty) return;
    _ticker.stop();
    for (final message in _messages) {
      message.dispose();
    }
    _messages.clear();
    _groups.clear();
    _trackTails.fillRange(0, _trackTails.length, null);
    if (repaint) _frame.value++;
  }

  void _setOpacity(double opacity) {
    _alpha = (opacity.clamp(0.0, 1.0) * 255).round();
    _layerPaint.color = Colors.white.withAlpha(_alpha);
  }

  void _updateOption(DanmakuOption option, {bool modeChanged = false}) {
    final layoutChanged = modeChanged ||
        option.fontSize != _option.fontSize ||
        option.fontWeight != _option.fontWeight ||
        option.showStroke != _option.showStroke ||
        option.area != _option.area ||
        option.safeArea != _option.safeArea ||
        option.hideScroll != _option.hideScroll;
    if (layoutChanged) {
      _clear();
    } else if (option.duration != _option.duration) {
      final now = _clock.elapsedMilliseconds;
      for (final message in _messages) {
        message.changeSpeed(now, _speedFor(message.width, option.duration));
      }
    }
    if (option.opacity != _option.opacity) {
      _setOpacity(option.opacity);
      if (_messages.isNotEmpty) _frame.value++;
    }
    _option = option;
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
    if (_messages.isEmpty || _alpha == 0) return;
    if (_alpha == 255) {
      _paintMessages(canvas, size);
      return;
    }
    // 正文、黑色描边与计数一起应用透明度，避免相交处叠加变暗。
    // 合成区域上下各多留一行，容纳字体外伸和计数放大动画。
    var first = 0;
    var last = _trackTails.length - 1;
    while (first < last && _trackTails[first] == null) {
      first++;
    }
    while (last > first && _trackTails[last] == null) {
      last--;
    }
    final bounds = Rect.fromLTRB(
      0,
      math.max(0.0, (first - 1) * _lineHeight),
      size.width,
      math.min(size.height, (last + 2) * _lineHeight),
    );
    // saveLayer 的 bounds 只是提示，先裁切以限制离屏缓冲区的范围。
    canvas.save();
    canvas.clipRect(bounds, doAntiAlias: false);
    canvas.saveLayer(bounds, _layerPaint);
    _paintMessages(canvas, size);
    canvas.restore();
    canvas.restore();
  }

  void _paintMessages(Canvas canvas, Size size) {
    final now = _frameTime;
    for (final message in _messages) {
      final x = message.x;
      final y = _merge
          ? (message.track + 1) * _lineHeight - message.body.fill.height
          : message.track * _lineHeight;
      if (x + message.body.width > 0) {
        message.body.paint(canvas, Offset(x, y));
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
      badge.paint(canvas, Offset(0, -badge.baseline));
      canvas.restore();
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final size = constraints.biggest;
      if (size != _viewport) {
        _clear();
        _viewport = size;
        _measureTracks();
      }
      return ClipRect(
        child: IgnorePointer(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _painter,
              child: const SizedBox.expand(),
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
    _clock.stop();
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

class _ScrollingDanmaku {
  static const peakScale = 1.28;
  static const _pulseMs = 280;
  static const _pulsePeak = 0.3;

  final DanmakuContentItem content;
  final _DanmakuText body;
  final double width;
  final int track;
  final int receivedAt;
  int startedAt;
  double startX;
  double speed;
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
    required this.startX,
    required this.speed,
  })  : startedAt = receivedAt,
        x = startX;

  double positionAt(int now) => startX - (now - startedAt) * speed;

  void changeSpeed(int now, double newSpeed) {
    x = startX = positionAt(now);
    startedAt = now;
    speed = newSpeed;
  }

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

// 每个弹幕层独立缓存。字号、字重或描边变化时由 _clear 清空。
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
  static final _strokeStyle = TextStyle(
    foreground: Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = Colors.black,
  );

  final TextPainter fill;
  final String _text;
  final DanmakuOption _option;
  TextPainter? _outline;
  // 缓存和每个使用者各持一份引用，淘汰缓存时在场弹幕仍可绘制。
  int _references = 1;

  _DanmakuText(this._text, Color color, this._option)
      : fill = _makePainter(_text, _option, TextStyle(color: color));

  double get width => fill.width;
  late final double baseline =
      fill.computeDistanceToActualBaseline(TextBaseline.alphabetic);

  static TextPainter _makePainter(
    String text,
    DanmakuOption option,
    TextStyle style,
  ) {
    return TextPainter(
      text: TextSpan(
        text: text,
        style: style.copyWith(
          fontSize: option.fontSize,
          fontWeight: FontWeight.values[option.fontWeight],
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
  }

  void paint(Canvas canvas, Offset offset) {
    if (_option.showStroke) {
      final outline = _outline ??= _makePainter(_text, _option, _strokeStyle);
      outline.paint(canvas, offset);
    }
    fill.paint(canvas, offset);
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
