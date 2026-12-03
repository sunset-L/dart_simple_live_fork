import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/web_socket_util.dart';
import 'package:simple_live_core/src/scripts/douyin_sign.dart';

import 'proto/douyin.pb.dart';

class DouyinDanmakuArgs {
  final String webRid;
  final String roomId;

  /// 授权身份可延迟到 refresh 解析，此时初始值为空，不能直接用于握手。
  final String userId;
  final String cookie;

  /// 新连接前复核授权，避免缓存的房间详情继续使用旧账号身份。
  final Future<DouyinDanmakuArgs> Function()? refresh;

  DouyinDanmakuArgs({
    required this.webRid,
    required this.roomId,
    required this.userId,
    required this.cookie,
    this.refresh,
  });
  @override
  String toString() {
    return json.encode({
      "webRid": webRid,
      "roomId": roomId,
      "userId": userId,
      "cookie": cookie.isEmpty ? '' : '[REDACTED]',
    });
  }
}

class DouyinDanmaku implements LiveDanmaku {
  @override
  int heartbeatTime = 10 * 1000;

  @override
  Function(LiveMessage msg)? onMessage;
  @override
  Function(String msg)? onClose;
  @override
  Function()? onReady;
  String serverUrl = "wss://webcast3-ws-web-lq.douyin.com/webcast/im/push/v2/";
  late DouyinDanmakuArgs danmakuArgs;
  WebScoketUtils? webScoketUtils;
  int _startGeneration = 0;
  LiveRequestScope? _identityRequestScope;

  @override
  Future start(dynamic args) async {
    final generation = ++_startGeneration;
    _identityRequestScope?.cancel();
    var currentArgs = args as DouyinDanmakuArgs;
    final refresh = currentArgs.refresh;
    if (refresh != null) {
      final scope = LiveRequestScope();
      _identityRequestScope = scope;
      try {
        currentArgs = await scope.run(refresh);
      } on CoreError catch (error) {
        if (generation == _startGeneration) onClose?.call(error.message);
        return;
      } catch (_) {
        if (generation == _startGeneration) onClose?.call('抖音弹幕授权读取失败');
        return;
      } finally {
        if (identical(_identityRequestScope, scope)) {
          _identityRequestScope = null;
        }
      }
    }
    // stop 或更新一次 start 后，旧的异步身份解析不能再创建连接。
    if (generation != _startGeneration) return;
    danmakuArgs = currentArgs;
    var ts = DateTime.now().millisecondsSinceEpoch;
    final queryParameters = <String, String>{
      "app_name": "douyin_web",
      "version_code": "180800",
      "webcast_sdk_version": "1.3.0",
      "update_version_code": "1.3.0",
      "compress": "gzip",
      "cursor": "h-1_t_${ts}_r-1_d-1_u-1",
      "host": "https://live.douyin.com",
      "aid": "6383",
      "live_id": "1",
      "did_rule": "3",
      "debug": "false",
      "maxCacheMessageNumber": "20",
      "endpoint": "live_pc",
      "support_wrds": "1",
      "im_path": "/webcast/im/fetch/",
      "user_unique_id": danmakuArgs.userId,
      "device_platform": "web",
      "cookie_enabled": "true",
      "screen_width": "1920",
      "screen_height": "1080",
      "browser_language": "zh-CN",
      "browser_platform": "Win32",
      "browser_name": "Mozilla",
      "browser_version": DouyinSite.kDefaultUserAgent.replaceAll(
        "Mozilla/",
        "",
      ),
      "browser_online": "true",
      "tz_name": "Asia/Shanghai",
      "identity": "audience",
      "room_id": danmakuArgs.roomId,
      "heartbeatDuration": "0",
    };
    // URI query encoding is required: the signature can contain reserved
    // characters such as `#` and `+` that must not be treated as a fragment.
    queryParameters["signature"] = DouyinSign.getSignature(
      danmakuArgs.roomId,
      danmakuArgs.userId,
    );

    final uri = Uri.parse(
      serverUrl,
    ).replace(scheme: "wss", queryParameters: queryParameters);
    final url = uri.toString();
    final backupUrl = url.replaceFirst(
      "webcast3-ws-web-lq",
      "webcast5-ws-web-lf",
    );
    final socketHeaders = <String, dynamic>{
      "User-Agent": DouyinSite.kDefaultUserAgent,
      "Origin": "https://live.douyin.com",
    };
    final danmakuCookie = danmakuArgs.cookie.trim();
    if (danmakuCookie.isNotEmpty) {
      socketHeaders["Cookie"] = danmakuCookie;
    }

    webScoketUtils = WebScoketUtils(
      url: url,
      backupUrl: backupUrl,
      headers: socketHeaders,
      heartBeatTime: heartbeatTime,
      onMessage: (e) {
        decodeMessage(e);
      },
      onReady: () {
        onReady?.call();
        joinRoom(args);
      },
      onHeartBeat: () {
        heartbeat();
      },
      onReconnect: () {
        onClose?.call("与服务器断开连接，正在尝试重连");
      },
      onClose: (_) {
        // WebSocket 握手错误可能包含请求头，不向上游日志传递原始异常。
        onClose?.call("服务器连接失败");
      },
    );
    webScoketUtils?.connect();
  }

  @override
  void heartbeat() {
    var obj = PushFrame();
    obj.payloadType = 'hb';
    webScoketUtils?.sendMessage(obj.writeToBuffer());
  }

  void decodeMessage(args) {
    // CoreLog.i(args.toString());

    var wssPackage = PushFrame.fromBuffer(args);

    var logId = wssPackage.logId;
    var decompressed = gzip.decode(wssPackage.payload);
    var payloadPackage = Response.fromBuffer(decompressed);
    if (payloadPackage.needAck) {
      sendAck(logId, payloadPackage.internalExt);
      //return;
    }
    for (var msg in payloadPackage.messagesList) {
      if (msg.method == 'WebcastChatMessage') {
        unPackWebcastChatMessage(msg.payload);
      } else if (msg.method == 'WebcastRoomUserSeqMessage') {
        unPackWebcastRoomUserSeqMessage(msg.payload);
      }
    }
  }

  void unPackWebcastChatMessage(List<int> payload) {
    var chatMessage = ChatMessage.fromBuffer(payload);
    onMessage?.call(
      LiveMessage(
        type: LiveMessageType.chat,
        color: LiveMessageColor.white,
        //暂不知道具体怎么转换颜色
        // color: chatMessage.common.fullScreenTextColor.
        //     ? LiveMessageColor.white
        //     : LiveMessageColor.numberToColor(color),
        message: chatMessage.content,
        userName: chatMessage.user.nickName,
      ),
    );
  }

  void unPackWebcastRoomUserSeqMessage(List<int> payload) {
    var roomUserSeqMessage = RoomUserSeqMessage.fromBuffer(payload);

    onMessage?.call(
      LiveMessage(
        type: LiveMessageType.online,
        data: roomUserSeqMessage.totalUser.toInt(),
        color: LiveMessageColor.white,
        message: "",
        userName: "",
      ),
    );
  }

  void sendAck(var logId, String internalExt) {
    var obj = PushFrame();
    obj.payloadType = 'ack';
    obj.logId = logId;
    obj.payloadType = internalExt;
    webScoketUtils?.sendMessage(obj.writeToBuffer());
  }

  void joinRoom(args) {
    var obj = PushFrame();
    obj.payloadType = 'hb';
    webScoketUtils?.sendMessage(obj.writeToBuffer());
  }

  @override
  Future stop() async {
    _startGeneration++;
    _identityRequestScope?.cancel();
    _identityRequestScope = null;
    onMessage = null;
    onClose = null;
    webScoketUtils?.close();
  }
}
