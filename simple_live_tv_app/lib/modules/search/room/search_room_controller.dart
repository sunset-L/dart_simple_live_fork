import 'package:simple_live_tv_app/app/app_focus_node.dart';
import 'package:simple_live_tv_app/app/sites.dart';
import 'package:simple_live_tv_app/modules/hot_live/hot_live_controller.dart';
import 'package:simple_live_tv_app/modules/search/search_controller.dart';

class SearchRoomController extends SearchController<LiveRoomItemExt> {
  SearchRoomController(super.keyword);

  @override
  Future<({List<LiveRoomItemExt> items, bool hasMore})> searchPage(
      Site site, int page) async {
    final result = await site.liveSite.searchRooms(keyword, page: page);
    return (
      items: result.items
          .map((e) => LiveRoomItemExt(
                roomId: e.roomId,
                title: e.title,
                cover: e.cover,
                userName: e.userName,
                online: e.online,
              ))
          .toList(),
      hasMore: result.hasMore,
    );
  }

  @override
  AppFocusNode focusNodeOf(LiveRoomItemExt item) => item.focusNode;
}
