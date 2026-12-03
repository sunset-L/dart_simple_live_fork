import 'live_room_detail.dart';

/// 房间展示资料，不包含播放线路、签名或弹幕连接信息。
class LiveRoomProfile {
  final bool status;
  final String cover;
  final String title;
  final String userName;
  final String userAvatar;
  final int online;

  /// 开播时间，沿用 LiveRoomDetail.showTime 的平台格式；未知时为 null。
  final String? showTime;

  const LiveRoomProfile({
    required this.status,
    this.cover = '',
    this.title = '',
    this.userName = '',
    this.userAvatar = '',
    this.online = 0,
    this.showTime,
  });

  factory LiveRoomProfile.fromDetail(LiveRoomDetail detail) {
    return LiveRoomProfile(
      status: detail.status,
      cover: detail.cover,
      title: detail.title,
      userName: detail.userName,
      userAvatar: detail.userAvatar,
      online: detail.online,
      showTime: detail.showTime,
    );
  }
}
