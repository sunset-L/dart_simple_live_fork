import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/log.dart';

class IndexedSettingsController extends GetxController {
  AppSettingsController get _settings => AppSettingsController.instance;
  SiteSortSettings get siteSort => _settings.siteSortSettings;
  RxList<String> get homeSort => _settings.homeSort;

  void showLastVisiblePlatformMessage() {
    SmartDialog.showToast("必须保留一个平台");
  }

  Future<void> updateSiteSort(int oldIndex, int newIndex) async {
    final settings = siteSort;
    final rows = <String?>[...settings.visible, null, ...settings.hidden];
    if (oldIndex >= rows.length || rows[oldIndex] == null) return;
    if (oldIndex == 0 && settings.visible.length == 1) {
      showLastVisiblePlatformMessage();
      return;
    }

    final siteId = rows.removeAt(oldIndex)!;
    // 空隐藏区的提示行也可以作为放置目标。
    final destination = newIndex.clamp(0, rows.length);
    rows.insert(destination, siteId);
    final hiddenHeaderIndex = rows.indexOf(null);
    final order = settings.all.toList();
    if (destination < hiddenHeaderIndex) {
      order.remove(siteId);
      final nextVisible = rows[destination + 1];
      final insertAt = nextVisible == null
          ? order.indexOf(rows[destination - 1]!) + 1
          : order.indexOf(nextVisible);
      order.insert(insertAt, siteId);
    }

    try {
      await _settings.setSiteSort(
        order,
        hidden: rows.skip(hiddenHeaderIndex + 1).nonNulls,
      );
    } catch (error) {
      Log.logPrint("保存平台排序失败（${error.runtimeType}）");
      SmartDialog.showToast("保存平台排序失败，请重试");
    }
  }

  void updateHomeSort(int oldIndex, int newIndex) {
    final String item = homeSort.removeAt(oldIndex);
    homeSort.insert(newIndex, item);
    // ignore: invalid_use_of_protected_member
    _settings.setHomeSort(homeSort.value);
  }
}
