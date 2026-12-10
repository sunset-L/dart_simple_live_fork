import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/home/home_controller.dart';
import 'package:simple_live_app/modules/home/home_list_view.dart';
import 'package:simple_live_app/widgets/scroll_to_top.dart';

class HomePage extends GetView<HomeController> {
  const HomePage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final tabs = controller.tabs;
      return Scaffold(
        appBar: AppBar(
          titleSpacing: 8,
          title: TabBar(
            controller: tabs.controller,
            labelPadding: EdgeInsets.zero,
            indicatorPadding: AppStyle.edgeInsetsH20,
            isScrollable: true,
            indicatorSize: TabBarIndicatorSize.label,
            tabAlignment: TabAlignment.center,
            tabs: tabs.siteIds.map(_buildTab).toList(),
          ),
          actions: [
            IconButton(
              onPressed: controller.toSearch,
              icon: const Icon(Icons.search),
            ),
          ],
        ),
        body: TabBarView(
          controller: tabs.controller,
          children: tabs.siteIds
              .map((id) => HomeListView(id, key: PageStorageKey(id)))
              .toList(),
        ),
      );
    });
  }

  Widget _buildTab(String siteId) {
    final site = Sites.allSites[siteId]!;
    return DoubleTapToTop(
      key: ValueKey(siteId),
      onDoubleTap: () => controller.scrollToTop(siteId: siteId),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: siteId == Constant.kDouyu
            ? AppSettingsController.instance.toggleDouyuReplayFilter
            : null,
        child: Padding(
          padding: AppStyle.edgeInsetsH20,
          child: Tab(
            child: Row(
              children: [
                Image.asset(site.logo, width: 24),
                AppStyle.hGap8,
                Text(site.name),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
