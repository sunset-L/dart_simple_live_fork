import 'dart:async';

import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/models/db/history.dart';

class DBService extends GetxService {
  static DBService get instance => Get.find<DBService>();
  static const int _maxHistoryCount = 50;
  late Box<History> historyBox;
  late Box<FollowUser> followBox;

  Future<void> init() async {
    final (history, follows) = await (
      Hive.openBox<History>("History"),
      Hive.openBox<FollowUser>("FollowUser"),
    ).wait;
    historyBox = history;
    followBox = follows;
    await _trimHistory();
  }

  bool getFollowExist(String id) {
    return followBox.containsKey(id);
  }

  List<FollowUser> getFollowList() {
    return followBox.values.toList();
  }

  Future addFollow(FollowUser follow) async {
    await followBox.put(follow.id, follow);
  }

  Future deleteFollow(String id) async {
    await followBox.delete(id);
  }

  History? getHistory(String id) {
    if (historyBox.containsKey(id)) {
      return historyBox.get(id);
    }
    return null;
  }

  Future<void> recordRoomVisit({
    required String siteId,
    required String roomId,
    required String userName,
    required String avatar,
  }) {
    final id = '${siteId}_$roomId';
    final previous = getHistory(id);
    return addOrUpdateHistory(History(
      id: id,
      roomId: roomId,
      siteId: siteId,
      userName: previous?.userName ?? userName,
      face: Utils.usableImageUrl(avatar) ?? previous?.face ?? '',
      updateTime: DateTime.now(),
    ));
  }

  Future<void> addOrUpdateHistory(History history) async {
    await historyBox.put(history.id, history);
    await _trimHistory();
  }

  /// 启动和每次写入（包括同步恢复）后，只保留最近更新的 50 条记录。
  Future<void> _trimHistory() async {
    if (historyBox.length <= _maxHistoryCount) return;

    final expiredIds = getHistores()
        .skip(_maxHistoryCount)
        .map((history) => history.id)
        .toList();
    await historyBox.deleteAll(expiredIds);
  }

  /// 读取已保留的全部历史，按更新时间倒序；不在读取时修改存储或刷新列表。
  List<History> getHistores() {
    var his = historyBox.values.toList();
    his.sort((a, b) => b.updateTime.compareTo(a.updateTime));
    return his;
  }
}
