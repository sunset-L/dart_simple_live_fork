import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/modules/search/search_controller.dart';
import 'package:simple_live_app/modules/search/search_list_view.dart';
import 'package:simple_live_app/widgets/scroll_to_top.dart';

class SearchPage extends GetView<AppSearchController> {
  const SearchPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final sites = controller.sites;
      return Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          title: TextField(
            controller: controller.searchController,
            autofocus: true,
            decoration: InputDecoration(
              hintText: "搜点什么吧",
              border: OutlineInputBorder(
                borderRadius: AppStyle.radius24,
              ),
              contentPadding: AppStyle.edgeInsetsH12,
              prefixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    onPressed: Get.back,
                    icon: const Icon(Icons.arrow_back),
                  ),
                  Obx(
                    () => DropdownButton<int>(
                      underline: const SizedBox(),
                      items: const [
                        DropdownMenuItem(
                          value: 0,
                          child: Text("房间"),
                        ),
                        DropdownMenuItem(
                          value: 1,
                          child: Text("主播"),
                        ),
                      ],
                      value: controller.searchMode.value,
                      onChanged: (e) => controller.changeSearchMode(e ?? 0),
                    ),
                  ),
                  AppStyle.hGap8,
                ],
              ),
              suffixIcon: IconButton(
                onPressed: controller.doSearch,
                icon: const Icon(Icons.search),
              ),
            ),
            onSubmitted: (e) {
              controller.doSearch();
            },
          ),
          bottom: TabBar(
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
          physics: const NeverScrollableScrollPhysics(),
          controller: controller.tabController,
          children: sites.map((site) {
            final results = controller.resultsFor(site.id);
            return SearchListView(
              results,
              key: PageStorageKey('search-${site.id}-${results.searchMode}'),
            );
          }).toList(),
        ),
      );
    });
  }
}
