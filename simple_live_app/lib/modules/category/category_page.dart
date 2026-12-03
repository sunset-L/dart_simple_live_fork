import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/category/category_controller.dart';
import 'package:simple_live_app/modules/category/category_list_view.dart';
import 'package:simple_live_app/widgets/scroll_to_top.dart';

class CategoryPage extends GetView<CategoryController> {
  const CategoryPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final sites = Sites.supportSites;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 8,
        title: TabBar(
          controller: controller.tabController,
          padding: EdgeInsets.zero,
          tabAlignment: TabAlignment.center,
          tabs: sites.map(
            (e) {
              final index = sites.indexOf(e);
              final siteId = e.id;
              return DoubleTapToTop(
                onDoubleTap: () => controller.scrollToTop(
                  index: index,
                  siteId: siteId,
                ),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onLongPress: e.id == Constant.kDouyu
                      ? AppSettingsController.instance.toggleDouyuReplayFilter
                      : null,
                  child: Padding(
                    padding: AppStyle.edgeInsetsH20,
                    child: Tab(
                      //text: e.name,
                      child: Row(
                        children: [
                          Image.asset(
                            e.logo,
                            width: 24,
                          ),
                          AppStyle.hGap8,
                          Text(e.name),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ).toList(),
          labelPadding: EdgeInsets.zero,
          indicatorPadding: AppStyle.edgeInsetsH20,
          isScrollable: true,
          indicatorSize: TabBarIndicatorSize.label,
        ),
      ),
      body: TabBarView(
        controller: controller.tabController,
        children: sites
            .map(
              (e) => CategoryListView(
                e.id,
              ),
            )
            .toList(),
      ),
    );
  }
}
