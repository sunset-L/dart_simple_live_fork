import 'dart:convert';

import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/models/sync_client_info_model.dart';
import 'package:simple_live_app/requests/sync_client_request.dart';
import 'package:simple_live_app/services/bilibili_account_service.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/douyu_account_service.dart';
import 'package:simple_live_app/services/douyin_account_service.dart';
import 'package:simple_live_app/services/kuaishou_account_service.dart';
import 'package:simple_live_app/services/sync_service.dart';

class SyncDeviceController extends BaseController {
  final SyncClinet client;
  final SyncClientInfoModel info;
  SyncDeviceController({required this.client, required this.info});
  SyncClientRequest request = SyncClientRequest();

  Future<bool> showOverlayDialog() async {
    var overlay = await Utils.showAlertDialog(
      "是否覆盖远端数据？",
      title: "数据覆盖",
      confirm: "覆盖",
      cancel: "不覆盖",
    );
    return overlay;
  }

  void syncFollow() async {
    try {
      var overlay = await showOverlayDialog();
      SmartDialog.showLoading(msg: "同步中...");
      var users = DBService.instance.getFollowList();
      var data = json.encode(users.map((e) => e.toJson()).toList());
      await request.syncFollow(client, data, overlay: overlay);
      SmartDialog.showToast("已同步关注列表");
    } catch (e) {
      SmartDialog.showToast("同步失败:$e");
      Log.logPrint(e);
    } finally {
      SmartDialog.dismiss();
    }
  }

  void syncHistory() async {
    try {
      var overlay = await showOverlayDialog();
      SmartDialog.showLoading(msg: "同步中...");
      var histores = DBService.instance.getHistores();
      var data = json.encode(histores.map((e) => e.toJson()).toList());
      await request.syncHistory(client, data, overlay: overlay);
      SmartDialog.showToast("已同步历史记录");
    } catch (e) {
      SmartDialog.showToast("同步失败:$e");
      Log.logPrint(e);
    } finally {
      SmartDialog.dismiss();
    }
  }

  void syncBlockedWord() async {
    try {
      var overlay = await showOverlayDialog();
      SmartDialog.showLoading(msg: "同步中...");
      var shieldList = AppSettingsController.instance.shieldList;
      var data = json.encode(shieldList.toList());
      await request.syncBlockedWord(client, data, overlay: overlay);
      SmartDialog.showToast("已同步屏蔽词");
    } catch (e) {
      SmartDialog.showToast("同步失败:$e");
      Log.logPrint(e);
    } finally {
      SmartDialog.dismiss();
    }
  }

  void syncBiliAccount() async {
    try {
      if (!BiliBiliAccountService.instance.logined.value) {
        SmartDialog.showToast("未登录哔哩哔哩");
        return;
      }
      if (info.type.toLowerCase() == 'web' &&
          !await Utils.showAlertDialog(
            '登录凭据会通过局域网 HTTP 明文传输，并保存到网页端本机。只向可信的网页实例同步。',
            title: '同步哔哩哔哩账号',
            confirm: '继续同步',
          )) {
        return;
      }
      SmartDialog.showLoading(msg: "同步中...");

      await request.syncBiliAccount(
          client, BiliBiliAccountService.instance.cookie);
      SmartDialog.showToast("已同步哔哩哔哩账号");
    } catch (e) {
      SmartDialog.showToast("同步失败:$e");
      Log.logPrint(e);
    } finally {
      SmartDialog.dismiss();
    }
  }

  void syncDouyinAccount() async {
    if (!info.supportsDouyinAccount) {
      SmartDialog.showToast('对方设备暂不支持抖音账号同步，请更新对方应用');
      return;
    }
    final account = DouyinAccountService.instance;
    if (!account.hasAccountData) {
      SmartDialog.showToast('请先到账号管理保存抖音 Cookie 或登录授权');
      return;
    }
    try {
      SmartDialog.showLoading(msg: '同步中...');
      final disabled = await request.syncDouyinAccount(
        client,
        account.exportAccount(),
      );
      SmartDialog.showToast(
          disabled.isEmpty ? '已同步抖音账号' : '已同步抖音账号，未开启${disabled.join('、')}');
    } catch (e) {
      SmartDialog.showToast('同步失败:$e');
      Log.logPrint(e);
    } finally {
      SmartDialog.dismiss();
    }
  }

  Future<void> syncKuaishouAccount() async {
    if (!info.supportsKuaishouAccount) {
      SmartDialog.showToast('对方设备暂不支持快手账号同步，请更新对方应用');
      return;
    }
    final account = KuaishouAccountService.instance.authorization;
    final issue = account.issue;
    if (issue != null) {
      SmartDialog.showToast(issue);
      return;
    }
    try {
      SmartDialog.showLoading(msg: '同步中...');
      await request.syncKuaishouAccount(client, account.toJson());
      SmartDialog.showToast('已同步快手账号');
    } catch (_) {
      SmartDialog.showToast('同步快手账号失败，请检查连接和对方设备');
    } finally {
      SmartDialog.dismiss();
    }
  }

  void syncDouyuAccount() async {
    try {
      if (!DouyuAccountService.instance.hasAuth.value) {
        SmartDialog.showToast("未登录斗鱼");
        return;
      }
      if (info.type.toLowerCase() == 'web' &&
          !await Utils.showAlertDialog(
            '登录凭据会通过局域网 HTTP 明文传输，并保存到网页端本机。只向可信的网页实例同步。',
            title: '同步斗鱼账号',
            confirm: '继续同步',
          )) {
        return;
      }
      SmartDialog.showLoading(msg: "同步中...");

      await request.syncDouyuAccount(client, DouyuAccountService.instance.auth);
      SmartDialog.showToast("已同步斗鱼账号");
    } catch (e) {
      SmartDialog.showToast("同步失败:$e");
      Log.logPrint(e);
    } finally {
      SmartDialog.dismiss();
    }
  }
}
