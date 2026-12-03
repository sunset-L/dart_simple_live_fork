import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/modules/mine/account/douyin/ttwid_login_controller.dart';
import 'package:simple_live_core/simple_live_core.dart';

class DouyinTtwidLoginPage extends GetView<DouyinTtwidLoginController> {
  const DouyinTtwidLoginPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('抖音网页登录授权'),
        actions: [
          Obx(() => TextButton.icon(
                onPressed: controller.isSaving.value
                    ? null
                    : controller.saveAuthorization,
                icon: const Icon(Icons.check),
                label: Text(controller.isSaving.value ? '正在保存' : '保存授权'),
              )),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: const Text(
              '请在官方网页完成登录，再点击“保存授权”。完整登录凭证将保存在本机，取流、搜索、弹幕授权需在账号管理中分别开启。',
              style: TextStyle(fontSize: 12),
            ),
          ),
          Expanded(
            child: InAppWebView(
              onWebViewCreated: controller.onWebViewCreated,
              onLoadStop: controller.onLoadStop,
              onUpdateVisitedHistory: controller.onUpdateVisitedHistory,
              initialSettings: InAppWebViewSettings(
                userAgent: DouyinSite.kDefaultUserAgent,
                javaScriptEnabled: true,
                domStorageEnabled: true,
                thirdPartyCookiesEnabled: true,
                sharedCookiesEnabled: true,
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Obx(
                () => Text(
                  controller.isReading.value
                      ? '正在读取抖音 Cookie…'
                      : controller.detectedLogin.value
                          ? '已检测到登录凭证，可点击右上角保存完整授权'
                          : '尚未检测到登录凭证，请完成登录后点击保存授权',
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
