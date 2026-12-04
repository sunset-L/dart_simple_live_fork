import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/routes/route_path.dart';
import 'package:simple_live_app/services/douyin_account_service.dart';

class SearchListController extends BasePageController {
  String keyword = '';

  /// 搜索模式，0=直播间，1=主播
  var searchMode = 0.obs;
  final openingAccount = false.obs;
  final Site site;
  bool _hasMore = true;
  int _queryRevision = 0;
  int? _refreshRevision;
  Future<void>? _refreshFuture;

  Worker? _authorizationWorker;

  SearchListController(this.site);

  @override
  void onInit() {
    super.onInit();
    if (site.id == Constant.kDouyin) {
      final service = DouyinAccountService.instance;
      _authorizationWorker = everAll([
        service.searchAuthEnabled,
        service.authorizationRevision,
      ], (_) {
        // 切换授权或更新账号后废弃旧结果、旧请求，避免混入上一账号的分页。
        clear();
        if (keyword.isNotEmpty) refreshData();
      });
    }
  }

  @override
  Future refreshData() {
    if (keyword.isEmpty) return Future<void>.value();
    // 同一轮搜索的刷新共用在途请求；切换关键词、模式或账号后允许新请求。
    if (_refreshRevision == _queryRevision && _refreshFuture != null) {
      return _refreshFuture!;
    }
    final revision = ++_queryRevision;
    _hasMore = false;
    canLoadMore.value = false;
    _refreshRevision = revision;
    return _refreshFuture = _refreshData(revision);
  }

  Future<void> _refreshData(int revision) async {
    try {
      await super.refreshData();
      if (revision == _queryRevision && !isClosed) {
        _updatePaginationState();
      }
    } finally {
      if (_refreshRevision == revision) {
        _refreshRevision = null;
        _refreshFuture = null;
      }
    }
  }

  @override
  Future loadData() async {
    if (!_hasMore) return;
    final revision = _queryRevision;
    await super.loadData();
    if (revision == _queryRevision && !isClosed) {
      _updatePaginationState();
    }
  }

  void _updatePaginationState() {
    final isDouyin = site.id == Constant.kDouyin;
    canLoadMore.value = _hasMore && (isDouyin || list.isNotEmpty);
    // 抖音可能整页都被过滤，但服务端仍有下一页，不能显示终止空态。
    if (isDouyin && _hasMore) pageEmpty.value = false;
  }

  @override
  bool shouldAdvancePage(List result) =>
      site.id == Constant.kDouyin || super.shouldAdvancePage(result);

  bool _hasNextSearchPage(bool hasMore, List items) {
    if (site.id == Constant.kDouyin) return hasMore;
    return items.isNotEmpty && (site.id == Constant.kBiliBili || hasMore);
  }

  @override
  Future<List> getData(int page, int pageSize) async {
    if (keyword.isEmpty) return [];
    if (site.id == Constant.kDouyin) {
      DouyinAccountService.instance.requireSearchAuthorization();
    }
    if (page > 1 && !_hasMore) return [];
    final revision = _queryRevision;
    if (searchMode.value == 1) {
      final result = await site.liveSite.searchAnchors(keyword, page: page);
      if (revision == _queryRevision) {
        _hasMore = _hasNextSearchPage(result.hasMore, result.items);
      }
      return result.items;
    }
    final result = await site.liveSite.searchRooms(keyword, page: page);
    if (revision == _queryRevision) {
      _hasMore = _hasNextSearchPage(result.hasMore, result.items);
    }
    return result.items;
  }

  Future<void> openDouyinAccount() async {
    if (site.id != Constant.kDouyin || openingAccount.value) return;
    final revision = _queryRevision;
    openingAccount.value = true;
    try {
      await Get.toNamed(RoutePath.kSettingsAccount);
      if (isClosed || revision != _queryRevision || keyword.isEmpty) return;
      if (DouyinAccountService.instance.searchAuthorizationReady) {
        await refreshData();
      }
    } finally {
      if (!isClosed) openingAccount.value = false;
    }
  }

  void clear() {
    _queryRevision++;
    invalidatePageRequests();
    _hasMore = false;
    pageEmpty.value = false;
    pageError.value = false;
    canLoadMore.value = false;
    list.clear();
  }

  @override
  void onClose() {
    _authorizationWorker?.dispose();
    super.onClose();
  }
}
