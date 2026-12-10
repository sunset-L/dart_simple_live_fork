import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/modules/mine/account/kuaishou/web_login_controller.dart';
import 'package:simple_live_app/services/kuaishou_account_service.dart';

class KuaishouWebLoginPage extends GetView<KuaishouWebLoginController> {
  const KuaishouWebLoginPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('快手网页登录'),
        actions: [
          Obx(() => TextButton.icon(
                onPressed: controller.saving.value
                    ? null
                    : controller.saveAuthorization,
                icon: const Icon(Icons.check),
                label: Text(controller.saving.value ? '正在保存' : '保存授权'),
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
              '请在快手官网登录并完成页面提示的验证，然后点击“保存授权”。授权用于搜索和弹幕。',
              style: TextStyle(fontSize: 12),
            ),
          ),
          Expanded(
            child: InAppWebView(
              initialUrlRequest:
                  URLRequest(url: WebUri(KuaishouAccountService.loginUrl)),
              onWebViewCreated: controller.onWebViewCreated,
              initialSettings: InAppWebViewSettings(
                preferredContentMode: UserPreferredContentMode.DESKTOP,
                javaScriptEnabled: true,
                domStorageEnabled: true,
                thirdPartyCookiesEnabled: true,
                sharedCookiesEnabled: true,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
