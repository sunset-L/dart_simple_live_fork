import 'package:get/get.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_tv_app/app/constant.dart';
import 'package:simple_live_tv_app/app/sites.dart';
import 'package:simple_live_tv_app/services/local_storage_service.dart';

class KuaishouAccountService extends GetxService {
  static KuaishouAccountService get instance => Get.find();
  static const syncHint = '请在手机或 Web 登录快手，再通过局域网同步账号到电视';

  final _authorization = const KuaishouAuthorization().obs;
  KuaishouAuthorization get authorization => _authorization.value;

  @override
  void onInit() {
    super.onInit();
    _authorization.value = KuaishouAuthorization.fromJson(
      LocalStorageService.instance.getValue<Object?>(
        LocalStorageService.kKuaishouAccount,
        null,
      ),
    );
    final site = Sites.allSites[Constant.kKuaishou]!.liveSite as KuaishouSite;
    site.authorizationProvider = () => authorization;
  }

  Future<void> importAccount(Object? data) async {
    final account = KuaishouAuthorization.fromJson(data);
    final issue = account.issue;
    if (issue != null) throw FormatException(issue);
    await LocalStorageService.instance.setValue(
      LocalStorageService.kKuaishouAccount,
      account.toJson(),
    );
    _authorization.value = account;
  }

  Future<void> clear() async {
    await LocalStorageService.instance.removeValue(
      LocalStorageService.kKuaishouAccount,
    );
    _authorization.value = const KuaishouAuthorization();
  }
}
