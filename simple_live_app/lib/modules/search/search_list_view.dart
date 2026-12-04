import 'package:flutter/material.dart';

import 'package:get/get.dart';
import 'package:remixicon/remixicon.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/modules/search/search_list_controller.dart';
import 'package:simple_live_app/routes/app_navigation.dart';
import 'package:simple_live_app/services/douyin_account_service.dart';
import 'package:simple_live_app/widgets/keep_alive_wrapper.dart';
import 'package:simple_live_app/widgets/live_room_card.dart';
import 'package:simple_live_app/widgets/net_image.dart';
import 'package:simple_live_app/widgets/page_grid_view.dart';
import 'package:simple_live_core/simple_live_core.dart';

class SearchListView extends StatelessWidget {
  final String tag;
  const SearchListView(this.tag, {Key? key}) : super(key: key);
  SearchListController get controller =>
      Get.find<SearchListController>(tag: tag);
  @override
  Widget build(BuildContext context) {
    var roomRowCount = MediaQuery.of(context).size.width ~/ 200;
    if (roomRowCount < 2) roomRowCount = 2;

    var userRowCount = MediaQuery.of(context).size.width ~/ 500;
    if (userRowCount < 1) userRowCount = 1;
    final results = Obx(
      () => controller.searchMode.value == 0
          ? PageGridView(
              pageController: controller,
              padding: AppStyle.edgeInsetsA12,
              firstRefresh: false,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              crossAxisCount: roomRowCount,
              showPageLoadding: true,
              itemBuilder: (_, i) {
                var item = controller.list[i] as LiveRoomItem;
                return LiveRoomCard(controller.site, item);
              },
            )
          : PageGridView(
              crossAxisSpacing: 12,
              crossAxisCount: userRowCount,
              pageController: controller,
              firstRefresh: tag != Constant.kDouyin,
              showPageLoadding: tag == Constant.kDouyin,
              itemBuilder: (_, i) {
                var item = controller.list[i] as LiveAnchorItem;

                return ListTile(
                  leading: NetImage(
                    item.avatar,
                    width: 48,
                    height: 48,
                    borderRadius: 24,
                  ),
                  title: Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.userName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (item.online > 0) ...[
                        AppStyle.hGap8,
                        Semantics(
                          label: '热度 ${Utils.onlineToString(item.online)}',
                          excludeSemantics: true,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Remix.fire_fill,
                                size: 14,
                                color: Colors.grey,
                              ),
                              AppStyle.hGap4,
                              Text(
                                Utils.onlineToString(item.online),
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.normal,
                                  color: Colors.grey,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                  subtitle: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: item.liveStatus ? Colors.green : Colors.grey,
                          borderRadius: AppStyle.radius12,
                        ),
                      ),
                      AppStyle.hGap4,
                      Text(
                        item.liveStatus ? "直播中" : "未开播",
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.normal,
                          color: item.liveStatus ? null : Colors.grey,
                        ),
                      ),
                    ],
                  ),
                  onLongPress: () => AppNavigator.toLiveRoomDetail(
                    site: controller.site,
                    roomId: item.roomId,
                    preferFloating: true,
                  ),
                  onTap: () {
                    AppNavigator.toLiveRoomDetail(
                      site: controller.site,
                      roomId: item.roomId,
                    );
                  },
                );
              },
            ),
    );
    return KeepAliveWrapper(
      child: tag == Constant.kDouyin
          ? Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Obx(() => Text(
                              DouyinAccountService
                                      .instance.searchAuthorizationReady
                                  ? '已启用搜索授权，使用 API 搜索主播和直播间'
                                  : '请到账号管理完成抖音网页登录授权，并启用搜索授权',
                              style: const TextStyle(fontSize: 12),
                            )),
                      ),
                      Obx(() => TextButton.icon(
                            onPressed: controller.openingAccount.value
                                ? null
                                : controller.openDouyinAccount,
                            icon: const Icon(Icons.manage_accounts_outlined,
                                size: 18),
                            label: const Text('账号管理'),
                          )),
                    ],
                  ),
                ),
                Expanded(child: results),
              ],
            )
          : results,
    );
  }
}
