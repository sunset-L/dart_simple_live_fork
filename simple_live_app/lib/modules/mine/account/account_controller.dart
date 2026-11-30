import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/routes/route_path.dart';
import 'package:simple_live_app/services/bilibili_account_service.dart';
import 'package:simple_live_app/services/douyin_account_service.dart';
import 'package:simple_live_app/services/douyu_account_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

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
    Utils.showCompactBottomSheet(
      title: "抖音直播 ttwid",
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.login),
            title: const Text("网页登录授权"),
            subtitle: const Text("打开抖音直播页面并读取 ttwid"),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Get.back();
              Get.toNamed(RoutePath.kDouyinTtwidLogin);
            },
          ),
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: const Text("手动填写 ttwid"),
            subtitle: const Text("可填写 ttwid 值或整行 Cookie"),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Get.back();
              doDouyinCookieConfig();
            },
          ),
          ListTile(
            leading: const Icon(Icons.restore),
            title: const Text("恢复默认 ttwid"),
            subtitle: const Text("清除手动填写值并重新获取游客凭证"),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              Get.back();
              final service = DouyinAccountService.instance;
              if (service.hasCookie.value) {
                final confirmed = await Utils.showAlertDialog(
                  "将清除手动填写的 ttwid，并切换为自动获取游客凭证。继续吗？",
                  title: "恢复默认 ttwid",
                );
                if (!confirmed) return;
              }

              SmartDialog.showLoading(msg: "正在恢复默认 ttwid...");
              try {
                final refreshed = await service.restoreDefaultTtwid();
                SmartDialog.dismiss(status: SmartStatus.loading);
                SmartDialog.showToast(
                  refreshed
                      ? "已恢复默认 ttwid，游客凭证已刷新"
                      : "已恢复自动获取，但当前无法获取游客凭证，请检查网络后重试",
                );
              } catch (_) {
                SmartDialog.dismiss(status: SmartStatus.loading);
                SmartDialog.showToast("恢复默认 ttwid 失败，请稍后重试");
              }
            },
          ),
        ],
      ),
    );
  }

  void doDouyinCookieConfig() async {
    final savedCookie = DouyinAccountService.instance.cookie;
    final initialValue = savedCookie.startsWith('ttwid=')
        ? savedCookie.substring('ttwid='.length)
        : savedCookie;
    final input = await Utils.showEditTextDialog(
      initialValue,
      title: "请输入抖音 ttwid",
      hintText: "填写 ttwid 值，或粘贴包含 ttwid 的 Cookie",
    );
    if (input == null || input.trim().isEmpty) {
      return;
    }

    final ttwid = _parseDouyinTtwid(input);
    if (ttwid == null) {
      SmartDialog.showToast("未找到有效的 ttwid，请检查输入内容");
      return;
    }
    DouyinAccountService.instance.setCookie(ttwid);
    SmartDialog.showToast("抖音 ttwid 已保存");
  }

  String? _parseDouyinTtwid(String input) {
    final value = input.trim();
    for (final part in value.split(';')) {
      final separator = part.indexOf('=');
      if (separator <= 0) continue;
      final name = part.substring(0, separator).trim();
      if (name.toLowerCase() == 'ttwid') {
        final cookieValue = part.substring(separator + 1).trim();
        return cookieValue.isEmpty ? null : 'ttwid=$cookieValue';
      }
    }
    if (!value.contains('=') && !value.contains(';')) {
      return 'ttwid=$value';
    }
    return null;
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
                subtitle: const Text("当前授权可能已失效时使用"),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Get.back();
                  toDouyuWebLogin();
                },
              ),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text("手动填写 dy_auth"),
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
                    DouyuAccountService.instance.clearAuth();
                    SmartDialog.showToast("已清除斗鱼授权，画质与地址有效期将恢复默认");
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
                  "登录后可看原画，且播放地址不再 5 分钟过期。授权仅保存在本机。",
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
                title: const Text("手动填写 dy_auth"),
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

  Future<void> toDouyuWebLogin() async {
    final authorized = await Get.toNamed(RoutePath.kDouyuWebLogin);
    if (authorized == true) {
      await doDouyuAuthInput(
        initialValue: DouyuAccountService.instance.auth,
      );
    }
  }

  /// 手动填写 dy_auth
  ///
  /// 保留这个入口是因为网页登录在部分机型上可能碰到 WebView 兼容问题，
  /// 手动粘贴是最后的可行路径。
  /// 输入框允许粘贴整行 Cookie，会自动抽出 `dy_auth` 的值。
  Future<void> doDouyuAuthInput({String? initialValue}) async {
    final service = DouyuAccountService.instance;
    final textController = TextEditingController(
      text: initialValue ?? service.auth,
    );
    final input = await Get.dialog<String>(
      AlertDialog(
        title: const Text("填写 dy_auth"),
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
              hintText: "粘贴 dy_auth 的值，或整行 Cookie",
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
                      SmartDialog.showToast("已复制 dy_auth");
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
    final value = DouyuAccountService.parseAuth(input);
    if (value.isEmpty) {
      SmartDialog.showToast("未识别到 dy_auth，请检查输入内容");
      return;
    }
    service.setAuth(value);
    SmartDialog.showToast("斗鱼授权已保存");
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
