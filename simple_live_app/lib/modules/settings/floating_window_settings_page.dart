import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/routes/route_path.dart';
import 'package:simple_live_app/services/native_player_bridge.dart';
import 'package:simple_live_app/widgets/settings/settings_action.dart';
import 'package:simple_live_app/widgets/settings/settings_card.dart';
import 'package:simple_live_app/widgets/settings/settings_number.dart';
import 'package:simple_live_app/widgets/settings/settings_switch.dart';
import 'package:simple_live_app/widgets/scroll_to_top.dart';

enum _PermissionAction { check, requestIfNeeded, openSettings }

class FloatingWindowSettingsPage extends StatefulWidget {
  const FloatingWindowSettingsPage({super.key});

  @override
  State<FloatingWindowSettingsPage> createState() =>
      _FloatingWindowSettingsPageState();
}

class _FloatingWindowSettingsPageState extends State<FloatingWindowSettingsPage>
    with WidgetsBindingObserver {
  bool _supported = GetPlatform.isAndroid;
  bool? _permission;
  bool _checkingPermission = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refreshPermission(_PermissionAction.requestIfNeeded);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshPermission();
  }

  Future<void> _refreshPermission([
    _PermissionAction action = _PermissionAction.check,
  ]) async {
    if (!_supported || _checkingPermission) return;
    _checkingPermission = true;
    try {
      final native = NativePlayerBridge.instance;
      if (await native.isTvDevice()) {
        if (mounted) setState(() => _supported = false);
        return;
      }
      final granted = await native.hasOverlayPermission();
      if (!mounted) return;
      setState(() => _permission = granted);
      if (action == _PermissionAction.openSettings ||
          (action == _PermissionAction.requestIfNeeded && !granted)) {
        await native.requestOverlayPermission();
      }
    } catch (e) {
      Log.logPrint(e);
      if (mounted && action != _PermissionAction.check) {
        SmartDialog.showToast("无法打开悬浮窗权限设置");
      }
    } finally {
      _checkingPermission = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppSettingsController.instance;
    return Scaffold(
      appBar: AppBar(title: const ScrollToTopTitle(child: Text("小窗设置"))),
      body: ListView(
        padding: AppStyle.edgeInsetsA12,
        children: [
          SettingsCard(
            child: Column(
              children: [
                IgnorePointer(
                  ignoring: !_supported,
                  child: Opacity(
                    opacity: _supported ? 1 : 0.5,
                    child: Obx(
                      () => SettingsSwitch(
                        title: "启用小窗",
                        value: settings.floatingWindowEnable.value,
                        onChanged: (value) {
                          settings.setFloatingWindowEnable(value);
                          if (value) {
                            _refreshPermission(
                                _PermissionAction.requestIfNeeded);
                          }
                        },
                      ),
                    ),
                  ),
                ),
                AppStyle.divider,
                SettingsAction(
                  title: "悬浮窗权限",
                  value: !_supported
                      ? "当前设备不支持"
                      : _permission == null
                          ? "检查中"
                          : _permission!
                              ? "已授权"
                              : "未授权",
                  onTap: _supported
                      ? () => _refreshPermission(_PermissionAction.openSettings)
                      : null,
                ),
                AppStyle.divider,
                Obx(() {
                  final enabled =
                      _supported && settings.floatingWindowEnable.value;
                  return IgnorePointer(
                    ignoring: !enabled,
                    child: Opacity(
                      opacity: enabled ? 1 : 0.5,
                      child: SettingsSwitch(
                        title: "强制小窗",
                        subtitle: "默认播放页返回开启小窗，开启本设置后任何操作离开本app都会小窗播放",
                        value: settings.floatingWindowOnLeave.value,
                        onChanged: (value) {
                          settings.setFloatingWindowOnLeave(value);
                          if (value) {
                            _refreshPermission(
                                _PermissionAction.requestIfNeeded);
                          }
                        },
                      ),
                    ),
                  );
                }),
                AppStyle.divider,
                Obx(
                  () => SettingsSwitch(
                    title: "小窗接管新主播",
                    subtitle: "默认小窗开启时接管新打开的主播，关闭后新主播点击进入播放页",
                    value: settings.floatingWindowTakeOverNewRoom.value,
                    onChanged: settings.setFloatingWindowTakeOverNewRoom,
                  ),
                ),
                AppStyle.divider,
                IgnorePointer(
                  ignoring: !_supported,
                  child: Opacity(
                    opacity: _supported ? 1 : 0.5,
                    child: Obx(
                      () => SettingsSwitch(
                        title: "返回时以系统小窗打开 App",
                        subtitle:
                            "在其他应用中点击直播浮窗时尝试以系统小窗返回。适配小米、魅族，效果取决于系统版本；不支持时仍正常返回",
                        value:
                            settings.floatingWindowReturnInSystemWindow.value,
                        onChanged:
                            settings.setFloatingWindowReturnInSystemWindow,
                      ),
                    ),
                  ),
                ),
                AppStyle.divider,
                Obx(
                  () => SettingsNumber(
                    title: "小窗圆角",
                    value: settings.floatingWindowCornerRadius.value,
                    min: 0,
                    max: 16,
                    unit: "dp",
                    onChanged: settings.setFloatingWindowCornerRadius,
                  ),
                ),
                AppStyle.divider,
                Obx(
                  () => SettingsSwitch(
                    title: "小窗贴边",
                    value: settings.floatingWindowDockEnable.value,
                    onChanged: settings.setFloatingWindowDockEnable,
                  ),
                ),
                AppStyle.divider,
                Obx(
                  () => SettingsNumber(
                    title: "贴边压低音量",
                    subtitle: "贴边后保留的音量比例，100% 不压低，不改变系统音量",
                    value: settings.floatingWindowDockVolumePercent.value,
                    step: 10,
                    min: 10,
                    max: 100,
                    unit: "%",
                    onChanged: settings.setFloatingWindowDockVolumePercent,
                  ),
                ),
                AppStyle.divider,
                SettingsAction(
                  title: "小窗弹幕设置",
                  onTap: () => Get.toNamed(RoutePath.kSettingsFloatingDanmu),
                ),
              ],
            ),
          ),
        ],
      ),
    ).withScrollToTop();
  }
}
