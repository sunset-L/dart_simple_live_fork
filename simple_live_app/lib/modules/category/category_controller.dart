import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/event_bus.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/category/category_list_controller.dart';

typedef CategoryTabs = ({List<String> siteIds, TabController controller});

class CategoryController extends GetxController
    with GetTickerProviderStateMixin {
  late final Rx<CategoryTabs> _tabs;
  CategoryTabs get tabs => _tabs.value;

  StreamSubscription<dynamic>? _bottomNavigationSubscription;
  StreamSubscription<SiteSortSettings>? _siteSortSubscription;

  @override
  void onInit() {
    final settings = AppSettingsController.instance;
    _tabs = _createTabs(settings.siteSortSettings.visible).obs;
    _siteSortSubscription = settings.siteSortChanges.listen(
      (settings) => _updateTabs(settings.visible),
    );
    _bottomNavigationSubscription = EventBus.instance.listen(
      EventBus.kBottomNavigationBarClicked,
      (index) {
        if (index == 2) {
          refreshOrScrollTop();
        }
      },
    );
    for (final site in Sites.allSites.values) {
      Get.put(CategoryListController(site), tag: site.id);
    }

    super.onInit();
  }

  CategoryTabs _createTabs(List<String> siteIds, {String? selectedSiteId}) {
    final index = siteIds.indexOf(selectedSiteId ?? siteIds.first);
    return (
      siteIds: siteIds,
      controller: TabController(
        length: siteIds.length,
        initialIndex: index < 0 ? 0 : index,
        vsync: this,
      ),
    );
  }

  void _updateTabs(List<String> siteIds) {
    final previous = tabs;
    if (listEquals(previous.siteIds, siteIds)) return;
    _tabs.value = _createTabs(
      siteIds,
      selectedSiteId: previous.siteIds[previous.controller.index],
    );
    previous.controller.dispose();
  }

  void scrollToTop({required String siteId}) {
    final current = tabs;
    final index = current.siteIds.indexOf(siteId);
    if (index < 0) return;
    current.controller.animateTo(index);
    Get.find<CategoryListController>(tag: siteId).scrollToTop();
  }

  void refreshOrScrollTop() {
    final current = tabs;
    final siteId = current.siteIds[current.controller.index];
    Get.find<CategoryListController>(tag: siteId).scrollToTopOrRefresh();
  }

  @override
  void onClose() {
    _siteSortSubscription?.cancel();
    _bottomNavigationSubscription?.cancel();
    tabs.controller.dispose();
    super.onClose();
  }
}
