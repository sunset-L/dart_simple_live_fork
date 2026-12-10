import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/modules/mine/account/douyin/cookie_config_dialog.dart';
import 'package:simple_live_app/modules/mine/account/kuaishou/cookie_config_dialog.dart';
import 'package:simple_live_app/routes/route_path.dart';
import 'package:simple_live_app/services/bilibili_account_service.dart';
import 'package:simple_live_app/services/douyin_account_service.dart';
import 'package:simple_live_app/services/douyu_account_service.dart';
import 'package:simple_live_app/services/kuaishou_account_service.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:url_launcher/url_launcher.dart';

class AccountController extends GetxController {
  void bilibiliTap() async {
    if (BiliBiliAccountService.instance.logined.value) {
      var result = await Utils.showAlertDialog("确定要退出哔哩哔哩账号吗？", title: "退出登录");
      if (result) {
        BiliBiliAccountService.instance.logout();
      }
    } else {
      //AppNavigator.toBiliBiliLogin();
      bilibiliLogin();
    }
  }

  void bilibiliLogin() {
    Utils.showBottomSheet(
      title: "登录哔哩哔哩",
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Visibility(
            visible: Platform.isAndroid || Platform.isIOS,
            child: ListTile(
              leading: const Icon(Icons.account_circle_outlined),
              title: const Text("Web登录"),
              subtitle: const Text("填写用户名密码登录"),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Get.back();
                Get.toNamed(RoutePath.kBiliBiliWebLogin);
              },
            ),
          ),
          ListTile(
            leading: const Icon(Icons.qr_code),
            title: const Text("扫码登录"),
            subtitle: const Text("使用哔哩哔哩APP扫描二维码登录"),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Get.back();
              Get.toNamed(RoutePath.kBiliBiliQRLogin);
            },
          ),
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text("Cookie登录"),
            subtitle: const Text("手动输入Cookie登录"),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Get.back();
              doBiliBiliCookieLogin();
            },
          ),
        ],
      ),
    );
  }

  void doBiliBiliCookieLogin() async {
    var cookie = await Utils.showEditTextDialog(
      "",
      title: "请输入Cookie",
      hintText: "整段粘贴即可，如 SESSDATA=xxx; buvid3=yyy; bili_jct=zzz;",
    );
    if (cookie == null || cookie.isEmpty) {
      return;
    }
    // 入口处先规范化，顺手把明显缺东西的情况挡下来。
    //
    // 少了 buvid3 时请求等价于匿名访问，B 站风控会直接给 412，
    // 表现是「明明填了 Cookie，进直播间还是加载失败」。
    final normalized = normalizeCookie(cookie);
    if (normalized.isEmpty) {
      SmartDialog.showToast("Cookie 格式不正确，请整段复制后粘贴");
      return;
    }
    if (!hasCookieValue(normalized, "SESSDATA")) {
      final go = await Utils.showAlertDialog(
        "未检测到 SESSDATA，这份 Cookie 里没有登录凭证，登录后依然只能看低清晰度。仍要保存吗？",
        title: "Cookie 不完整",
      );
      if (!go) {
        return;
      }
    }
    BiliBiliAccountService.instance.setCookie(normalized);
    await BiliBiliAccountService.instance.loadUserInfo();
    if (BiliBiliAccountService.instance.logined.value &&
        BiliBiliAccountService.instance.name.value != "未登录") {
      SmartDialog.showToast(
          "已登录：${BiliBiliAccountService.instance.name.value}");
    }
  }

  void douyinTap() {
    final service = DouyinAccountService.instance;
    Utils.showCompactBottomSheet(
      title: '抖音直播',
      maxHeightRatio: 0.8,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Obx(() => ListTile(
                  leading: const Icon(Icons.login),
                  title: const Text('网页登录授权'),
                  subtitle: Text(service.hasAuthorization.value
                      ? '已保存完整授权，可重新登录后更新'
                      : '登录官方网页，保存完整授权供各功能按需使用'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    Get.back();
                    Get.toNamed(RoutePath.kDouyinTtwidLogin);
                  },
                )),
            Obx(() => SwitchListTile(
                  title: const Text('启用取流授权'),
                  subtitle: const Text('开启后使用网页登录态取流，关闭时使用游客 ttwid'),
                  value: service.streamAuthEnabled.value,
                  onChanged: (value) => _setDouyinAuthorization(
                      DouyinAuthorizationUse.stream, value),
                )),
            Obx(() => SwitchListTile(
                  title: const Text('启用搜索授权'),
                  subtitle: const Text('开启后使用网页登录态，通过 API 搜索主播和直播间'),
                  value: service.searchAuthEnabled.value,
                  onChanged: (value) => _setDouyinAuthorization(
                      DouyinAuthorizationUse.search, value),
                )),
            Obx(() => SwitchListTile(
                  title: const Text('启用弹幕授权'),
                  subtitle: const Text('开启后使用网页登录态连接弹幕，关闭时使用游客弹幕'),
                  value: service.danmakuAuthEnabled.value,
                  onChanged: (value) => _setDouyinAuthorization(
                      DouyinAuthorizationUse.danmaku, value),
                )),
            const Divider(height: 1),
            Obx(() => ListTile(
                  leading: const Icon(Icons.edit_outlined),
                  title: const Text('手动填写 Cookie'),
                  subtitle: Text(service.authorizationCookieCount.value > 0 ||
                          service.hasCookie.value
                      ? '已保存 Cookie，点击修改或恢复默认'
                      : '可粘贴完整 Cookie，也兼容单独填写 ttwid'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    Get.back();
                    doDouyinCookieConfig();
                  },
                )),
          ],
        ),
      ),
    );
  }

  Future<void> _setDouyinAuthorization(
      DouyinAuthorizationUse use, bool value) async {
    try {
      await DouyinAccountService.instance.setAuthorizationEnabled(use, value);
    } on CoreError catch (error) {
      SmartDialog.showToast(error.message);
    } catch (_) {
      SmartDialog.showToast('保存授权开关失败，请稍后重试');
    }
  }

  void doDouyinCookieConfig() {
    Get.dialog<void>(const DouyinCookieConfigDialog());
  }

  void kuaishouTap() {
    final service = KuaishouAccountService.instance;
    Utils.showCompactBottomSheet(
      title: '快手账号',
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (Platform.isAndroid || Platform.isIOS)
              ListTile(
                leading: const Icon(Icons.login),
                title: const Text('网页登录授权'),
                subtitle: const Text('在快手官网登录后保存授权'),
                onTap: () {
                  Get.back();
                  Get.toNamed(RoutePath.kKuaishouWebLogin);
                },
              )
            else
              ListTile(
                leading: const Icon(Icons.open_in_browser),
                title: const Text('在浏览器打开快手'),
                subtitle: const Text('登录后可返回这里手动填写 Cookie'),
                onTap: () async {
                  try {
                    if (await launchUrl(
                      Uri.parse(KuaishouAccountService.loginUrl),
                      mode: LaunchMode.externalApplication,
                    )) {
                      return;
                    }
                  } catch (_) {}
                  SmartDialog.showToast('无法打开快手官网，请在浏览器中打开');
                },
              ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('手动填写 Cookie'),
              onTap: () {
                Get.back();
                Get.dialog<void>(const KuaishouCookieConfigDialog());
              },
            ),
            Obx(() => service.authorization.hasData
                ? ListTile(
                    leading: const Icon(Icons.logout),
                    title: const Text('清除本机授权'),
                    onTap: () async {
                      Get.back();
                      if (!await Utils.showAlertDialog('确定清除本机保存的快手授权吗？')) {
                        return;
                      }
                      try {
                        await service.clearAuthorization();
                        SmartDialog.showToast('已清除快手授权');
                      } catch (_) {
                        SmartDialog.showToast('清除快手授权失败，请重试');
                      }
                    },
                  )
                : const SizedBox.shrink()),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------- 斗鱼账号

  /// 斗鱼账号入口
  ///
  /// 已登录 → 让用户选择「重新授权 / 退出登录」；
  /// 未登录 → 直接进网页授权页。
  void douyuTap() async {
    if (DouyuAccountService.instance.hasAuth.value) {
      Utils.showCompactBottomSheet(
        title: "斗鱼账号",
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.refresh),
                title: const Text("重新授权"),
                subtitle: const Text("补全或更新原画直链授权"),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Get.back();
                  toDouyuWebLogin();
                },
              ),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text("手动填写 Cookie"),
                subtitle: const Text("从浏览器 DevTools 复制"),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Get.back();
                  doDouyuAuthInput();
                },
              ),
              ListTile(
                leading: const Icon(Icons.logout),
                title: const Text("退出登录"),
                subtitle: const Text("清除本机保存的授权参数"),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  Get.back();
                  var result =
                      await Utils.showAlertDialog("确定要退出斗鱼账号吗？", title: "退出登录");
                  if (result) {
                    try {
                      await DouyuAccountService.instance.clearAuth();
                      SmartDialog.showToast("已清除斗鱼授权");
                    } catch (_) {
                      SmartDialog.showToast("清除斗鱼授权失败，请重试");
                    }
                  }
                },
              ),
            ],
          ),
        ),
      );
    } else {
      Utils.showCompactBottomSheet(
        title: "登录斗鱼",
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  "登录授权后，可获取用于投屏的原画独立直链。",
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.account_circle_outlined),
                title: const Text("网页登录授权"),
                subtitle: const Text("跳转斗鱼网页登录，自动获取授权参数"),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Get.back();
                  toDouyuWebLogin();
                },
              ),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text("手动填写 Cookie"),
                subtitle: const Text("已从浏览器 DevTools 拿到 Cookie 时使用"),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Get.back();
                  doDouyuAuthInput();
                },
              ),
            ],
          ),
        ),
      );
    }
  }

  void toDouyuWebLogin() {
    Get.toNamed(RoutePath.kDouyuWebLogin);
  }

  /// 手动填写完整 Cookie，也兼容旧版 dy_auth 票据。
  ///
  /// 保留这个入口是因为网页登录在部分机型上可能碰到 WebView 兼容问题，
  /// 手动粘贴是最后的可行路径。
  /// 整行 Cookie 同时保存普通播放票据和独立直链授权字段。
  Future<void> doDouyuAuthInput({String? initialValue}) async {
    final service = DouyuAccountService.instance;
    final originalInput = initialValue ?? service.manualCookieInput;
    final textController = TextEditingController(
      text: originalInput,
    );
    final input = await Get.dialog<String>(
      AlertDialog(
        title: const Text("填写斗鱼 Cookie"),
        content: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: TextField(
            controller: textController,
            minLines: 1,
            maxLines: 4,
            autofocus: true,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              contentPadding: const EdgeInsets.all(12),
              hintText: "粘贴完整 Cookie 以获取独立直链，也可填写旧版 dy_auth",
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: "复制",
                    onPressed: () async {
                      if (textController.text.isEmpty) return;
                      await Clipboard.setData(
                        ClipboardData(text: textController.text),
                      );
                      SmartDialog.showToast("已复制授权内容");
                    },
                    icon: const Icon(Icons.copy),
                  ),
                  IconButton(
                    tooltip: "清空输入",
                    onPressed: textController.clear,
                    icon: const Icon(Icons.clear),
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: Get.back,
            child: const Text("取消"),
          ),
          TextButton(
            onPressed: () => Get.back(result: textController.text),
            child: const Text("保存"),
          ),
        ],
      ),
    );
    textController.dispose();
    if (input == null || input.trim().isEmpty) {
      return;
    }
    if (initialValue == null && input == originalInput) {
      SmartDialog.showToast("授权内容未更改");
      return;
    }
    final value = DouyuAccountService.parseAuth(input);
    if (value.isEmpty) {
      SmartDialog.showToast("未识别到 dy_auth，请检查输入内容");
      return;
    }
    try {
      await service.setAuth(input);
    } catch (_) {
      SmartDialog.showToast("斗鱼授权保存失败，请检查 Cookie 后重试");
      return;
    }
    SmartDialog.showToast(service.hasProjectionAuthorization.value
        ? "斗鱼原画直链授权已保存"
        : "已保存播放票据，获取独立直链还需完整 Cookie 或重新网页登录");
    // 保存后异步校验一次，结果体现在账号页副标题上（不阻塞操作）
    service.verify().then((verdict) {
      if (verdict == false) {
        SmartDialog.showToast("该 dy_auth 校验未通过，可能已失效");
      } else if (verdict == true) {
        SmartDialog.showToast("斗鱼授权已生效，可观看原画");
      }
    });
  }
}
