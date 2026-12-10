import 'package:simple_live_app/models/sync_client_info_model.dart';
import 'package:simple_live_app/requests/http_client.dart';
import 'package:simple_live_app/services/sync_service.dart';

class SyncClientRequest {
  Future<SyncClientInfoModel> getClientInfo(SyncClinet client) async {
    var url = "http://${client.address}:${client.port}/info";
    var data = await HttpClient.instance.getJson(
      url,
      timeout: const Duration(seconds: 8),
    );

    return SyncClientInfoModel.fromJson(data);
  }

  Future<bool> syncFollow(
    SyncClinet client,
    dynamic body, {
    bool overlay = false,
  }) async {
    var url = "http://${client.address}:${client.port}/sync/follow";
    var data = await HttpClient.instance.postJson(
      url,
      data: body,
      queryParameters: {
        'overlay': overlay ? '1' : '0',
      },
    );

    if (data["status"]) {
      return true;
    } else {
      throw data["message"];
    }
  }

  Future<bool> syncHistory(
    SyncClinet client,
    dynamic body, {
    bool overlay = false,
  }) async {
    var url = "http://${client.address}:${client.port}/sync/history";
    var data = await HttpClient.instance.postJson(
      url,
      data: body,
      queryParameters: {
        'overlay': overlay ? '1' : '0',
      },
    );

    if (data["status"]) {
      return true;
    } else {
      throw data["message"];
    }
  }

  Future<bool> syncBlockedWord(
    SyncClinet client,
    dynamic body, {
    bool overlay = false,
  }) async {
    var url = "http://${client.address}:${client.port}/sync/blocked_word";
    var data = await HttpClient.instance.postJson(
      url,
      data: body,
      queryParameters: {
        'overlay': overlay ? '1' : '0',
      },
    );

    if (data["status"]) {
      return true;
    } else {
      throw data["message"];
    }
  }

  Future<bool> syncBiliAccount(SyncClinet client, String cookie) async {
    var url = "http://${client.address}:${client.port}/sync/account/bilibili";
    var data = await HttpClient.instance.postJson(
      url,
      data: {
        "cookie": cookie,
      },
    );

    if (data["status"]) {
      return true;
    } else {
      throw data["message"];
    }
  }

  Future<List<String>> syncDouyinAccount(
    SyncClinet client,
    Map<String, dynamic> account,
  ) async {
    final data = await HttpClient.instance.postJson(
      'http://${client.address}:${client.port}/sync/account/douyin',
      data: account,
    );
    if (data['status'] != true) {
      throw data['message'] ?? '同步抖音账号失败';
    }
    return (data['disabledAuthorizations'] as List? ?? []).cast<String>();
  }

  Future<void> syncKuaishouAccount(
    SyncClinet client,
    Map<String, Object> account,
  ) async {
    final data = await HttpClient.instance.postJson(
      'http://${client.address}:${client.port}/sync/account/kuaishou',
      data: account,
    );
    if (data is! Map || data['status'] != true) {
      throw StateError('对方设备未能导入快手授权');
    }
  }

  Future<bool> syncDouyuAccount(SyncClinet client, String auth) async {
    var url = "http://${client.address}:${client.port}/sync/account/douyu";
    var data = await HttpClient.instance.postJson(
      url,
      data: {
        "auth": auth,
      },
    );

    if (data["status"]) {
      return true;
    } else {
      throw data["message"];
    }
  }
}
