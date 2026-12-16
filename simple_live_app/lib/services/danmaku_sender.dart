import 'dart:async';
import 'dart:collection';

import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/services/native_player_bridge.dart';

/// 每个窗口至多一批等待原生确认。普通流量保持 40ms，积压时缩短间隔。
class DanmakuSender {
  DanmakuSender(this._send, this._enabled, {this.capacity});

  final Future<void> Function(List<FloatingDanmakuItem>) _send;
  final bool Function() _enabled;
  final int? capacity;
  final _pending = ListQueue<FloatingDanmakuItem>();
  Timer? _timer;
  bool _sending = false;

  void add(FloatingDanmakuItem item) {
    if (item.text.isEmpty) return;
    final limit = capacity;
    if (limit != null && _pending.length >= limit) _pending.removeFirst();
    _pending.addLast(item);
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
    final count = _pending.length.clamp(0, _pending.length >= 40 ? 40 : 20);
    final batch =
        List.generate(count, (_) => _pending.removeFirst(), growable: false);
    _sending = true;
    try {
      await _send(batch);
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
}
