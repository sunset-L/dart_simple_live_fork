import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:fixnum/fixnum.dart';
import 'package:protobuf/protobuf.dart';

import '../common/core_error.dart';
import '../common/kuaishou_live_link.dart';
import '../common/web_socket_util.dart';
import '../interface/live_danmaku.dart';
import '../model/live_message.dart';

final class KuaishouDanmakuRoom {
  final Uri url;
  final String streamId;
  final String expTag;
  final String attach;

  const KuaishouDanmakuRoom({
    required this.url,
    required this.streamId,
    this.expTag = '',
    this.attach = '',
  });
}

final class KuaishouDanmakuTicket {
  final String token;
  final List<String> urls;
  final String pageId;
  final String userAgent;

  const KuaishouDanmakuTicket({
    required this.token,
    required this.urls,
    required this.pageId,
    required this.userAgent,
  });
}

class KuaishouDanmaku extends LiveDanmaku {
  static const reconnectingMessage = '快手弹幕连接中断，正在重连';
  static const _disconnected = '快手弹幕连接失败，请刷新直播间后重试';
  static const _authorizationRejected = '快手弹幕凭证失效，请在账号设置中重新登录';
  static const _maxPayloadSize = 1024 * 1024;
  static const _heartbeat = 1;
  static const _serverError = 103;
  static const _enterRoom = 200;
  static const _enterRoomAck = 300;
  static const _feed = 310;

  final Future<KuaishouDanmakuTicket> Function(KuaishouDanmakuRoom, CancelToken)
  _loadTicket;
  CancelToken? _ticketRequest;
  WebScoketUtils? _socket;
  Timer? _joinTimeout;
  bool _joined = false;

  KuaishouDanmaku(this._loadTicket) {
    heartbeatTime = 20 * 1000;
  }

  static bool isSocketUrl(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
        uri.scheme == 'wss' &&
        (!uri.hasPort || uri.port == 443) &&
        uri.userInfo.isEmpty &&
        !uri.hasFragment &&
        (uri.host == 'kuaishou.com' || uri.host.endsWith('.kuaishou.com'));
  }

  @override
  Future<void> start(dynamic args) async {
    _reset();
    if (args is! KuaishouDanmakuRoom || args.streamId.isEmpty) {
      onClose?.call('快手暂未提供该直播间的弹幕信息');
      return;
    }
    final cancel = CancelToken();
    _ticketRequest = cancel;
    try {
      final ticket = await _loadTicket(args, cancel);
      if (_ticketRequest == cancel) _connect(args, ticket);
    } on CoreError catch (error) {
      if (_ticketRequest == cancel) onClose?.call(error.message);
    } catch (_) {
      if (_ticketRequest == cancel) onClose?.call(_disconnected);
    } finally {
      if (_ticketRequest == cancel) _ticketRequest = null;
    }
  }

  void _connect(KuaishouDanmakuRoom room, KuaishouDanmakuTicket ticket) {
    final urls = ticket.urls.where(isSocketUrl);
    if (ticket.token.isEmpty || urls.isEmpty) throw CoreError(_disconnected);

    late final WebScoketUtils socket;
    void retrying() {
      if (!identical(_socket, socket)) return;
      _joinTimeout?.cancel();
      _joinTimeout = null;
      _joined = false;
      if (socket.reconnectTime >= socket.maxReconnectTime) {
        _reset();
        onClose?.call(_disconnected);
      } else {
        onClose?.call(reconnectingMessage);
      }
    }

    socket = WebScoketUtils(
      url: urls.first,
      backupUrl: urls.skip(1).firstOrNull,
      heartBeatTime: heartbeatTime,
      headers: {
        'User-Agent': ticket.userAgent,
        'Origin': KuaishouLiveLink.origin,
        'Referer': room.url.toString(),
      },
      onMessage: _decodeMessage,
      onReady: () {
        _joinTimeout?.cancel();
        _joinTimeout = Timer(const Duration(seconds: 12), () {
          if (identical(_socket, socket)) socket.onDone();
        });
        final payload = CodedBufferWriter()
          ..writeField(1, PbFieldType.OS, ticket.token)
          ..writeField(2, PbFieldType.OS, room.streamId)
          ..writeField(3, PbFieldType.OU3, 0)
          ..writeField(4, PbFieldType.OU3, 0)
          ..writeField(5, PbFieldType.OS, room.expTag)
          ..writeField(6, PbFieldType.OS, room.attach)
          ..writeField(7, PbFieldType.OS, ticket.pageId);
        _send(_enterRoom, payload);
      },
      onHeartBeat: heartbeat,
      onReconnect: retrying,
      onClose: (_) => retrying(),
    );
    _socket = socket;
    socket.connect();
  }

  @override
  void heartbeat() {
    final payload = CodedBufferWriter()
      ..writeField(
        1,
        PbFieldType.OU6,
        Int64(DateTime.now().millisecondsSinceEpoch),
      );
    _send(_heartbeat, payload);
  }

  void _send(int type, CodedBufferWriter payload) {
    final envelope = CodedBufferWriter()
      ..writeField(1, PbFieldType.OU3, type)
      ..writeField(3, PbFieldType.OY, payload.toBuffer());
    _socket?.sendMessage(envelope.toBuffer());
  }

  void _reset() {
    _ticketRequest?.cancel();
    _ticketRequest = null;
    _joinTimeout?.cancel();
    _joinTimeout = null;
    _joined = false;
    _socket?.close();
    _socket = null;
  }

  @override
  Future<void> stop() async {
    onReady = null;
    onClose = null;
    onMessage = null;
    _reset();
  }

  void _decodeMessage(dynamic data) {
    final bytes = data is ByteBuffer ? data.asUint8List() : data;
    if (bytes is! List<int> || bytes.length > _maxPayloadSize) return;
    try {
      final reader = CodedBufferReader(bytes);
      var type = 0;
      var compression = 0;
      List<int> payload = const [];
      while (!reader.isAtEnd()) {
        final tag = reader.readTag();
        switch (tag) {
          case 8:
            type = reader.readEnum();
          case 16:
            compression = reader.readEnum();
          case 26:
            payload = reader.readBytes();
          default:
            if (!reader.skipField(tag)) return;
        }
      }
      switch (type) {
        case _serverError:
          _reset();
          onClose?.call(_authorizationRejected);
        case _enterRoomAck:
          _markJoined();
        case _feed:
          if (compression == 2) {
            payload = gzip.decode(payload);
          } else if (compression != 0 && compression != 1) {
            return;
          }
          if (payload.isEmpty || payload.length > _maxPayloadSize) return;
          _markJoined();
          _decodeFeed(payload);
      }
    } on FormatException {
      // 忽略损坏的一帧。
    } on InvalidProtocolBufferException {
      // 忽略损坏的一帧。
    }
  }

  void _markJoined() {
    if (_joined) return;
    _joinTimeout?.cancel();
    _joinTimeout = null;
    _joined = true;
    onReady?.call();
  }

  void _decodeFeed(List<int> payload) {
    final reader = CodedBufferReader(payload);
    while (!reader.isAtEnd()) {
      final tag = reader.readTag();
      if (tag == 42) {
        final message = _decodeComment(reader.readBytes());
        if (message != null) onMessage?.call(message);
      } else if (!reader.skipField(tag)) {
        return;
      }
    }
  }

  LiveMessage? _decodeComment(List<int> payload) {
    final reader = CodedBufferReader(payload);
    var username = '';
    var message = '';
    var color = LiveMessageColor.white;
    var hidden = false;
    while (!reader.isAtEnd()) {
      final tag = reader.readTag();
      switch (tag) {
        case 18:
          username = _decodeUsername(reader.readBytes());
        case 26:
          message = reader.readString();
        case 50:
          final value = reader.readString().trim().replaceFirst('#', '');
          final rgb = value.length == 6 ? int.tryParse(value, radix: 16) : null;
          if (rgb != null && rgb >= 0) {
            color = LiveMessageColor.numberToColor(rgb);
          }
        case 56:
          hidden = reader.readEnum() == 2;
        default:
          if (!reader.skipField(tag)) return null;
      }
    }
    if (hidden || message.isEmpty) return null;
    return LiveMessage(
      type: LiveMessageType.chat,
      userName: username,
      message: message,
      color: color,
    );
  }

  String _decodeUsername(List<int> payload) {
    final reader = CodedBufferReader(payload);
    while (!reader.isAtEnd()) {
      final tag = reader.readTag();
      if (tag == 18) return reader.readString();
      if (!reader.skipField(tag)) break;
    }
    return '';
  }
}
