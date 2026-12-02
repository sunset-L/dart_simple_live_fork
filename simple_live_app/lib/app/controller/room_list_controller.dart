import 'dart:async';

import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_core/simple_live_core.dart';

/// 首页和分类房间列表共用的轮播过滤；其他平台沿用原分页行为。
abstract class RoomListController extends BasePageController<LiveRoomItem> {
  final Site site;
  RoomListController(this.site);

  final _allRooms = <LiveRoomItem>[];
  final _roomIds = <String>{};
  Worker? _replayFilterWorker;
  int _requestRevision = 0;
  bool _hasLoaded = false;

  bool get _isDouyu => site.id == Constant.kDouyu;
  bool get _hideReplay =>
      _isDouyu && AppSettingsController.instance.hideDouyuReplay.value;

  Future<LiveCategoryResult> getRoomPage(int page);

  @override
  Future<List<LiveRoomItem>> getData(int page, int pageSize) async {
    return (await getRoomPage(page)).items;
  }

  @override
  void onInit() {
    super.onInit();
    if (_isDouyu) {
      _replayFilterWorker = ever(
        AppSettingsController.instance.hideDouyuReplay,
        (_) {
          _updateVisibleRooms();
          if (_hasLoaded && list.isEmpty && canLoadMore.value && !loadding) {
            unawaited(loadData(silent: true));
          }
        },
      );
    }
  }

  void _updateVisibleRooms() {
    list.assignAll(
        _hideReplay ? _allRooms.where((room) => !room.isRecord) : _allRooms);
    if (list.isNotEmpty) pageError.value = false;
    pageEmpty.value = _hasLoaded &&
        list.isEmpty &&
        !loadding &&
        !canLoadMore.value &&
        !pageError.value;
  }

  @override
  Future<void> refreshData() async {
    if (!_isDouyu) {
      await super.refreshData();
      return;
    }
    // 刷新可替代仍在途的旧请求，旧响应不能再覆盖本轮列表和页码。
    _requestRevision++;
    _allRooms.clear();
    _roomIds.clear();
    _hasLoaded = false;
    currentPage = 1;
    list.clear();
    canLoadMore.value = false;
    loadding = false;
    await loadData();
  }

  @override
  Future<void> loadData({bool silent = false}) async {
    if (!_isDouyu) {
      await super.loadData();
      return;
    }
    if (loadding || (_hasLoaded && !canLoadMore.value)) return;
    final revision = _requestRevision;
    var hasNewVisibleRooms = false;
    var consecutiveDuplicatePages = 0;
    loadding = true;
    pageError.value = false;
    pageEmpty.value = false;
    notLogin.value = false;
    if (!silent) pageLoadding.value = !_hasLoaded;
    try {
      do {
        final result = await getRoomPage(currentPage);
        if (revision != _requestRevision) return;
        final newRooms =
            result.items.where((room) => _roomIds.add(room.roomId)).toList();
        _allRooms.addAll(newRooms);
        _hasLoaded = true;
        currentPage++;
        // 容忍偶发重复页；连续两页没有新房间时停止，避免未知总页数接口无限重复末页。
        consecutiveDuplicatePages = result.items.isNotEmpty && newRooms.isEmpty
            ? consecutiveDuplicatePages + 1
            : 0;
        canLoadMore.value = result.hasMore && consecutiveDuplicatePages < 2;
        hasNewVisibleRooms =
            newRooms.any((room) => !_hideReplay || !room.isRecord);
        // 每次响应按最新开关过滤，切换发生在请求途中也不会回填旧状态。
        _updateVisibleRooms();
      } while (canLoadMore.value && !hasNewVisibleRooms);
    } catch (e) {
      if (revision == _requestRevision) {
        if (silent) {
          // 长按切换触发的补页只在后台进行，不弹加载、错误页或额外提示。
          Log.logPrint(e);
        } else {
          handleError(e, showPageError: list.isEmpty);
        }
      }
    } finally {
      if (revision == _requestRevision) {
        loadding = false;
        pageLoadding.value = false;
        _updateVisibleRooms();
      }
    }
  }

  @override
  void onClose() {
    _requestRevision++;
    _replayFilterWorker?.dispose();
    super.onClose();
  }
}
