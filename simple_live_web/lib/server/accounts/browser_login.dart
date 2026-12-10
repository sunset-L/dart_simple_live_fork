import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:simple_live_core/simple_live_core.dart';

enum BrowserLoginSite { douyin, kuaishou }

/// 根据用户操作打开独立浏览器配置，并读取官方页面的登录凭据。
/// 凭据由调用方持久化，登录接口仅向前端返回会话信息和账号摘要。
class BrowserLogin {
  BrowserLogin(this.site);

  final BrowserLoginSite site;
  static const _lifetime = Duration(minutes: 10);
  static const _startupTimeout = Duration(seconds: 20);

  // 与 App 的 DouyinAccountService.authorizationUrls 保持一致；必须逐 URL
  // 查询，不能将 SSO 的 host-only Cookie 合并到直播站的请求头中。
  static const _douyinUrls = [
    'https://www.douyin.com/',
    'https://www.douyin.com/aweme/v1/web/discover/search/',
    'https://www.douyin.com/aweme/v1/web/live/search/',
    'https://www.douyin.com/aweme/v1/web/user/profile/other/',
    'https://live.douyin.com/',
    'https://live.douyin.com/webcast/room/web/enter/',
    'https://live.douyin.com/webcast/im/fetch/',
    'https://sso.douyin.com/',
  ];
  static const _douyinSessionNames = {'sessionid', 'sessionid_ss', 'sid_tt'};
  static const _kuaishouUrl = '${KuaishouLiveLink.origin}/';

  List<String> get _authorizationUrls => switch (site) {
    BrowserLoginSite.douyin => _douyinUrls,
    BrowserLoginSite.kuaishou => const [_kuaishouUrl],
  };
  String get _userAgent => switch (site) {
    BrowserLoginSite.douyin => DouyinSite.kDefaultUserAgent,
    BrowserLoginSite.kuaishou => KuaishouSite.userAgent,
  };
  String get _temporaryPrefix => 'simple-live-${site.name}-login-';

  final _random = Random.secure();
  Future<void> _queue = Future.value();
  _LoginSession? _session;
  bool _disposed = false;

  /// 当前服务器所在电脑是否安装了可使用的浏览器，不代表访问端的浏览器。
  bool get supported => !_disposed && _findBrowser() != null;

  bool get pending {
    final session = _session;
    return !_disposed &&
        session != null &&
        !session.closing &&
        !session.exited &&
        session.expiresAt.isAfter(DateTime.now());
  }

  /// 返回 {sessionId: String, expiresAt: int}，时间单位为 Unix 毫秒。
  /// 重复点击不会新开浏览器，而是返回同一个仍有效的会话。
  Future<Map<String, dynamic>> start() => _locked(() async {
    if (_disposed) throw const FormatException('网页登录服务已关闭');
    final existing = _session;
    if (existing != null) {
      if (pending) return _sessionInfo(existing);
      await _cleanup(existing);
    }
    final browser = _findBrowser();
    if (browser == null) {
      throw const FormatException('未找到已安装的 Edge 或 Chrome，请先安装浏览器或手动导入账号');
    }
    final session = _LoginSession(
      base64UrlEncode(
        List.generate(32, (_) => _random.nextInt(256)),
      ).replaceAll('=', ''),
      DateTime.now().add(_lifetime),
      browser.name,
    );
    _session = session;
    session.timer = Timer(_lifetime, () => _scheduleCleanup(session));
    try {
      session.directory = await Directory.systemTemp.createTemp(
        _temporaryPrefix,
      );
      _checkSession(session);
      final process = await Process.start(browser.executable, [
        '--user-data-dir=${session.directory!.path}',
        // 与 App 的授权网页及后续 core 请求保持一致的 User-Agent。
        '--user-agent=$_userAgent',
        '--remote-debugging-address=127.0.0.1',
        '--remote-debugging-port=0',
        '--no-first-run',
        '--no-default-browser-check',
        '--disable-extensions',
        '--disable-background-mode',
        '--disable-sync',
        '--new-window',
        'about:blank',
      ]);
      session.process = process;
      // 丢弃浏览器输出，其中可能包含调试地址或页面信息。
      unawaited(process.stdout.drain<void>().catchError((Object _) {}));
      unawaited(process.stderr.drain<void>().catchError((Object _) {}));
      unawaited(
        process.exitCode.then((_) {
          session.exited = true;
          _scheduleCleanup(session);
        }),
      );
      _checkSession(session);
      final address = await _debugAddress(session);
      _checkSession(session);
      session.connection = await _CdpConnection.connect(address);
      _checkSession(session);
      final version = await session.connection!.call(
        'Browser.getVersion',
        const {},
      );
      session.userAgent = version['userAgent'] is String
          ? version['userAgent'] as String
          : null;
      final target = await session.connection!.call('Target.createTarget', {
        'url': _authorizationUrls.first,
        'newWindow': false,
      });
      if (target['targetId'] is! String) throw const FormatException();
      final attached = await session.connection!.call('Target.attachToTarget', {
        'targetId': target['targetId'],
        'flatten': true,
      });
      if (attached['sessionId'] is! String) throw const FormatException();
      session.pageSessionId = attached['sessionId'] as String;
      _checkSession(session);
      return _sessionInfo(session);
    } catch (_) {
      await _cleanup(session);
      throw const FormatException('无法启动网页登录窗口，请确认浏览器可以运行后重试');
    }
  });

  /// 验证有效登录 Cookie 后直接返回完整账号快照（不是 {account: ...}）。
  /// 尚未完成登录时保留窗口和会话，允许再次保存。
  Future<Map<String, dynamic>> finish(String sessionId) => _locked(() async {
    final session = _session;
    if (sessionId.isEmpty || session == null || session.id != sessionId) {
      throw const FormatException('没有有效的网页登录会话，请先点击网页登录');
    }
    try {
      _checkSession(session);
      final connection = session.connection;
      final pageSessionId = session.pageSessionId;
      if (connection == null || pageSessionId == null) {
        throw const FormatException('网页登录尚未准备好，请稍后重试');
      }
      final urls = _authorizationUrls;
      final groups = await Future.wait([
        for (final url in urls)
          connection.call('Network.getCookies', {
            'urls': [url],
          }, sessionId: pageSessionId),
      ]);
      _checkSession(session);
      final snapshot = <String, List<Map<String, dynamic>>>{};
      for (var index = 0; index < urls.length; index++) {
        final cookies = groups[index]['cookies'];
        if (cookies is! List) throw const FormatException();
        snapshot[urls[index]] = [
          for (final cookie in cookies) _cookieSnapshot(cookie),
        ];
      }
      final account = switch (site) {
        BrowserLoginSite.douyin => _douyinSnapshot(session, snapshot),
        BrowserLoginSite.kuaishou => await _kuaishouSnapshot(
          connection,
          pageSessionId,
          snapshot[_kuaishouUrl]!,
        ),
      };
      _checkSession(session);
      if (utf8.encode(jsonEncode(account)).length > 256 * 1024) {
        throw const FormatException('网页登录数据超过 256 KB，请重新登录');
      }
      await _cleanup(session);
      return account;
    } on _LoginNotReady catch (error) {
      throw FormatException(error.message);
    } catch (_) {
      await _cleanup(session);
      throw const FormatException('读取网页登录信息失败，会话可能已过期或窗口已关闭，请重新登录');
    }
  });

  Map<String, dynamic> _douyinSnapshot(
    _LoginSession session,
    Map<String, List<Map<String, dynamic>>> snapshot,
  ) {
    final loginCookies = [
      ...snapshot['https://live.douyin.com/']!,
      ...snapshot['https://www.douyin.com/']!,
    ];
    if (!loginCookies.any(
      (cookie) =>
          _douyinSessionNames.contains(cookie['name']) && _usable(cookie),
    )) {
      throw const _LoginNotReady('尚未读取到登录凭证，请在新开的抖音窗口完成登录后重试');
    }
    final ttwid = loginCookies
        .where((cookie) => cookie['name'] == 'ttwid' && _usable(cookie))
        .firstOrNull;
    if (ttwid == null) {
      throw const _LoginNotReady('尚未读取到 ttwid，请刷新授权窗口中的抖音页面后重试');
    }
    final updatedAt = DateTime.now().millisecondsSinceEpoch;
    return {
      'version': 1,
      'cookie': 'ttwid=${ttwid['value']}',
      'authorization': {
        'version': 1,
        'updatedAt': updatedAt,
        'savedAt': updatedAt,
        'browser': session.browser,
        if (session.userAgent != null) 'userAgent': session.userAgent,
        'cookies': snapshot,
      },
      'streamAuthEnabled': false,
      'searchAuthEnabled': false,
      'danmakuAuthEnabled': false,
    };
  }

  Future<Map<String, dynamic>> _kuaishouSnapshot(
    _CdpConnection connection,
    String pageSessionId,
    List<Map<String, dynamic>> snapshot,
  ) async {
    final cookies = <String, String>{};
    var expiresAt = 0;
    for (final cookie in snapshot.where(_usable)) {
      final name = cookie['name'] as String;
      final value = cookie['value'] as String;
      final isLogin = KuaishouAuthorization.loginCookieNames.contains(name);
      final previous = cookies[name];
      if (previous != null && previous != value) {
        if (isLogin || name == 'kwfv1') {
          throw const _LoginNotReady('读取到多份快手登录凭据，请在快手网页退出后重新登录');
        }
        continue;
      }
      cookies[name] = value;
      final expiry = cookie['expiresDate'] as int;
      if (isLogin && expiry > 0 && (expiresAt == 0 || expiry < expiresAt)) {
        expiresAt = expiry;
      }
    }
    if (!cookies.keys.any(KuaishouAuthorization.loginCookieNames.contains)) {
      throw const _LoginNotReady('请在快手网页登录窗口完成登录后再保存');
    }
    var kww = '';
    if (!cookies.containsKey('kwfv1')) {
      try {
        final result = await connection.call('Runtime.evaluate', {
          'expression':
              "location.origin === '${KuaishouLiveLink.origin}'"
              " ? localStorage.getItem('kwfv1') : null",
          'returnByValue': true,
        }, sessionId: pageSessionId);
        if ((result['result'] as Map?)?['value'] case final String value) {
          kww = value.trim();
        }
      } catch (_) {
        // 网页可能正在跳转，仍可先保存已获得的登录 Cookie。
      }
    }
    final account = KuaishouAuthorization(
      cookie: cookies.entries
          .map((entry) => '${entry.key}=${entry.value}')
          .join('; '),
      kww: kww,
      cookieExpiresAt: expiresAt,
    );
    final issue = account.issue;
    if (issue != null) throw _LoginNotReady(issue);
    return account.toJson();
  }

  /// null 取消当前会话；提供 ID 时只允许取消该会话，防止旧请求关闭新窗口。
  Future<void> cancel(String? sessionId) => _locked(() async {
    final session = _session;
    if (session == null) return;
    if (sessionId != null && sessionId != session.id) {
      throw const FormatException('网页登录会话已变更，请刷新账号页面后重试');
    }
    await _cleanup(session);
  });

  /// 立即禁止新操作，随后异步清理；需要等待清理时先 await cancel(null)。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final session = _session;
    if (session != null) _scheduleCleanup(session);
  }

  Future<T> _locked<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Map<String, dynamic> _sessionInfo(_LoginSession session) => {
    'sessionId': session.id,
    'expiresAt': session.expiresAt.millisecondsSinceEpoch,
  };

  void _checkSession(_LoginSession session) {
    if (_disposed ||
        !identical(_session, session) ||
        session.closing ||
        session.exited ||
        !session.expiresAt.isAfter(DateTime.now())) {
      throw const FormatException('网页登录会话已结束，请重新点击网页登录');
    }
  }

  Future<Uri> _debugAddress(_LoginSession session) async {
    final file = File('${session.directory!.path}/DevToolsActivePort');
    final deadline = DateTime.now().add(_startupTimeout);
    while (DateTime.now().isBefore(deadline)) {
      _checkSession(session);
      if (await file.exists()) {
        // 只信任本次新建的私有目录，不扫描端口、不接管已有浏览器。
        if (await file.length() > 1024) throw const FormatException();
        final lines = await file.readAsLines();
        if (lines.length >= 2) {
          final port = int.tryParse(lines[0].trim());
          final path = lines[1].trim();
          if (port != null &&
              port > 0 &&
              port <= 65535 &&
              RegExp(r'^/devtools/browser/[a-zA-Z0-9-]+$').hasMatch(path)) {
            return Uri(scheme: 'ws', host: '127.0.0.1', port: port, path: path);
          }
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw const FormatException('等待授权浏览器启动超时');
  }

  void _scheduleCleanup(_LoginSession session) {
    unawaited(_locked(() => _cleanup(session)).catchError((Object _) {}));
  }

  Future<void> _cleanup(_LoginSession session) async {
    if (session.cleaned) return;
    session.closing = true;
    session.timer?.cancel();
    final connection = session.connection;
    if (connection != null) {
      if (!session.exited) {
        try {
          await connection.call(
            'Browser.close',
            const {},
            timeout: const Duration(seconds: 1),
          );
        } catch (_) {
          // Browser.close 可能在回包前断开连接，仍需等待本次启动进程退出。
        }
      }
      await connection.close();
      session.connection = null;
    }
    final process = session.process;
    if (process != null && !await _waitForExit(session)) {
      if (Platform.isWindows) {
        try {
          // 仅以自己启动的 PID 终止其进程树，绝不按浏览器名称清理。
          final systemRoot =
              Platform.environment['SystemRoot'] ?? r'C:\Windows';
          await Process.run('$systemRoot\\System32\\taskkill.exe', [
            '/PID',
            '${process.pid}',
            '/T',
            '/F',
          ]).timeout(const Duration(seconds: 5));
        } catch (_) {
          process.kill();
        }
      } else {
        process.kill();
      }
      if (!await _waitForExit(session)) {
        process.kill(ProcessSignal.sigkill);
        if (!await _waitForExit(session)) {
          throw const FormatException('无法关闭本次授权窗口，请手动关闭该窗口后再次取消');
        }
      }
    }
    final directory = session.directory;
    if (directory != null) {
      final directoryPath = directory.absolute.path;
      final temporaryRoot = Directory.systemTemp.absolute.path;
      // 递归清理前核对绝对路径：只能删除本次创建的临时登录目录。
      final separator = Platform.pathSeparator;
      final directoryParent = directory.absolute.parent.path;
      final name = directoryPath.split(separator).last;
      if (directoryParent.toLowerCase() != temporaryRoot.toLowerCase() ||
          !name.startsWith(_temporaryPrefix)) {
        throw const FormatException('临时登录目录位置异常，已停止自动清理');
      }
      for (var attempt = 0; ; attempt++) {
        try {
          if (await directory.exists()) await directory.delete(recursive: true);
          break;
        } on FileSystemException {
          if (attempt >= 5) {
            throw const FormatException('临时登录数据仍被占用，请关闭授权窗口后再次取消以完成清理');
          }
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    }
    session.cleaned = true;
    if (identical(_session, session)) _session = null;
  }

  Future<bool> _waitForExit(_LoginSession session) async {
    final process = session.process;
    if (process == null || session.exited) return true;
    try {
      await process.exitCode.timeout(const Duration(seconds: 2));
      session.exited = true;
      return true;
    } on TimeoutException {
      return false;
    }
  }

  static Map<String, dynamic> _cookieSnapshot(Object? input) {
    if (input is! Map ||
        input['name'] is! String ||
        input['value'] is! String ||
        (input['name'] as String).isEmpty ||
        RegExp(r'[\s=;,\x00-\x1f\x7f]').hasMatch(input['name'] as String) ||
        RegExp(r'[;\x00-\x1f\x7f]').hasMatch(input['value'] as String)) {
      throw const FormatException('浏览器 Cookie 字段格式无效');
    }
    final expires = input['expires'];
    if (expires is! num || !expires.isFinite) throw const FormatException();
    return {
      'name': input['name'],
      'value': input['value'],
      'domain': input['domain'],
      'path': input['path'],
      'expiresDate': expires < 0 ? -1 : (expires * 1000).round(),
      'isHttpOnly': input['httpOnly'] == true,
      'isSecure': input['secure'] == true,
      'isSessionOnly': input['session'] == true,
      'sameSite': input['sameSite'],
    };
  }

  static bool _usable(Map<String, dynamic> cookie) {
    final expires = cookie['expiresDate'] as int;
    return (cookie['value'] as String).isNotEmpty &&
        (expires < 0 || expires > DateTime.now().millisecondsSinceEpoch);
  }

  static ({String executable, String name})? _findBrowser() {
    final candidates = <({String executable, String name})>[];
    if (Platform.isWindows) {
      final roots = [
        Platform.environment['ProgramFiles(x86)'],
        Platform.environment['ProgramFiles'],
        Platform.environment['LOCALAPPDATA'],
      ].whereType<String>().where((root) => root.isNotEmpty);
      for (final browser in [
        (relative: r'Microsoft\Edge\Application\msedge.exe', name: 'Edge'),
        (relative: r'Google\Chrome\Application\chrome.exe', name: 'Chrome'),
      ]) {
        for (final root in roots) {
          candidates.add((
            executable: '$root\\${browser.relative}',
            name: browser.name,
          ));
        }
      }
    } else if (Platform.isMacOS) {
      for (final root in [
        '/Applications',
        if (Platform.environment['HOME'] case final String home)
          '$home/Applications',
      ]) {
        candidates.addAll([
          (
            executable:
                '$root/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
            name: 'Edge',
          ),
          (
            executable: '$root/Google Chrome.app/Contents/MacOS/Google Chrome',
            name: 'Chrome',
          ),
        ]);
      }
    } else if (Platform.isLinux) {
      for (final name in [
        'microsoft-edge',
        'google-chrome',
        'google-chrome-stable',
      ]) {
        for (final root in (Platform.environment['PATH'] ?? '').split(':')) {
          if (!root.startsWith('/')) continue;
          candidates.add((
            executable: '$root/$name',
            name: name == 'microsoft-edge' ? 'Edge' : 'Chrome',
          ));
        }
      }
    }
    for (final candidate in candidates) {
      if (File(candidate.executable).existsSync()) return candidate;
    }
    return null;
  }
}

class _LoginSession {
  _LoginSession(this.id, this.expiresAt, this.browser);

  final String id;
  final DateTime expiresAt;
  final String browser;
  Directory? directory;
  Process? process;
  _CdpConnection? connection;
  String? pageSessionId;
  String? userAgent;
  Timer? timer;
  bool exited = false;
  bool closing = false;
  bool cleaned = false;
}

class _LoginNotReady implements Exception {
  const _LoginNotReady(this.message);
  final String message;
}

/// 每个实例只连接本次浏览器的一个回环 WebSocket，错误不携带协议原文。
class _CdpConnection {
  _CdpConnection(this._socket, this._client) {
    _subscription = _socket.listen(
      _onMessage,
      onError: (Object _) => _disconnect(),
      onDone: _disconnect,
      cancelOnError: true,
    );
  }

  final WebSocket _socket;
  final HttpClient _client;
  late final StreamSubscription<dynamic> _subscription;
  final _requests = <int, Completer<Map<String, dynamic>>>{};
  int _nextId = 0;
  bool _closed = false;

  static Future<_CdpConnection> connect(Uri address) async {
    if (address.scheme != 'ws' || address.host != '127.0.0.1') {
      throw const FormatException('授权浏览器连接地址无效');
    }
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 5);
    client.findProxy = (_) => 'DIRECT';
    var abandoned = false;
    try {
      final socket =
          await WebSocket.connect(address.toString(), customClient: client)
              .then((socket) {
                // Future.timeout 不会取消握手；超时后才完成的连接也必须关闭。
                if (abandoned) {
                  unawaited(
                    socket.close().then<void>((_) {}, onError: (Object _) {}),
                  );
                }
                return socket;
              })
              .timeout(const Duration(seconds: 5));
      return _CdpConnection(socket, client);
    } catch (_) {
      abandoned = true;
      client.close(force: true);
      throw const FormatException('无法连接本次授权浏览器');
    }
  }

  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> parameters, {
    String? sessionId,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (_closed) throw const FormatException('授权浏览器连接已关闭');
    final id = ++_nextId;
    final completer = Completer<Map<String, dynamic>>();
    _requests[id] = completer;
    try {
      try {
        _socket.add(
          jsonEncode({
            'id': id,
            'method': method,
            'params': parameters,
            if (sessionId != null) 'sessionId': sessionId,
          }),
        );
      } catch (_) {
        completer.completeError(const FormatException('无法读取授权浏览器信息'));
      }
      return await completer.future.timeout(timeout);
    } finally {
      _requests.remove(id);
    }
  }

  void _onMessage(dynamic message) {
    try {
      if (message is! String || message.length > 1024 * 1024) {
        _disconnect();
        return;
      }
      final value = jsonDecode(message);
      if (value is! Map<String, dynamic>) return;
      final completer = _requests.remove(value['id']);
      if (completer == null) return;
      if (value['error'] != null || value['result'] is! Map<String, dynamic>) {
        completer.completeError(const FormatException('读取授权浏览器信息失败'));
      } else {
        completer.complete(value['result'] as Map<String, dynamic>);
      }
    } catch (_) {
      _disconnect();
    }
  }

  void _disconnect() {
    if (_closed) return;
    _closed = true;
    for (final request in _requests.values) {
      request.completeError(const FormatException('授权浏览器连接已断开'));
    }
    _requests.clear();
    _client.close(force: true);
  }

  Future<void> close() async {
    _disconnect();
    try {
      await _subscription.cancel();
    } catch (_) {
      // 即使监听器取消失败，也继续关闭连接和本次启动的进程。
    }
    try {
      await _socket.close().timeout(const Duration(seconds: 1));
    } catch (_) {
      // 客户端已经强制关闭；不向上层泄露 WebSocket 地址。
    }
  }
}
