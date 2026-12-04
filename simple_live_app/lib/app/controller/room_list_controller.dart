import 'dart:async';

import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_core/simple_live_core.dart';

/// 首页和分类列表共用的结果分页；斗鱼额外支持轮播过滤。
abstract class RoomListController extends BasePageController<LiveRoomItem> {
  final Site site;
  RoomListController(this.site);

  final _allRooms = <LiveRoomItem>[];
  final _roomIds = <String>{};
  Worker? _replayFilterWorker;
  int _requestRevision = 0;
  bool _hasLoaded = false;

  bool get _isDouyu => site.id == Constant.kDouyu;
  bool get _usesResultPagination => _isDouyu || site.id == Constant.kBiliBili;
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
    _updateEmptyState();
  }

  void _updateEmptyState() {
    pageEmpty.value = _hasLoaded &&
        list.isEmpty &&
        !loadding &&
        !canLoadMore.value &&
        !pageError.value;
  }

  @override
  Future<void> refreshData() async {
    if (!_usesResultPagination) {
      await super.refreshData();
      return;
    }
    // 刷新可替代仍在途的旧请求，旧响应不能再覆盖本轮列表和页码。
    await _loadRoomPages(refresh: true);
  }

  @override
  Future<void> loadData({bool silent = false}) async {
    if (!_usesResultPagination) {
      await super.loadData();
      return;
    }
    await _loadRoomPages(silent: silent);
  }

  Future<void> _loadRoomPages({
    bool refresh = false,
    bool silent = false,
  }) async {
    if (!refresh && (loadding || (_hasLoaded && !canLoadMore.value))) return;
    final revision = refresh ? ++_requestRevision : _requestRevision;
    final rooms = refresh ? <LiveRoomItem>[] : _allRooms;
    final roomIds = refresh ? <String>{} : _roomIds;
    var page = refresh ? 1 : currentPage;
    var hasMore = false;
    var hasNewVisibleRooms = false;
    var consecutiveDuplicatePages = 0;
    loadding = true;
    pageError.value = false;
    pageEmpty.value = false;
    notLogin.value = false;
    if (!silent) pageLoadding.value = !_hasLoaded;
    try {
      do {
        final result = await getRoomPage(page);
        if (revision != _requestRevision) return;
        final newRooms =
            result.items.where((room) => roomIds.add(room.roomId)).toList();
        rooms.addAll(newRooms);
        page++;
        // 容忍偶发重复页；连续两页没有新房间时停止，避免未知总页数接口无限重复末页。
        consecutiveDuplicatePages = result.items.isNotEmpty && newRooms.isEmpty
            ? consecutiveDuplicatePages + 1
            : 0;
        hasMore = result.hasMore &&
            result.items.isNotEmpty &&
            consecutiveDuplicatePages < 2;
        // 刷新需按最新开关检查本轮全部暂存房间，等待期间仍只过滤旧缓存。
        hasNewVisibleRooms = (refresh ? rooms : newRooms)
            .any((room) => !_hideReplay || !room.isRecord);
        if (!refresh || hasNewVisibleRooms || !hasMore) {
          // 刷新找到可见房间或耗尽后才提交；此前补页失败不影响旧缓存和分页。
          if (refresh) {
            _allRooms
              ..clear()
              ..addAll(rooms);
            _roomIds
              ..clear()
              ..addAll(roomIds);
          }
          _hasLoaded = true;
          currentPage = page;
          canLoadMore.value = hasMore;
          // 普通加载更多仍每页成功后立即追加并发布。
          _updateVisibleRooms();
        }
      } while (hasMore && !hasNewVisibleRooms);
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
        _updateEmptyState();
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
