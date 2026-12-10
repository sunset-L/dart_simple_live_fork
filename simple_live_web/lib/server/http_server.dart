import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_quickjs/dart_quickjs.dart';
import 'package:simple_live_core/simple_live_core.dart';

import 'accounts/account_service.dart';
import 'danmaku/danmaku_service.dart';
import 'library/library_service.dart';
import 'lan_addresses.dart';
import 'playback/playback_service.dart';
import 'routes/catalog_routes.dart';
import 'routes/douyin_search_sessions.dart';
import 'routes/live_status_routes.dart';
import 'routes/parse_routes.dart';
import 'routes/playback_routes.dart';
import 'routes/static_routes.dart';
import 'settings/preferences_service.dart';
import 'sync/lan_receiver.dart';
import 'sync/sync_service.dart';

const maxBody = 28 * 1024 * 1024;
final sites = <String, LiveSite>{
  'bilibili': BiliBiliSite(),
  'douyu': DouyuSite(),
  'huya': HuyaSite(),
  'douyin': DouyinSite(),
  'kuaishou': KuaishouSite(),
};
final douyinSearchSessions = DouyinSearchSessions(sites);
final playback = PlaybackService(sites);
final accounts = AccountService(sites, playback.invalidate);
final playbackRoutes = PlaybackRoutes(playback, accounts);
final danmaku = DanmakuService(playback);
final library = LibraryService();
final preferences = PreferencesService();
final liveStatuses = LiveStatusRoutes(sites);
final lanSyncReceiver = LanSyncReceiver(library, accounts);
final serverInstance = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
Set<String> _localHosts = {'127.0.0.1', 'localhost'};
DateTime? _hostsUpdated;

Future<bool> _allowsRequest(HttpRequest request) async {
  final peer = request.connectionInfo?.remoteAddress;
  if (peer == null || (!peer.isLoopback && !isPrivateIPv4(peer))) {
    return false;
  }
  final now = DateTime.now();
  // Refresh on demand so DHCP changes do not require a periodic timer.
  if (_hostsUpdated == null ||
      now.difference(_hostsUpdated!) > const Duration(seconds: 15)) {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    );
    _localHosts = {
      '127.0.0.1',
      'localhost',
      for (final interface in interfaces)
        for (final address in interface.addresses)
          if (isPrivateIPv4(address)) address.address,
    };
    _hostsUpdated = now;
  }
  final host = request.headers.value('host');
  if (host == null) return false;
  final target = Uri.tryParse('http://$host');
  if (target == null ||
      !_localHosts.contains(target.host) ||
      target.userInfo.isNotEmpty ||
      target.path.isNotEmpty ||
      target.hasQuery ||
      target.hasFragment) {
    return false;
  }
  final origin = request.headers.value('origin');
  if (origin == null) return true;
  final source = Uri.tryParse(origin);
  return source != null &&
      source.scheme == 'http' &&
      source.userInfo.isEmpty &&
      source.path.isEmpty &&
      !source.hasQuery &&
      !source.hasFragment &&
      source.host == target.host &&
      source.port == target.port;
}

Future<void> main() async {
  CoreLog.enableLog = false;
  CoreLog.requestLogType = RequestLogType.none;
  if (!const bool.fromEnvironment('SIMPLE_LIVE_NO_NATIVE')) {
    try {
      final runtime = JsRuntime();
      runtime.dispose();
    } catch (error) {
      stderr.writeln('QuickJS 运行库初始化失败，服务未启动：$error');
      exitCode = 1;
      return;
    }
  }
  final port = int.parse(Platform.environment['PORT'] ?? '23236');
  try {
    await accounts.refresh();
  } catch (_) {
    stderr.writeln('账号数据读取失败，请在账号管理中检查本地数据文件');
  }
  final server = await HttpServer.bind(
    Platform.environment['SIMPLE_LIVE_LISTEN_LAN'] == '1'
        ? InternetAddress.anyIPv4
        : InternetAddress.loopbackIPv4,
    port,
  );
  stdout.writeln('Simple Live Web: http://127.0.0.1:${server.port}');
  await for (final request in server) {
    unawaited(handle(request));
  }
}

Future<void> handle(HttpRequest request) async {
  final response = request.response;
  var upgraded = false;
  response.headers.set('X-Content-Type-Options', 'nosniff');
  response.headers.set('Referrer-Policy', 'no-referrer');
  response.headers.set('Cache-Control', 'no-store');
  try {
    // Proxies preserve the browser's Host and Origin, including its entry port.
    if (!await _allowsRequest(request)) {
      response.statusCode = HttpStatus.forbidden;
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode({'error': '仅允许本机或局域网同源访问'}));
      return;
    }
    if (!request.uri.path.startsWith('/api/')) {
      if (request.uri.path == '/ws/activity') {
        final socket = await WebSocketTransformer.upgrade(request);
        upgraded = true;
        socket.add(jsonEncode({'instance': serverInstance}));
        // A passive playback lease needs no heartbeat or periodic work.
        await socket.drain<void>();
        return;
      }
      if (request.uri.path == '/ws/danmaku') {
        await accounts.refresh();
        final socket = await WebSocketTransformer.upgrade(request);
        upgraded = true;
        await danmaku.serve(
          socket,
          request.uri,
          kuaishouAuthorizationIssue: accounts.kuaishouAuthorizationIssue,
        );
        return;
      }
      await serveStatic(request);
      return;
    }
    final proxyMatch = RegExp(
      r'^/api/playback/proxy/([A-Za-z0-9_-]{20,64})$',
    ).firstMatch(request.uri.path);
    if (proxyMatch != null && request.method == 'GET') {
      await playbackRoutes.proxy(request, proxyMatch.group(1)!);
      return;
    }
    if (request.headers.value('x-simple-live') != 'web') {
      throw const HttpException('缺少请求标识');
    }
    Object result;
    if (request.method == 'GET') {
      if (request.uri.path == '/api/health') {
        result = {
          'status': true,
          'native': !const bool.fromEnvironment('SIMPLE_LIVE_NO_NATIVE'),
          'canSleep': !accounts.hasPendingLogin && !lanSyncReceiver.isActive,
        };
      } else if (request.uri.path == '/api/library') {
        result = await library.read();
      } else if (request.uri.path == '/api/preferences') {
        result = await preferences.read();
      } else if (request.uri.path == '/api/accounts') {
        result = await accounts.summary();
      } else if (request.uri.path == '/api/live-status') {
        await accounts.refresh();
        result = await liveStatuses.read(request.uri);
      } else if (request.uri.path == '/api/parse') {
        result = await parseLiveLink(request.uri);
      } else if (request.uri.path.startsWith('/api/playback/')) {
        await accounts.refresh();
        result = await playbackRoutes
            .read(request.uri)
            .timeout(const Duration(seconds: 90));
      } else {
        await accounts.refresh();
        if (request.uri.path == '/api/search') {
          switch (request.uri.queryParameters['site']) {
            case 'douyin':
              accounts.requireDouyinSearchAuthorization();
            case 'kuaishou':
              final issue = accounts.kuaishouAuthorizationIssue;
              if (issue != null) throw HttpException(issue);
          }
        }
        result = await readCatalogApi(
          request.uri,
          sites,
          douyinSearchSessions: douyinSearchSessions,
        ).timeout(const Duration(seconds: 90));
      }
    } else if (request.method == 'POST') {
      final bytes = <int>[];
      await for (final chunk in request.timeout(const Duration(seconds: 30))) {
        if (bytes.length + chunk.length > maxBody) {
          throw const FormatException('请求数据过大');
        }
        bytes.addAll(chunk);
      }
      final body = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      if (request.uri.path == '/api/live-status/batch') {
        await accounts.refresh();
      }
      result = switch (request.uri.path) {
        '/api/library' => await library.write(body),
        '/api/preferences' => await preferences.write(body),
        '/api/accounts' => await accounts.handle(body),
        '/api/live-status/batch' => await liveStatuses.readBatch(
          body['items'],
          fresh: body['fresh'] == true,
        ),
        '/api/webdav' => await webdav(body),
        '/api/device' => await device(body, accounts, lanSyncReceiver),
        _ => throw const FormatException('接口不存在'),
      };
    } else {
      throw const FormatException('不支持的请求方法');
    }
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(result));
  } catch (error) {
    if (upgraded) return;
    response.statusCode = error is LibraryConflict
        ? 409
        : error is FormatException
        ? 400
        : 502;
    response.headers.contentType = ContentType.json;
    // Never echo upstream URLs, credentials, or private response bodies.
    final message = switch (error) {
      LibraryConflict _ => '数据已在其他页面更新，请重新执行操作',
      FileSystemException _ => '本地数据文件读写失败，请检查数据目录权限和磁盘空间',
      FormatException e => e.message,
      HttpException e => e.message,
      TimeoutException _ => '请求超时，请重试',
      _ => '请求失败，请检查网络、连接配置或平台访问限制',
    };
    response.write(jsonEncode({'error': message}));
  } finally {
    if (!upgraded) await response.close();
  }
}
