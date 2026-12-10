import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/routes/route_path.dart';
import 'package:simple_live_app/services/douyin_account_service.dart';
import 'package:simple_live_app/services/kuaishou_account_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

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

  bool get needsSearchAuthorization =>
      site.id == Constant.kDouyin || site.id == Constant.kKuaishou;

  bool get _searchAuthorizationReady => switch (site.id) {
        Constant.kDouyin =>
          DouyinAccountService.instance.searchAuthorizationReady,
        Constant.kKuaishou => KuaishouAccountService.instance.isAuthorized,
        _ => true,
      };

  String get searchAuthorizationHint => switch (site.id) {
        Constant.kDouyin => _searchAuthorizationReady
            ? '已启用搜索授权，使用 API 搜索主播和直播间'
            : '请到账号管理完成抖音网页登录授权，并启用搜索授权',
        Constant.kKuaishou =>
          _searchAuthorizationReady ? '已保存快手授权，可搜索主播和直播间' : '请到账号管理登录快手后搜索',
        _ => '',
      };

  @override
  void onInit() {
    super.onInit();
    if (site.id == Constant.kDouyin) {
      final service = DouyinAccountService.instance;
      _authorizationWorker = everAll([
        service.searchAuthEnabled,
        service.authorizationRevision,
      ], _refreshForAuthorization);
    } else if (site.id == Constant.kKuaishou) {
      _authorizationWorker = ever(
        KuaishouAccountService.instance.authorizationRevision,
        _refreshForAuthorization,
      );
    }
  }

  void _refreshForAuthorization(Object? _) {
    // 账号变更后废弃旧结果和分页请求。
    clear();
    if (keyword.isNotEmpty) refreshData();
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
    canLoadMore.value = _hasMore;
    // 搜索接口有下一页时，允许继续加载被过滤后的空页。
    if (_hasMore) pageEmpty.value = false;
  }

  @override
  bool shouldAdvancePage(List result) =>
      _hasMore || super.shouldAdvancePage(result);

  bool _hasNextSearchPage(bool hasMore, List items) => switch (site.id) {
        Constant.kDouyin || Constant.kKuaishou => hasMore,
        Constant.kBiliBili => items.isNotEmpty,
        _ => items.isNotEmpty && hasMore,
      };

  @override
  Future<List> getData(int page, int pageSize) async {
    if (keyword.isEmpty) return [];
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

  @override
  void handleError(Object exception, {bool showPageError = false}) {
    if (exception is DouyinSearchVerificationRequired) {
      _hasMore = false;
      canLoadMore.value = false;
    }
    super.handleError(exception, showPageError: showPageError);
  }

  @override
  String exceptionToString(Object exception) {
    if (exception is DouyinSearchVerificationRequired) {
      return '抖音要求验证，暂时无法完成搜索，请稍后重试';
    }
    return super.exceptionToString(exception);
  }

  Future<void> openAccount() async {
    if (!needsSearchAuthorization || openingAccount.value) return;
    final revision = _queryRevision;
    openingAccount.value = true;
    try {
      await Get.toNamed(RoutePath.kSettingsAccount);
      if (isClosed || revision != _queryRevision || keyword.isEmpty) return;
      if (_searchAuthorizationReady) await refreshData();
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
