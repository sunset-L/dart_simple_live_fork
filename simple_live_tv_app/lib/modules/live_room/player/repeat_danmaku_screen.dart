import 'dart:math' as math;

import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

class RepeatDanmakuScreen extends StatefulWidget {
  final DanmakuOption option;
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
  static const _maxMessages = 120;
  final _clock = Stopwatch()..start();
  final _frame = ValueNotifier(0);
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

  @override
  void initState() {
    super.initState();
    _option = widget.option;
    _ticker = createTicker((_) {
      _removeDeparted(_clock.elapsedMilliseconds);
      if (_messages.isEmpty) _ticker.stop();
      _frame.value++;
    });
    _controller = DanmakuController(
      onAddDanmaku: _addDanmaku,
      onUpdateOption: _updateOption,
      onPause: () => _setRunning(false),
      onResume: () => _setRunning(true),
      onClear: _clear,
    )..option = _option;
    widget.createdController(_controller);
  }

  @override
  void didUpdateWidget(covariant RepeatDanmakuScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.windowSeconds != widget.windowSeconds) _groups.clear();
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
    _removeDeparted(now);
    final repeat = _groups[content.text];
    if (repeat != null &&
        now - repeat.receivedAt < widget.windowSeconds * 1000) {
      repeat.count++;
      repeat.pulsePending = true;
      return;
    }
    if (_messages.length >= _maxMessages) return;

    final body = _DanmakuText(content.text, content.color, _option);
    final width = body.width + _countGap + _countReserve;
    final track = _findTrack(width, now);
    if (track < 0) {
      body.dispose();
      return;
    }
    final message = _ScrollingDanmaku(
      content: content,
      body: body,
      width: width,
      track: track,
      receivedAt: now,
      startX: _viewport.width,
    );
    _messages.add(message);
    _groups[content.text] = message;
    _trackTails[track] = message;
    if (!_ticker.isActive) _ticker.start();
  }

  int _findTrack(double width, int now) {
    final screenWidth = _viewport.width;
    for (var track = 0; track < _trackTails.length; track++) {
      final tail = _trackTails[track];
      if (tail == null) return track;
      final right = _position(tail, now) + tail.width;
      // 同一轨道先等上一条完整进入，再确认新弹幕不会在离屏前追上它。
      if (right <= screenWidth &&
          right * (screenWidth + width) <=
              screenWidth * (screenWidth + tail.width)) {
        return track;
      }
    }
    return -1;
  }

  double _position(_ScrollingDanmaku message, int now) {
    final durationMs = math.max(1, _option.duration) * 1000;
    final distance = _viewport.width + message.width;
    return message.startX - (now - message.startedAt) * distance / durationMs;
  }

  void _removeDeparted(int now) {
    _messages.removeWhere((message) {
      final x = _position(message, now);
      final departed = x + message.width <= 0;
      final expired = now - message.receivedAt >= widget.windowSeconds * 1000;
      if ((x + message.body.width <= 0 || expired) &&
          identical(_groups[message.content.text], message)) {
        _groups.remove(message.content.text);
      }
      if (departed) {
        if (identical(_trackTails[message.track], message)) {
          _trackTails[message.track] = null;
        }
        message.dispose();
      }
      return departed;
    });
  }

  void _clear({bool repaint = true}) {
    if (!mounted) return;
    _ticker.stop();
    for (final message in _messages) {
      message.dispose();
    }
    _messages.clear();
    _groups.clear();
    _trackTails.fillRange(0, _trackTails.length, null);
    if (repaint) _frame.value++;
  }

  void _updateOption(DanmakuOption option) {
    if (!mounted) return;
    final layoutChanged = option.fontSize != _option.fontSize ||
        option.fontWeight != _option.fontWeight ||
        option.showStroke != _option.showStroke ||
        option.area != _option.area ||
        option.safeArea != _option.safeArea ||
        option.hideScroll != _option.hideScroll;
    if (layoutChanged) {
      _clear(repaint: false);
    } else if (option.duration != _option.duration) {
      final now = _clock.elapsedMilliseconds;
      for (final message in _messages) {
        message.startX = _position(message, now);
        message.startedAt = now;
      }
    }
    setState(() {
      _option = option;
      _controller.option = option;
      if (layoutChanged) _measureTracks();
    });
  }

  void _measureTracks() {
    final probe = _DanmakuText('×9999', Colors.white, _option);
    _lineHeight = probe.fill.height * _ScrollingDanmaku.peakScale;
    _countGap = _option.fontSize * 0.18;
    _countReserve = probe.width * _ScrollingDanmaku.peakScale;
    probe.dispose();
    var count = (_viewport.height * _option.area / _lineHeight).floor();
    if (_option.safeArea && _option.area == 1) count--;
    _trackTails = List.filled(math.max(0, count), null);
  }

  void _paint(Canvas canvas, Size size) {
    final now = _clock.elapsedMilliseconds;
    for (final message in _messages) {
      final x = _position(message, now);
      final y = (message.track + 1) * _lineHeight - message.body.fill.height;
      message.body.paint(canvas, Offset(x, y));
      if (message.count == 1) continue;
      final countX = x + message.body.width + _countGap;
      if (countX >= size.width || countX + _countReserve <= 0) continue;
      final badge = message.countText(_option);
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
        _clear(repaint: false);
        _viewport = size;
        _measureTracks();
      }
      return ClipRect(
        child: IgnorePointer(
          child: Opacity(
            opacity: _option.opacity,
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _DanmakuPainter(this),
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
  bool shouldRepaint(covariant _DanmakuPainter oldDelegate) => true;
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
  }) : startedAt = receivedAt;

  _DanmakuText countText(DanmakuOption option) {
    if (_measuredCount != count) {
      _badge?.dispose();
      _badge = _DanmakuText('×$count', content.color, option);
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
    body.dispose();
    _badge?.dispose();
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
  final TextPainter? _outline;

  _DanmakuText(String text, Color color, DanmakuOption option)
      : fill = _makePainter(text, option, TextStyle(color: color)),
        _outline =
            option.showStroke ? _makePainter(text, option, _strokeStyle) : null;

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
    _outline?.paint(canvas, offset);
    fill.paint(canvas, offset);
  }

  void dispose() {
    fill.dispose();
    _outline?.dispose();
  }
}
