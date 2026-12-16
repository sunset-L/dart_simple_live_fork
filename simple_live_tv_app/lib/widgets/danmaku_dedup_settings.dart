import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_tv_app/app/app_focus_node.dart';
import 'package:simple_live_tv_app/app/app_style.dart';
import 'package:simple_live_tv_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_tv_app/widgets/settings_item_widget.dart';

class DanmakuDedupSettings extends StatefulWidget {
  const DanmakuDedupSettings({super.key});

  @override
  State<DanmakuDedupSettings> createState() => _DanmakuDedupSettingsState();
}

class _DanmakuDedupSettingsState extends State<DanmakuDedupSettings> {
  static final _windowChoices = {
    for (var seconds = 1;
        seconds <= AppSettingsController.danmuDedupMaxSeconds;
        seconds++)
      seconds: '$seconds 秒',
  };

  final _toggleFocus = AppFocusNode();
  final _windowFocus = AppFocusNode();

  @override
  Widget build(BuildContext context) {
    final settings = AppSettingsController.instance;
    return Obx(() {
      final enabled = settings.danmuDedupEnabled.value;
      return Column(
        children: [
          SettingsItemWidget(
            foucsNode: _toggleFocus,
            title: '合并重复弹幕',
            items: const {false: '关', true: '开'},
            value: enabled,
            onChanged: (value) => settings.setDanmuDedupEnabled(value as bool),
          ),
          if (enabled) ...[
            AppStyle.vGap24,
            Obx(
              () => SettingsItemWidget(
                foucsNode: _windowFocus,
                title: '合并时间',
                items: _windowChoices,
                value: settings.danmuDedupSeconds.value,
                onChanged: (value) =>
                    settings.setDanmuDedupSeconds(value as int),
              ),
            ),
          ],
        ],
      );
    });
  }

  @override
  void dispose() {
    _toggleFocus.dispose();
    _windowFocus.dispose();
    super.dispose();
  }
}
