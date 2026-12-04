import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_tv_app/app/app_focus_node.dart';
import 'package:simple_live_tv_app/app/sites.dart';
import 'package:simple_live_tv_app/modules/search/search_controller.dart';

class SearchAnchorController extends SearchController<LiveAnchorItemExt> {
  SearchAnchorController(super.keyword);

  @override
  Future<({List<LiveAnchorItemExt> items, bool hasMore})> searchPage(
      Site site, int page) async {
    final result = await site.liveSite.searchAnchors(keyword, page: page);
    return (
      items: result.items
          .map((e) => LiveAnchorItemExt(
                roomId: e.roomId,
                avatar: e.avatar,
                liveStatus: e.liveStatus,
                userName: e.userName,
                online: e.online,
              ))
          .toList(),
      hasMore: result.hasMore,
    );
  }

  @override
  AppFocusNode focusNodeOf(LiveAnchorItemExt item) => item.focusNode;
}

class LiveAnchorItemExt extends LiveAnchorItem {
  LiveAnchorItemExt({
    required super.roomId,
    required super.avatar,
    required super.liveStatus,
    required super.userName,
    super.online,
  });

  final AppFocusNode focusNode = AppFocusNode();
}
