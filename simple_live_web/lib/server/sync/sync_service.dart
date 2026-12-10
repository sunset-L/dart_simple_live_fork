import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import '../network.dart';
import '../accounts/account_service.dart';
import 'lan_receiver.dart';

Future<Map<String, dynamic>> webdav(Map<String, dynamic> body) async {
  final base = Uri.tryParse(body['url'] as String? ?? '');
  if (base == null ||
      !['http', 'https'].contains(base.scheme) ||
      base.host.isEmpty ||
      base.userInfo.isNotEmpty ||
      base.hasQuery ||
      base.hasFragment) {
    throw const FormatException('请输入有效的 WebDAV 根地址');
  }
  final authorization =
      'Basic ${base64Encode(utf8.encode('${body['username'] ?? ''}:${body['password'] ?? ''}'))}';
  final root = base.replace(
    path: '${base.path.replaceFirst(RegExp(r'/+$'), '')}/simple_live_app',
  );
  final backup = root.replace(path: '${root.path}/backup.zip');
  Future<Response<dynamic>> send(
    String method,
    Uri url, {
    Object? data,
    Map<String, String>? extra,
  }) => network.request<dynamic>(
    url.toString(),
    data: data,
    options: Options(
      method: method,
      responseType: ResponseType.stream,
      headers: {'Authorization': authorization, ...?extra},
    ),
  );

  final action = body['action'];
  if (action == 'check') {
    final response = await send('PROPFIND', base, extra: {'Depth': '0'});
    await discard(response);
    requireSuccess(response);
    return {'status': true};
  }
  if (action == 'download') {
    final response = await send('GET', backup);
    if (response.statusCode == 404) {
      await discard(response);
      return {'missing': true};
    }
    if ((response.statusCode ?? 0) >= 300) {
      await discard(response);
      requireSuccess(response);
    }
    final bytes = await limitedBytes(response);
    return {
      'data': base64Encode(bytes),
      'etag': response.headers.value('etag'),
    };
  }
  if (action == 'upload') {
    final bytes = base64Decode(body['data'] as String);
    if (bytes.length > 20 * 1024 * 1024) {
      throw const FormatException('备份不能超过 20 MB');
    }
    final mkdir = await send('MKCOL', root);
    await discard(mkdir);
    if (mkdir.statusCode != 405) requireSuccess(mkdir);
    final etag = body['etag'] as String?;
    final response = await send(
      'PUT',
      backup,
      data: Stream.value(bytes),
      extra: {
        'Content-Type': 'application/zip',
        'Content-Length': '${bytes.length}',
        if (body['missing'] == true) 'If-None-Match': '*',
        if (etag != null && etag.isNotEmpty && !etag.startsWith('W/'))
          'If-Match': etag,
      },
    );
    await discard(response);
    requireSuccess(response);
    return {'status': true};
  }
  throw const FormatException('未知同步操作');
}

Future<void> discard(Response<dynamic> response) async {
  await (response.data as ResponseBody).stream.listen(null).cancel();
}

Future<List<int>> limitedBytes(Response<dynamic> response) async {
  final bytes = <int>[];
  await for (final chunk in (response.data as ResponseBody).stream.timeout(
    const Duration(seconds: 30),
  )) {
    if (bytes.length + chunk.length > 20 * 1024 * 1024) {
      throw const FormatException('备份不能超过 20 MB');
    }
    bytes.addAll(chunk);
  }
  return bytes;
}

void requireSuccess(Response<dynamic> response) {
  final code = response.statusCode ?? 0;
  if (code < 200 || code >= 300) {
    throw HttpException(switch (code) {
      401 || 403 => '认证失败或没有访问权限',
      404 => '远端文件或目录不存在',
      412 => '远端备份已变化，请重新同步',
      >= 300 && < 400 => '服务返回重定向，请使用最终的 WebDAV 地址',
      _ => '远端请求失败（HTTP $code）',
    });
  }
}

Future<Object> device(
  Map<String, dynamic> body,
  AccountService accounts,
  LanSyncReceiver lanSyncReceiver,
) async {
  if (body['kind'] == 'lan-receiver') {
    return lanSyncReceiver.control(body);
  }
  final address = InternetAddress.tryParse(body['address'] as String? ?? '');
  if (address == null || address.type != InternetAddressType.IPv4) {
    throw const FormatException('请输入设备的 IPv4 地址');
  }
  final octets = address.rawAddress;
  if (!(octets[0] == 10 ||
      octets[0] == 127 ||
      (octets[0] == 192 && octets[1] == 168) ||
      (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31))) {
    throw const FormatException('仅支持本机或局域网设备');
  }
  final kind = body['kind'];
  if (kind is! String ||
      ![
        'info',
        'follow',
        'history',
        'blocked_word',
        'account/bilibili',
        'account/douyu',
        'account/douyin',
        'account/kuaishou',
      ].contains(kind)) {
    throw const FormatException('不支持的数据类型');
  }
  final uri = Uri(
    scheme: 'http',
    host: address.address,
    port: 23234,
    path: kind == 'info' ? '/info' : '/sync/$kind',
    queryParameters: kind == 'info'
        ? null
        : {'overlay': body['overlay'] == true ? '1' : '0'},
  );
  Object? payload = body['data'];
  if (kind == 'account/douyin' || kind == 'account/kuaishou') {
    final kuaishou = kind == 'account/kuaishou';
    final info = await _deviceRequest(uri.replace(path: '/info', query: ''));
    final capability = kuaishou
        ? 'supportsKuaishouAccount'
        : 'supportsDouyinAccount';
    if (info is! Map || info[capability] != true) {
      final name = kuaishou ? '快手' : '抖音';
      throw HttpException('目标设备不支持$name账号同步，请取消勾选对应账号或升级目标设备客户端');
    }
  }
  if (kind.startsWith('account/')) {
    final site = kind.split('/').last;
    final saved = await accounts.export(body['revision'], [site]);
    if (site == 'kuaishou') {
      final issue = KuaishouAuthorization.fromJson(saved[site]).issue;
      if (issue != null) throw HttpException(issue);
    }
    payload = switch (site) {
      'bilibili' => {'cookie': saved[site]},
      'douyu' => {'auth': saved[site]},
      _ => saved[site],
    };
  }
  final result = await _deviceRequest(
    uri,
    post: kind != 'info',
    payload: payload,
  );
  if (result is! Map || (kind != 'info' && result['status'] != true)) {
    throw const HttpException('设备拒绝同步，部分数据可能已传输');
  }
  return kind == 'info'
      ? {
          'name': result['name'],
          'type': result['type'],
          'version': result['version'],
          'supportsDouyinAccount': result['supportsDouyinAccount'] == true,
          'supportsKuaishouAccount': result['supportsKuaishouAccount'] == true,
        }
      : {
          'status': true,
          if (kind == 'account/douyin' &&
              result['disabledAuthorizations'] is List)
            'disabledAuthorizations': (result['disabledAuthorizations'] as List)
                .whereType<String>()
                .where((value) => value.length <= 300)
                .take(3)
                .toList(),
        };
}

Future<Object?> _deviceRequest(
  Uri uri, {
  bool post = false,
  Object? payload,
}) async {
  try {
    final response = await network.request<dynamic>(
      uri.toString(),
      data: post ? jsonEncode(payload) : null,
      options: Options(
        method: post ? 'POST' : 'GET',
        responseType: ResponseType.stream,
        headers: {'Content-Type': 'application/json'},
      ),
    );
    if ((response.statusCode ?? 0) >= 300) {
      await discard(response);
      requireSuccess(response);
    }
    return jsonDecode(utf8.decode(await limitedBytes(response)));
  } on DioException {
    // Do not expose request details containing complete account credentials.
    throw const HttpException('无法连接同步设备，请检查局域网连接及设备接收服务');
  } on FormatException {
    throw const FormatException('设备返回的数据格式无效，请检查并升级设备客户端');
  }
}
