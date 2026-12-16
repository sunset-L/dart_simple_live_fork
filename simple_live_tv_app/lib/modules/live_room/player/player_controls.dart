import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:simple_live_tv_app/app/app_focus_node.dart';
import 'package:simple_live_tv_app/app/app_style.dart';
import 'package:simple_live_tv_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_tv_app/app/sites.dart';
import 'package:simple_live_tv_app/app/utils.dart';
import 'package:simple_live_tv_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_tv_app/modules/live_room/player/player_room_title.dart';
import 'package:simple_live_tv_app/modules/live_room/player/repeat_danmaku_screen.dart';
import 'package:simple_live_tv_app/services/follow_user_service.dart';
import 'package:simple_live_tv_app/widgets/button/highlight_button.dart';
import 'package:simple_live_tv_app/widgets/card/anchor_card.dart';
import 'package:simple_live_tv_app/widgets/danmaku_dedup_settings.dart';
import 'package:simple_live_tv_app/widgets/settings_item_widget.dart';
import 'package:simple_live_tv_app/widgets/status/app_empty_widget.dart';

Widget playerControls(VideoState videoState, LiveRoomController controller) {
  return buildControls(videoState, controller);
}

Widget buildControls(VideoState videoState, LiveRoomController controller) {
  return Stack(
    children: [
      Container(),
      buildDanmuView(videoState, controller),
      // 点击播放器打开设置
      Positioned.fill(
        child: GestureDetector(onTap: () => showPlayerSettings(controller)),
      ),
      Center(
        child: // 中间
            StreamBuilder(
          stream: videoState.widget.controller.player.stream.buffering,
          initialData: videoState.widget.controller.player.state.buffering,
          builder: (_, s) => Visibility(
            visible: s.data ?? false,
            child: SizedBox(
              width: 64.w,
              height: 64.w,
              child: CircularProgressIndicator(
                strokeWidth: 8.w,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ),

      // 顶部
      Obx(
        () => AnimatedPositioned(
          left: 0,
          right: 0,
          top: (controller.showControlsState.value &&
                  !controller.lockControlsState.value)
              ? 0
              : -200.w,
          duration: const Duration(milliseconds: 200),
          child: Container(
            padding: EdgeInsets.only(
              left: 32.w,
              right: 32.w,
              top: 24.w,
              bottom: 24.w,
            ),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [Colors.transparent, Colors.black87],
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      PlayerRoomTitle(
                        title: controller.detail.value?.title,
                        // 使用本次加载的热度，不随弹幕推送变化。
                        online: controller.detail.value?.online ?? 0,
                      ),
                      Text(
                        "${controller.detail.value?.userName} · ${controller.followed.value ? "已关注" : "未关注"}",
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppStyle.textStyleWhite.copyWith(fontSize: 24.w),
                      ),
                    ],
                  ),
                ),
                AppStyle.hGap24,
                Obx(
                  () => Text(
                    controller.datetime.value,
                    style: AppStyle.titleStyleWhite,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      // 底部
      Obx(
        () => AnimatedPositioned(
          left: 0,
          right: 0,
          bottom: (controller.showControlsState.value &&
                  !controller.lockControlsState.value)
              ? 0
              : -300.w,
          duration: const Duration(milliseconds: 200),
          child: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Colors.black87],
              ),
            ),
            padding: EdgeInsets.only(
              left: 32.w,
              right: 32.w,
              bottom: 24.w,
              top: 24.w,
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    //清晰度
                    Obx(
                      () => Text(
                        "清晰度: ${controller.currentQualityInfo.value}",
                        style: AppStyle.textStyleWhite,
                      ),
                    ),
                    //线路
                    AppStyle.hGap32,
                    Obx(
                      () => Text(
                        "线路：${controller.currentLineInfo.value}",
                        style: AppStyle.textStyleWhite,
                      ),
                    ),
                    //弹幕开关
                    AppStyle.hGap32,
                    Obx(
                      () => Text(
                        "弹幕: ${controller.showDanmakuState.value ? "开" : "关"}",
                        style: AppStyle.textStyleWhite,
                      ),
                    ),
                    //分辨率
                    AppStyle.hGap32,
                    Obx(
                      () => Text(
                        "分辨率: ${controller.width.value}x${controller.height.value}",
                        style: AppStyle.textStyleWhite,
                      ),
                    ),
                  ],
                ),
                AppStyle.vGap12,
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.arrow_circle_up_rounded,
                      color: Colors.white,
                      size: 40.w,
                    ),
                    AppStyle.hGap16,
                    Text("上一频道", style: AppStyle.textStyleWhite),
                    AppStyle.hGap32,
                    Icon(
                      Icons.arrow_circle_down_rounded,
                      color: Colors.white,
                      size: 40.w,
                    ),
                    AppStyle.hGap16,
                    Text("下一频道", style: AppStyle.textStyleWhite),
                    AppStyle.hGap32,
                    Icon(
                      Icons.arrow_circle_left_outlined,
                      color: Colors.white,
                      size: 40.w,
                    ),
                    AppStyle.hGap16,
                    Text("关注列表", style: AppStyle.textStyleWhite),
                    AppStyle.hGap32,
                    Icon(
                      Icons.arrow_circle_right_outlined,
                      color: Colors.white,
                      size: 40.w,
                    ),
                    AppStyle.hGap16,
                    Icon(Icons.menu, color: Colors.white, size: 44.w),
                    AppStyle.hGap16,
                    Text("设置", style: AppStyle.textStyleWhite),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ],
  );
}

Widget buildDanmuView(VideoState videoState, LiveRoomController controller) {
  // TV 端全程沉浸式（main.dart 里 SystemUiMode.manual + overlays: []），
  // 系统栏已隐藏；但部分机型（Android 15+ 强制 edge-to-edge）隐藏后
  // 依旧上报 padding.top / padding.bottom，再套一层会让弹幕整体下移
  // 一个状态栏高度（观感约两行）。所以这里铺满整块视频区域，
  // 上下安全区只由 danmuTopMargin / danmuBottomMargin 控制。
  final settings = AppSettingsController.instance;
  return Positioned.fill(
    child: Obx(() {
      final enabled = controller.showDanmakuState.value;
      final strokeWidth = settings.danmuStrokeWidth.value;
      final option = DanmakuOption(
        fontSize: settings.danmuSize.value.w,
        showStroke: strokeWidth > 0,
        area: settings.danmuArea.value,
        duration: settings.danmuSpeed.value.toInt(),
        opacity: settings.danmuOpacity.value,
      );
      return Offstage(
        offstage: !enabled,
        child: Padding(
          padding: controller.fullScreenState.value
              ? EdgeInsets.only(
                  top: settings.danmuTopMargin.value,
                  bottom: settings.danmuBottomMargin.value,
                )
              : EdgeInsets.zero,
          child: RepeatDanmakuScreen(
            key: controller.globalDanmuKey,
            option: option,
            strokeWidth: strokeWidth,
            enabled: enabled,
            windowSeconds: settings.danmuDedupEnabled.value
                ? settings.danmuDedupSeconds.value
                : 0,
            createdController: controller.initDanmakuController,
          ),
        ),
      );
    }),
  );
}

// void showLinesInfo(LiveRoomController controller) {
//   Utils.showRightDialog(
//     title: "线路",
//     useSystem: true,
//     child: ListView.builder(
//       padding: EdgeInsets.zero,
//       itemCount: controller.playUrls.length,
//       itemBuilder: (_, i) {
//         return ListTile(
//           selected: controller.currentLineIndex == i,
//           title: Text.rich(
//             TextSpan(
//               text: "线路${i + 1}",
//               children: [
//                 WidgetSpan(
//                     child: Container(
//                   decoration: BoxDecoration(
//                     borderRadius: AppStyle.radius4,
//                     border: Border.all(
//                       color: Colors.grey,
//                     ),
//                   ),
//                   padding: AppStyle.edgeInsetsH4,
//                   margin: AppStyle.edgeInsetsL8,
//                   child: Text(
//                     controller.playUrls[i].contains(".flv") ? "FLV" : "HLS",
//                     style: const TextStyle(
//                       fontSize: 12,
//                     ),
//                   ),
//                 )),
//               ],
//             ),
//             style: const TextStyle(fontSize: 14),
//           ),
//           minLeadingWidth: 16,
//           onTap: () {
//             Utils.hideRightDialog();
//             //controller.currentLineIndex = i;
//             //controller.setPlayer();
//             controller.changePlayLine(i);
//           },
//         );
//       },
//     ),
//   );
// }

// void showQualitesInfo(LiveRoomController controller) {
//   Utils.showRightDialog(
//     title: "清晰度",
//     useSystem: true,
//     child: ListView.builder(
//       padding: EdgeInsets.zero,
//       itemCount: controller.qualites.length,
//       itemBuilder: (_, i) {
//         var item = controller.qualites[i];
//         return ListTile(
//           selected: controller.currentQuality == i,
//           title: Text(
//             item.quality,
//             style: const TextStyle(fontSize: 14),
//           ),
//           minLeadingWidth: 16,
//           onTap: () {
//             Utils.hideRightDialog();
//             controller.currentQuality = i;
//             controller.getPlayUrl();
//           },
//         );
//       },
//     ),
//   );
// }

void showPlayerSettings(LiveRoomController controller) {
  if (controller.isClosed || controller.showSettingState.value) return;
  controller.showSettingState.value = true;
  controller.focusNode.unfocus();
  Utils.showSystemRightDialog(
    width: 800.w,
    child: _PlayerSettingsPanel(controller),
  ).whenComplete(() {
    if (controller.isClosed) return;
    controller.showSettingState.value = false;
    controller.focusNode.requestFocus();
  });
}

class _PlayerSettingsPanel extends StatefulWidget {
  final LiveRoomController controller;

  const _PlayerSettingsPanel(this.controller);

  @override
  State<_PlayerSettingsPanel> createState() => _PlayerSettingsPanelState();
}

class _PlayerSettingsPanelState extends State<_PlayerSettingsPanel> {
  static final _sizeChoices = <double, String>{
    24.0: "24",
    32.0: "32",
    40.0: "40",
    48.0: "48",
    56.0: "56",
    64.0: "64",
    72.0: "72",
  };
  static final _speedChoices = <double, String>{
    18.0: "很慢",
    14.0: "较慢",
    12.0: "慢",
    10.0: "正常",
    8.0: "快",
    6.0: "较快",
    4.0: "很快",
  };
  static final _areaChoices = <double, String>{
    0.25: "1/4",
    0.5: "1/2",
    0.75: "3/4",
    1.0: "全屏"
  };
  static final _opacityChoices = <double, String>{
    0.1: "10%",
    0.2: "20%",
    0.3: "30%",
    0.4: "40%",
    0.5: "50%",
    0.6: "60%",
    0.7: "70%",
    0.8: "80%",
    0.9: "90%",
    1.0: "100%",
  };

  final _backFocus = AppFocusNode();
  final _followFocus = AppFocusNode();
  final _qualityFocus = AppFocusNode();
  final _lineFocus = AppFocusNode();
  final _scaleFocus = AppFocusNode();
  final _danmakuFocus = AppFocusNode();
  final _sizeFocus = AppFocusNode();
  final _speedFocus = AppFocusNode();
  final _areaFocus = AppFocusNode();
  final _opacityFocus = AppFocusNode();
  final _strokeFocus = AppFocusNode();

  @override
  void dispose() {
    _backFocus.dispose();
    _followFocus.dispose();
    _qualityFocus.dispose();
    _lineFocus.dispose();
    _scaleFocus.dispose();
    _danmakuFocus.dispose();
    _sizeFocus.dispose();
    _speedFocus.dispose();
    _areaFocus.dispose();
    _opacityFocus.dispose();
    _strokeFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final settings = AppSettingsController.instance;
    return Column(
      children: [
        AppStyle.vGap24,
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            AppStyle.hGap48,
            HighlightButton(
              focusNode: _backFocus,
              iconData: Icons.arrow_back,
              text: "返回",
              onTap: () => Get.back(),
            ),
            AppStyle.hGap32,
            Text(
              "设置",
              style: AppStyle.titleStyleWhite.copyWith(
                fontSize: 36.w,
                fontWeight: FontWeight.bold,
              ),
            ),
            AppStyle.hGap24,
            const Spacer(),
          ],
        ),
        Expanded(
          child: ListView(
            padding: AppStyle.edgeInsetsA48,
            children: [
              Obx(
                () => SettingsItemWidget(
                  foucsNode: _followFocus,
                  autofocus: true,
                  title: "关注用户",
                  items: const {false: "否", true: "是"},
                  value: controller.followed.value,
                  onChanged: (e) {
                    if (e) {
                      controller.followUser();
                    } else {
                      controller.removeFollowUser();
                    }
                  },
                ),
              ),

              Divider(color: Colors.grey.withAlpha(50), height: 36.w),
              AppStyle.vGap24,
              Padding(
                padding: AppStyle.edgeInsetsH20,
                child: Text(
                  "清晰度与线路",
                  style: AppStyle.textStyleWhite.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              AppStyle.vGap24,

              // 清晰度切换
              Obx(
                () => SettingsItemWidget(
                  title: "清晰度",
                  foucsNode: _qualityFocus,
                  items: {
                    for (var i = 0; i < controller.qualites.length; i++)
                      i: controller.qualites[i].quality,
                  },
                  value: controller.currentQuality,
                  onChanged: (e) {
                    Get.back();
                    controller.currentQuality = e;
                    controller.getPlayUrl();
                  },
                ),
              ),

              AppStyle.vGap32,
              // 线路切换
              Obx(
                () => SettingsItemWidget(
                  title: "线路",
                  foucsNode: _lineFocus,
                  items: {
                    for (var i = 0; i < controller.playUrls.length; i++)
                      i: "线路${i + 1}",
                  },
                  value: controller.currentLineInfo.value.isEmpty
                      ? -1
                      : controller.currentLineIndex,
                  onChanged: (e) {
                    Get.back();
                    controller.changePlayLine(e);
                  },
                ),
              ),
              Divider(color: Colors.grey.withAlpha(50), height: 36.w),
              Padding(
                padding: AppStyle.edgeInsetsH20,
                child: Text(
                  "播放器",
                  style: AppStyle.textStyleWhite.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              AppStyle.vGap24,
              Obx(
                () => SettingsItemWidget(
                  foucsNode: _scaleFocus,
                  title: "画面比例",
                  items: const {0: "适应", 1: "拉伸", 2: "铺满", 3: "16:9", 4: "4:3"},
                  value: settings.scaleMode.value,
                  onChanged: (e) {
                    settings.setScaleMode(e);
                    controller.updateScaleMode();
                  },
                ),
              ),
              Divider(color: Colors.grey.withAlpha(50), height: 36.w),
              Padding(
                padding: AppStyle.edgeInsetsH20,
                child: Text(
                  "弹幕",
                  style: AppStyle.textStyleWhite.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              AppStyle.vGap24,
              Obx(
                () => SettingsItemWidget(
                  foucsNode: _danmakuFocus,
                  title: "弹幕开关",
                  items: const {0: "关", 1: "开"},
                  value: controller.showDanmakuState.value ? 1 : 0,
                  onChanged: (e) {
                    controller.setDanmakuEnabled(e == 1);
                  },
                ),
              ),
              AppStyle.vGap24,
              const DanmakuDedupSettings(),
              AppStyle.vGap24,
              Obx(
                () => SettingsItemWidget(
                  foucsNode: _sizeFocus,
                  title: "弹幕大小",
                  items: _sizeChoices,
                  value: settings.danmuSize.value,
                  onChanged: (e) => settings.setDanmuSize(e),
                ),
              ),
              AppStyle.vGap24,
              Obx(
                () => SettingsItemWidget(
                  foucsNode: _speedFocus,
                  title: "弹幕速度",
                  items: _speedChoices,
                  value: settings.danmuSpeed.value,
                  onChanged: (e) => settings.setDanmuSpeed(e),
                ),
              ),

              AppStyle.vGap24,
              Obx(
                () => SettingsItemWidget(
                  foucsNode: _areaFocus,
                  title: "显示区域",
                  items: _areaChoices,
                  value: settings.danmuArea.value,
                  onChanged: (e) => settings.setDanmuArea(e),
                ),
              ),
              AppStyle.vGap24,
              Obx(
                () => SettingsItemWidget(
                  foucsNode: _opacityFocus,
                  title: "不透明度",
                  items: _opacityChoices,
                  value: settings.danmuOpacity.value,
                  onChanged: (e) => settings.setDanmuOpacity(e),
                ),
              ),
              AppStyle.vGap24,
              Obx(
                () => SettingsItemWidget(
                  foucsNode: _strokeFocus,
                  title: "描边宽度",
                  items: AppSettingsController.danmuStrokeChoices,
                  value: settings.danmuStrokeWidth.value,
                  onChanged: (e) => settings.setDanmuStrokeWidth(e),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

void showFollowUser(LiveRoomController controller) {
  var currentIndex = 0;
  if (controller.followed.value) {
    currentIndex = FollowUserService.instance.livingList.indexWhere(
      (e) =>
          e.id ==
          "${controller.rxSite.value.id}_${controller.detail.value?.roomId}",
    );
    if (currentIndex == -1) {
      currentIndex = 0;
    }
  }

  Utils.showSystemRightDialog(
    width: 800.w,
    child: Column(
      children: [
        AppStyle.vGap24,
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            AppStyle.hGap48,
            HighlightButton(
              focusNode: AppFocusNode(),
              iconData: Icons.arrow_back,
              text: "返回",
              autofocus: currentIndex == 0 &&
                  FollowUserService.instance.livingList.isEmpty,
              onTap: () {
                // Utils.hideRightDialog();
                Get.back();
              },
            ),
            AppStyle.hGap32,
            Text(
              "我的关注",
              style: AppStyle.titleStyleWhite.copyWith(
                fontSize: 36.w,
                fontWeight: FontWeight.bold,
              ),
            ),
            AppStyle.hGap24,
            const Spacer(),
          ],
        ),
        Expanded(
          child: Stack(
            children: [
              Obx(
                () => ListView.separated(
                  itemCount: FollowUserService.instance.livingList.length,
                  separatorBuilder: (context, index) => AppStyle.vGap32,
                  padding: AppStyle.edgeInsetsA40.copyWith(
                    left: 48.w,
                    right: 48.w,
                  ),
                  itemBuilder: (_, i) {
                    var item = FollowUserService.instance.livingList[i];
                    var site = Sites.allSites[item.siteId]!;
                    return AnchorCard(
                      face: item.face,
                      name: item.userName,
                      siteId: item.siteId,
                      liveStatus: item.liveStatus.value,
                      roomId: item.roomId,
                      autofocus: i == currentIndex,
                      onTap: () {
                        controller.resetRoom(site, item.roomId);
                        Get.back();
                      },
                    );
                  },
                ),
              ),
              Obx(
                () => Visibility(
                  visible: FollowUserService.instance.list.isEmpty,
                  child: const AppEmptyWidget(text: "关注列表为空，快去关注一些主播吧"),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  ).then((value) {
    // 还原焦点
    controller.focusNode.requestFocus();
  });
}
