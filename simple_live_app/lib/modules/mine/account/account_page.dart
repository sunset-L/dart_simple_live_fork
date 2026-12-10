import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/modules/mine/account/account_controller.dart';
import 'package:simple_live_app/services/bilibili_account_service.dart';
import 'package:simple_live_app/services/douyin_account_service.dart';
import 'package:simple_live_app/services/douyu_account_service.dart';
import 'package:simple_live_app/services/kuaishou_account_service.dart';
import 'package:simple_live_app/widgets/scroll_to_top.dart';

class AccountPage extends GetView<AccountController> {
  const AccountPage({Key? key}) : super(key: key);

  /// 斗鱼登录状态的副标题
  String _douyuSubtitle() {
    final service = DouyuAccountService.instance;
    if (!service.hasAuth.value) {
      return "未授权，登录后可获取原画独立直链";
    }
    if (service.hasProjectionAuthorization.value) {
      return "已保存原画独立直链授权";
    }
    if (service.authInvalid.value) {
      return "播放票据已失效，请重新授权";
    }
    return "已保存播放票据，获取原画独立直链需重新授权";
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const ScrollToTopTitle(child: Text("账号管理")),
      ),
      body: ListView(
        children: [
          const Padding(
            padding: AppStyle.edgeInsetsA12,
            child: Text(
              "B站与斗鱼登录获取更高画质，抖音和快手登录可用搜索",
              textAlign: TextAlign.center,
            ),
          ),
          Obx(
            () => ListTile(
              leading: Image.asset(
                'assets/images/bilibili_2.png',
                width: 36,
                height: 36,
              ),
              title: const Text("哔哩哔哩"),
              subtitle: Text(BiliBiliAccountService.instance.name.value),
              trailing: BiliBiliAccountService.instance.logined.value
                  ? const Icon(Icons.logout)
                  : const Icon(Icons.chevron_right),
              onTap: controller.bilibiliTap,
            ),
          ),
          Obx(
            () => ListTile(
              leading: Image.asset(
                'assets/images/douyu.png',
                width: 36,
                height: 36,
              ),
              title: const Text("斗鱼直播"),
              subtitle: Text(_douyuSubtitle()),
              trailing: DouyuAccountService.instance.hasAuth.value
                  ? const Icon(Icons.logout)
                  : const Icon(Icons.chevron_right),
              onTap: controller.douyuTap,
            ),
          ),
          ListTile(
            leading: Image.asset(
              'assets/images/huya.png',
              width: 36,
              height: 36,
            ),
            title: const Text("虎牙直播"),
            subtitle: const Text("无需登录"),
            enabled: false,
            trailing: const Icon(Icons.chevron_right),
          ),
          Obx(
            () => ListTile(
              leading: Image.asset(
                'assets/images/douyin.png',
                width: 36,
                height: 36,
              ),
              title: const Text("抖音直播"),
              subtitle:
                  Text(DouyinAccountService.instance.authorizationSummary),
              trailing: const Icon(Icons.chevron_right),
              onTap: controller.douyinTap,
            ),
          ),
          Obx(
            () => ListTile(
              leading: Image.asset(
                'assets/images/kuaishou.png',
                width: 36,
                height: 36,
              ),
              title: const Text('快手直播'),
              subtitle:
                  Text(KuaishouAccountService.instance.authorizationSummary),
              trailing: const Icon(Icons.chevron_right),
              onTap: controller.kuaishouTap,
            ),
          ),
        ],
      ),
    ).withScrollToTop();
  }
}
