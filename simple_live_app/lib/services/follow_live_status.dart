import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_core/simple_live_core.dart';

/// 同时刷新房间展示资料和直播状态，封面复用本次房间请求。
Future<LiveRoomProfile> fetchFollowLiveStatus(
  LiveSite site,
  String roomId,
) async {
  try {
    return await site.getRoomProfile(roomId: roomId);
  } catch (error) {
    Log.logPrint(error);
    // 房间资料获取失败时，仍尝试刷新直播状态。
    final status = await site
        .getLiveStatus(roomId: roomId)
        .timeout(const Duration(seconds: 25));
    return LiveRoomProfile(status: status);
  }
}
