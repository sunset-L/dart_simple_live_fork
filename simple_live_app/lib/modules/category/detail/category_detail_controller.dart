import 'package:simple_live_app/app/controller/room_list_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_core/simple_live_core.dart';

class CategoryDetailController extends RoomListController {
  final LiveSubCategory subCategory;
  CategoryDetailController({
    required Site site,
    required this.subCategory,
  }) : super(site);

  @override
  Future<LiveCategoryResult> getRoomPage(int page) {
    return site.liveSite.getCategoryRooms(subCategory, page: page);
  }
}
