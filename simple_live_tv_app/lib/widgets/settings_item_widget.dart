import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';
import 'package:simple_live_tv_app/app/app_focus_node.dart';
import 'package:simple_live_tv_app/app/app_style.dart';
import 'package:simple_live_tv_app/widgets/highlight_widget.dart';

class SettingsItemWidget extends StatelessWidget {
  final AppFocusNode foucsNode;
  final Map<dynamic, String> items;
  final dynamic value;
  final String title;
  final bool autofocus;
  final Function(dynamic) onChanged;
  const SettingsItemWidget({
    required this.foucsNode,
    required this.items,
    required this.value,
    required this.title,
    required this.onChanged,
    this.autofocus = false,
    super.key,
  });

  KeyEventResult _step({required bool forward}) {
    final keys = items.keys.iterator;
    if (!keys.moveNext()) return KeyEventResult.handled;
    final first = keys.current;
    var previous = first;
    while (keys.moveNext()) {
      final current = keys.current;
      if ((forward ? previous : current) == value) {
        onChanged(forward ? current : previous);
        return KeyEventResult.handled;
      }
      previous = current;
    }
    // 首尾循环，已保存的值不在选项中时也能通过方向键恢复。
    onChanged(forward ? first : previous);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return HighlightWidget(
      focusNode: foucsNode,
      autofocus: autofocus,
      borderRadius: AppStyle.radius16,
      onLeftKey: () => _step(forward: false),
      onRightKey: () => _step(forward: true),
      onTap: showSettingsDialog,
      child: Obx(() {
        final focused = foucsNode.isFoucsed.value;
        final style =
            focused ? AppStyle.textStyleBlack : AppStyle.textStyleWhite;
        final showArrows = focused && items.isNotEmpty;
        return Padding(
          padding: AppStyle.edgeInsetsA24,
          child: Row(
            children: [
              Text(title, style: style),
              const Spacer(),
              if (showArrows)
                Icon(Icons.chevron_left, size: 40.w, color: Colors.black),
              AppStyle.hGap12,
              ConstrainedBox(
                constraints: BoxConstraints(minWidth: 120.w),
                child: Text(
                  items[value] ?? '',
                  style: style,
                  textAlign: focused ? TextAlign.center : TextAlign.right,
                ),
              ),
              AppStyle.hGap12,
              if (showArrows)
                Icon(Icons.chevron_right, size: 40.w, color: Colors.black),
            ],
          ),
        );
      }),
    );
  }

  void showSettingsDialog() {
    Get.dialog(
      AlertDialog(
        backgroundColor: Get.theme.cardColor,
        surfaceTintColor: Colors.transparent,
        title: Text(title, style: AppStyle.titleStyleWhite),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: items.keys.map((e) {
            return ListTile(
              title: Text(items[e] ?? '', style: AppStyle.textStyleWhite),
              contentPadding: AppStyle.edgeInsetsH20,
              autofocus: e == value,
              shape: RoundedRectangleBorder(
                borderRadius: AppStyle.radius16,
              ),
              focusColor: Colors.white54,
              onTap: () {
                onChanged(e);
                Get.back();
              },
            );
          }).toList(),
        ),
      ),
    );
  }
}
