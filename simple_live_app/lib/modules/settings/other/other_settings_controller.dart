import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:path/path.dart' as p;
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/services/douyin_account_service.dart';
import 'package:simple_live_app/services/douyu_account_service.dart';
import 'package:simple_live_app/services/image_disk_cache_service.dart';
import 'package:simple_live_app/services/kuaishou_account_service.dart';
import 'package:simple_live_app/services/local_storage_service.dart';

class OtherSettingsController extends BaseController {
  RxList<LogFileModel> logFiles = <LogFileModel>[].obs;
  final imageCache = ImageDiskCacheService.instance;

  @override
  void onInit() {
    loadLogFiles();
    unawaited(imageCache.refreshSize());
    super.onInit();
  }

  Future<void> clearImageCache() async {
    try {
      await imageCache.clear();
      SmartDialog.showToast("图片磁盘缓存已清理，正在显示的图片不受影响");
    } catch (_) {
      await imageCache.refreshSize();
      SmartDialog.showToast("图片缓存清理失败，请稍后重试");
    }
  }

  void setLogEnable(e) {
    AppSettingsController.instance.setLogEnable(e);
    if (e) {
      Log.initWriter();
      Future.delayed(const Duration(milliseconds: 100), () {
        loadLogFiles();
      });
    } else {
      Log.disposeWriter();
    }
  }

  void loadLogFiles() async {
    var supportDir = await getApplicationSupportDirectory();
    var logDir = Directory("${supportDir.path}/log");
    if (!await logDir.exists()) {
      await logDir.create();
    }
    logFiles.clear();
    await logDir.list().forEach((element) {
      var file = element as File;
      var name = p.basename(file.path);
      var time = file.lastModifiedSync();
      var size = file.lengthSync();
      logFiles.add(LogFileModel(name, file.path, time, size));
    });
    //logFiles 名称倒序
    logFiles.sort((a, b) => b.time.compareTo(a.time));
  }

  void cleanLog() async {
    if (AppSettingsController.instance.logEnable.value) {
      SmartDialog.showToast("请先关闭日志记录");
      return;
    }

    var supportDir = await getApplicationSupportDirectory();
    var logDir = Directory("${supportDir.path}/log");
    if (await logDir.exists()) {
      await logDir.delete(recursive: true);
    }
    loadLogFiles();
  }

  void shareLogFile(LogFileModel item) {
    SharePlus.instance.share(ShareParams(
      files: [XFile(item.path)],
    ));
  }

  void saveLogFile(LogFileModel item) async {
    var filePath = await FilePicker.platform.saveFile(
      allowedExtensions: ['log'],
      type: FileType.custom,
      fileName: item.name,
      bytes: Uint8List(0),
    );
    if (filePath != null) {
      var file = File(item.path);
      await file.copy(filePath);
      SmartDialog.showToast("保存成功");
    }
  }

  void exportConfig() async {
    try {
      // 账号单独备份，避免在普通设置中重复保存凭据。
      final config = LocalStorageService.instance.settingsBox.toMap()
        ..removeWhere((key, _) =>
            DouyinAccountService.storageKeys.contains(key) ||
            DouyuAccountService.storageKeys.contains(key) ||
            KuaishouAccountService.storageKeys.contains(key));
      var data = {
        "type": "simple_live",
        "platform": Platform.operatingSystem,
        "version": 1,
        "time": DateTime.now().millisecondsSinceEpoch,
        "config": config,
        "douyinAccount": DouyinAccountService.instance.exportAccount(),
        "douyuAccount": DouyuAccountService.instance.exportAccount(),
        "shield": LocalStorageService.instance.shieldBox.toMap(),
      };

      var bytes = Uint8List.fromList(utf8.encode(jsonEncode(data)));

      // FilePicker 直接写入
      var inlineSave = Platform.isAndroid || Platform.isIOS || kIsWeb;

      var path = await FilePicker.platform.saveFile(
        allowedExtensions: ['json'],
        type: FileType.custom,
        fileName: "simple_live_config.json",
        bytes: inlineSave ? bytes : null,
      );

      if (path == null && !kIsWeb) {
        SmartDialog.showToast("保存取消");
        return;
      }

      // 桌面平台需要手动写入
      if (!inlineSave && path != null) {
        await File(path).writeAsBytes(bytes);
      }

      SmartDialog.showToast("保存成功");
    } catch (e) {
      // 异常内容可能包含账号凭据，只记录异常类型。
      Log.logPrint("本地配置导出失败：${e.runtimeType}");
      SmartDialog.showToast("导出失败，请检查配置数据和文件保存权限");
    }
  }

  void importConfig() async {
    var stage = "读取配置文件";
    var restoreStarted = false;
    try {
      var file = await FilePicker.platform.pickFiles(
        allowedExtensions: ['json'],
        type: FileType.custom,
      );
      if (file == null) {
        return;
      }
      var filePath = file.files.single.path!;
      final content = await File(filePath).readAsString();
      stage = "解析配置文件";
      final data = jsonDecode(content);
      if (data is! Map || data["type"] != "simple_live") {
        SmartDialog.showToast("不支持的配置文件");
        return;
      }
      final configData = data["config"];
      final shieldData = data["shield"];
      final hasDouyinAccount = data.containsKey("douyinAccount");
      final accountData = data["douyinAccount"];
      final hasDouyuAccount = data.containsKey("douyuAccount");
      final douyuAccountData = data["douyuAccount"];
      if (configData is! Map || shieldData is! Map) {
        SmartDialog.showToast("配置文件格式不正确，未导入");
        return;
      }
      if (hasDouyinAccount && accountData is! Map) {
        SmartDialog.showToast("抖音账号配置格式不正确，未导入");
        return;
      }
      if (hasDouyuAccount && douyuAccountData is! Map) {
        SmartDialog.showToast("斗鱼账号配置格式不正确，未导入");
        return;
      }
      final config = Map.of(configData);
      final shield = Map<String, String>.from(shieldData);
      // 专用字段优先；旧备份仅在包含账号键时恢复账号。
      final account = hasDouyinAccount
          ? Map<String, dynamic>.from(accountData as Map)
          : DouyinAccountService.accountFromSettings(config);
      final douyuAccount = hasDouyuAccount
          ? Map<String, dynamic>.from(douyuAccountData as Map)
          : DouyuAccountService.accountFromSettings(config);
      // 检查platform
      if (data["platform"] != Platform.operatingSystem &&
          !await Utils.showAlertDialog("导入配置文件平台不匹配,是否继续导入?", title: "平台不匹配")) {
        return;
      }
      stage = "准备还原配置";
      final storage = LocalStorageService.instance;
      final accountKeys = {
        ...DouyinAccountService.storageKeys,
        ...DouyuAccountService.storageKeys,
        ...KuaishouAccountService.storageKeys,
      };
      // 普通设置不直接覆盖账号，由账号服务统一校验、持久化并更新运行态。
      config.removeWhere((key, _) => accountKeys.contains(key));
      stage = "还原普通设置";
      restoreStarted = true;
      await storage.settingsBox.deleteAll(storage.settingsBox.keys
          .where((key) => !accountKeys.contains(key))
          .toList());
      await storage.settingsBox.putAll(config);
      stage = "还原弹幕屏蔽配置";
      await storage.shieldBox.clear();
      await storage.shieldBox.putAll(shield);
      var accountNotice = "";
      if (account != null) {
        stage = "还原抖音账号";
        final disabledUses =
            await DouyinAccountService.instance.importAccount(account);
        accountNotice = "，抖音账号已立即生效";
        if (disabledUses.isNotEmpty) {
          accountNotice += "；以下抖音授权未启用：${disabledUses.join('、')}";
        }
      }
      if (douyuAccount != null) {
        stage = "还原斗鱼账号";
        await DouyuAccountService.instance.importAccount(douyuAccount);
        accountNotice += "，斗鱼账号已立即生效";
      }
      SmartDialog.showToast("导入成功$accountNotice，其他设置重启生效");
    } catch (e) {
      // 不记录原始异常或配置内容，避免解析/存储错误泄露 Cookie。
      Log.logPrint("本地配置导入失败（$stage，${e.runtimeType}）");
      final partialNotice = restoreStarted ? "，部分配置可能已还原" : "";
      SmartDialog.showToast("导入失败：$stage$partialNotice，请检查后重试");
    }
  }

  Future<void> resetDefaultConfig() async {
    if (!await Utils.showAlertDialog("是否重置所有配置为默认值?")) return;
    try {
      final storage = LocalStorageService.instance;
      await DouyuAccountService.instance.clearAuth();
      await storage.settingsBox.deleteAll(storage.settingsBox.keys
          .where((key) => !KuaishouAccountService.storageKeys.contains(key))
          .toList());
      await KuaishouAccountService.instance.clearAuthorization();
      await storage.shieldBox.clear();
      SmartDialog.showToast("重置成功，重启生效");
    } catch (e) {
      Log.logPrint("重置配置失败（${e.runtimeType}）");
      SmartDialog.showToast("重置配置失败，请重试");
    }
  }
}

class LogFileModel {
  late String name;
  late String path;
  late DateTime time;
  late int size;
  LogFileModel(this.name, this.path, this.time, this.size);
}
