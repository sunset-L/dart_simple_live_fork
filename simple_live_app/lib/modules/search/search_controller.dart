import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/search/search_list_controller.dart';
import 'package:simple_live_app/services/local_storage_service.dart';

class AppSearchController extends GetxController
    with GetSingleTickerProviderStateMixin {
  final List<Site> sites = Sites.supportSites;
  late TabController tabController;
  int index = 0;

  var searchMode = 0.obs;

  AppSearchController({String? initialSiteId}) {
    final selectedSiteId = LocalStorageService.instance.getValue(
      LocalStorageService.kSearchSiteId,
      initialSiteId ?? '',
    );
    index = sites.indexWhere((site) => site.id == selectedSiteId);
    if (index < 0) {
      index = sites.indexWhere((site) => site.id == initialSiteId);
    }
    if (index < 0) index = 0;
    tabController = TabController(
      length: sites.length,
      initialIndex: index,
      vsync: this,
    );
    tabController.addListener(_onTabChanged);
  }

  final TextEditingController searchController = TextEditingController();

  void _rememberSite() {
    LocalStorageService.instance.setValue(
      LocalStorageService.kSearchSiteId,
      sites[index].id,
    );
  }

  void _onTabChanged() {
    final currentIndex = tabController.index;
    if (index == currentIndex) return;
    index = currentIndex;
    _rememberSite();

    final controller = Get.find<SearchListController>(tag: sites[index].id);
    if (controller.list.isEmpty &&
        !controller.pageEmpty.value &&
        controller.keyword.isNotEmpty) {
      controller.refreshData();
    }
  }

  @override
  void onInit() {
    for (var site in sites) {
      Get.put(
        SearchListController(site),
        tag: site.id,
      );
    }

    super.onInit();
  }

  void scrollToTop({required int index, required String siteId}) {
    tabController.animateTo(index);
    Get.find<SearchListController>(tag: siteId).scrollToTop();
  }

  void doSearch() {
    if (searchController.text.isEmpty) {
      return;
    }
    for (var site in sites) {
      var controller = Get.find<SearchListController>(tag: site.id);
      controller.clear();
      controller.keyword = searchController.text;
      controller.searchMode.value = searchMode.value;
    }
    var controller = Get.find<SearchListController>(tag: sites[index].id);
    controller.refreshData();
  }

  @override
  void onClose() {
    _rememberSite();
    tabController.removeListener(_onTabChanged);
    tabController.dispose();
    searchController.dispose();
    super.onClose();
  }
}
