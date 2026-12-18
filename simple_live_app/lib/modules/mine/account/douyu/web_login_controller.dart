import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/web_login_controller.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/services/douyu_account_service.dart';
import 'package:simple_live_app/services/douyu_web_login.dart';
import 'package:simple_live_core/simple_live_core.dart';

/// 从原生 Cookie store 读取同一 URL 下的完整授权快照，包含 HttpOnly 票据。
class DouyuWebLoginController extends WebLoginController {
  final CookieManager cookieManager = CookieManager.instance();
  final successed = false.obs;
  final verifying = false.obs;
  final lastCookieCount = 0.obs;
  final failureMessage = '请完成斗鱼网页登录后重试'.obs;
  Worker? _successWorker;
  bool _waitingForFreshPage = false;

  @override
  void onInit() {
    super.onInit();
    _successWorker = ever(successed, (bool ok) {
      if (isWebLoginClosed || !ok) return;
      SmartDialog.showToast('斗鱼直链授权已保存');
      Get.back();
    });
  }

  void onWebViewCreated(InAppWebViewController controller) async {
    if (isWebLoginClosed) return;
    webViewController = controller;
    final service = DouyuAccountService.instance;
    _waitingForFreshPage = service.authInvalid.value;
    // 已被播放链路判定失效时，先让斗鱼页面联网刷新会话；不能把 Cookie
    // store 里结构完整但服务端已拒绝的旧票据重新保存后直接关闭页面。
    if (!_waitingForFreshPage && (await tryExtract() || isWebLoginClosed)) {
      return;
    }
    await controller.loadUrl(
      urlRequest: URLRequest(
        url: WebUri(DouyuWebLogin.url),
      ),
    );
  }

  static bool _isDouyuHost(String host) =>
      host == 'douyu.com' || host.endsWith('.douyu.com');

  void onLoadStop(InAppWebViewController controller, Uri? uri) async {
    if (isWebLoginClosed || uri == null || !_isDouyuHost(uri.host)) return;
    _waitingForFreshPage = false;
    await tryExtract();
  }

  void onUpdateVisitedHistory(
    InAppWebViewController controller,
    WebUri? url,
    bool? isReload,
  ) async {
    if (isWebLoginClosed ||
        url == null ||
        successed.value ||
        _waitingForFreshPage ||
        !_isDouyuHost(url.host)) {
      return;
    }
    await tryExtract();
  }

  Future<List<String>> _candidateUrls() async {
    final urls = <String>{'https://www.douyu.com/'};
    try {
      final current = await webViewController?.getUrl();
      if (isWebLoginClosed) return [];
      if (current != null &&
          current.scheme == 'https' &&
          _isDouyuHost(current.host)) {
        urls.add(current.toString());
      }
    } catch (_) {
      Log.d('斗鱼登录页面地址暂不可读');
    }
    urls.addAll([
      'https://m.douyu.com/',
      'https://douyu.com/',
      'https://passport.douyu.com/',
    ]);
    return urls.toList();
  }

  /// 各 URL 独立判断，不能把不同域或账号的字段合并为一份授权。
  Future<bool> tryExtract() async {
    if (isWebLoginClosed) return false;
    if (successed.value) return true;
    if (verifying.value) return false;
    verifying.value = true;
    final service = DouyuAccountService.instance;
    final revision = service.authorizationRevision;
    try {
      final urls = await _candidateUrls();
      var total = 0;
      var smallestMissing = DouyuProjectionSession.requiredCookies.length + 1;
      for (final url in urls) {
        if (isWebLoginClosed) return false;
        List<Cookie> cookies;
        try {
          cookies = await cookieManager.getCookies(url: WebUri(url));
        } catch (_) {
          Log.d('斗鱼原生 Cookie 快照暂不可读');
          continue;
        }
        if (isWebLoginClosed) return false;
        total += cookies.length;
        lastCookieCount.value = total;
        final now = DateTime.now().millisecondsSinceEpoch;
        final records = [
          for (final cookie in cookies)
            {...cookie.toJson(), 'value': cookie.value.toString()},
        ];
        final values = <String, String>{
          for (final record in records)
            if (record['expiresDate'] is! num ||
                record['expiresDate'] <= 0 ||
                record['expiresDate'] > now)
              record['name'] as String: record['value'] as String,
        };
        final missing = [
          for (final name in [
            'dy_auth',
            ...DouyuProjectionSession.requiredCookies
          ])
            if (values[name]?.isNotEmpty != true) name,
        ];
        if (missing.length < smallestMissing) {
          smallestMissing = missing.length;
          failureMessage.value = missing.contains('dy_auth')
              ? '尚未读取到斗鱼登录票据，请确认登录完成后重试'
              : '已读取到登录票据，直链授权还缺少 ${missing.length} 项，请完成登录后重试';
        }
        if (missing.isNotEmpty) continue;
        final session = DouyuProjectionSession.fromCookies(values);
        if (session.validationIssue != null) {
          failureMessage.value = '斗鱼直链授权字段格式不完整，请重新登录后重试';
          continue;
        }
        if (revision != service.authorizationRevision) {
          failureMessage.value = '斗鱼账号已更新，请重试授权';
          return false;
        }
        final sameRejectedAuth =
            service.authInvalid.value && values['dy_auth'] == service.auth;
        await service.saveAuthorization(records);
        if (isWebLoginClosed) return false;
        if (sameRejectedAuth &&
            !await service.renewAuthorization(allowWebRefresh: false)) {
          failureMessage.value = '当前斗鱼票据仍未恢复，请在页面完成登录后重试';
          return false;
        }
        if (isWebLoginClosed) return false;
        successed.value = true;
        return true;
      }
      if (total == 0) {
        failureMessage.value = '未读取到斗鱼 Cookie，请确认页面已完全加载并登录';
      }
      return false;
    } catch (e) {
      Log.logPrint('斗鱼直链授权保存未完成（${e.runtimeType}）');
      if (!isWebLoginClosed) {
        failureMessage.value = '斗鱼直链授权保存未完成，请重试';
      }
      return false;
    } finally {
      if (!isWebLoginClosed) verifying.value = false;
    }
  }

  Future<bool> confirmLogin() async {
    if (isWebLoginClosed) return false;
    if (successed.value) return true;
    for (var i = 0; i < 5; i++) {
      var guard = 0;
      while (!isWebLoginClosed && verifying.value && guard < 20) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        guard++;
      }
      if (isWebLoginClosed) return false;
      if (await tryExtract()) return true;
      if (i < 4) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
    return false;
  }

  @override
  void onClose() {
    _successWorker?.dispose();
    _successWorker = null;
    super.onClose();
  }
}
