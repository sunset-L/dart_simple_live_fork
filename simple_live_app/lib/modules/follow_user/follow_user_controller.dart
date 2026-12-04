// ignore_for_file: invalid_use_of_protected_member

import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/app/event_bus.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/modules/mine/history/history_controller.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/services/local_storage_service.dart';

enum FollowFilter {
  all('0', '全部'),
  live('1', '直播中'),
  offline('2', '未开播'),
  history('__watch_history__', '观看记录');

  const FollowFilter(this.id, this.label);

  final String id;
  final String label;
}

class FollowUserController extends BasePageController<FollowUser> {
  StreamSubscription<dynamic>? onUpdatedIndexedStream;
  StreamSubscription<dynamic>? onUpdatedListStream;

  final gridMode = false.obs;
  final filterMode = FollowFilter.all.obs;
  List<FollowFilter> get pageFilters => FollowFilter.values;
  bool get isHistorySelected => filterMode.value == FollowFilter.history;

  static const String _historyControllerTag = 'follow-watch-history';
  late final HistoryController historyController;

  final PageController filterPageController = PageController(keepPage: false);
  final filterUsers = <FollowFilter, List<FollowUser>>{}.obs;
  List<FollowUser> nonOfflineUsers = const [];
  final Map<FollowFilter,
          ({VoidCallback scrollToTop, VoidCallback scrollToTopOrRefresh})>
      _filterScrollActions = {};
  FollowFilter? _pendingScrollToTop;
  FollowFilter? _targetFilter;
  int _pageTransition = 0;

  int get selectedFilterIndex => filterMode.value.index;

  @override
  void onInit() {
    gridMode.value =
        LocalStorageService.instance.getValue('FollowGridMode', false);
    historyController = Get.put(
      HistoryController(refreshOnChanges: false),
      tag: _historyControllerTag,
    );
    onUpdatedIndexedStream = EventBus.instance.listen(
      EventBus.kBottomNavigationBarClicked,
      (index) {
        if (index == 1) {
          if (isHistorySelected) {
            setFilterMode(FollowFilter.all);
          } else {
            scrollToTopOrRefresh();
          }
        }
      },
    );
    onUpdatedListStream =
        FollowService.instance.updatedListStream.listen((event) {
      filterData();
    });
    filterData();
    super.onInit();
  }

  @override
  void onReady() {
    super.onReady();
    if (!isClosed) {
      refreshData();
    }
  }

  @override
  Future refreshData() async {
    await FollowService.instance.loadData();
    filterData();
    await super.refreshData();
  }

  @override
  Future<List<FollowUser>> getData(int page, int pageSize) async {
    if (page > 1 || isHistorySelected) return [];
    return usersForFilter(filterMode.value);
  }

  void filterData() {
    final service = FollowService.instance;
    final offline = service.notLiveList.toSet();
    nonOfflineUsers =
        service.followList.where((user) => !offline.contains(user)).toList();
    // 各页读取独立快照，拖动过程中相邻页能同时显示正确的筛选结果。
    filterUsers.value = {
      FollowFilter.all: service.followList.toList(),
      FollowFilter.live: service.liveList.toList(),
      FollowFilter.offline: service.notLiveList.toList(),
    };
    _updateSelectedList();
  }

  List<FollowUser> usersForFilter(FollowFilter filter) =>
      filterUsers[filter] ?? [];

  void _updateSelectedList() {
    if (isHistorySelected) {
      list.clear();
      pageEmpty.value = false;
      return;
    }
    list.assignAll(usersForFilter(filterMode.value));
    pageEmpty.value = list.isEmpty;
  }

  void setFilterMode(FollowFilter filter, {bool scrollToTop = false}) {
    if (scrollToTop) {
      _pendingScrollToTop = filter;
    } else if (_pendingScrollToTop != filter) {
      _pendingScrollToTop = null;
    }
    _selectFilter(filter);
    if (_pendingScrollToTop == filter) {
      this.scrollToTop();
    }
    if (!filterPageController.hasClients) {
      return;
    }
    final transition = ++_pageTransition;
    _targetFilter = filter;
    filterPageController
        .animateToPage(
      selectedFilterIndex,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    )
        .whenComplete(() {
      if (isClosed || transition != _pageTransition) {
        return;
      }
      _targetFilter = null;
      if (filterPageController.hasClients) {
        onFilterPageChanged(filterPageController.page!.round());
      }
      if (_pendingScrollToTop == filter) {
        this.scrollToTop();
      }
    });
  }

  void onFilterPageChanged(int index) {
    if (index < 0 || index >= pageFilters.length) {
      return;
    }
    final filter = pageFilters[index];
    // 点击远处筛选项时，动画路过的中间页不改变目标项的高亮。
    if (_targetFilter != null && _targetFilter != filter) {
      return;
    }
    if (_pendingScrollToTop != filter) {
      cancelPendingScrollToTop();
    }
    _selectFilter(filter);
  }

  void _selectFilter(FollowFilter filter) {
    final enteringHistory =
        filter == FollowFilter.history && !isHistorySelected;
    filterMode.value = filter;
    _updateSelectedList();
    if (enteringHistory) {
      unawaited(historyController.refreshData());
    }
  }

  void onPageSelected() {
    if (isHistorySelected) {
      unawaited(historyController.refreshData());
    }
  }

  void cancelPendingScrollToTop() {
    _pendingScrollToTop = null;
  }

  void onFilterDragStarted() {
    cancelPendingScrollToTop();
    _pageTransition++;
    _targetFilter = null;
    if (filterPageController.hasClients) {
      onFilterPageChanged(filterPageController.page!.round());
    }
  }

  void registerFilterScrollAction(
    FollowFilter filter,
    VoidCallback action, {
    required VoidCallback scrollToTop,
  }) {
    _filterScrollActions[filter] = (
      scrollToTop: scrollToTop,
      scrollToTopOrRefresh: action,
    );
    if (_pendingScrollToTop == filter) {
      this.scrollToTop();
    }
  }

  void unregisterFilterScrollAction(FollowFilter filter) {
    _filterScrollActions.remove(filter);
  }

  @override
  void scrollToTop() {
    final filter = filterMode.value;
    _pendingScrollToTop = filter;
    // 双击的第二次单击仍会切页；等本帧结束后再回顶，兼容尚未挂载的目标页。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (isClosed ||
          filterMode.value != filter ||
          _pendingScrollToTop != filter) {
        return;
      }
      if (filter == FollowFilter.history) {
        if (!historyController.scrollController.hasClients) return;
        historyController.scrollToTop();
      } else {
        final action = _filterScrollActions[filter];
        if (action == null) return;
        action.scrollToTop();
      }
      _pendingScrollToTop = null;
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void scrollToTopOrRefresh() {
    if (isHistorySelected) {
      final scroll = historyController.scrollController;
      if (scroll.hasClients && scroll.offset > 0) {
        scroll.animateTo(0,
            duration: const Duration(milliseconds: 200), curve: Curves.linear);
      } else {
        historyController.refreshData();
      }
      return;
    }
    final action = _filterScrollActions[filterMode.value];
    if (action != null) {
      action.scrollToTopOrRefresh();
    } else {
      refreshData();
    }
  }

  void switchFilter(int offset) {
    final nextIndex = selectedFilterIndex + offset;
    if (nextIndex < 0 || nextIndex >= pageFilters.length) {
      return;
    }
    setFilterMode(pageFilters[nextIndex]);
  }

  Future<void> toggleGridMode() async {
    final enabled = !gridMode.value;
    gridMode.value = enabled;
    await LocalStorageService.instance.setValue('FollowGridMode', enabled);
  }

  void removeItem(FollowUser item) async {
    var result =
        await Utils.showAlertDialog("确定要取消关注${item.userName}吗?", title: "取消关注");
    if (!result) {
      return;
    }
    await DBService.instance.deleteFollow(item.id);
    await refreshData();
  }

  @override
  void onClose() {
    Get.delete<HistoryController>(tag: _historyControllerTag);
    onUpdatedIndexedStream?.cancel();
    onUpdatedListStream?.cancel();
    _filterScrollActions.clear();
    _pendingScrollToTop = null;
    filterPageController.dispose();
    scrollController.dispose();
    easyRefreshController.dispose();
    super.onClose();
  }
}
