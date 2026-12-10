import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/app/event_bus.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/app/utils/document.dart';
import 'package:simple_live_app/models/db/follow_user.dart';
import 'package:simple_live_app/models/db/history.dart';
import 'package:simple_live_app/modules/sync/remote_sync/webdav/webdav_client.dart';
import 'package:simple_live_app/services/bilibili_account_service.dart';
import 'package:simple_live_app/services/db_service.dart';
import 'package:simple_live_app/services/douyu_account_service.dart';
import 'package:simple_live_app/services/douyin_account_service.dart';
import 'package:simple_live_app/services/kuaishou_account_service.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

class RemoteSyncWebDAVController extends BaseController {
  // ui
  var passwordVisible = true.obs;
  // ui-用户选择是否同步
  var isSyncFollows = true.obs;
  var isSyncHistories = true.obs;
  var isSyncBlockWord = true.obs;
  var isSyncBilibiliAccount = true.obs;
  var isSyncDouyuAccount = true.obs;
  var isSyncDouyinAccount = true.obs;
  var isSyncKuaishouAccount = true.obs;

  late DAVClient davClient;
  var user = "--".obs;
  var lastRecoverTime = "--".obs;
  var lastUploadTime = "--".obs;

  final _userFollowJsonName = 'SimpleLive_follows.json';
  final _userHistoriesJsonName = 'SimpleLive_histories.json';
  final _userBlockedWordJsonName = 'SimpleLive_blocked_word.json';
  final _userBilibiliAccountJsonName = 'SimpleLive_bilibili_account.json';
  final _userDouyuAccountJsonName = 'SimpleLive_douyu_account.json';
  final _userDouyinAccountJsonName = 'SimpleLive_douyin_account.json';
  final _userKuaishouAccountJsonName = 'SimpleLive_kuaishou_account.json';
  final _userSettingsJsonName = 'SimpleLive_Settings.json';

  @override
  void onInit() {
    doWebDAVInit();
    super.onInit();
  }

  // webDAV 逻辑
  // 初始化webDAV
  void doWebDAVInit() {
    var uri = LocalStorageService.instance
        .getValue(LocalStorageService.kWebDAVUri, "");
    if (uri.isEmpty) {
      notLogin.value = true;
    } else {
      user.value = LocalStorageService.instance
          .getValue(LocalStorageService.kWebDAVUser, "");
      var password = LocalStorageService.instance
          .getValue(LocalStorageService.kWebDAVPassword, "");
      davClient = DAVClient(uri, user.value, password);
      // 从未同步过默认为最新数据
      lastRecoverTime.value = Utils.parseTime(
        DateTime.fromMillisecondsSinceEpoch(
          LocalStorageService.instance.getValue(
            LocalStorageService.kWebDAVLastRecoverTime,
            DateTime.now().millisecondsSinceEpoch,
          ),
        ),
      );
      lastUploadTime.value = Utils.parseTime(
        DateTime.fromMillisecondsSinceEpoch(
          LocalStorageService.instance.getValue(
            LocalStorageService.kWebDAVLastUploadTime,
            DateTime.now().millisecondsSinceEpoch,
          ),
        ),
      );
      checkIsLogin();
    }
  }

  // 检查webDAV登录状态
  Future<void> checkIsLogin() async {
    try {
      // 返回登录结果
      bool value = await davClient.pingCompleter.future;
      notLogin.value = !value;
    } catch (e) {
      Log.e("$e", StackTrace.current);
      notLogin.value = true;
    }
  }

  // WebDAV登录
  void doWebDAVLogin(
      String webDAVUri, String webDAVUser, String webDAVPassword) async {
    // 确认登录
    davClient = DAVClient(webDAVUri, webDAVUser, webDAVPassword);
    await checkIsLogin();
    if (!notLogin.value) {
      // 保存到本地
      LocalStorageService.instance
          .setValue(LocalStorageService.kWebDAVUri, webDAVUri);
      LocalStorageService.instance
          .setValue(LocalStorageService.kWebDAVUser, webDAVUser);
      user.value = webDAVUser;
      LocalStorageService.instance
          .setValue(LocalStorageService.kWebDAVPassword, webDAVPassword);
      Get.back();
      SmartDialog.showToast("登录成功！");
    } else {
      SmartDialog.showToast("WebDAV账号密码验证失败，请重新输入！");
    }
  }

  // WebDAV登出
  @override
  Future<void> onLogout() async {
    var result = await Utils.showAlertDialog("确定要登出WebDAV账号？", title: "退出登录");
    if (result) {
      // 清除本地账号数据
      LocalStorageService.instance.setValue(LocalStorageService.kWebDAVUri, "");
      LocalStorageService.instance
          .setValue(LocalStorageService.kWebDAVUser, "");
      LocalStorageService.instance
          .setValue(LocalStorageService.kWebDAVPassword, "");
      notLogin.value = true;
    }
  }

  // webDAV上传到云端
  Future<void> doWebDAVUpload() async {
    final kuaishou = isSyncKuaishouAccount.value
        ? KuaishouAccountService.instance.authorization
        : const KuaishouAuthorization();
    final issue = kuaishou.hasData ? kuaishou.issue : null;
    if (issue != null) {
      SmartDialog.showToast(issue);
      return;
    }
    SmartDialog.showLoading(msg: "正在上传到云端");
    _backupData(kuaishou).then((value) async {
      SmartDialog.dismiss();
      if (value.isNotEmpty) {
        var result = await davClient.backup(Uint8List.fromList(value));
        if (result) {
          SmartDialog.showToast("上传成功");
          DateTime uploadTime = DateTime.now();
          lastUploadTime.value = Utils.parseTime(uploadTime);
          LocalStorageService.instance.setValue(
              LocalStorageService.kWebDAVLastUploadTime,
              uploadTime.millisecondsSinceEpoch);
        } else {
          Log.e("备份失败", StackTrace.current);
          SmartDialog.showToast("上传失败");
        }
      } else {
        SmartDialog.showToast("上传失败");
      }
    });
  }

  // 备份所有数据
  Future<List<int>> _backupData(KuaishouAuthorization kuaishou) async {
    final archive = Archive();
    List<int> zipBytes = [];
    // 获取本地备份路径
    var dir = (await getApplicationSupportDirectory()).path;
    var profile = Directory(join(dir, 'backup'));
    if (!profile.existsSync()) {
      profile.createSync();
    }
    try {
      // archive.add(filepath, data_map) 会导致文件损坏
      // follows
      var userFollowList = DBService.instance.getFollowList();
      var dataFollowsMap = {
        'data': userFollowList.map((e) => e.toJson()).toList()
      };
      final userFollowJsonFile = File(join(profile.path, _userFollowJsonName));
      await userFollowJsonFile.writeAsString(jsonEncode(dataFollowsMap));
      // histories
      var userHistoriesList = DBService.instance.getHistores();
      var dataHistoriesMap = {
        'data': userHistoriesList.map((e) => e.toJson()).toList()
      };
      final userHistoriesJsonFile =
          File(join(profile.path, _userHistoriesJsonName));
      await userHistoriesJsonFile.writeAsString(jsonEncode(dataHistoriesMap));

      // blocked_word
      var userShieldList = AppSettingsController.instance.shieldList;
      var dataShieldListMap = {'data': userShieldList.toList()};
      final userBlockedWordJsonFile =
          File(join(profile.path, _userBlockedWordJsonName));
      await userBlockedWordJsonFile
          .writeAsString(jsonEncode(dataShieldListMap));

      // bilibili_account
      var userBiliAccountCookieMap = {
        'data': {'cookie': BiliBiliAccountService.instance.cookie}
      };
      final bilibiliAccountJsonFile =
          File(join(profile.path, _userBilibiliAccountJsonName));
      await bilibiliAccountJsonFile
          .writeAsString(jsonEncode(userBiliAccountCookieMap));

      // settings
      // 账号独立同步，通用设置仅保留其他配置。
      var settingList = LocalStorageService.instance.settingsBox.toMap()
        ..removeWhere((key, _) =>
            DouyinAccountService.storageKeys.contains(key) ||
            DouyuAccountService.storageKeys.contains(key) ||
            KuaishouAccountService.storageKeys.contains(key));
      var dataSettingListMap = {'data': settingList};
      final settingJsonFile = File(join(profile.path, _userSettingsJsonName));
      await settingJsonFile.writeAsString(jsonEncode(dataSettingListMap));

      // 只打包本次生成的文件，避免历史缓存中的已停用数据进入新备份。
      for (final file in [
        userFollowJsonFile,
        userHistoriesJsonFile,
        userBlockedWordJsonFile,
        bilibiliAccountJsonFile,
        settingJsonFile,
      ]) {
        final bytes = await file.readAsBytes();
        archive.addFile(ArchiveFile(basename(file.path), bytes.length, bytes));
      }
      if (isSyncDouyuAccount.value) {
        final bytes = utf8.encode(jsonEncode({
          'data': DouyuAccountService.instance.exportAccount(),
        }));
        archive.addFile(
            ArchiveFile(_userDouyuAccountJsonName, bytes.length, bytes));
      }
      if (isSyncDouyinAccount.value) {
        // 直接写入归档，不在备份工作目录额外留下完整登录凭据。
        final bytes = utf8.encode(jsonEncode({
          'data': DouyinAccountService.instance.exportAccount(),
        }));
        archive.addFile(
            ArchiveFile(_userDouyinAccountJsonName, bytes.length, bytes));
      }
      if (kuaishou.hasData) {
        final bytes = utf8.encode(jsonEncode({'data': kuaishou.toJson()}));
        archive.addFile(
            ArchiveFile(_userKuaishouAccountJsonName, bytes.length, bytes));
      }
      final zipEncoder = ZipEncoder();
      zipBytes = zipEncoder.encode(archive);
      profile.clearSync();
    } catch (e) {
      Log.logPrint(e);
      SmartDialog.showToast("备份失败：$e");
    }
    return zipBytes;
  }

  // webDAV恢复到本地
  void doWebDAVRecovery() async {
    SmartDialog.showLoading(msg: "正在恢复到本地");
    try {
      final data = await davClient.recovery();
      final archive = await Isolate.run<Archive>(() {
        final zipDecoder = ZipDecoder();
        return zipDecoder.decodeBytes(data);
      });
      ArchiveFile? douyinFile;
      Map<String, dynamic>? legacyDouyin;
      ArchiveFile? douyuFile;
      Map<String, dynamic>? legacyDouyu;
      ArchiveFile? kuaishouFile;
      Map<String, Object?>? legacyKuaishou;
      for (final file in archive) {
        if (!file.isFile) continue;
        if (file.name == _userDouyinAccountJsonName) {
          douyinFile = file;
          continue;
        }
        if (file.name == _userDouyuAccountJsonName) {
          douyuFile = file;
          continue;
        }
        if (file.name == _userKuaishouAccountJsonName) {
          kuaishouFile = file;
          continue;
        }
        if (file.name == _userSettingsJsonName) {
          final settings = _readArchiveData(file);
          if (settings is Map) {
            if (isSyncDouyinAccount.value) {
              legacyDouyin = DouyinAccountService.accountFromSettings(settings);
            }
            if (isSyncDouyuAccount.value) {
              legacyDouyu = DouyuAccountService.accountFromSettings(settings);
            }
            if (isSyncKuaishouAccount.value) {
              legacyKuaishou =
                  KuaishouAccountService.accountFromSettings(settings);
            }
          }
        }
      }

      var kuaishou = const KuaishouAuthorization();
      if (isSyncKuaishouAccount.value &&
          (kuaishouFile != null || legacyKuaishou != null)) {
        final account = kuaishouFile == null
            ? legacyKuaishou
            : _readArchiveData(kuaishouFile);
        if (account is! Map) {
          SmartDialog.showToast('快手账号备份格式不正确');
          return;
        }
        kuaishou = KuaishouAuthorization.fromJson(account);
        final issue = kuaishou.hasData ? kuaishou.issue : null;
        if (issue != null) {
          SmartDialog.showToast(issue);
          return;
        }
      }

      for (final file in archive) {
        await _recovery(file);
      }
      final disabled = <String>[];
      if (isSyncDouyinAccount.value) {
        // 账号最后恢复，不受 ZIP 内文件顺序和通用设置覆盖的影响。
        final account =
            douyinFile == null ? legacyDouyin : _readArchiveData(douyinFile);
        if (account != null) {
          if (account is! Map) {
            throw const FormatException('抖音账号备份格式不正确');
          }
          disabled.addAll(await DouyinAccountService.instance
              .importAccount(Map<String, dynamic>.from(account)));
          Log.i('已恢复抖音账号');
        }
      }
      if (isSyncDouyuAccount.value) {
        final account =
            douyuFile == null ? legacyDouyu : _readArchiveData(douyuFile);
        if (account != null) {
          if (account is! Map) {
            throw const FormatException('斗鱼账号备份格式不正确');
          }
          await DouyuAccountService.instance
              .importAccount(Map<String, dynamic>.from(account));
          Log.i('已恢复斗鱼账号');
        }
      }
      if (kuaishou.hasData) {
        await KuaishouAccountService.instance.saveAuthorization(kuaishou);
        Log.i('已恢复快手账号');
      }
      DateTime recoverTime = DateTime.now();
      lastRecoverTime.value = Utils.parseTime(recoverTime);
      await LocalStorageService.instance.setValue(
          LocalStorageService.kWebDAVLastRecoverTime,
          recoverTime.millisecondsSinceEpoch);
      SmartDialog.showToast(
          disabled.isEmpty ? '同步完成' : '同步完成，未开启${disabled.join('、')}');
    } catch (e) {
      // 解析错误可能附带原始备份内容，不能把登录凭据写入日志或提示。
      Log.logPrint('WebDAV恢复未完成：${e.runtimeType}');
      SmartDialog.showToast('恢复未完成，请检查网络或备份文件');
    } finally {
      SmartDialog.dismiss();
    }
  }

  dynamic _readArchiveData(ArchiveFile file) =>
      json.decode(utf8.decode(file.content))['data'];

  Future<void> _recovery(ArchiveFile file) async {
    if (file.isFile && file.name.endsWith('.json')) {
      if (!{
        _userFollowJsonName,
        _userHistoriesJsonName,
        _userBlockedWordJsonName,
        _userBilibiliAccountJsonName,
        _userSettingsJsonName,
      }.contains(file.name)) {
        return;
      }
      var jsonData = _readArchiveData(file);
      // 同步follows
      if (file.name == _userFollowJsonName && isSyncFollows.value) {
        // 当前云优先
        try {
          // 清空本地关注列表
          await DBService.instance.followBox.clear();
          for (var item in jsonData) {
            var user = FollowUser.fromJson(item);
            await DBService.instance.followBox.put(user.id, user);
          }
          EventBus.instance.emit(Constant.kUpdateFollow, 0);
          Log.i('已同步关注用户列表');
        } catch (e) {
          Log.e('同步关注用户列表失败: $e', StackTrace.current);
        }
      } else if (file.name == _userHistoriesJsonName && isSyncHistories.value) {
        try {
          for (var item in jsonData) {
            var history = History.fromJson(item);
            if (DBService.instance.historyBox.containsKey(history.id)) {
              var old = DBService.instance.historyBox.get(history.id);
              //如果本地的更新时间比较新，就不更新
              if (old!.updateTime.isAfter(history.updateTime)) {
                continue;
              }
            }
            await DBService.instance.addOrUpdateHistory(history);
          }
          Log.i('已同步用户观看历史记录');
        } catch (e) {
          Log.e('同步用户观看历史记录失败: $e', StackTrace.current);
        }
      } else if (file.name == _userBlockedWordJsonName &&
          isSyncBlockWord.value) {
        try {
          for (var keyword in jsonData) {
            AppSettingsController.instance.addShieldList(keyword.trim());
          }
          Log.i('已同步用户屏蔽词');
        } catch (e) {
          Log.e('同步用户屏蔽词失败:$e', StackTrace.current);
        }
      } else if (file.name == _userBilibiliAccountJsonName &&
          isSyncBilibiliAccount.value) {
        try {
          var cookie = jsonData['cookie'];
          BiliBiliAccountService.instance.setCookie(cookie);
          BiliBiliAccountService.instance.loadUserInfo();
          Log.i('已同步哔哩哔哩账号');
        } catch (e) {
          Log.e('同步哔哩哔哩账号失败：$e', StackTrace.current);
        }
      } else if (file.name == _userSettingsJsonName) {
        try {
          final box = LocalStorageService.instance.settingsBox;
          final settings = Map<dynamic, dynamic>.from(jsonData);
          final accountKeys = {
            ...DouyinAccountService.storageKeys,
            ...DouyuAccountService.storageKeys,
            ...KuaishouAccountService.storageKeys,
          };
          settings.removeWhere((key, _) => accountKeys.contains(key));
          await box.deleteAll(
              box.keys.where((key) => !accountKeys.contains(key)).toList());
          await box.putAll(settings);
          Log.i('已同步用户设置');
        } catch (e) {
          Log.e("同步用户设置失败：$e", StackTrace.current);
        }
      } else {
        return;
      }
    } else {
      Log.i('不是正确的文件名');
    }
  }

  // ui控制--密码可见控制
  void changePasswordVisible() {
    passwordVisible.value = !passwordVisible.value;
  }

  void changeIsSyncFollows() {
    isSyncFollows.value = !isSyncFollows.value;
  }

  void changeIsSyncHistories() {
    isSyncHistories.value = !isSyncHistories.value;
  }

  void changeIsSyncBlockWord() {
    isSyncBlockWord.value = !isSyncBlockWord.value;
  }

  void changeIsSyncBilibiliAccount() {
    isSyncBilibiliAccount.value = !isSyncBilibiliAccount.value;
  }

  void changeIsSyncDouyuAccount() {
    isSyncDouyuAccount.value = !isSyncDouyuAccount.value;
  }

  void changeIsSyncDouyinAccount() {
    isSyncDouyinAccount.value = !isSyncDouyinAccount.value;
  }

  void changeIsSyncKuaishouAccount() {
    isSyncKuaishouAccount.value = !isSyncKuaishouAccount.value;
  }
}
