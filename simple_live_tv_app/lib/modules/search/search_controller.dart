import 'package:flutter/widgets.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';
import 'package:simple_live_tv_app/app/app_error.dart';
import 'package:simple_live_tv_app/app/app_focus_node.dart';
import 'package:simple_live_tv_app/app/constant.dart';
import 'package:simple_live_tv_app/app/controller/base_controller.dart';
import 'package:simple_live_tv_app/app/sites.dart';
import 'package:simple_live_tv_app/services/douyin_account_service.dart';
import 'package:simple_live_tv_app/services/kuaishou_account_service.dart';

/// 搜索独立维护服务端分页与请求代次，不改变其他 TV 列表的加载规则。
abstract class SearchController<T> extends BasePageController<T> {
  SearchController(this.keyword);

  final String keyword;
  final siteId = Constant.kBiliBili.obs;
  Site site = Sites.allSites[Constant.kBiliBili]!;

  /// 刷新失败时仍展示原列表，卡片导航必须使用这批结果所属的平台。
  Site resultSite = Sites.allSites[Constant.kBiliBili]!;
  final backFocusNode = AppFocusNode();
  final refreshFocusNode = AppFocusNode();
  final loadMoreFocusNode = AppFocusNode();
  final siteFocusNodes = {
    for (final site in Sites.supportSites) site.id: AppFocusNode(),
  };

  int _requestRevision = 0;
  bool _needsRefresh = true;
  String? _refreshSiteId;
  Future<void>? _refreshFuture;

  @override
  void onInit() {
    super.onInit();
    scrollController.addListener(_scrollListener);
    refreshData();
  }

  void _scrollListener() {
    if (!scrollController.hasClients ||
        !canLoadMore.value ||
        errorMsg.value.isNotEmpty) {
      return;
    }
    if (scrollController.position.pixels >=
        scrollController.position.maxScrollExtent - 100.w) {
      loadData();
    }
  }

  void setSite(String id) {
    site = Sites.allSites[id]!;
    siteId.value = id;
    refreshData();
  }

  @override
  Future<void> refreshData() {
    if (isClosed) return Future<void>.value();
    // 同平台重复刷新复用首屏请求；切换平台可立即发起新一轮搜索。
    if (_refreshFuture != null && _refreshSiteId == site.id) {
      return _refreshFuture!;
    }
    final revision = ++_requestRevision;
    _needsRefresh = true;
    canLoadMore.value = false;
    _refreshSiteId = site.id;
    return _refreshFuture =
        _loadPage(site, 1, revision, replace: true).whenComplete(() {
      if (revision == _requestRevision) {
        _refreshFuture = null;
        _refreshSiteId = null;
      }
    });
  }

  @override
  Future<void> loadData() {
    if (loadding.value || isClosed) return Future<void>.value();
    if (_needsRefresh) return refreshData();
    if (!canLoadMore.value) return Future<void>.value();
    return _loadPage(site, currentPage, _requestRevision, replace: false);
  }

  Future<void> _loadPage(Site requestSite, int page, int revision,
      {required bool replace}) async {
    loadding.value = true;
    pageLoadding.value = list.isEmpty;
    pageError.value = false;
    pageEmpty.value = false;
    notLogin.value = false;
    errorMsg.value = '';
    try {
      if (requestSite.id == Constant.kDouyin &&
          !DouyinAccountService.instance.searchAuthEnabled) {
        throw AppError('请在手机端登录抖音并启用搜索授权，再同步账号到 TV 后重试');
      }
      if (requestSite.id == Constant.kKuaishou &&
          KuaishouAccountService.instance.authorization.issue != null) {
        throw AppError(KuaishouAccountService.syncHint);
      }
      final result = await searchPage(requestSite, page);
      if (!_isCurrent(revision)) {
        _disposeItems(result.items);
        return;
      }
      final focusNewItems =
          replace || list.isEmpty || loadMoreFocusNode.hasFocus;
      final focusIndex = replace ? 0 : list.length;
      if (replace) {
        final previous = list.toList();
        resultSite = requestSite;
        list.assignAll(result.items);
        if (scrollController.hasClients) scrollController.jumpTo(0);
        // 旧卡片先离开 Widget 树，再释放其遥控焦点。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _disposeItems(previous);
        });
      } else {
        list.addAll(result.items);
      }
      // 成功页即使映射后为空也已消费服务端游标，必须推进页码。
      currentPage = page + 1;
      _needsRefresh = false;
      canLoadMore.value = result.hasMore;
      pageEmpty.value = list.isEmpty && !result.hasMore;
      if (focusNewItems) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_isCurrent(revision)) return;
          if (focusIndex < list.length) {
            focusNodeOf(list[focusIndex]).requestFocus();
          } else if (canLoadMore.value) {
            loadMoreFocusNode.requestFocus();
          } else if (list.isNotEmpty) {
            focusNodeOf(list.last).requestFocus();
          } else {
            refreshFocusNode.requestFocus();
          }
        });
      }
    } catch (e) {
      if (!_isCurrent(revision)) return;
      errorMsg.value = exceptionToString(e);
      handleError(e, showPageError: list.isEmpty);
      // 保留原列表和页码。刷新失败后只能重试首屏，不能接续旧游标。
    } finally {
      if (_isCurrent(revision)) {
        loadding.value = false;
        pageLoadding.value = false;
      }
    }
  }

  bool _isCurrent(int revision) => !isClosed && revision == _requestRevision;

  @override
  String exceptionToString(Object exception) {
    final message = super.exceptionToString(exception);
    if (site.id == Constant.kKuaishou && message.contains('请在账号设置中重新登录')) {
      return KuaishouAccountService.syncHint;
    }
    return message
        .replaceAll(
          '请到“账号管理”的“抖音直播”完成网页登录并启用搜索授权后重试',
          '请在手机端“账号管理 → 抖音直播”登录并启用搜索授权，再同步账号到 TV 后重试',
        )
        .replaceAll(
          '请到“账号管理”的“抖音直播”重新登录',
          '请在手机端重新登录抖音并同步账号到 TV 后重试',
        );
  }

  Future<({List<T> items, bool hasMore})> searchPage(Site site, int page);

  AppFocusNode focusNodeOf(T item);

  void _disposeItems(Iterable<T> items) {
    for (final item in items) {
      focusNodeOf(item).dispose();
    }
  }

  @override
  void onClose() {
    _requestRevision++;
    scrollController.removeListener(_scrollListener);
    scrollController.dispose();
    easyRefreshController.dispose();
    _disposeItems(list);
    backFocusNode.dispose();
    refreshFocusNode.dispose();
    loadMoreFocusNode.dispose();
    for (final focusNode in siteFocusNodes.values) {
      focusNode.dispose();
    }
    super.onClose();
  }
}
