import 'package:flutter/material.dart';
import 'package:simple_live_app/widgets/app_easy_refresh.dart';
import 'package:flutter_easyrefresh/easy_refresh.dart';

import 'package:get/get.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/modules/category/category_list_controller.dart';
import 'package:simple_live_app/routes/app_navigation.dart';
import 'package:simple_live_app/widgets/keep_alive_wrapper.dart';
import 'package:simple_live_app/widgets/net_image.dart';
import 'package:simple_live_app/widgets/shadow_card.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:sticky_headers/sticky_headers.dart';

class CategoryListView extends StatelessWidget {
  // 抖音首页分类没有图标，复用斗鱼和哔哩哔哩的对应分类图标。
  static const _douyinCategoryIcons = {
    '聊天':
        'https://i0.hdslb.com/bfs/vc/a95b25ebec1e009870c2e3dd823e8cae50fa5223.png@100w.png',
    '音乐':
        'https://i0.hdslb.com/bfs/vc/72b93ddafdf63c9f0b626ad546847a3c03c92b6f.png@100w.png',
    '游戏':
        'https://sta-op.douyucdn.cn/dycatr/e8d2f2deca2025ec12874d6d6792489a.png',
    '二次元':
        'https://sta-op.douyucdn.cn/dycatr/346f48f437946cd2ef2a00bb0314e6f3.jpg',
    '舞蹈':
        'https://i0.hdslb.com/bfs/vc/5837fa9608fab6c1465ec29c5abecab44f7bc376.png@100w.png',
    '文化':
        'https://i0.hdslb.com/bfs/live/daca5556d70a19771884818ef47525d701105712.png@100w.png',
    '生活':
        'https://i0.hdslb.com/bfs/live/fd7a23073b7ff9c7260c2fa8bf50e3738ecdc60a.png@100w.png',
    '运动':
        'https://message.biliimg.com/bfs/im/3ac39fd658fa60aa3153be392ed18cb0f7758953.png@100w.png',
    '三角洲行动':
        'https://sta-op.douyucdn.cn/dycatr/dea05a0997c94c6698f319f29da955da.png',
    '王者荣耀':
        'https://sta-op.douyucdn.cn/dycatr/0d96d63ee9550728acd899d66eee3625.png',
    '和平精英':
        'https://sta-op.douyucdn.cn/dycatr/8560eb4cba9e734a0d7408f6a9b9efb8.png',
    '英雄联盟':
        'https://sta-op.douyucdn.cn/dycatr/1de1ea5215b513cf4f5b3c326f5f9657.png',
    '无畏契约':
        'https://sta-op.douyucdn.cn/dycatr/1ce37f9b81ca774c9b627528e371daac.png',
    'QQ飞车端游':
        'https://cs-op.douyucdn.cn/dycatr/game_cate/301b7135d0eb2ee5c5bc97fd8f2ae635.jpg',
    '火影忍者手游':
        'https://i0.hdslb.com/bfs/vc/f2f30d97710a2f017efe8a0ad9a8b55aac82ca1f.png@100w.png',
    '金铲铲之战':
        'https://sta-op.douyucdn.cn/dycatr/4594694d441d5723db9b2365c136b0d8.png',
  };

  final String tag;
  const CategoryListView(this.tag, {Key? key}) : super(key: key);
  CategoryListController get controller =>
      Get.find<CategoryListController>(tag: tag);
  @override
  Widget build(BuildContext context) {
    return KeepAliveWrapper(
      child: Obx(
        () => AppEasyRefresh(
          firstRefresh: true,
          controller: controller.easyRefreshController,
          onRefresh: controller.refreshData,
          header: MaterialHeader(
            completeDuration: const Duration(milliseconds: 400),
          ),
          child: ListView.builder(
            padding: AppStyle.edgeInsetsA12,
            itemCount: controller.list.length,
            controller: controller.scrollController,
            itemBuilder: (_, i) {
              var item = controller.list[i];
              return Column(
                children: [
                  StickyHeader(
                    header: Container(
                      padding: AppStyle.edgeInsetsV8.copyWith(left: 4),
                      color: Theme.of(context).scaffoldBackgroundColor,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        item.name,
                        style: const TextStyle(
                            fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                    ),
                    content: Obx(
                      () => GridView.count(
                        shrinkWrap: true,
                        padding: AppStyle.edgeInsetsV8,
                        physics: const NeverScrollableScrollPhysics(),
                        crossAxisCount: MediaQuery.of(context).size.width ~/ 80,
                        crossAxisSpacing: 8,
                        mainAxisSpacing: 8,
                        children: item.showAll.value
                            ? (item.children
                                .map(
                                  (e) => buildSubCategory(e),
                                )
                                .toList())
                            : (item.take15
                                .map(
                                  (e) => buildSubCategory(e),
                                )
                                .toList()
                              ..add(buildShowMore(item))),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget buildSubCategory(LiveSubCategory item) {
    final pic = item.pic ?? '';
    final iconUrl = tag == Constant.kDouyin && pic.trim().isEmpty
        ? _douyinCategoryIcons[item.name.trim()]
        : pic;
    return ShadowCard(
      onTap: () {
        AppNavigator.toCategoryDetail(site: controller.site, category: item);
      },
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (iconUrl == null)
            const SizedBox.square(
              dimension: 40,
              child: Icon(Icons.category_outlined),
            )
          else
            NetImage(
              iconUrl,
              width: 40,
              height: 40,
              borderRadius: 8,
            ),
          AppStyle.vGap4,
          Text(
            item.name,
            maxLines: 1,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget buildShowMore(AppLiveCategory item) {
    return ShadowCard(
      onTap: () {
        item.showAll.value = true;
      },
      child: const Center(
        child: Text(
          "显示全部",
          maxLines: 1,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12),
        ),
      ),
    );
  }
}
