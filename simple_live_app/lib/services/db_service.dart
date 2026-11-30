import 'dart:async';

import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/models/db/history.dart';

class DBService extends GetxService {
  static DBService get instance => Get.find<DBService>();
  late Box<History> historyBox;
  late Box<FollowUser> followBox;

  Future<void> init() async {
    final (history, follows) = await (
      Hive.openBox<History>("History"),
      Hive.openBox<FollowUser>("FollowUser"),
    ).wait;
    historyBox = history;
    followBox = follows;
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

  Future addOrUpdateHistory(History history) async {
    await historyBox.put(history.id, history);
  }

  /// 读取全部历史，按更新时间倒序。
  ///
  /// 【不要在这里做条数裁剪】
  /// 「我的 - 历史」页面需要完整记录，WebDAV 备份、局域网同步也要搬全量。
  /// 只有播放器全屏那个弹窗才限 20 条 —— 那是显示层的取舍，
  /// 放在 [PlayerRoomListPanel] 里，不要污染数据层。
  List<History> getHistores() {
    var his = historyBox.values.toList();
    his.sort((a, b) => b.updateTime.compareTo(a.updateTime));
    return his;
  }
}
