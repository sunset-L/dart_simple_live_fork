import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/web_login_controller.dart';
import 'package:simple_live_app/services/douyin_account_service.dart';
import 'package:simple_live_app/services/douyin_search_browser_capture.dart';
import 'package:simple_live_core/simple_live_core.dart';

/// 通过原生 Cookie 存储读取网页登录授权，包含 HttpOnly 登录凭证。
class DouyinTtwidLoginController extends WebLoginController {
  final CookieManager cookieManager = CookieManager.instance();
  final detectedLogin = false.obs;
  final cookieCount = 0.obs;
  final isReading = false.obs;
  final isSaving = false.obs;
  Future<Map<String, List<Cookie>>>? _reading;
  static final searchPageUrl =
      'https://www.douyin.com/search/${Uri.encodeComponent('直播')}?type=live';

  void onWebViewCreated(InAppWebViewController controller) {
    if (isWebLoginClosed) return;
    webViewController = controller;
    openSearchPage();
  }

  Future<void> openSearchPage() async {
    if (isWebLoginClosed || isSaving.value) return;
    try {
      await webViewController?.loadUrl(
        urlRequest: URLRequest(url: WebUri(searchPageUrl)),
      );
    } catch (_) {
      if (!isWebLoginClosed) SmartDialog.showToast('打开抖音搜索页失败，请稍后重试');
    }
  }

  Future<Map<String, String>> _readSearchBrowser() async {
    final controller = webViewController;
    if (isWebLoginClosed || controller == null) return {};
    try {
      final url = await controller.getUrl();
      if (isWebLoginClosed ||
          url?.scheme != 'https' ||
          url?.host != 'www.douyin.com') {
        return {};
      }
      final value = await controller.evaluateJavascript(
        source: DouyinSearchBrowserCapture.readScript,
      );
      if (isWebLoginClosed) return {};
      return DouyinSearchBrowserCapture.sanitize(value);
    } catch (_) {
      // 网页跳转或销毁时仍可保存 Cookie，不把页面内容带入异常日志。
      return {};
    }
  }

  void onLoadStop(InAppWebViewController controller, Uri? uri) {
    if (!isWebLoginClosed && _isDouyinUrl(uri)) refreshAuthorization();
  }

  void onUpdateVisitedHistory(
    InAppWebViewController controller,
    WebUri? uri,
    bool? isReload,
  ) {
    if (!isWebLoginClosed && _isDouyinUrl(uri)) refreshAuthorization();
  }

  bool _isDouyinUrl(Uri? uri) =>
      uri != null &&
      uri.scheme == 'https' &&
      (uri.host == 'douyin.com' || uri.host.endsWith('.douyin.com'));

  Future<Map<String, List<Cookie>>> refreshAuthorization() {
    if (isWebLoginClosed) return Future.value({});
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
        if (isWebLoginClosed) return {};
        cookies[url] = await cookieManager.getCookies(url: WebUri(url));
      }
      if (!isWebLoginClosed) {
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
      if (!isWebLoginClosed) {
        detectedLogin.value = false;
        cookieCount.value = 0;
      }
      return {};
    } finally {
      if (!isWebLoginClosed) isReading.value = false;
    }
  }

  Future<void> saveAuthorization() async {
    if (isWebLoginClosed || isSaving.value) return;
    isSaving.value = true;
    try {
      // 若自动读取尚未完成，先等它完成，再读取点击保存时的最新 Cookie。
      final pending = _reading;
      if (pending != null) await pending;
      if (isWebLoginClosed) return;
      final cookies = await refreshAuthorization();
      if (isWebLoginClosed) return;
      final browser = await _readSearchBrowser();
      if (isWebLoginClosed) return;
      await DouyinAccountService.instance.saveAuthorization(
        cookies,
        searchBrowser: browser,
      );
      if (isWebLoginClosed) return;
      SmartDialog.showToast('抖音网页授权已保存，请按需启用取流、搜索或弹幕授权');
      Get.back();
    } on CoreError catch (error) {
      if (!isWebLoginClosed) SmartDialog.showToast(error.message);
    } catch (_) {
      if (!isWebLoginClosed) SmartDialog.showToast('读取或保存授权失败，请稍后重试');
    } finally {
      if (!isWebLoginClosed) isSaving.value = false;
    }
  }

  @override
  void onClose() {
    _reading = null;
    super.onClose();
  }
}
