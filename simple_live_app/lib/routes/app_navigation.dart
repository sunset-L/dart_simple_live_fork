import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/models/sync_client_info_model.dart';
import 'package:simple_live_app/routes/route_path.dart';
import 'package:simple_live_app/services/bilibili_account_service.dart';
import 'package:simple_live_app/services/floating_session.dart';
import 'package:simple_live_app/services/native_player_bridge.dart';
import 'package:simple_live_app/services/sync_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

/// APP页面跳转封装
/// * 需要参数的页面都应使用此类
/// * 如不需要参数，可以使用Get.toNamed
class AppNavigator {
  static int _roomEntryRevision = 0;

  /// 跳转至分类详情
  static void toCategoryDetail(
      {required Site site, required LiveSubCategory category}) {
    Get.toNamed(RoutePath.kCategoryDetail, arguments: [site, category]);
  }

  /// 跳转至直播间
  ///
  /// 不再携带封面参数：直播页加载期统一用「黑屏 + loading」，
  /// 封面垫底会让用户先看到一张与画面无关的图，反而不如黑屏干净。
  static void toLiveRoomDetail({
    required Site site,
    required String roomId,
    String avatar = '',
    bool preferFloating = false,
  }) async {
    final revision = ++_roomEntryRevision;
    if (site.id == Constant.kBiliBili &&
        !BiliBiliAccountService.instance.logined.value &&
        AppSettingsController.instance.bilibiliLoginTip.value) {
      var result = await Utils.showAlertDialog(
        "哔哩哔哩需要登录才能观看高清直播，是否前往登录？",
        title: "登录哔哩哔哩",
        actions: [
          TextButton(
            onPressed: () {
              AppSettingsController.instance.setBiliBiliLoginTip(false);
              Get.back(result: false);
            },
            child: const Text("不再提示"),
          ),
        ],
      );
      if (result == true) {
        await toBiliBiliLogin();
        if (!BiliBiliAccountService.instance.logined.value) {
          SmartDialog.showToast("未完成登录");
        }
      }
    }

    if (revision != _roomEntryRevision) return;
    final settings = AppSettingsController.instance;
    if (Platform.isAndroid &&
        (preferFloating || settings.floatingWindowTakeOverNewRoom.value) &&
        await FloatingSession.instance.playInFloating(
          site,
          roomId,
          createIfNeeded: preferFloating,
        )) {
      return;
    }
    if (revision != _roomEntryRevision) return;

    try {
      if (Platform.isAndroid) {
        FloatingSession.instance.cancelPendingRoomSelection();
        await NativePlayerBridge.instance.preparePlayerEntry();
      }
      if (revision != _roomEntryRevision) return;
      await Get.toNamed(
        RoutePath.kLiveRoomDetail,
        arguments: (site: site, avatar: avatar),
        parameters: {
          "roomId": roomId,
        },
      );
    } finally {
      if (Platform.isAndroid) {
        await NativePlayerBridge.instance.cancelPlayerEntry();
      }
    }
  }

  /// 跳转至哔哩哔哩登录
  static Future toBiliBiliLogin() async {
    if (Platform.isAndroid || Platform.isIOS) {
      await Get.toNamed(RoutePath.kBiliBiliWebLogin);
    } else {
      await Get.toNamed(RoutePath.kBiliBiliQRLogin);
    }
  }

  /// 跳转至同步设备
  static Future toSyncDevice(
      SyncClinet client, SyncClientInfoModel info) async {
    await Get.toNamed(
      RoutePath.kLocalSyncDevice,
      arguments: {
        "client": client,
        "info": info,
      },
    );
  }
}
