/// 房间号沿用平台原格式；抖音额外接受 Core 搜索返回的用户引用。
bool isValidRoomIdentifier(String siteId, String roomId) {
  if (siteId == 'kuaishou') {
    return RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(roomId);
  }
  return RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(roomId) ||
      (siteId == 'douyin' &&
          RegExp(r'^douyin-user:[A-Za-z0-9_-]{1,100}$').hasMatch(roomId));
}
