import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:get/get.dart';
import 'package:remixicon/remixicon.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/modules/follow_user/follow_user_controller.dart';
import 'package:simple_live_app/modules/mine/history/history_page.dart';
import 'package:simple_live_app/routes/app_navigation.dart';
import 'package:simple_live_app/services/follow_service.dart';
import 'package:simple_live_app/widgets/filter_button.dart';
import 'package:simple_live_app/widgets/follow_user_card.dart';
import 'package:simple_live_app/widgets/follow_user_item.dart';
import 'package:simple_live_app/widgets/scroll_to_top.dart';
import 'package:simple_live_app/widgets/status/app_empty_widget.dart';
import 'package:simple_live_app/widgets/status/app_error_widget.dart';
import 'package:simple_live_app/widgets/status/app_loadding_widget.dart';

class FollowUserPage extends GetView<FollowUserController> {
  const FollowUserPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    var count = MediaQuery.of(context).size.width ~/ 500;
    if (count < 1) count = 1;
    return Scaffold(
      appBar: AppBar(
        title: DoubleTapToTop(
          onDoubleTap: controller.scrollToTop,
          child: const Text("关注用户"),
        ),
        actions: [
          Obx(() {
            if (controller.isHistorySelected) {
              return TextButton.icon(
                onPressed: controller.historyController.clean,
                icon: const Icon(Icons.delete_outline),
                label: const Text("清空"),
              );
            }
            final gridMode = controller.gridMode.value;
            return PopupMenuButton<int>(
              itemBuilder: (context) {
                return [
                  const PopupMenuItem(
                    value: 0,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Remix.save_2_line),
                        AppStyle.hGap12,
                        Text("导出文件")
                      ],
                    ),
                  ),
                  const PopupMenuItem(
                    value: 1,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Remix.folder_open_line),
                        AppStyle.hGap12,
                        Text("导入文件")
                      ],
                    ),
                  ),
                  const PopupMenuItem(
                    value: 2,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Remix.text),
                        AppStyle.hGap12,
                        Text("导出文本"),
                      ],
                    ),
                  ),
                  const PopupMenuItem(
                    value: 3,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Remix.file_text_line),
                        AppStyle.hGap12,
                        Text("导入文本"),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 4,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(gridMode ? Icons.view_list : Icons.grid_view),
                        AppStyle.hGap12,
                        Text(gridMode ? '切换单栏' : '切换双栏'),
                      ],
                    ),
                  ),
                ];
              },
              onSelected: (value) {
                if (value == 0) {
                  FollowService.instance.exportFile();
                } else if (value == 1) {
                  FollowService.instance.inputFile();
                } else if (value == 2) {
                  FollowService.instance.exportText();
                } else if (value == 3) {
                  FollowService.instance.inputText();
                } else if (value == 4) {
                  controller.toggleGridMode();
                }
              },
            );
          }),
        ],
        leading: Obx(() {
          if (controller.isHistorySelected) {
            return IconButton(
              onPressed: controller.historyController.refreshData,
              icon: const Icon(Icons.refresh),
            );
          }
          return FollowService.instance.updating.value
              ? const IconButton(
                  onPressed: null,
                  icon: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : IconButton(
                  onPressed: controller.refreshData,
                  icon: const Icon(Icons.refresh),
                );
        }),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: AppStyle.edgeInsetsL8.copyWith(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: Obx(
                    () => SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Wrap(
                          spacing: 12,
                          children: controller.pageFilters.map((option) {
                            final selected =
                                controller.filterMode.value.id == option.id;
                            return Builder(
                              key: ValueKey(option.id),
                              builder: (filterContext) {
                                if (selected) {
                                  WidgetsBinding.instance
                                      .addPostFrameCallback((_) {
                                    if (filterContext.mounted &&
                                        controller.filterMode.value.id ==
                                            option.id) {
                                      Scrollable.ensureVisible(
                                        filterContext,
                                        alignment: 0.5,
                                        duration:
                                            const Duration(milliseconds: 200),
                                      );
                                    }
                                  });
                                }
                                return AnimatedContainer(
                                  duration: const Duration(milliseconds: 180),
                                  curve: Curves.easeOut,
                                  decoration: BoxDecoration(
                                    borderRadius: AppStyle.radius24,
                                    color: selected
                                        ? Theme.of(context)
                                            .colorScheme
                                            .primary
                                            .withAlpha(24)
                                        : Colors.transparent,
                                  ),
                                  child: DoubleTapToTop(
                                    onDoubleTap: () => controller.setFilterMode(
                                      option,
                                      scrollToTop: true,
                                    ),
                                    child: FilterButton(
                                      text: option.label,
                                      selected: selected,
                                      onTap: () {
                                        controller.setFilterMode(option);
                                      },
                                    ),
                                  ),
                                );
                              },
                            );
                          }).toList()),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (notification is ScrollStartNotification &&
                    notification.dragDetails != null) {
                  controller.cancelPendingScrollToTop();
                  if (notification.metrics.axis == Axis.horizontal) {
                    controller.onFilterDragStarted();
                  }
                } else if (notification is UserScrollNotification &&
                    notification.direction != ScrollDirection.idle) {
                  controller.cancelPendingScrollToTop();
                }
                return false;
              },
              child: PageView.builder(
                key: const ValueKey('follow-filter-pager'),
                controller: controller.filterPageController,
                physics: const BouncingScrollPhysics(),
                dragStartBehavior: DragStartBehavior.down,
                allowImplicitScrolling: true,
                itemCount: controller.pageFilters.length,
                onPageChanged: controller.onFilterPageChanged,
                findChildIndexCallback: (key) {
                  final index = controller.pageFilters.indexWhere(
                    (filter) =>
                        key == ValueKey('follow-filter-page-${filter.id}'),
                  );
                  return index < 0 ? null : index;
                },
                itemBuilder: (_, index) {
                  final filter = controller.pageFilters[index];
                  if (filter == FollowFilter.history) {
                    return HistoryContent(
                      key: ValueKey('follow-filter-page-${filter.id}'),
                      controller: controller.historyController,
                    );
                  }
                  return _FollowFilterPage(
                    key: ValueKey('follow-filter-page-${filter.id}'),
                    controller: controller,
                    filter: filter,
                    crossAxisCount: count,
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FollowFilterPage extends StatefulWidget {
  final FollowUserController controller;
  final FollowFilter filter;
  final int crossAxisCount;

  const _FollowFilterPage({
    required this.controller,
    required this.filter,
    required this.crossAxisCount,
    required super.key,
  });

  @override
  State<_FollowFilterPage> createState() => _FollowFilterPageState();
}

class _FollowFilterPageState extends State<_FollowFilterPage>
    with AutomaticKeepAliveClientMixin {
  final ScrollController _scrollController = ScrollController();
  final _refreshKey = GlobalKey<RefreshIndicatorState>();

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    widget.controller.registerFilterScrollAction(
      widget.filter,
      _scrollToTopOrRefresh,
      scrollToTop: () => scrollControllerToTop(_scrollController),
    );
  }

  void _scrollToTopOrRefresh() {
    if (!_scrollController.hasClients) {
      return;
    }
    if (_scrollController.offset > 0) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
    } else {
      _refreshKey.currentState?.show();
    }
  }

  @override
  void dispose() {
    widget.controller.unregisterFilterScrollAction(widget.filter);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Obx(() {
      final gridMode = widget.controller.gridMode.value;
      var gridCount = MediaQuery.of(context).size.width ~/ 200;
      if (gridCount < 2) gridCount = 2;
      final users = widget.controller.usersForFilter(widget.filter);
      final hasError = widget.controller.pageError.value;
      final loading = widget.controller.pageLoadding.value;
      Widget content;
      if (hasError || users.isEmpty) {
        content = CustomScrollView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverFillRemaining(
              hasScrollBody: false,
              child: hasError
                  ? AppErrorWidget(
                      errorMsg: widget.controller.errorMsg.value,
                      onRefresh: widget.controller.refreshData,
                    )
                  : loading
                      ? const AppLoaddingWidget()
                      : AppEmptyWidget(
                          onRefresh: widget.controller.refreshData,
                        ),
            ),
          ],
        );
      } else {
        final nonOfflineUsers = <FollowUser>[];
        final offlineUsers = <FollowUser>[];
        var hasLiveUsers = false;
        if (widget.filter == FollowFilter.all) {
          for (final item in users) {
            final status = item.liveStatus.value;
            if (status == 1) {
              offlineUsers.add(item);
            } else {
              // 未知状态保留在上组，不归入明确未开播的列表。
              nonOfflineUsers.add(item);
            }
            if (status == 2) hasLiveUsers = true;
          }
        }
        final grouped = hasLiveUsers && offlineUsers.isNotEmpty;
        final count = gridMode ? gridCount : widget.crossAxisCount;
        final padding = gridMode
            ? AppStyle.edgeInsetsA12
            : EdgeInsets.only(
                top: MediaQuery.paddingOf(context).top,
                bottom: MediaQuery.paddingOf(context).bottom,
              );
        content = CustomScrollView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding:
                  grouped && !gridMode ? padding.copyWith(bottom: 0) : padding,
              sliver: _buildUserGrid(
                grouped ? nonOfflineUsers : users,
                gridMode: gridMode,
                crossAxisCount: count,
              ),
            ),
            if (grouped) ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: AppStyle.edgeInsetsH12,
                  child: Row(
                    children: [
                      const Expanded(child: Divider(height: 0)),
                      Padding(
                        padding: AppStyle.edgeInsetsH8,
                        child: Text(
                          '以下未开播',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                      const Expanded(child: Divider(height: 0)),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: gridMode ? padding : padding.copyWith(top: 0),
                sliver: _buildUserGrid(
                  offlineUsers,
                  gridMode: gridMode,
                  crossAxisCount: count,
                ),
              ),
            ],
          ],
        );
      }
      return RefreshIndicator(
        key: _refreshKey,
        onRefresh: () async {
          await widget.controller.refreshData();
        },
        child: content,
      );
    });
  }

  Widget _buildUserGrid(
    List<FollowUser> users, {
    required bool gridMode,
    required int crossAxisCount,
  }) {
    if (!gridMode) {
      return SliverMasonryGrid.count(
        crossAxisCount: crossAxisCount,
        crossAxisSpacing: 12,
        mainAxisSpacing: 0,
        childCount: users.length,
        itemBuilder: (_, index) =>
            _buildUserItem(users[index], gridMode: false),
      );
    }

    final rowCount = (users.length + crossAxisCount - 1) ~/ crossAxisCount;
    return SliverList.builder(
      itemCount: rowCount,
      itemBuilder: (_, rowIndex) {
        final firstIndex = rowIndex * crossAxisCount;
        return Padding(
          padding: EdgeInsets.only(bottom: rowIndex < rowCount - 1 ? 12 : 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var column = 0; column < crossAxisCount; column++) ...[
                if (column > 0) AppStyle.hGap12,
                Expanded(
                  child: firstIndex + column < users.length
                      ? _buildUserItem(users[firstIndex + column],
                          gridMode: true)
                      : const SizedBox.shrink(),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildUserItem(FollowUser item, {required bool gridMode}) {
    void onTap() => AppNavigator.toLiveRoomDetail(
          site: Sites.allSites[item.siteId]!,
          roomId: item.roomId,
        );
    final VoidCallback? onLongPress = GetPlatform.isAndroid
        ? () => AppNavigator.toLiveRoomDetail(
              site: Sites.allSites[item.siteId]!,
              roomId: item.roomId,
              preferFloating: true,
            )
        : null;
    if (gridMode) {
      return FollowUserCard(
        key: ValueKey(item.id),
        item: item,
        onTap: onTap,
        onLongPress: onLongPress,
      );
    }
    return FollowUserItem(
      key: ValueKey(item.id),
      item: item,
      onRemove: () => widget.controller.removeItem(item),
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}
