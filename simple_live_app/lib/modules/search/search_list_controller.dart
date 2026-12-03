import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/search/douyin/douyin_web_search_page.dart';
import 'package:simple_live_app/routes/app_navigation.dart';
import 'package:simple_live_core/simple_live_core.dart';

class SearchListController extends BasePageController {
  String keyword = '';

  /// 搜索模式，0=直播间，1=主播
  var searchMode = 0.obs;
  final openingWebSearch = false.obs;
  final Site site;
  bool _hasMore = true;
  List<dynamic>? _webResults;
  int _queryRevision = 0;

  SearchListController(this.site);

  @override
  Future refreshData() async {
    if (keyword.isEmpty) return;
    final revision = _queryRevision;
    await super.refreshData();
    if (revision == _queryRevision && !isClosed) {
      canLoadMore.value = _hasMore && list.isNotEmpty;
    }
  }

  @override
  Future loadData() async {
    if (!_hasMore) return;
    final revision = _queryRevision;
    await super.loadData();
    if (revision == _queryRevision && !isClosed) {
      canLoadMore.value = _hasMore && list.isNotEmpty;
    }
  }

  @override
  Future<List> getData(int page, int pageSize) async {
    if (keyword.isEmpty) return [];
    final imported = _webResults;
    if (page == 1 && imported != null) {
      _webResults = null;
      // 网页可能已加载多页，不能再混入接口的第二页；刷新可重新请求接口。
      _hasMore = false;
      return imported;
    }
    if (page > 1 && !_hasMore) return [];
    final revision = _queryRevision;
    if (searchMode.value == 1) {
      final result = await site.liveSite.searchAnchors(keyword, page: page);
      if (revision == _queryRevision) {
        _hasMore = site.id != Constant.kDouyin || result.hasMore;
      }
      return result.items;
    }
    final result = await site.liveSite.searchRooms(keyword, page: page);
    if (revision == _queryRevision) {
      _hasMore = site.id != Constant.kDouyin || result.hasMore;
    }
    return result.items;
  }

  Future<void> openWebSearch() async {
    if (site.id != Constant.kDouyin || openingWebSearch.value) return;
    if (keyword.trim().isEmpty) return;
    final revision = _queryRevision;
    final query = keyword;
    final mode = searchMode.value;
    openingWebSearch.value = true;
    try {
      final result =
          await Get.to<DouyinWebSearchResult>(() => DouyinWebSearchPage(
                keyword: query,
                anchors: mode == 1,
                site: site.liveSite as DouyinSite,
              ));
      if (isClosed || revision != _queryRevision || result == null) return;
      if (result.selectedRoomId != null) {
        AppNavigator.toLiveRoomDetail(
            site: site, roomId: result.selectedRoomId!);
        return;
      }
      if (result.items.isNotEmpty) _webResults = result.items;
      await refreshData();
    } finally {
      if (!isClosed) openingWebSearch.value = false;
    }
  }

  void clear() {
    _queryRevision++;
    _hasMore = true;
    _webResults = null;
    pageEmpty.value = false;
    pageError.value = false;
    list.clear();
  }
}
