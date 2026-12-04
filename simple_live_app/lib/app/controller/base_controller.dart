import 'dart:async';

import 'package:flutter/widgets.dart';

import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/widgets/scroll_to_top.dart';

import 'package:flutter_easyrefresh/easy_refresh.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';

class BaseController extends GetxController {
  /// 加载中，更新页面
  var pageLoadding = false.obs;

  /// 加载中,不会更新页面
  var loadding = false;

  /// 空白页面
  var pageEmpty = false.obs;

  /// 页面错误
  var pageError = false.obs;

  /// 未登录
  var notLogin = false.obs;

  /// 错误信息
  var errorMsg = "".obs;

  /// 显示错误
  /// * [msg] 错误信息
  /// * [showPageError] 显示页面错误
  /// * 只在第一页加载错误时showPageError=true，后续页加载错误时使用Toast弹出通知
  void handleError(Object exception, {bool showPageError = false}) {
    Log.e(exception.toString(), StackTrace.current);
    var msg = exceptionToString(exception);

    if (showPageError) {
      pageError.value = true;
      errorMsg.value = msg;
    } else {
      SmartDialog.showToast(exceptionToString(msg));
    }
  }

  String exceptionToString(Object exception) {
    return exception.toString().replaceAll("Exception:", "");
  }

  void onLogin() {}
  void onLogout() {}
}

class BasePageController<T> extends BaseController {
  final ScrollController scrollController = ScrollController();
  final EasyRefreshController easyRefreshController = EasyRefreshController();
  int currentPage = 1;
  int count = 0;
  int maxPage = 0;
  int pageSize = 24;
  var canLoadMore = false.obs;
  var list = <T>[].obs;

  int _requestRevision = 0;

  /// 废弃在途分页请求，旧响应不能再修改列表或加载状态。
  void invalidatePageRequests() {
    _requestRevision++;
    loadding = false;
    pageLoadding.value = false;
  }

  /// 默认仅非空结果推进页码，子类可按接口分页语义覆盖。
  bool shouldAdvancePage(List<T> result) => result.isNotEmpty;
  Future refreshData() => _loadPage(1, refresh: true);

  Future loadData() => _loadPage(currentPage);

  Future<void> _loadPage(int page, {bool refresh = false}) async {
    if (loadding && !refresh) return;
    // 刷新保留现有列表，并使仍在途的旧请求失效。
    final revision = refresh ? ++_requestRevision : _requestRevision;
    loadding = true;
    try {
      pageError.value = false;
      pageEmpty.value = false;
      notLogin.value = false;
      pageLoadding.value = page == 1 && list.isEmpty;

      final result = await getData(page, pageSize);
      if (revision != _requestRevision) return;
      // 用请求页码决定替换或追加，成功后再更新下一页。
      if (page == 1) {
        list.assignAll(result);
      } else {
        list.addAll(result);
      }
      currentPage = shouldAdvancePage(result) ? page + 1 : page;
      canLoadMore.value = result.isNotEmpty;
      pageEmpty.value = list.isEmpty;
    } catch (e) {
      if (revision == _requestRevision) {
        handleError(e, showPageError: list.isEmpty);
      }
    } finally {
      if (revision == _requestRevision) {
        loadding = false;
        pageLoadding.value = false;
      }
    }
  }

  @override
  void onClose() {
    _requestRevision++;
    super.onClose();
  }

  Future<List<T>> getData(int page, int pageSize) async {
    return [];
  }

  void scrollToTop() => scrollControllerToTop(scrollController);

  void scrollToTopOrRefresh() {
    if (!scrollController.hasClients) return;
    if (scrollController.offset > 0) {
      scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 200),
        curve: Curves.linear,
      );
    } else {
      easyRefreshController.callRefresh();
    }
  }
}
