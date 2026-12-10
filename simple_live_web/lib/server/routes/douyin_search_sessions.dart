import 'dart:io';

import 'package:simple_live_core/simple_live_core.dart';

/// Web 的一轮搜索独占 Core 实例，避免相同关键词/模式的浏览器互相重置游标。
class DouyinSearchSessions {
  DouyinSearchSessions(this.sites);

  final Map<String, LiveSite> sites;
  static const _ttl = Duration(minutes: 15);
  static const _capacity = 128;
  final _sessions = <String, _SearchSession>{};

  Future<Object> run({
    required String session,
    required String keyword,
    required String mode,
    required int page,
    required Future<Object> Function(DouyinSite) search,
  }) {
    final now = DateTime.now();
    // 按请求清理，不启动定时器；进行中的请求始终保留，防止创建第二个实例。
    _sessions.removeWhere(
      (_, entry) =>
          entry.pending == null && now.difference(entry.lastUsed) >= _ttl,
    );
    var entry = _sessions[session];
    if (entry == null) {
      if (page != 1) {
        throw const HttpException('搜索会话已失效，请刷新后从第一页重新搜索');
      }
      if (_sessions.length >= _capacity) {
        String? oldest;
        for (final key in _sessions.keys) {
          if (_sessions[key]!.pending == null) {
            oldest = key;
            break;
          }
        }
        if (oldest == null) {
          throw const HttpException('搜索请求过多，请稍后刷新重试');
        }
        _sessions.remove(oldest);
      }
      final isolatedSite = DouyinSite()
        ..searchCookieProvider = (() async {
          // AccountService 会替换 sites 中的实例；每次动态取当前提供器，
          // 由 Core 对实际 Cookie 的变化执行账号切换检测和分页失效处理。
          final current = sites['douyin'];
          final provider = current is DouyinSite
              ? current.searchCookieProvider
              : null;
          if (provider == null) {
            throw CoreError('读取抖音授权失败，请到“账号管理”的“抖音直播”重新登录');
          }
          final cookie = await provider();
          if (cookie.trim().isEmpty) {
            throw CoreError('请到账号管理的“抖音直播”完成登录，并启用搜索授权');
          }
          return cookie;
        })
        ..searchRequestCookieProvider = ((path) async {
          final current = sites['douyin'];
          if (current is! DouyinSite) {
            throw CoreError('读取抖音授权失败，请到“账号管理”的“抖音直播”重新登录');
          }
          final provider = current.searchRequestCookieProvider;
          if (provider != null) return provider(path);
          final cookie = await current.searchCookieProvider?.call();
          if (cookie == null || cookie.trim().isEmpty) {
            throw CoreError('请到账号管理的“抖音直播”完成登录，并启用搜索授权');
          }
          return cookie;
        });
      entry = _SearchSession(keyword, mode, isolatedSite, now);
      _sessions[session] = entry;
    } else if (entry.keyword != keyword || entry.mode != mode) {
      throw const FormatException('搜索 session 不能复用于其他关键词或模式，请生成新 session');
    }
    final current = sites['douyin'];
    entry.site.searchBrowserProvider = current is DouyinSite
        ? current.searchBrowserProvider
        : null;
    _sessions.remove(session);
    _sessions[session] = entry;
    entry.lastUsed = now;
    final pending = entry.pending;
    if (pending != null) {
      if (entry.pendingPage == page) return pending;
      throw const HttpException('上一页搜索仍在进行，请等待完成后重试');
    }
    return _start(entry, page, search);
  }

  Future<Object> _start(
    _SearchSession entry,
    int page,
    Future<Object> Function(DouyinSite) search,
  ) {
    entry.pendingPage = page;
    // 即使首个 HTTP 请求被浏览器 abort，也继续共用该 Future，避免 StrictMode
    // 对同 session/page=1 的重发再次重置 Core 会话。只合并进行中请求，不缓存错误。
    return entry.pending = Future<Object>.sync(() => search(entry.site))
        .whenComplete(() {
          entry.pending = null;
          entry.pendingPage = null;
          entry.lastUsed = DateTime.now();
        });
  }
}

class _SearchSession {
  _SearchSession(this.keyword, this.mode, this.site, this.lastUsed);

  final String keyword;
  final String mode;
  final DouyinSite site;
  DateTime lastUsed;
  int? pendingPage;
  Future<Object>? pending;
}
