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
            child: Stack(
              fit: StackFit.expand,
              children: [
                InAppWebView(
                  initialUrlRequest:
                      URLRequest(url: WebUri(KuaishouAccountService.loginUrl)),
                  onWebViewCreated: controller.onWebViewCreated,
                  onLoadStart: controller.onLoadStart,
                  onLoadStop: controller.onLoadStop,
                  onReceivedError: (_, request, __) =>
                      controller.onLoadFailure(request),
                  onReceivedHttpError: (_, request, __) =>
                      controller.onLoadFailure(request),
                  onCreateWindow: controller.onCreateWindow,
                  initialSettings: InAppWebViewSettings(
                    userAgent: controller.userAgent,
                    javaScriptEnabled: true,
                    domStorageEnabled: true,
                    databaseEnabled: true,
                    thirdPartyCookiesEnabled: true,
                    sharedCookiesEnabled: true,
                    javaScriptCanOpenWindowsAutomatically: true,
                    supportMultipleWindows: true,
                  ),
                ),
                Obx(() {
                  if (!controller.loadFailed.value) return const SizedBox();
                  return ColoredBox(
                    color: Theme.of(context).colorScheme.surface,
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('快手登录页面加载失败'),
                          TextButton.icon(
                            onPressed: controller.reopenLoginPage,
                            icon: const Icon(Icons.refresh),
                            label: const Text('重新打开快手官网'),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
