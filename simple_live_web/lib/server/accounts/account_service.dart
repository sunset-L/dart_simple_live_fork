import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';

import '../library/library_service.dart';
import '../storage/data_directory.dart';
import '../sync/douyin_account_sync_store.dart';
import 'browser_login.dart';
import 'douyin_authorization.dart';

const accountSites = ['bilibili', 'douyu', 'douyin', 'kuaishou'];

Map<String, dynamic> normalizeAccounts(Object? value) {
  if (value is! Map<String, dynamic>) {
    throw const FormatException('账号数据格式无效');
  }
  final result = <String, dynamic>{};
  for (final entry in value.entries) {
    if (!accountSites.contains(entry.key)) {
      throw const FormatException('账号字段无效');
    }
    if (entry.key == 'douyin') {
      result[entry.key] = normalizeDouyinAccount(entry.value);
      continue;
    }
    if (entry.key == 'kuaishou') {
      final raw = entry.value;
      if (raw == '') {
        result[entry.key] = const KuaishouAuthorization().toJson();
        continue;
      }
      if (raw is! Map ||
          raw['cookie'] is! String ||
          raw['kww'] is! String ||
          raw['cookieExpiresAt'] is! int) {
        throw const FormatException('快手账号数据格式无效');
      }
      final account = KuaishouAuthorization.fromJson(raw);
      if (!account.hasValidFormat) {
        throw const FormatException('快手账号数据格式无效');
      }
      result[entry.key] = account.toJson();
      continue;
    }
    if (entry.value is! String || (entry.value as String).length > 50000) {
      throw const FormatException('账号字段无效或过长');
    }
    var text = (entry.value as String).trim();
    if (text.isNotEmpty && entry.key == 'bilibili') {
      text = normalizeCookie(text);
      if (text.isEmpty) throw const FormatException('Cookie 格式无效');
    } else if (text.isNotEmpty) {
      final match = RegExp(r'(?:^|[;\s])dy_auth=([^;\s]+)').firstMatch(text);
      if (match != null) {
        text = match[1]!;
      } else if (text.contains(';') || text.contains('dy_auth=')) {
        throw const FormatException('未识别到 dy_auth');
      }
      text = text.replaceAll(RegExp(r'''^["']|["';]+$'''), '').trim();
      if (text.isEmpty || RegExp(r'[\x00-\x20\x7f;,]').hasMatch(text)) {
        throw const FormatException('dy_auth 格式无效');
      }
    }
    if (RegExp(r'[\r\n\x00]').hasMatch(text)) {
      throw const FormatException('账号数据含有无效字符');
    }
    result[entry.key] = text;
  }
  return result;
}

class AccountService {
  AccountService(this.sites, this.onChanged);
  final Map<String, LiveSite> sites;
  final void Function() onChanged;
  final _directory = localDataDirectory();
  final _random = Random.secure();
  final _network = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 20),
      followRedirects: false,
      validateStatus: (status) =>
          status != null && status >= 200 && status < 300,
    ),
  );
  Future<void> _queue = Future.value();
  String? _revision;
  Map<String, dynamic> _data = normalizeAccounts({
    for (final site in accountSites) site: '',
  });
  final _browserLogins = {
    for (final site in BrowserLoginSite.values) site: BrowserLogin(site),
  };
  final _browserSessions = <BrowserLoginSite, ({String id, String revision})>{};
  final _states = <String, Map<String, dynamic>>{};
  final _qr = <String, ({String key, String revision, DateTime expires})>{};
  final _polling = <String>{};

  bool get hasPendingLogin =>
      _browserLogins.values.any((login) => login.pending) ||
      _polling.isNotEmpty ||
      _qr.values.any((session) => session.expires.isAfter(DateTime.now()));

  File get _file => File('${_directory.path}/accounts.json');
  String _token() => base64UrlEncode(
    List.generate(24, (_) => _random.nextInt(256)),
  ).replaceAll('=', '');

  Future<T> _locked<T>(Future<T> Function() action) {
    final result = _queue.then((_) async {
      await _directory.create(recursive: true);
      final lock = await File(
        '${_directory.path}/accounts.lock',
      ).open(mode: FileMode.append);
      try {
        await lock.lock(FileLock.blockingExclusive);
        return await action();
      } finally {
        await lock.close();
      }
    });
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<Map<String, dynamic>> _read() async {
    if (!await _file.exists()) {
      return {'revision': '', 'data': <String, dynamic>{}};
    }
    if ((await _file.stat()).size > 512 * 1024) {
      throw const FormatException('账号文件过大，已停止写入，请先手动备份');
    }
    try {
      final value = jsonDecode(await _file.readAsString());
      if (value is! Map<String, dynamic> || value['revision'] is! String) {
        throw const FormatException();
      }
      return {
        'revision': value['revision'],
        'data': normalizeAccounts(value['data']),
      };
    } on FormatException {
      throw const FormatException('账号文件损坏，已停止写入，请先手动备份');
    }
  }

  Future<void> refresh() => _locked(() async {
    final value = await _read();
    if (_revision == value['revision']) return;
    _revision = value['revision'] as String;
    _data = normalizeAccounts({
      for (final site in accountSites) site: '',
      ...value['data'] as Map<String, dynamic>,
    });
    _states.clear();
    final bili = BiliBiliSite()
      ..cookie = _data['bilibili'] as String
      ..userId =
          int.tryParse(
            cookieValue(_data['bilibili'] as String, 'DedeUserID'),
          ) ??
          0;
    BiliBiliSite.clearWbiCache();
    sites['bilibili'] = bili;
    sites['douyu'] = DouyuSite()..dyAuth = _data['douyu'] as String;
    sites['douyin'] = DouyinSite()
      ..cookie = _douyin.manualCookie
      ..streamCookieProvider = (() async => _douyin.cookieFor('stream'))
      ..searchCookieProvider = (() async => _douyin.cookieFor('search'))
      ..searchBrowserProvider = _douyin.hasSearchBrowser
          ? (() async => _douyin.browserForSearch())
          : null
      ..searchRequestCookieProvider = ((path) async =>
          _douyin.searchCookieForPath(path))
      ..danmakuCookieProvider = (() async => _douyin.cookieFor('danmaku'));
    final kuaishou = _kuaishou;
    sites['kuaishou'] = KuaishouSite()..authorizationProvider = () => kuaishou;
    onChanged();
  });

  DouyinAuthorization get _douyin =>
      DouyinAuthorization(_data['douyin'] as Map<String, dynamic>);
  KuaishouAuthorization get _kuaishou =>
      KuaishouAuthorization.fromJson(_data['kuaishou']);

  Map<String, dynamic> _summary() {
    final douyin = _douyin;
    final kuaishou = _kuaishou;
    final kuaishouIssue = kuaishouAuthorizationIssue;
    final browserLoginSupported =
        _browserLogins[BrowserLoginSite.douyin]!.supported;
    return {
      'revision': _revision ?? '',
      'douyin': douyin.summary(browserLoginSupported: browserLoginSupported),
      'kuaishou': {
        'hasAuthorization': kuaishouIssue == null,
        'issue': kuaishouIssue,
        'cookieExpiresAt': kuaishou.cookieExpiresAt,
        'browserLoginSupported': browserLoginSupported,
      },
      'items': [
        for (final site in [...accountSites, 'huya'])
          {
            'site': site,
            'configured': switch (site) {
              'douyin' => douyin.hasData,
              'kuaishou' => kuaishou.hasData,
              _ => (_data[site] as String? ?? '').isNotEmpty,
            },
            'state': switch (site) {
              'huya' => 'default',
              'douyin' =>
                douyin.hasAuthorization
                    ? 'valid'
                    : douyin.hasData
                    ? 'saved'
                    : 'default',
              'kuaishou' =>
                kuaishouIssue == null
                    ? 'saved'
                    : kuaishou.hasData
                    ? 'invalid'
                    : 'default',
              _ => (_data[site] as String).isEmpty ? 'empty' : 'saved',
            },
            if (site == 'douyin')
              'message': douyin.hasAuthorization
                  ? '已保存登录 Cookie · 请按需启用授权用途'
                  : douyin.hasData
                  ? '已保存 Cookie · 缺少有效登录凭证'
                  : '游客模式',
            if (site == 'kuaishou')
              'message': kuaishouIssue == null
                  ? '已保存搜索和弹幕授权'
                  : kuaishou.hasData
                  ? kuaishouIssue
                  : '搜索和弹幕需登录',
            ...?_states[site],
          },
      ],
    };
  }

  String? get kuaishouAuthorizationIssue =>
      _kuaishou.issue?.replaceAll('账号设置', '账号管理');

  void _checkKuaishouBackupAccount(Object? value) {
    final account = KuaishouAuthorization.fromJson(value);
    if (!account.hasData) return;
    final issue = account.issue;
    if (issue != null) throw FormatException(issue.replaceAll('账号设置', '账号管理'));
  }

  void requireDouyinSearchAuthorization() {
    if (!_douyin.enabled('search')) {
      throw const HttpException('请到账号管理的“抖音直播”完成登录，并启用搜索授权');
    }
    final issue = _douyin.issue('search');
    if (issue != null) throw HttpException('搜索授权不可用：$issue。请更新抖音 Cookie');
  }

  Future<Map<String, dynamic>> summary() async {
    await refresh();
    return _summary();
  }

  Future<bool> markDouyuInvalid(String credential) async {
    await refresh();
    // 旧取流结果不能覆盖用户刚替换的授权；未登录时保留账号页的未登录状态。
    if (_data['douyu'] != credential) return false;
    if (credential.isNotEmpty) {
      _states['douyu'] = {'state': 'invalid', 'message': '授权已失效，请重新登录'};
    }
    return true;
  }

  void _expect(Object? revision) {
    if (revision != _revision) throw LibraryConflict();
  }

  Future<void> _save(
    Object? revision,
    Map<String, dynamic> patch, {
    bool Function()? allowed,
  }) async {
    await _locked(() async {
      if (allowed != null && !allowed()) {
        throw const HttpException('二维码已取消或过期，请重新扫码');
      }
      final current = await _read();
      if (revision != current['revision']) throw LibraryConflict();
      final next = {
        'revision': _token(),
        'data': {
          ...current['data'] as Map<String, dynamic>,
          ...normalizeAccounts(patch),
        },
      };
      final encoded = jsonEncode(next);
      if (utf8.encode(encoded).length > 512 * 1024) {
        throw const FormatException('账号数据不能超过 512 KB');
      }
      final temporary = File('${_file.path}.tmp');
      try {
        await temporary.writeAsString(encoded, flush: true);
        await temporary.rename(_file.path);
      } finally {
        if (await temporary.exists()) await temporary.delete();
      }
    });
    await refresh();
  }

  Future<Map<String, dynamic>> export(
    Object? revision,
    Object? selected,
  ) async {
    await refresh();
    _expect(revision);
    if (selected is! List ||
        selected.any((site) => !accountSites.contains(site))) {
      throw const FormatException('请选择有效的账号类型');
    }
    if (selected.contains('kuaishou')) {
      _checkKuaishouBackupAccount(_data['kuaishou']);
    }
    return {for (final site in selected) site as String: _data[site]!};
  }

  Future<void> _verify(String site) async {
    final revision = _revision;
    if (site == 'douyin' || site == 'kuaishou') return;
    final credential = _data[site] as String;
    if (credential.isEmpty) return;
    var state = <String, dynamic>{
      'state': 'unknown',
      'message': '已保存，暂时无法校验，请稍后重试',
    };
    try {
      if (site == 'bilibili') {
        final response = await _network.get<dynamic>(
          'https://api.bilibili.com/x/member/web/account',
          options: Options(headers: {'Cookie': credential}),
        );
        final value = response.data;
        if (value is Map && value['code'] == 0 && value['data'] is Map) {
          state = {
            'state': 'valid',
            'name': value['data']['uname']?.toString() ?? '已登录',
          };
        } else if (value is Map && value['code'] == -101) {
          state = {'state': 'invalid', 'message': '登录已失效，请重新登录'};
        }
      } else if (!const bool.fromEnvironment('SIMPLE_LIVE_NO_NATIVE')) {
        final douyu = DouyuSite()..dyAuth = credential;
        final rooms = await douyu.getRecommendRooms(page: 1);
        if (rooms.items.isNotEmpty) {
          final detail = await douyu.getRoomDetail(
            roomId: rooms.items.first.roomId,
          );
          if (detail.status) {
            final valid = await douyu.verifyAuth(
              detail.roomId,
              args: detail.data.toString(),
            );
            if (valid != null) {
              state = {
                'state': valid ? 'valid' : 'invalid',
                'message': valid ? '已授权' : '授权已失效，请重新登录',
              };
            }
          }
        }
      }
    } catch (_) {
      // Network errors do not prove that saved authorization has expired.
    }
    await refresh();
    if (_revision == revision) _states[site] = state;
  }

  Future<Object> handle(Map<String, dynamic> body) async {
    await refresh();
    final action = body['action'];
    if (action is String) {
      for (final site in BrowserLoginSite.values) {
        final prefix = '${site.name}-login-';
        if (action.startsWith(prefix)) {
          return _handleBrowserLogin(
            site,
            action.substring(prefix.length),
            body,
          );
        }
      }
      if (action.startsWith('douyin-')) return _handleDouyin(action, body);
      if (action == 'kuaishou-cookie') return _saveKuaishouCookie(body);
    }
    if (action == 'export') {
      return {'data': await export(body['revision'], body['sites'])};
    }
    if (action == 'validate' || action == 'restore') {
      final patch = normalizeAccounts(body['data']);
      _checkKuaishouBackupAccount(patch['kuaishou']);
      if (action == 'validate') return {'status': true};
      await _save(body['revision'], patch);
      return _summary();
    }
    if (['save', 'clear', 'check'].contains(action)) {
      final site = body['site'];
      if (!accountSites.contains(site)) {
        throw const FormatException('该平台无需管理账号');
      }
      if (action == 'check') {
        _expect(body['revision']);
      } else {
        final patch = normalizeAccounts({
          site as String: action == 'clear' ? '' : body['credential'],
        });
        if (site == 'douyin' && action == 'save') {
          patch['douyin'] = {
            ..._douyin.account,
            'cookie': (patch['douyin'] as Map)['cookie'],
          };
        }
        await _save(body['revision'], patch);
        if (action == 'clear') {
          for (final browserSite in BrowserLoginSite.values) {
            if (browserSite.name == site) {
              await _browserLogins[browserSite]!.cancel(null);
              _browserSessions.remove(browserSite);
            }
          }
        }
      }
      if (action != 'clear') await _verify(site as String);
      return _summary();
    }
    if (action == 'qr-cancel') {
      _qr.remove(body['sessionId']);
      return {'status': true};
    }
    if (action == 'qr-generate') {
      _expect(body['revision']);
      final revision = _revision!;
      _qr.removeWhere((_, value) => value.expires.isBefore(DateTime.now()));
      if (_qr.length >= 32) throw const HttpException('登录请求过多，请稍后重试');
      final response = await _network.get<dynamic>(
        'https://passport.bilibili.com/x/passport-login/web/qrcode/generate',
      );
      final value = response.data;
      final data = value is Map ? value['data'] : null;
      final uri = Uri.tryParse(data is Map ? '${data['url']}' : '');
      if (value is! Map ||
          value['code'] != 0 ||
          data is! Map ||
          data['qrcode_key'] is! String ||
          uri?.scheme != 'https' ||
          uri?.host != 'passport.bilibili.com') {
        throw const HttpException('二维码获取失败，请稍后重试');
      }
      final id = _token();
      final expires = DateTime.now().add(const Duration(minutes: 3));
      _qr[id] = (
        key: data['qrcode_key'] as String,
        revision: revision,
        expires: expires,
      );
      return {
        'sessionId': id,
        'url': uri.toString(),
        'expiresAt': expires.millisecondsSinceEpoch,
      };
    }
    if (action == 'qr-poll') {
      final id = body['sessionId'];
      final session = _qr[id];
      if (session == null || session.expires.isBefore(DateTime.now())) {
        _qr.remove(id);
        return {'state': 'expired'};
      }
      if (!_polling.add(id as String)) return {'state': 'waiting'};
      try {
        final response = await _network.get<dynamic>(
          'https://passport.bilibili.com/x/passport-login/web/qrcode/poll',
          queryParameters: {'qrcode_key': session.key},
        );
        final value = response.data;
        if (value is! Map || value['code'] != 0 || value['data'] is! Map) {
          throw const HttpException('二维码登录状态获取失败，请重试');
        }
        final code = value['data']['code'];
        if (code == 0) {
          final cookie = normalizeCookie(
            (response.headers['set-cookie'] ?? [])
                .map((value) => value.split(';').first)
                .join(';'),
          );
          if (!hasCookieValue(cookie, 'SESSDATA')) {
            throw const HttpException('登录未返回有效凭据，请重新扫码');
          }
          if (!_qr.containsKey(id)) return {'state': 'expired'};
          await _save(
            session.revision,
            {'bilibili': cookie},
            allowed: () =>
                _qr.containsKey(id) && session.expires.isAfter(DateTime.now()),
          );
          _qr.remove(id);
          return {'state': 'success', 'accounts': _summary()};
        }
        if (code == 86038) {
          _qr.remove(id);
          return {'state': 'expired'};
        }
        return {'state': code == 86090 ? 'scanned' : 'waiting'};
      } finally {
        _polling.remove(id);
      }
    }
    throw const FormatException('未知账号操作');
  }

  Future<Object> _handleBrowserLogin(
    BrowserLoginSite site,
    String action,
    Map<String, dynamic> body,
  ) async {
    final browser = _browserLogins[site]!;
    final sessionId = body['sessionId'];
    if (action == 'cancel') {
      if (sessionId is! String) throw const FormatException('登录会话无效');
      await browser.cancel(sessionId);
      if (_browserSessions[site]?.id == sessionId) {
        _browserSessions.remove(site);
      }
      return {'status': true};
    }
    final revision = body['revision'];
    _expect(revision);
    if (action == 'start') {
      final session = await browser.start();
      final id = session['sessionId'] as String;
      if (_browserSessions[site]?.id != id) {
        _browserSessions[site] = (id: id, revision: revision as String);
      }
      return session;
    }
    if (action == 'finish') {
      if (sessionId is! String) throw const FormatException('登录会话无效');
      final session = _browserSessions[site];
      if (session == null ||
          session.id != sessionId ||
          session.revision != revision) {
        throw LibraryConflict();
      }
      final account = await browser.finish(sessionId);
      if (_browserSessions[site]?.id == sessionId) {
        _browserSessions.remove(site);
      }
      if (site == BrowserLoginSite.douyin) {
        await _saveDouyinCookie(revision, account);
      } else {
        await _save(revision, {'kuaishou': account});
      }
      return _summary();
    }
    throw const FormatException('未知网页登录操作');
  }

  Future<Object> _saveKuaishouCookie(Map<String, dynamic> body) async {
    final revision = body['revision'];
    _expect(revision);
    final input = body['credential'];
    final kww = body['kww'] ?? '';
    if (input is! String ||
        input.length > 16384 ||
        kww is! String ||
        kww.length > 4096) {
      throw const FormatException('快手 Cookie 或弹幕凭证格式无效');
    }
    final account = KuaishouAuthorization(
      cookie: input.trim().replaceFirst(
        RegExp(r'^cookie\s*:\s*', caseSensitive: false),
        '',
      ),
      kww: kww.trim().replaceFirst(
        RegExp(r'^kww:\s*', caseSensitive: false),
        '',
      ),
    );
    final issue = account.issue;
    if (issue != null) throw FormatException(issue);
    await _save(revision, {'kuaishou': account.toJson()});
    return _summary();
  }

  Future<Object> _handleDouyin(String action, Map<String, dynamic> body) async {
    _expect(body['revision']);
    if (action == 'douyin-cookie') {
      final input = body['credential'];
      if (input is! String ||
          input.trim().isEmpty ||
          input.length > 50000 ||
          RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]').hasMatch(input)) {
        throw const FormatException('请输入有效的抖音 Cookie（最多 50000 字）');
      }
      var text = input.trim().replaceFirst(
        RegExp(r'^cookie\s*:\s*', caseSensitive: false),
        '',
      );
      if (!text.contains('=') && !text.contains(';')) text = 'ttwid=$text';
      // 与手机端共用规范化：处理复制时的换行、引号及重复字段。
      text = normalizeCookie(text);
      final cookies = <Map<String, dynamic>>[];
      for (final part in text.split(';')) {
        if (part.trim().isEmpty) continue;
        final separator = part.indexOf('=');
        if (separator <= 0) throw const FormatException('Cookie 字段格式不正确');
        final name = part.substring(0, separator).trim();
        final value = part.substring(separator + 1).trim();
        if (!RegExp(r"^[!#$%&'*+.^_`|~0-9a-zA-Z-]+$").hasMatch(name)) {
          throw const FormatException('Cookie 字段名格式不正确，请粘贴完整的 Cookie 请求头内容');
        }
        // 浏览器 Cookie 可能包含 JSON 等带逗号、空格的值，与账号同步校验一致。
        if (RegExp(r'[\x00-\x1f\x7f;]').hasMatch(value)) {
          throw const FormatException('Cookie 字段值不能包含控制字符或分号');
        }
        cookies.add({
          'name': name,
          'value': value,
          'domain': '.douyin.com',
          'path': '/',
          'isSecure': true,
          'isHttpOnly': false,
          'expiresDate': -1,
        });
      }
      if (cookies.isEmpty) throw const FormatException('未找到有效 Cookie 字段');
      final ttwid = cookies
          .where((cookie) => cookie['name'] == 'ttwid')
          .firstOrNull;
      await _saveDouyinCookie(body['revision'], {
        'version': 1,
        'cookie': ttwid == null || (ttwid['value'] as String).isEmpty
            ? ''
            : "ttwid=${ttwid['value']}",
        'authorization': {
          'version': 1,
          'updatedAt': DateTime.now().millisecondsSinceEpoch,
          'browser': 'manual',
          'cookies': {for (final url in DouyinAuthorization.urls) url: cookies},
        },
      });
    } else if (action == 'douyin-authorize') {
      final use = body['use'];
      final enabled = body['enabled'];
      if (use is! String ||
          !DouyinAuthorization.uses.contains(use) ||
          enabled is! bool) {
        throw const FormatException('抖音授权用途或开关无效');
      }
      final issue = _douyin.issue(use);
      if (enabled && issue != null) {
        throw FormatException('无法开启${DouyinAuthorization.label(use)}：$issue');
      }
      await _save(body['revision'], {
        'douyin': {..._douyin.account, DouyinAuthorization.key(use): enabled},
      });
    } else {
      throw const FormatException('未知抖音账号操作');
    }
    return _summary();
  }

  Future<void> _saveDouyinCookie(
    Object? revision,
    Map<String, dynamic> account,
  ) async {
    // 更新 Cookie 不自动开启授权；已开启的用途仅在新凭据仍有效时保留。
    await _save(revision, {
      'douyin': {
        ...account,
        for (final use in DouyinAuthorization.uses)
          DouyinAuthorization.key(use): _douyin.enabled(use),
      },
    });
  }
}
