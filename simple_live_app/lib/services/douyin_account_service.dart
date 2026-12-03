import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

class DouyinAccountService extends GetxService {
  static DouyinAccountService get instance => Get.find<DouyinAccountService>();

  var cookie = "";
  var hasCookie = false.obs;

  @override
  void onInit() {
    cookie = LocalStorageService.instance
        .getValue(LocalStorageService.kDouyinCookie, "");
    hasCookie.value = cookie.isNotEmpty;
    setSite();
    super.onInit();
  }

  void setSite() {
    var site = (Sites.allSites[Constant.kDouyin]!.liveSite as DouyinSite);
    site.cookie = cookie;
    site.searchCookieProvider = _readSearchCookie;
  }

  Future<String> _readSearchCookie() async {
    try {
      // Cookie 由系统 WebView 管理，不复制到取流配置，也不写入日志。
      final cookies = await CookieManager.instance().getCookies(
        url: WebUri('https://www.douyin.com/'),
      );
      return cookies
          .map((cookie) => '${cookie.name}=${cookie.value}')
          .join('; ');
    } catch (_) {
      return '';
    }
  }

  void setCookie(String cookie) {
    this.cookie = cookie;
    LocalStorageService.instance
        .setValue(LocalStorageService.kDouyinCookie, cookie);
    hasCookie.value = cookie.isNotEmpty;
    setSite();
  }

  Future<bool> restoreDefaultTtwid() async {
    await LocalStorageService.instance
        .setValue(LocalStorageService.kDouyinCookie, "");
    cookie = "";
    hasCookie.value = false;

    final site = Sites.allSites[Constant.kDouyin]!.liveSite as DouyinSite;
    site.cookie = "";
    return await site.refreshGuestTtwid() != null;
  }
}
