import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/modules/mine/account/douyin/ttwid_login_controller.dart';
import 'package:simple_live_app/services/douyin_search_browser_capture.dart';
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
              '请在官方网页登录，并搜索一次直播；如有验证码，请先完成验证，再点击“保存授权”。登录凭证和搜索浏览器参数保存在本机，授权开关需分别开启。',
              style: TextStyle(fontSize: 12),
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Obx(() => TextButton.icon(
                  onPressed: controller.isSaving.value
                      ? null
                      : controller.openSearchPage,
                  icon: const Icon(Icons.search),
                  label: const Text('打开直播搜索页'),
                )),
          ),
          Expanded(
            child: InAppWebView(
              initialUserScripts: UnmodifiableListView([
                UserScript(
                  source: DouyinSearchBrowserCapture.installScript,
                  injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
                  forMainFrameOnly: true,
                ),
              ]),
              onWebViewCreated: controller.onWebViewCreated,
              onLoadStop: controller.onLoadStop,
              onUpdateVisitedHistory: controller.onUpdateVisitedHistory,
              initialSettings: InAppWebViewSettings(
                userAgent: DouyinSearchBrowser.defaultUserAgent,
                preferredContentMode: UserPreferredContentMode.DESKTOP,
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
