import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/search/search_list_controller.dart';

typedef SearchTabs = ({List<String> siteIds, TabController controller});

class AppSearchController extends GetxController
    with GetTickerProviderStateMixin {
  late final Rx<SearchTabs> _tabs;
  SearchTabs get tabs => _tabs.value;
  List<Site> get sites =>
      tabs.siteIds.map((id) => Sites.allSites[id]!).toList();
  TabController get tabController => tabs.controller;
  int get index => tabController.index;
  final String? _initialSiteId;
  String? _selectedSiteId;
  String _keyword = '';
  StreamSubscription<SiteSortSettings>? _siteSortSubscription;

  var searchMode = 0.obs;

  AppSearchController({String? initialSiteId}) : _initialSiteId = initialSiteId;

  SearchTabs _createTabs(List<String> siteIds, {String? selectedSiteId}) {
    final index = siteIds.indexOf(selectedSiteId ?? siteIds.first);
    final controller = TabController(
      length: siteIds.length,
      initialIndex: index < 0 ? 0 : index,
      vsync: this,
    );
    controller.addListener(_onTabChanged);
    return (siteIds: siteIds, controller: controller);
  }

  void _updateTabs(List<String> siteIds) {
    final previous = tabs;
    if (listEquals(previous.siteIds, siteIds)) return;
    for (final id in Sites.allSites.keys) {
      if (previous.siteIds.contains(id) == siteIds.contains(id)) continue;
      final controller = Get.find<SearchListController>(tag: id);
      controller.clear();
      controller.keyword = siteIds.contains(id) ? _keyword : '';
      controller.searchMode.value = searchMode.value;
    }
    _tabs.value = _createTabs(
      siteIds,
      selectedSiteId: previous.siteIds[previous.controller.index],
    );
    previous.controller.removeListener(_onTabChanged);
    previous.controller.dispose();
    _onTabChanged();
  }

  final TextEditingController searchController = TextEditingController();

  void _onTabChanged() {
    final siteId = tabs.siteIds[index];
    if (_selectedSiteId == siteId) return;
    _selectedSiteId = siteId;

    final controller = Get.find<SearchListController>(tag: siteId);
    if (controller.list.isEmpty &&
        !controller.pageEmpty.value &&
        !controller.verificationRequired.value &&
        controller.keyword.isNotEmpty) {
      controller.refreshData();
    }
  }

  @override
  void onInit() {
    for (var site in Sites.allSites.values) {
      Get.put(
        SearchListController(site),
        tag: site.id,
      );
    }
    final settings = AppSettingsController.instance;
    _tabs = _createTabs(
      settings.siteSortSettings.visible,
      selectedSiteId: _initialSiteId,
    ).obs;
    _selectedSiteId = tabs.siteIds[index];
    _siteSortSubscription = settings.siteSortChanges.listen(
      (settings) => _updateTabs(settings.visible),
    );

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
    _keyword = searchController.text;
    final mode = searchMode.value;
    for (var site in Sites.allSites.values) {
      var controller = Get.find<SearchListController>(tag: site.id);
      final keyword = tabs.siteIds.contains(site.id) ? _keyword : '';
      // 复用相同关键词和模式的抖音搜索状态，使重复提交共用在途刷新。
      if (site.id == Constant.kDouyin &&
          controller.keyword == keyword &&
          controller.searchMode.value == mode) {
        continue;
      }
      controller.clear();
      controller.keyword = keyword;
      controller.searchMode.value = mode;
    }
    var controller = Get.find<SearchListController>(tag: sites[index].id);
    controller.refreshData();
  }

  @override
  void onClose() {
    _siteSortSubscription?.cancel();
    tabController.removeListener(_onTabChanged);
    tabController.dispose();
    searchController.dispose();
    super.onClose();
  }
}
