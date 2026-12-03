import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/services/douyin_account_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

/// 通过原生 Cookie 存储读取网页登录授权，包含 HttpOnly 登录凭证。
class DouyinTtwidLoginController extends BaseController {
  InAppWebViewController? webViewController;
  final CookieManager cookieManager = CookieManager.instance();
  final detectedLogin = false.obs;
  final cookieCount = 0.obs;
  final isReading = false.obs;
  final isSaving = false.obs;
  Future<Map<String, List<Cookie>>>? _reading;

  void onWebViewCreated(InAppWebViewController controller) {
    webViewController = controller;
    controller.loadUrl(
      urlRequest: URLRequest(url: WebUri('https://www.douyin.com/')),
    );
  }

  void onLoadStop(InAppWebViewController controller, Uri? uri) {
    if (_isDouyinUrl(uri)) refreshAuthorization();
  }

  void onUpdateVisitedHistory(
    InAppWebViewController controller,
    WebUri? uri,
    bool? isReload,
  ) {
    if (_isDouyinUrl(uri)) refreshAuthorization();
  }

  bool _isDouyinUrl(Uri? uri) =>
      uri != null &&
      uri.scheme == 'https' &&
      (uri.host == 'douyin.com' || uri.host.endsWith('.douyin.com'));

  Future<Map<String, List<Cookie>>> refreshAuthorization() {
    final pending = _reading;
    if (pending != null) return pending;
    late final Future<Map<String, List<Cookie>>> request;
    request = _readCookies().whenComplete(() {
      if (identical(_reading, request)) _reading = null;
    });
    _reading = request;
    return request;
  }

  Future<Map<String, List<Cookie>>> _readCookies() async {
    isReading.value = true;
    try {
      final cookies = <String, List<Cookie>>{};
      for (final url in DouyinAccountService.authorizationUrls) {
        cookies[url] = await cookieManager.getCookies(url: WebUri(url));
      }
      if (!isClosed) {
        cookieCount.value = {
          for (final group in cookies.entries)
            for (final cookie in group.value)
              '${Uri.parse(group.key).host}:${cookie.name}:${cookie.domain}:${cookie.path}',
        }.length;
        detectedLogin.value = [
          ...?cookies['https://www.douyin.com/'],
          ...?cookies['https://live.douyin.com/'],
        ].any((cookie) =>
            const {'sessionid', 'sessionid_ss', 'sid_tt'}
                .contains(cookie.name) &&
            cookie.value.isNotEmpty);
      }
      return cookies;
    } catch (_) {
      if (!isClosed) {
        detectedLogin.value = false;
        cookieCount.value = 0;
      }
      return {};
    } finally {
      if (!isClosed) isReading.value = false;
    }
  }

  Future<void> saveAuthorization() async {
    if (isSaving.value) return;
    isSaving.value = true;
    try {
      // 若自动读取尚未完成，先等它完成，再读取点击保存时的最新 Cookie。
      final pending = _reading;
      if (pending != null) await pending;
      if (isClosed) return;
      final cookies = await refreshAuthorization();
      if (isClosed) return;
      await DouyinAccountService.instance.saveAuthorization(cookies);
      if (isClosed) return;
      SmartDialog.showToast('抖音网页授权已保存，请按需启用取流、搜索或弹幕授权');
      Get.back();
    } on CoreError catch (error) {
      if (!isClosed) SmartDialog.showToast(error.message);
    } catch (_) {
      if (!isClosed) SmartDialog.showToast('读取或保存授权失败，请稍后重试');
    } finally {
      if (!isClosed) isSaving.value = false;
    }
  }
}
