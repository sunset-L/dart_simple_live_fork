import 'dart:collection';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:simple_live_core/simple_live_core.dart';

class DouyinWebSearchResult {
  final List<dynamic> items;
  final String? selectedRoomId;
  const DouyinWebSearchResult(this.items, {this.selectedRoomId});
}

/// 让官方网页自行完成登录、验证和请求签名，仅读取其真实搜索结果。
class DouyinWebSearchPage extends StatefulWidget {
  final String keyword;
  final bool anchors;
  final DouyinSite site;
  const DouyinWebSearchPage({
    super.key,
    required this.keyword,
    required this.anchors,
    required this.site,
  });

  @override
  State<DouyinWebSearchPage> createState() => _DouyinWebSearchPageState();
}

class _DouyinWebSearchPageState extends State<DouyinWebSearchPage> {
  InAppWebViewController? _controller;
  final Map<int, List<dynamic>> _pages = {};
  bool _closing = false;
  String _status = '等待网页搜索结果；如提示登录或验证，请在网页中完成。';

  List<dynamic> get _items {
    final seen = <String>{};
    final pages = _pages.keys.toList()..sort();
    return [
      for (final offset in pages)
        for (final item in _pages[offset]!)
          if (seen.add(item is LiveAnchorItem
              ? item.roomId
              : (item as LiveRoomItem).roomId))
            item,
    ];
  }

  String get _script => '''
(() => {
  if (window.top !== window.self || window.__simpleLiveSearchCapture) return;
  window.__simpleLiveSearchCapture = true;
  const keyword = ${jsonEncode(widget.keyword)};
  const channel = ${jsonEncode(widget.anchors ? 'aweme_user_web' : 'aweme_live')};
  function capture(url, text) {
    try {
      const request = new URL(url, location.href);
      if (request.hostname !== 'www.douyin.com') return;
      if (!['/aweme/v1/web/discover/search/', '/aweme/v1/web/live/search/',
            '/aweme/v1/web/general/search/single/'].includes(request.pathname)) return;
      if (request.searchParams.get('keyword') !== keyword ||
          request.searchParams.get('search_channel') !== channel) return;
      if (typeof text !== 'string' || text.length > 8000000) return;
      if (!window.flutter_inappwebview) return;
      window.flutter_inappwebview.callHandler('simpleLiveDouyinSearch', {
        keyword, channel, offset: Number(request.searchParams.get('offset') || 0), data: text
      });
    } catch (_) {}
  }
  const originalFetch = window.fetch;
  window.fetch = function(...args) {
    return originalFetch.apply(this, args).then(response => {
      response.clone().text().then(text => capture(response.url, text)).catch(() => {});
      return response;
    });
  };
  const originalOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function(...args) {
    this.__simpleLiveSearchUrl = String(args[1]);
    return originalOpen.apply(this, args);
  };
  const originalSend = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.send = function(...args) {
    this.addEventListener('load', () => {
      try {
        const text = this.responseType === 'json'
          ? JSON.stringify(this.response) : this.responseText;
        capture(this.responseURL || this.__simpleLiveSearchUrl, text);
      } catch (_) {}
    }, {once: true});
    return originalSend.apply(this, args);
  };
})();
''';

  Future<void> _onResults(List<dynamic> arguments) async {
    if (!mounted ||
        _closing ||
        arguments.length != 1 ||
        arguments.first is! Map) {
      return;
    }
    final current = await _controller?.getUrl();
    if (!mounted || current?.host != 'www.douyin.com') return;
    final message = Map<String, dynamic>.from(arguments.first as Map);
    if (message['keyword'] != widget.keyword ||
        message['channel'] !=
            (widget.anchors ? 'aweme_user_web' : 'aweme_live')) {
      return;
    }
    final offset = int.tryParse('${message['offset']}');
    if (offset == null || offset < 0) return;
    try {
      final List<dynamic> items = widget.anchors
          ? widget.site.parseSearchAnchorsResponse(message['data']).items
          : widget.site.parseSearchRoomsResponse(message['data']).items;
      if (!mounted || _closing) return;
      setState(() {
        if (offset == 0) _pages.clear();
        _pages[offset] = items;
        _status = _items.isEmpty
            ? '网页未返回可打开的直播间，可继续搜索或点击网页中的主播查看。'
            : '已读取 ${_items.length} 条结果，可继续下滑加载，再点击右上角导入列表。';
      });
    } on CoreError catch (error) {
      if (mounted) setState(() => _status = error.message);
    } catch (_) {
      if (mounted) setState(() => _status = '暂未读取到列表，可直接点击网页中的直播间进入播放。');
    }
  }

  void _finish({String? roomId}) {
    if (_closing) return;
    _closing = true;
    Navigator.of(context)
        .pop(DouyinWebSearchResult(_items, selectedRoomId: roomId));
  }

  @override
  Widget build(BuildContext context) {
    final uri = Uri.https('www.douyin.com', '/search/${widget.keyword}', {
      'type': widget.anchors ? 'user' : 'live',
    });
    return Scaffold(
      appBar: AppBar(
        title: const Text('抖音网页搜索/授权'),
        actions: [
          IconButton(
            tooltip: '刷新网页',
            onPressed: () => _controller?.reload(),
            icon: const Icon(Icons.refresh),
          ),
          TextButton(
            onPressed: _finish,
            child: Text(_items.isEmpty ? '完成并重试' : '使用结果（${_items.length}）'),
          ),
        ],
      ),
      body: Column(children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: const Text(
              '请在抖音官方网页完成登录或验证。登录仅用于搜索，不改变取流与弹幕的 ttwid。也可直接点击网页中的直播间进入播放。',
              style: TextStyle(fontSize: 12)),
        ),
        Expanded(
          child: InAppWebView(
            initialUrlRequest: URLRequest(url: WebUri(uri.toString())),
            initialUserScripts: UnmodifiableListView([
              UserScript(
                  source: _script,
                  injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START),
            ]),
            initialSettings: InAppWebViewSettings(
              userAgent: DouyinSite.kDefaultUserAgent,
              javaScriptEnabled: true,
              domStorageEnabled: true,
              thirdPartyCookiesEnabled: true,
              sharedCookiesEnabled: true,
              useShouldOverrideUrlLoading: true,
              supportMultipleWindows: true,
            ),
            onWebViewCreated: (controller) {
              _controller = controller;
              controller.addJavaScriptHandler(
                handlerName: 'simpleLiveDouyinSearch',
                callback: _onResults,
              );
            },
            onUpdateVisitedHistory: (controller, url, isReload) {
              if (!mounted || url?.host != 'www.douyin.com') return;
              final parts = url!.pathSegments;
              if (parts.length >= 2 &&
                  parts.first == 'search' &&
                  (parts[1] != widget.keyword ||
                      (url.queryParameters['type'] != null &&
                          url.queryParameters['type'] !=
                              (widget.anchors ? 'user' : 'live')))) {
                setState(() {
                  _pages.clear();
                  _status = '网页搜索条件已改变，请返回 App 修改关键词后重新搜索；仍可直接点击网页直播间播放。';
                });
              }
            },
            onCreateWindow: (controller, action) async {
              final url = action.request.url;
              if (url == null) return false;
              if (url.host != 'douyin.com' &&
                  !url.host.endsWith('.douyin.com')) {
                return false;
              }
              if (url.host == 'live.douyin.com' &&
                  url.pathSegments.isNotEmpty &&
                  RegExp(r'^\d{1,20}$').hasMatch(url.pathSegments.first)) {
                if (mounted) _finish(roomId: url.pathSegments.first);
              } else {
                await controller.loadUrl(urlRequest: URLRequest(url: url));
              }
              return true;
            },
            shouldOverrideUrlLoading: (controller, action) async {
              final url = action.request.url;
              if (action.isForMainFrame &&
                  url?.host == 'live.douyin.com' &&
                  url!.pathSegments.isNotEmpty &&
                  RegExp(r'^\d{1,20}$').hasMatch(url.pathSegments.first)) {
                if (mounted) _finish(roomId: url.pathSegments.first);
                return NavigationActionPolicy.CANCEL;
              }
              return NavigationActionPolicy.ALLOW;
            },
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
              padding: const EdgeInsets.all(10),
              child: Text(_status, style: const TextStyle(fontSize: 12))),
        ),
      ]),
    );
  }

  @override
  void dispose() {
    _closing = true;
    _controller = null;
    super.dispose();
  }
}
