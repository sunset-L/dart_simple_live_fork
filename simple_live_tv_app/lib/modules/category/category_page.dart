import 'package:extended_image/extended_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:simple_live_tv_app/routes/app_navigation.dart';
import 'package:simple_live_tv_app/widgets/highlight_widget.dart';
import 'package:simple_live_tv_app/widgets/net_image.dart';
import 'package:get/get.dart';
import 'package:simple_live_tv_app/app/app_focus_node.dart';
import 'package:simple_live_tv_app/app/app_style.dart';
import 'package:simple_live_tv_app/app/constant.dart';
import 'package:simple_live_tv_app/app/sites.dart';
import 'package:simple_live_tv_app/modules/category/category_controller.dart';
import 'package:simple_live_tv_app/widgets/app_scaffold.dart';
import 'package:simple_live_tv_app/widgets/button/highlight_button.dart';

class CategoryPage extends GetView<CategoryController> {
  // 与手机、Web 端复用相同的斗鱼和哔哩哔哩分类图标。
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

  const CategoryPage({super.key});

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
                focusNode: AppFocusNode(),
                iconData: Icons.arrow_back,
                text: "返回",
                autofocus: true,
                onTap: () {
                  Get.back();
                },
              ),
              AppStyle.hGap32,
              Text(
                "直播类目",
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
              //  AppStyle.hGap24,
              // HighlightButton(
              //   focusNode: AppFocusNode(),
              //   iconData: Icons.refresh,
              //   text: "刷新",
              //   onTap: () {
              //     controller.refreshData();
              //   },
              // ),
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
                      focusNode: AppFocusNode(),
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
              () => ListView.builder(
                padding: AppStyle.edgeInsetsH48,
                itemCount: controller.list.length,
                controller: controller.scrollController,
                itemBuilder: (_, i) {
                  var item = controller.list[i];
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: AppStyle.edgeInsetsV32,
                        child: Text(
                          item.name,
                          style: AppStyle.titleStyleWhite,
                        ),
                      ),
                      Obx(
                        () => GridView.count(
                          shrinkWrap: true,
                          padding: AppStyle.edgeInsetsV8,
                          physics: const NeverScrollableScrollPhysics(),
                          crossAxisCount: 8,
                          crossAxisSpacing: 36.w,
                          mainAxisSpacing: 36.w,
                          children: item.showAll.value
                              ? (item.childrenExt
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
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget buildSubCategory(LiveSubCategoryExt item) {
    return HighlightWidget(
      focusNode: item.focusNode,
      onTap: () {
        AppNavigator.toCategoryDetail(site: controller.site, category: item);
      },
      color: Colors.white10,
      borderRadius: AppStyle.radius16,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _buildCategoryIcon(item),
          AppStyle.vGap12,
          Text(
            item.name,
            maxLines: 1,
            textAlign: TextAlign.center,
            style: item.focusNode.isFoucsed.value
                ? AppStyle.textStyleBlack
                : AppStyle.textStyleWhite,
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryIcon(LiveSubCategoryExt item) {
    final site = controller.site;
    final size = 64.w;
    final logo = Image.asset(site.logo, width: size, height: size);
    final pic = item.pic ?? '';
    if (site.id != Constant.kDouyin) {
      return pic.isEmpty
          ? logo
          : NetImage(
              pic,
              width: size,
              height: size,
              borderRadius: 16.w,
              cacheWidth: 100,
            );
    }

    final apiUrl = _categoryIconUrl(pic);
    final mappedUrl = _douyinCategoryIcons[item.name.trim()];
    Widget networkIcon(String url, Widget fallback) {
      return ExtendedImage.network(
        url,
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: 100,
        loadStateChanged: (state) => switch (state.extendedImageLoadState) {
          LoadState.loading => const SizedBox.shrink(),
          LoadState.failed => fallback,
          LoadState.completed => null,
        },
      );
    }

    final fallback = mappedUrl == null || mappedUrl == apiUrl
        ? logo
        : networkIcon(mappedUrl, logo);
    return SizedBox.square(
      dimension: size,
      child: ClipRRect(
        borderRadius: AppStyle.radius16,
        child: apiUrl == null ? fallback : networkIcon(apiUrl, fallback),
      ),
    );
  }

  String? _categoryIconUrl(String value) {
    var url = value.trim();
    if (url.startsWith('//')) url = 'https:$url';
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    return url;
  }

  Widget buildShowMore(AppLiveCategory item) {
    return HighlightWidget(
      focusNode: item.moreFocusNode,
      onTap: () {
        item.showAll.value = true;
      },
      color: Colors.white10,
      borderRadius: AppStyle.radius16,
      child: Center(
        child: Text(
          "显示全部",
          maxLines: 1,
          textAlign: TextAlign.center,
          style: item.moreFocusNode.isFoucsed.value
              ? AppStyle.textStyleBlack
              : AppStyle.textStyleWhite,
        ),
      ),
    );
  }
}
