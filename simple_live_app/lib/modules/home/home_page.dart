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
    final sites = Sites.supportSites;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 8,
        title: TabBar(
          controller: controller.tabController,
          labelPadding: EdgeInsets.zero,
          indicatorPadding: AppStyle.edgeInsetsH20,
          isScrollable: true,
          indicatorSize: TabBarIndicatorSize.label,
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
        ),
        actions: [
          IconButton(
            onPressed: () => controller.toSearch(
              siteId: sites[controller.tabController.index].id,
            ),
            icon: const Icon(Icons.search),
          )
        ],
      ),
      body: TabBarView(
        controller: controller.tabController,
        children: sites
            .map(
              (e) => HomeListView(
                e.id,
              ),
            )
            .toList(),
      ),
    );
  }
}
