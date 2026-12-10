import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

class KuaishouAccountService extends GetxService {
  static KuaishouAccountService get instance =>
      Get.find<KuaishouAccountService>();

  static const loginUrl = 'https://live.kuaishou.com/';

  static const storageKeys = {
    LocalStorageService.kKuaishouCookie,
    LocalStorageService.kKuaishouKww,
    LocalStorageService.kKuaishouCookieExpiresAt,
  };

  final _authorization = const KuaishouAuthorization().obs;
  final authorizationRevision = 0.obs;
  Future<void> _writeQueue = Future<void>.value();

  KuaishouAuthorization get authorization => _authorization.value;
  bool get isAuthorized => authorization.issue == null;
  String get authorizationSummary {
    final account = authorization;
    if (!account.hasData) return '未登录，登录后可使用搜索和弹幕';
    return account.issue ?? '已保存授权，可使用搜索和弹幕';
  }

  @override
  void onInit() {
    final box = LocalStorageService.instance.settingsBox;
    _authorization.value = KuaishouAuthorization.fromJson({
      'cookie': box.get(LocalStorageService.kKuaishouCookie),
      'kww': box.get(LocalStorageService.kKuaishouKww),
      'cookieExpiresAt': box.get(LocalStorageService.kKuaishouCookieExpiresAt),
    });
    final site = Sites.allSites[Constant.kKuaishou]!.liveSite as KuaishouSite;
    site.authorizationProvider = () => authorization;
    super.onInit();
  }

  static Map<String, Object?>? accountFromSettings(Map settings) {
    if (!storageKeys.any(settings.containsKey)) return null;
    return {
      'cookie': settings[LocalStorageService.kKuaishouCookie],
      'kww': settings[LocalStorageService.kKuaishouKww],
      'cookieExpiresAt': settings[LocalStorageService.kKuaishouCookieExpiresAt],
    };
  }

  Future<void> importAccount(Object? value) =>
      saveAuthorization(KuaishouAuthorization.fromJson(value));

  Future<void> saveAuthorization(KuaishouAuthorization account) async {
    final issue = account.issue;
    if (issue != null) throw CoreError(issue);
    await _store(account);
  }

  Future<void> clearAuthorization() => _store(const KuaishouAuthorization());

  Future<void> _store(KuaishouAuthorization account) {
    final operation = _writeQueue.then((_) async {
      final settings = LocalStorageService.instance.settingsBox;
      if (account.hasData) {
        await settings.putAll({
          LocalStorageService.kKuaishouCookie: account.cookie,
          LocalStorageService.kKuaishouKww: account.kww,
          LocalStorageService.kKuaishouCookieExpiresAt: account.cookieExpiresAt,
        });
      } else {
        await settings.deleteAll(storageKeys);
      }
      _authorization.value = account;
      authorizationRevision.value++;
    });
    _writeQueue =
        operation.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return operation;
  }
}
