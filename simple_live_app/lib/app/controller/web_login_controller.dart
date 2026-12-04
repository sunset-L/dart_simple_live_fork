import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/app/log.dart';

/// 登录页共用的 WebView 生命周期，仅在 Android 清理网页资源缓存。
abstract class WebLoginController extends BaseController {
  static final _activeControllers = <WebLoginController>{};
  static int _cacheRevision = 0;

  InAppWebViewController? webViewController;
  bool _closing = false;

  bool get isWebLoginClosed => _closing || isClosed;

  @override
  void onInit() {
    _activeControllers.add(this);
    _cacheRevision++;
    super.onInit();
  }

  @override
  void onClose() {
    _closing = true;
    // 原生视图由 InAppWebView widget 销毁，这里只释放 Dart 引用。
    webViewController = null;
    _activeControllers.remove(this);
    final revision = ++_cacheRevision;
    super.onClose();
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      unawaited(_clearResourceCache(revision));
    }
  }

  static Future<void> _clearResourceCache(int revision) async {
    try {
      // 等退出帧完成，避免在登录页面仍挂载时清理共享缓存。
      await WidgetsBinding.instance.endOfFrame;
      await Future<void>.delayed(Duration.zero);
      if (_activeControllers.isNotEmpty || revision != _cacheRevision) return;
      // 必须使用静态 API。插件旧实例 clearCache() 还会删除登录数据。
      // Android 静态实现只调用 WebView.clearCache(true)，保留 Cookie、
      // WebStorage 和 IndexedDB；缓存为整个应用的 WebView 共享。
      await InAppWebViewController.clearAllCache(includeDiskFiles: true);
    } catch (_) {
      Log.w('登录网页资源缓存清理失败');
    }
  }
}
