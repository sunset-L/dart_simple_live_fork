import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:simple_live_core/simple_live_core.dart';
import '../playback/playback_service.dart';

class DanmakuService {
  DanmakuService(this.playback);
  final PlaybackService playback;
  int _active = 0;
  Future<void> serve(
    WebSocket socket,
    Uri uri, {
    required String? kuaishouAuthorizationIssue,
  }) async {
    if (_active >= 16) {
      await socket.close(1013, 'busy');
      return;
    }
    _active++;
    final site = uri.queryParameters['site'] ?? '';
    final room = uri.queryParameters['roomId'] ?? '';
    LiveDanmaku? connection;
    var closed = false;
    var terminating = false;
    const kuaishouFailure = '快手弹幕连接失败，请到账号管理更新登录授权，或稍后重连';
    final queue = <Map<String, dynamic>>[];
    Timer? flush;
    void flushQueue() {
      flush = null;
      if (closed || socket.readyState != WebSocket.open || queue.isEmpty) {
        return;
      }
      socket.add(jsonEncode({'type': 'batch', 'events': List.of(queue)}));
      queue.clear();
    }

    void send(Map<String, dynamic> value) {
      if (!closed &&
          !terminating &&
          socket.readyState == WebSocket.open &&
          queue.length < 100) {
        queue.add(value);
        flush ??= Timer(const Duration(milliseconds: 100), flushQueue);
      }
    }

    Future<void> cleanup() async {
      if (closed) return;
      closed = true;
      _active--;
      flush?.cancel();
      queue.clear();
      try {
        await connection?.stop();
      } catch (_) {
        // Disconnected upstreams may already have disposed their transport.
      }
    }

    Future<void> closeWithError(String message, int code) async {
      if (closed || terminating || socket.readyState != WebSocket.open) return;
      terminating = true;
      flush?.cancel();
      queue.clear();
      try {
        socket.add(
          jsonEncode({'type': 'status', 'status': 'error', 'message': message}),
        );
        await socket.close(code);
      } finally {
        await cleanup();
      }
    }

    socket.pingInterval = const Duration(seconds: 20);
    socket.listen((_) {}, onDone: cleanup, onError: (_) => cleanup());
    try {
      if (site == 'kuaishou' && kuaishouAuthorizationIssue != null) {
        await closeWithError(kuaishouAuthorizationIssue, 1008);
        return;
      }
      final detail = await playback.detail(site, room);
      if (closed) return;
      if (!detail.status) {
        await socket.close(1000, 'offline');
        return;
      }
      final live = playback.site(site).getDanmaku();
      connection = live;
      live.onReady = () => send({'type': 'status', 'status': 'ready'});
      live.onClose = (reason) {
        if (site == 'kuaishou' &&
            reason != KuaishouDanmaku.reconnectingMessage) {
          final message = switch (reason) {
            '快手暂未提供该直播间的弹幕信息' => '快手暂未提供该直播间的弹幕信息',
            '快手弹幕凭证失效，请在账号设置中重新登录' ||
            '快手登录失效或需要验证，请在账号设置中重新登录' => '快手弹幕登录已失效，请到账号管理更新登录授权',
            _ => kuaishouFailure,
          };
          unawaited(closeWithError(message, 1008).catchError((Object _) {}));
          return;
        }
        send({
          'type': 'status',
          'status': 'reconnecting',
          'message': '平台弹幕连接中断，正在重试',
        });
      };
      live.onMessage = (value) => send(liveMessageJson(value));
      send({'type': 'status', 'status': 'connecting'});
      await live.start(detail.danmakuData);
      if (closed) await live.stop();
    } catch (_) {
      if (site == 'kuaishou') {
        await closeWithError(kuaishouFailure, 1008);
      } else {
        await closeWithError('弹幕连接失败，请刷新房间或重新连接', 1011);
      }
    }
  }
}
