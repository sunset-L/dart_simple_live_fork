import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:image_gallery_saver_plus/image_gallery_saver_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:remixicon/remixicon.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/routes/route_path.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:simple_live_app/widgets/scroll_to_top.dart';

class MinePage extends StatelessWidget {
  const MinePage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: Get.isDarkMode
          ? SystemUiOverlayStyle.light.copyWith(
              systemNavigationBarColor: Colors.transparent,
            )
          : SystemUiOverlayStyle.dark.copyWith(
              systemNavigationBarColor: Colors.transparent,
            ),
      child: SafeArea(
        child: ListView(
          padding: AppStyle.edgeInsetsA4,
          children: [
            AppStyle.vGap12,
            ListTile(
              leading: Image.asset(
                'assets/images/logo.png',
                width: 56,
                height: 56,
              ),
              title: ScrollToTopTitle(
                onTap: _showAboutDialog,
                child: const Text(
                  "Simple Live",
                  style: TextStyle(height: 1.0),
                ),
              ),
              subtitle: const Text("简简单单看直播"),
              trailing: const Icon(Icons.chevron_right),
              onTap: _showAboutDialog,
            ),
            Divider(
              indent: 12,
              endIndent: 12,
              color: Colors.grey.withAlpha(25),
            ),
            ListTile(
              leading: const Icon(Remix.account_circle_line),
              title: const Text("账号管理"),
              trailing: const Icon(
                Icons.chevron_right,
                color: Colors.grey,
              ),
              onTap: () {
                Get.toNamed(RoutePath.kSettingsAccount);
              },
            ),
            Divider(
              indent: 12,
              endIndent: 12,
              color: Colors.grey.withAlpha(25),
            ),
            ListTile(
              leading: const Icon(Icons.devices),
              title: const Text("数据同步"),
              trailing: const Icon(
                Icons.chevron_right,
                color: Colors.grey,
              ),
              onTap: () {
                Get.toNamed(RoutePath.kSync);
              },
            ),
            Divider(
              indent: 12,
              endIndent: 12,
              color: Colors.grey.withAlpha(25),
            ),
            ListTile(
              leading: const Icon(Remix.link),
              title: const Text("链接解析"),
              trailing: const Icon(
                Icons.chevron_right,
                color: Colors.grey,
              ),
              onTap: () {
                Get.toNamed(RoutePath.kTools);
              },
            ),
            Divider(
              indent: 12,
              endIndent: 12,
              color: Colors.grey.withAlpha(25),
            ),
            _buildCard(
              context,
              children: [
                ListTile(
                  leading: const Icon(Remix.moon_line),
                  title: const Text("外观设置"),
                  trailing: const Icon(
                    Icons.chevron_right,
                    color: Colors.grey,
                  ),
                  onTap: () {
                    Get.toNamed(RoutePath.kAppstyleSetting);
                  },
                ),
                ListTile(
                  leading: const Icon(Remix.home_2_line),
                  title: const Text("主页设置"),
                  trailing: const Icon(
                    Icons.chevron_right,
                    color: Colors.grey,
                  ),
                  onTap: () {
                    Get.toNamed(RoutePath.kSettingsIndexed);
                  },
                ),
                ListTile(
                  leading: const Icon(Remix.play_circle_line),
                  title: const Text("直播设置"),
                  trailing: const Icon(
                    Icons.chevron_right,
                    color: Colors.grey,
                  ),
                  onTap: () {
                    Get.toNamed(RoutePath.kSettingsPlay);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.picture_in_picture_alt_outlined),
                  title: const Text("小窗设置"),
                  trailing: const Icon(
                    Icons.chevron_right,
                    color: Colors.grey,
                  ),
                  onTap: () {
                    Get.toNamed(RoutePath.kSettingsFloatingWindow);
                  },
                ),
                ListTile(
                  leading: const Icon(Remix.text),
                  title: const Text("弹幕设置"),
                  trailing: const Icon(
                    Icons.chevron_right,
                    color: Colors.grey,
                  ),
                  onTap: () {
                    Get.toNamed(RoutePath.kSettingsDanmu);
                  },
                ),
                ListTile(
                  leading: const Icon(Remix.heart_line),
                  title: const Text("关注设置"),
                  trailing: const Icon(
                    Icons.chevron_right,
                    color: Colors.grey,
                  ),
                  onTap: () {
                    Get.toNamed(RoutePath.kSettingsFollow);
                  },
                ),
                ListTile(
                  leading: const Icon(Remix.timer_2_line),
                  title: const Text("定时关闭"),
                  trailing: const Icon(
                    Icons.chevron_right,
                    color: Colors.grey,
                  ),
                  onTap: () {
                    Get.toNamed(RoutePath.kSettingsAutoExit);
                  },
                ),
                ListTile(
                  leading: const Icon(Remix.apps_line),
                  title: const Text("其他设置"),
                  trailing: const Icon(
                    Icons.chevron_right,
                    color: Colors.grey,
                  ),
                  onTap: () {
                    Get.toNamed(RoutePath.kSettingsOther);
                  },
                ),
              ],
            ),
            Divider(
              indent: 12,
              endIndent: 12,
              color: Colors.grey.withAlpha(25),
            ),
            _buildCard(
              context,
              children: [
                const ListTile(
                  leading: Icon(Remix.error_warning_line),
                  title: Text("免责声明"),
                  trailing: Icon(
                    Icons.chevron_right,
                    color: Colors.grey,
                  ),
                  onTap: Utils.showStatement,
                ),
                ListTile(
                  leading: const Icon(Remix.github_line),
                  title: const Text("开源主页"),
                  trailing: const Icon(
                    Icons.chevron_right,
                    color: Colors.grey,
                  ),
                  onTap: () {
                    launchUrlString(
                      "https://github.com/sunset-L/dart_simple_live_fork",
                      mode: LaunchMode.externalApplication,
                    );
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    ).withScrollToTop();
  }

  void _showAboutDialog() {
    Get.dialog(AboutDialog(
      applicationIcon: Image.asset(
        'assets/images/logo.png',
        width: 48,
        height: 48,
      ),
      applicationName: "Simple Live",
      applicationVersion: "简简单单看直播",
      applicationLegalese: "Ver ${Utils.packageInfo.version}",
      children: [
        AppStyle.vGap12,
        TextButton(
          onPressed: _showSupportDialog,
          child: const Text("想第一时间获取更新？想提出一些需求？点击这里"),
        ),
      ],
    ));
  }

  static const _rewardQrCodeAsset = 'assets/images/reward_qrcode.png';

  void _showSupportDialog() {
    var isSaving = false;
    Get.dialog(
      StatefulBuilder(
        builder: (dialogContext, setState) => AlertDialog(
          title: const Text("更新与需求反馈"),
          scrollable: true,
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  "赞赏时的留言留下邮箱，更新时自动发送app到你的邮箱，或者提出一些需求我会与你留下的邮箱联系",
                ),
                const SizedBox(height: 16),
                Center(
                  child: Image.asset(
                    _rewardQrCodeAsset,
                    width: 240,
                    fit: BoxFit.contain,
                    semanticLabel: "赞赏码",
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Get.back(),
              child: const Text("关闭"),
            ),
            TextButton(
              onPressed: isSaving
                  ? null
                  : () async {
                      setState(() => isSaving = true);
                      try {
                        await _saveRewardQrCode();
                      } finally {
                        if (dialogContext.mounted) {
                          setState(() => isSaving = false);
                        }
                      }
                    },
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // 按字形的视觉中心微调，而不只对齐图标与文字的布局框。
                  Transform.translate(
                    offset: const Offset(0, 2),
                    child: const Icon(Icons.download_outlined, size: 18),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    isSaving ? "保存中…" : "保存赞赏码",
                    style: const TextStyle(
                      height: 1,
                      leadingDistribution: TextLeadingDistribution.even,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _saveRewardQrCode() async {
    try {
      if (Platform.isAndroid) {
        final androidInfo = await Utils.deviceInfo.androidInfo;
        // Android 10 及以上通过 MediaStore 保存，无需申请存储权限。
        if (androidInfo.version.sdkInt < 29 &&
            !await Permission.storage.request().isGranted) {
          SmartDialog.showToast("请授予存储权限后重试");
          return;
        }
      } else if (Platform.isIOS && !await Utils.checkPhotoPermission()) {
        return;
      }

      final data = await rootBundle.load(_rewardQrCodeAsset);
      final bytes =
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      if (Platform.isAndroid || Platform.isIOS) {
        final result = await ImageGallerySaverPlus.saveImage(
          bytes,
          quality: 100,
          name: "simple_live_reward_${DateTime.now().millisecondsSinceEpoch}",
        );
        if (result is Map && result['isSuccess'] == true) {
          SmartDialog.showToast("赞赏码已保存到相册");
        } else {
          SmartDialog.showToast("保存失败，请检查相册权限后重试");
        }
      } else {
        final path = await FilePicker.platform.saveFile(
          dialogTitle: "保存赞赏码",
          fileName: "simple_live_reward.png",
          type: FileType.custom,
          allowedExtensions: ['png'],
        );
        if (path == null) {
          return;
        }
        await File(path).writeAsBytes(bytes);
        SmartDialog.showToast("赞赏码已保存");
      }
    } catch (_) {
      SmartDialog.showToast("保存失败，请稍后重试");
    }
  }

  Widget _buildCard(BuildContext context, {required List<Widget> children}) {
    return Theme(
      data: Theme.of(context).copyWith(
        listTileTheme: ListTileThemeData(
          shape: RoundedRectangleBorder(borderRadius: AppStyle.radius8),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}
