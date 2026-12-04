import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:get/get.dart';
import 'package:simple_live_tv_app/app/app_style.dart';
import 'package:simple_live_tv_app/app/sites.dart';
import 'package:simple_live_tv_app/app/utils.dart';
import 'package:simple_live_tv_app/modules/search/anchor/search_anchor_controller.dart';
import 'package:simple_live_tv_app/routes/app_navigation.dart';
import 'package:simple_live_tv_app/widgets/app_scaffold.dart';
import 'package:simple_live_tv_app/widgets/button/highlight_button.dart';
import 'package:simple_live_tv_app/widgets/highlight_widget.dart';
import 'package:simple_live_tv_app/widgets/net_image.dart';
import 'package:simple_live_tv_app/widgets/status/app_empty_widget.dart';
import 'package:simple_live_tv_app/widgets/status/app_error_widget.dart';

class SearchAnchorPage extends GetView<SearchAnchorController> {
  const SearchAnchorPage({super.key});

  @override
  Widget build(BuildContext context) {
    return AppScaffold(
      child: Column(
        children: [
          AppStyle.vGap32,
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              AppStyle.hGap48,
              HighlightButton(
                focusNode: controller.backFocusNode,
                iconData: Icons.arrow_back,
                text: "返回",
                //autofocus: true,
                onTap: () {
                  Get.back();
                },
              ),
              AppStyle.hGap32,
              Text(
                "搜索：${controller.keyword}",
                style: AppStyle.titleStyleWhite.copyWith(
                  fontSize: 36.w,
                  fontWeight: FontWeight.bold,
                ),
              ),
              AppStyle.hGap24,
              const Spacer(),
              Obx(
                () => Visibility(
                  visible: controller.loadding.value,
                  child: SizedBox(
                    width: 48.w,
                    height: 48.w,
                    child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 4.w,
                    ),
                  ),
                ),
              ),
              AppStyle.hGap24,
              HighlightButton(
                focusNode: controller.refreshFocusNode,
                iconData: Icons.refresh,
                text: "刷新 / 重试",
                onTap: () {
                  controller.refreshData();
                },
              ),
              AppStyle.hGap48,
            ],
          ),
          AppStyle.vGap24,
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 36.w,
            children: Sites.supportSites
                .map(
                  (e) => Obx(
                    () => HighlightButton(
                      icon: Image.asset(
                        e.logo,
                        width: 48.w,
                        height: 48.w,
                      ),
                      text: e.name,
                      selected: controller.siteId.value == e.id,
                      focusNode: controller.siteFocusNodes[e.id]!,
                      onTap: () {
                        controller.setSite(e.id);
                      },
                    ),
                  ),
                )
                .toList(),
          ),
          AppStyle.vGap24,
          Expanded(
            child: Obx(
              () => Stack(
                children: [
                  MasonryGridView.count(
                    padding: AppStyle.edgeInsetsA48,
                    itemCount: controller.list.length,
                    crossAxisCount: 3,
                    crossAxisSpacing: 48.w,
                    mainAxisSpacing: 40.w,
                    controller: controller.scrollController,
                    itemBuilder: (_, i) {
                      var item = controller.list[i];

                      final resultSite = controller.resultSite;
                      return _SearchAnchorCard(
                        site: resultSite,
                        item: item,
                        onTap: () {
                          AppNavigator.toLiveRoomDetail(
                            site: resultSite,
                            roomId: item.roomId,
                          );
                        },
                      );
                    },
                  ),
                  Obx(
                    () => Visibility(
                      visible: controller.list.isEmpty &&
                          !controller.loadding.value &&
                          !controller.pageError.value &&
                          !controller.canLoadMore.value,
                      child: AppEmptyWidget(
                        onRefresh: () {
                          controller.refreshData();
                        },
                      ),
                    ),
                  ),
                  Obx(
                    () => Visibility(
                      visible: controller.list.isEmpty &&
                          controller.pageError.value &&
                          !controller.loadding.value,
                      child: AppErrorWidget(
                        errorMsg: controller.errorMsg.value,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Obx(() => Visibility(
                visible: controller.canLoadMore.value ||
                    (controller.list.isNotEmpty &&
                        controller.errorMsg.value.isNotEmpty),
                maintainState: true,
                child: Padding(
                  padding: EdgeInsets.only(bottom: 24.w),
                  child: HighlightButton(
                    focusNode: controller.loadMoreFocusNode,
                    iconData: Icons.expand_more,
                    text: controller.loadding.value
                        ? "加载中…"
                        : controller.errorMsg.value.isNotEmpty
                            ? "重试"
                            : "加载更多",
                    onTap: () {
                      controller.loadData();
                    },
                  ),
                ),
              )),
        ],
      ),
    );
  }
}

/// 沿用 TV 主播卡片样式；热度仅在搜索页内展示，不影响其他页面。
class _SearchAnchorCard extends StatelessWidget {
  const _SearchAnchorCard({
    required this.site,
    required this.item,
    required this.onTap,
  });

  final Site site;
  final LiveAnchorItemExt item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final focused = item.focusNode.isFoucsed.value;
      final color = focused ? Colors.black : Colors.white;
      return HighlightWidget(
        onTap: onTap,
        focusNode: item.focusNode,
        borderRadius: AppStyle.radius16,
        color: Colors.white10,
        child: Stack(
          children: [
            Padding(
              // 给右上角直播状态留位，避免遮挡名称同行的热度。
              padding: AppStyle.edgeInsetsA20.copyWith(
                top: item.liveStatus ? 40.w : 20.w,
              ),
              child: Row(
                children: [
                  NetImage(
                    item.avatar,
                    width: 100.w,
                    height: 100.w,
                    borderRadius: 100.w,
                    cacheWidth: 100,
                  ),
                  AppStyle.hGap16,
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                item.userName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 36.w, color: color),
                              ),
                            ),
                            if (item.online > 0) ...[
                              AppStyle.hGap16,
                              Icon(
                                Icons.whatshot,
                                size: 24.w,
                                color: focused ? Colors.orange : Colors.white,
                              ),
                              SizedBox(width: 4.w),
                              Text(
                                Utils.onlineToString(item.online),
                                style: TextStyle(fontSize: 24.w, color: color),
                              ),
                            ],
                          ],
                        ),
                        Text.rich(
                          TextSpan(
                            children: [
                              WidgetSpan(
                                child: Image.asset(site.logo, width: 32.w),
                              ),
                              TextSpan(text: ' ${site.name}'),
                            ],
                          ),
                          style: TextStyle(fontSize: 24.w, color: color),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (item.liveStatus)
              Positioned(
                right: 0,
                top: 0,
                child: Container(
                  padding:
                      AppStyle.edgeInsetsH16.copyWith(top: 4.w, bottom: 4.w),
                  decoration: BoxDecoration(
                    color: Colors.green,
                    borderRadius: BorderRadius.only(
                      topRight: Radius.circular(12.w),
                      bottomLeft: Radius.circular(12.w),
                    ),
                  ),
                  child: Text(
                    '直播中',
                    style: TextStyle(fontSize: 24.w, color: Colors.white),
                  ),
                ),
              ),
          ],
        ),
      );
    });
  }
}
