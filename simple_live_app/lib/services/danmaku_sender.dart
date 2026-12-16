import 'dart:async';
import 'dart:collection';

import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/services/native_player_bridge.dart';

/// 每个窗口至多一批等待原生确认。普通流量保持 40ms，积压时缩短间隔。
class DanmakuSender {
  DanmakuSender(
    this._send,
    this._enabled, {
    this.capacity,
    Duration? maxQueueAge,
  }) : _maxQueueAgeMicros = maxQueueAge?.inMicroseconds;

  final Future<void> Function(
    List<FloatingDanmakuItem>,
    List<int>,
  ) _send;
  final bool Function() _enabled;
  final int? capacity;
  final int? _maxQueueAgeMicros;
  final _clock = Stopwatch()..start();
  final _pending = ListQueue<_QueuedDanmaku>();
  Timer? _timer;
  bool _sending = false;

  void add(FloatingDanmakuItem item) {
    if (item.text.isEmpty) return;
    _discardExpired(_clock.elapsedMicroseconds);
    final limit = capacity;
    if (limit != null && _pending.length >= limit) _pending.removeFirst();
    _pending.addLast(_QueuedDanmaku(item, _clock.elapsedMicroseconds));
    _schedule();
  }

  void _schedule() {
    if (_timer != null || _sending || _pending.isEmpty) return;
    final delay = _pending.length >= 20 ? 16 : 40;
    _timer = Timer(Duration(milliseconds: delay), _flush);
  }

  Future<void> _flush() async {
    _timer = null;
    if (!_enabled()) {
      clear();
      return;
    }
    _discardExpired(_clock.elapsedMicroseconds);
    if (_pending.isEmpty) return;

    final count = _pending.length.clamp(0, _pending.length >= 40 ? 40 : 20);
    final queuedBatch =
        List.generate(count, (_) => _pending.removeFirst(), growable: false);
    final now = _clock.elapsedMicroseconds;
    final batch =
        queuedBatch.map((queued) => queued.item).toList(growable: false);
    final agesMs = queuedBatch
        .map((queued) => (now - queued.enqueuedAtMicros + 999) ~/ 1000)
        .toList(growable: false);
    _sending = true;
    try {
      await _send(batch, agesMs);
    } catch (e) {
      Log.logPrint(e);
    } finally {
      _sending = false;
      _schedule();
    }
  }

  void clear() {
    _timer?.cancel();
    _timer = null;
    _pending.clear();
  }

  void _discardExpired(int nowMicros) {
    final maxAgeMicros = _maxQueueAgeMicros;
    if (maxAgeMicros == null) return;
    while (_pending.isNotEmpty &&
        nowMicros - _pending.first.enqueuedAtMicros >= maxAgeMicros) {
      _pending.removeFirst();
    }
  }
}

class _QueuedDanmaku {
  const _QueuedDanmaku(this.item, this.enqueuedAtMicros);

  final FloatingDanmakuItem item;
  final int enqueuedAtMicros;
}
