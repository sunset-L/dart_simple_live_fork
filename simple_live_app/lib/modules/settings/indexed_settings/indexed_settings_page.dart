import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/app_style.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/settings/indexed_settings/indexed_settings_controller.dart';
import 'package:simple_live_app/widgets/settings/settings_card.dart';
import 'package:simple_live_app/widgets/scroll_to_top.dart';

class IndexedSettingsPage extends GetView<IndexedSettingsController> {
  const IndexedSettingsPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const ScrollToTopTitle(child: Text("主页设置")),
      ),
      body: CustomScrollView(
        primary: true,
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: AppStyle.edgeInsetsA12.copyWith(bottom: 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: AppStyle.edgeInsetsA12.copyWith(top: 0),
                    child: Text(
                      "主页排序 (长按拖动排序，重启后生效)",
                      style: Get.textTheme.titleSmall,
                    ),
                  ),
                  SettingsCard(
                    child: Obx(
                      () => ReorderableListView(
                        primary: false,
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        onReorderItem: controller.updateHomeSort,
                        children: controller.homeSort.map(
                          (key) {
                            final page = Constant.allHomePages[key]!;
                            return ListTile(
                              key: ValueKey(page.title),
                              title: Text(page.title),
                              visualDensity: VisualDensity.compact,
                              leading: Icon(page.iconData),
                              trailing: const Icon(Icons.drag_handle),
                            );
                          },
                        ).toList(),
                      ),
                    ),
                  ),
                  Padding(
                    padding: AppStyle.edgeInsetsA12.copyWith(top: 24),
                    child: Text(
                      "平台排序 (长按拖动排序、隐藏或恢复)",
                      style: Get.textTheme.titleSmall,
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: AppStyle.edgeInsetsA12.copyWith(top: 0),
            sliver: Obx(() => _buildSiteSort(context)),
          ),
        ],
      ),
    ).withScrollToTop();
  }

  Widget _buildSiteSort(BuildContext context) {
    final settings = controller.siteSort;
    final visibleCount = settings.visible.length;
    final rows = <String?>[...settings.visible, null, ...settings.hidden];

    return DecoratedSliver(
      decoration: SettingsCard.decorationOf(context),
      sliver: SliverReorderableList(
        itemCount: rows.length + (settings.hidden.isEmpty ? 1 : 0),
        onReorderItem: controller.updateSiteSort,
        proxyDecorator: (child, _, __) => Material(
          elevation: 6,
          borderRadius: AppStyle.radius8,
          child: child,
        ),
        itemBuilder: (context, index) {
          if (index == visibleCount) {
            return Column(
              key: const ValueKey("hidden-platforms"),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Divider(height: 1),
                Padding(
                  padding: AppStyle.edgeInsetsA12,
                  child: Text(
                    "隐藏平台",
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
              ],
            );
          }
          if (index == rows.length) {
            return const ListTile(
              key: ValueKey("hidden-platforms-empty"),
              title: Text("将平台拖到这里隐藏"),
            );
          }

          final site = Sites.allSites[rows[index]]!;
          final key = ValueKey(site.id);
          final onlyVisible = index == 0 && visibleCount == 1;
          final tile = ListTile(
            visualDensity: VisualDensity.compact,
            title: Text(site.name),
            leading: Image.asset(site.logo, width: 24, height: 24),
            trailing: onlyVisible ? null : const Icon(Icons.drag_handle),
            onLongPress:
                onlyVisible ? controller.showLastVisiblePlatformMessage : null,
          );
          return onlyVisible
              ? KeyedSubtree(key: key, child: tile)
              : ReorderableDelayedDragStartListener(
                  key: key,
                  index: index,
                  child: tile,
                );
        },
      ),
    );
  }
}
