import 'dart:async';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_core/simple_live_core.dart';

/// 手动登录和静默刷新使用相同的桌面页面和系统 WebView 登录状态。
class DouyuWebLogin {
  static const url = 'https://www.douyu.com/member/login';

  static InAppWebViewSettings settings() => InAppWebViewSettings(
        userAgent: DouyuSite.kUserAgent,
        javaScriptEnabled: true,
        domStorageEnabled: true,
        thirdPartyCookiesEnabled: true,
        sharedCookiesEnabled: true,
      );

  static bool _isLoginSite(Uri? uri) =>
      uri != null &&
      uri.scheme == 'https' &&
      uri.port == 443 &&
      (uri.host == 'douyu.com' || uri.host.endsWith('.douyu.com'));

  /// 仅尝试恢复已有登录。网页要求交互时超时退出，不跳转到登录页。
  static Future<T?> refresh<T>(Future<T?> Function() readFresh,
      {required bool Function() isCurrent}) async {
    if (!GetPlatform.isAndroid && !GetPlatform.isIOS) return null;
    final loaded = Completer<void>();
    final view = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(url)),
      initialSettings: settings()..useShouldOverrideUrlLoading = true,
      shouldOverrideUrlLoading: (_, action) async =>
          !action.isForMainFrame || _isLoginSite(action.request.url)
              ? NavigationActionPolicy.ALLOW
              : NavigationActionPolicy.CANCEL,
      onLoadStop: (_, uri) {
        if (!loaded.isCompleted && _isLoginSite(uri)) loaded.complete();
      },
    );
    var finished = false;
    Future<T?> run() async {
      await view.run();
      if (finished) {
        await view.dispose();
        return null;
      }
      // 页面脚本可能在加载完成前后异步更新登录状态。
      await loaded.future.timeout(const Duration(seconds: 2), onTimeout: () {});
      while (!finished && isCurrent()) {
        final result = await readFresh();
        if (result != null) return result;
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
      return null;
    }

    try {
      return await run()
          .timeout(const Duration(seconds: 6), onTimeout: () => null);
    } finally {
      finished = true;
      if (view.isRunning()) {
        try {
          await view.dispose();
        } catch (_) {
          Log.d('斗鱼静默授权网页释放失败');
        }
      }
    }
  }
}
