import 'package:simple_live_app/app/controller/room_list_controller.dart';
import 'package:simple_live_core/simple_live_core.dart';

class HomeListController extends RoomListController {
  HomeListController(super.site);

  @override
  Future<LiveCategoryResult> getRoomPage(int page) {
    return site.liveSite.getRecommendRooms(page: page);
  }
}
