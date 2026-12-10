import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/search/search_list_controller.dart';

typedef SearchTabs = ({List<String> siteIds, TabController controller});

class AppSearchController extends GetxController
    with GetTickerProviderStateMixin {
  static const _searchModes = [0, 1];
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
      final keyword = siteIds.contains(id) ? _keyword : '';
      for (final mode in _searchModes) {
        resultsFor(id, mode: mode).setKeyword(keyword);
      }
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

  String _listTag(String siteId, int mode) => 'search-$siteId-$mode';

  SearchListController resultsFor(String siteId, {int? mode}) =>
      Get.find<SearchListController>(
        tag: _listTag(siteId, mode ?? searchMode.value),
      );

  void _onTabChanged() {
    final siteId = tabs.siteIds[index];
    if (_selectedSiteId == siteId) return;
    _selectedSiteId = siteId;

    resultsFor(siteId).searchIfNeeded();
  }

  @override
  void onInit() {
    for (final site in Sites.allSites.values) {
      for (final mode in _searchModes) {
        Get.put(
          SearchListController(
            site,
            searchMode: mode,
            isActive: () =>
                !isClosed &&
                _selectedSiteId == site.id &&
                searchMode.value == mode,
          ),
          tag: _listTag(site.id, mode),
        );
      }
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
    resultsFor(siteId).scrollToTop();
  }

  void _setKeyword(String keyword) {
    if (_keyword == keyword) return;
    _keyword = keyword;
    for (final site in Sites.allSites.values) {
      final siteKeyword = tabs.siteIds.contains(site.id) ? keyword : '';
      for (final mode in _searchModes) {
        resultsFor(site.id, mode: mode).setKeyword(siteKeyword);
      }
    }
  }

  void changeSearchMode(int mode) {
    if (searchMode.value == mode) return;
    _setKeyword(searchController.text.trim());
    searchMode.value = mode;
    resultsFor(tabs.siteIds[index]).searchIfNeeded();
  }

  void doSearch() {
    final keyword = searchController.text.trim();
    if (keyword.isEmpty) return;
    _setKeyword(keyword);
    resultsFor(tabs.siteIds[index]).refreshData();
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
