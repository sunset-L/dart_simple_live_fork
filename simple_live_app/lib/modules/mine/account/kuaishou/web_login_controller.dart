import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/web_login_controller.dart';
import 'package:simple_live_app/services/kuaishou_account_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

class KuaishouWebLoginController extends WebLoginController {
  final saving = false.obs;

  void onWebViewCreated(InAppWebViewController controller) {
    if (isWebLoginClosed) return;
    webViewController = controller;
  }

  Future<void> saveAuthorization() async {
    if (isWebLoginClosed || saving.value) return;
    saving.value = true;
    try {
      final cookies = await CookieManager.instance().getCookies(
        url: WebUri(KuaishouAccountService.loginUrl),
      );
      if (isWebLoginClosed) return;

      final now = DateTime.now().millisecondsSinceEpoch;
      final values = <String, String>{};
      var expiresAt = 0;
      for (final cookie in cookies) {
        final value = cookie.value;
        final expiry = cookie.expiresDate ?? 0;
        if (value is! String ||
            value.isEmpty ||
            (expiry > 0 && expiry <= now)) {
          continue;
        }
        final name = cookie.name;
        final isLogin = KuaishouAuthorization.loginCookieNames.contains(name);
        final previous = values[name];
        if (previous != null && previous != value) {
          if (isLogin || name == 'kwfv1') {
            throw CoreError('读取到多份快手登录凭证，请在网页退出后重新登录');
          }
          continue;
        }
        values[name] = value;
        if (isLogin && expiry > 0 && (expiresAt == 0 || expiry < expiresAt)) {
          expiresAt = expiry;
        }
      }
      final cookie = values.entries
          .map((entry) => '${entry.key}=${entry.value}')
          .join('; ');
      final kww = values.containsKey('kwfv1') ? '' : await _readPageKww();
      if (isWebLoginClosed) return;
      await KuaishouAccountService.instance.saveAuthorization(
        KuaishouAuthorization(
            cookie: cookie, kww: kww, cookieExpiresAt: expiresAt),
      );
      if (isWebLoginClosed) return;
      SmartDialog.showToast('快手网页授权已保存');
      Get.back();
    } on CoreError catch (error) {
      if (!isWebLoginClosed) SmartDialog.showToast(error.message);
    } catch (_) {
      if (!isWebLoginClosed) SmartDialog.showToast('读取或保存快手授权失败，请重试');
    } finally {
      if (!isWebLoginClosed) saving.value = false;
    }
  }

  Future<String> _readPageKww() async {
    try {
      final controller = webViewController;
      final url = await controller?.getUrl();
      if (controller == null ||
          isWebLoginClosed ||
          url?.scheme != 'https' ||
          url?.host != 'live.kuaishou.com') {
        return '';
      }
      final value = await controller.evaluateJavascript(
        source: "location.origin === 'https://live.kuaishou.com'"
            " ? (localStorage.getItem('kwfv1') || '') : ''",
      );
      return value is String ? value.trim() : '';
    } catch (_) {
      return '';
    }
  }
}
