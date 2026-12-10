import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';

import '../network.dart';
import 'douyin_search_sessions.dart';

Future<Object> readCatalogApi(
  Uri uri,
  Map<String, LiveSite> sites, {
  required DouyinSearchSessions douyinSearchSessions,
}) async {
  final q = uri.queryParameters;
  final site = sites[q['site']];
  if (site == null) throw const FormatException('未知直播平台');
  if (const bool.fromEnvironment('SIMPLE_LIVE_NO_NATIVE') &&
      q['site'] == 'douyin' &&
      uri.path == '/api/rooms') {
    throw const HttpException('抖音直播列表需要 QuickJS 原生运行库');
  }
  if (uri.path == '/api/search') {
    return _readSearch(uri, site, douyinSearchSessions);
  }
  final page = int.tryParse(q['page'] ?? '1') ?? 1;
  if (page < 1 || page > 1000) throw const FormatException('页码超出范围');
  if (uri.path == '/api/categories') {
    return (await site.getCategores())
        .map(
          (group) => {
            'id': group.id,
            'name': group.name,
            'children': group.children
                .map(
                  (sub) => {
                    'id': sub.id,
                    'name': sub.name,
                    'parentId': sub.parentId,
                    'pic': sub.pic,
                  },
                )
                .toList(),
          },
        )
        .toList();
  }
  final List<LiveRoomItem> rooms;
  final bool hasMore;
  if (uri.path == '/api/rooms') {
    final category = q['category'];
    final result = site.id == 'douyu'
        ? await _readDouyuRooms(category, page)
        : category == null
        ? await site.getRecommendRooms(page: page)
        : await site.getCategoryRooms(
            LiveSubCategory(
              id: category,
              parentId: q['parent'] ?? '',
              name: '',
            ),
            page: page,
          );
    rooms = result.items;
    hasMore = result.hasMore;
  } else {
    throw const FormatException('接口不存在');
  }
  return {
    'hasMore': hasMore,
    'items': rooms
        .map(
          (room) => {
            'roomId': room.roomId,
            'siteId': site.id,
            'title': room.title,
            'cover': room.cover,
            'userName': room.userName,
            'online': room.online,
            'isRecord': room.isRecord,
          },
        )
        .toList(),
  };
}

Future<Object> _readSearch(
  Uri uri,
  LiveSite site,
  DouyinSearchSessions douyinSearchSessions,
) async {
  final q = uri.queryParameters;
  for (final name in ['mode', 'session', 'page']) {
    if ((uri.queryParametersAll[name]?.length ?? 0) > 1) {
      throw const FormatException('搜索参数不能重复');
    }
  }
  final mode = q['mode'] ?? 'room';
  if (mode != 'room' && mode != 'anchor') {
    throw const FormatException('搜索模式须为 room 或 anchor');
  }
  final session = q['session'];
  if (session != null &&
      !RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        caseSensitive: false,
      ).hasMatch(session)) {
    throw const FormatException('搜索 session 须为有效的 UUID v4');
  }
  final rawPage = q['page'] ?? '1';
  final page = int.tryParse(rawPage);
  if (!RegExp(r'^[1-9][0-9]{0,3}$').hasMatch(rawPage) ||
      page == null ||
      page > 1000) {
    throw const FormatException('搜索页码须为 1 至 1000 的整数');
  }
  final keyword = (q['q'] ?? '').trim();
  if (keyword.isEmpty || keyword.length > 100) {
    throw const FormatException('搜索内容长度须为 1 至 100 字');
  }

  Future<Object> search(LiveSite searchSite) async {
    if (mode == 'anchor') {
      final result = await searchSite.searchAnchors(keyword, page: page);
      return {
        'items': result.items
            .map(
              (anchor) => {
                'roomId': anchor.roomId,
                'siteId': site.id,
                'userName': anchor.userName,
                'avatar': anchor.avatar,
                'liveStatus': anchor.liveStatus,
                'online': anchor.online,
              },
            )
            .toList(),
        'hasMore': result.hasMore,
      };
    }
    final result = await searchSite.searchRooms(keyword, page: page);
    return {
      'items': result.items
          .map(
            (room) => {
              'roomId': room.roomId,
              'siteId': site.id,
              'title': room.title,
              'cover': room.cover,
              'userName': room.userName,
              'online': room.online,
              'isRecord': room.isRecord,
            },
          )
          .toList(),
      'hasMore': result.hasMore,
    };
  }

  try {
    if (site.id == 'douyin' && session != null) {
      return await douyinSearchSessions.run(
        session: session.toLowerCase(),
        keyword: keyword,
        mode: mode,
        page: page,
        search: search,
      );
    }
    // 其他平台以及未传 session 的旧调用仍使用原站点实例。
    return await search(site);
  } on CoreError catch (error) {
    throw HttpException(_searchErrorMessage(error, site.id));
  }
}

String _searchErrorMessage(CoreError error, String site) {
  if (site == 'kuaishou') {
    return switch (error.message) {
      '请先在账号设置中登录快手' ||
      '快手登录已过期，请在账号设置中重新登录' ||
      '快手登录失效或需要验证，请在账号设置中重新登录' => error.message.replaceAll('账号设置', '账号管理'),
      '快手请求过于频繁，请稍后重试' || '请求已取消' => error.message,
      _ => '快手搜索失败，请稍后重试。若仍失败，请到账号管理更新快手登录授权',
    };
  }
  const authorizationHint = '请到“账号管理”的“抖音直播”完成网页登录并启用搜索授权后重试';
  // 只透传已知的固定文案。CoreError 的 message/toString 也可能包含上游正文、
  // URL 或凭证，不能仅凭异常类型或包含中文就原样回显。
  const messages = {
    '搜索分页已失效，请下拉刷新后再加载更多',
    '抖音未返回有效的下一页游标，请下拉刷新后重试',
    '搜索已取消',
    '抖音搜索请求失败，$authorizationHint',
    '抖音未返回有效搜索数据，请稍后重试；持续失败时请检查搜索授权',
    '抖音搜索需要网页登录，ttwid 不能代替登录，$authorizationHint',
    '抖音搜索暂不可用，$authorizationHint',
    '抖音暂未接受本次搜索请求，请稍后重试；持续失败时请检查搜索授权',
    '抖音未返回搜索列表，$authorizationHint',
    '读取抖音授权失败，请到“账号管理”的“抖音直播”重新登录',
    '请到账号管理的“抖音直播”完成登录，并启用搜索授权',
    '搜索授权不可用：登录凭证已过期，请重新登录。请到账号管理更新 Cookie',
    '搜索授权不可用：缺少登录凭证 sessionid（或 sessionid_ss、sid_tt）。请到账号管理更新 Cookie',
    '请求已取消',
    '网络请求超时，请检查网络后重试',
    '无法连接到服务器，请检查网络后重试',
    '服务器证书校验失败',
  };
  if (messages.contains(error.message)) return error.message;
  // 状态码说明由 Core 的固定映射生成，不拼接 error.message。
  if (error.statusCode != 0) return error.statusCodeToString(error.statusCode);
  return '搜索失败，请检查网络或平台授权后重试';
}

Future<LiveCategoryResult> _readDouyuRooms(String? category, int page) async {
  final url = category == null
      ? 'https://www.douyu.com/japi/weblist/apinc/allpage/6/$page'
      : 'https://www.douyu.com/gapi/rkc/directory/mixList/2_${Uri.encodeComponent(category)}/$page';
  final response = await network.get<dynamic>(
    url,
    options: Options(
      responseType: ResponseType.json,
      followRedirects: true,
      validateStatus: (status) =>
          status != null && status >= 200 && status < 300,
      headers: {
        'referer': 'https://www.douyu.com/',
        'user-agent': DouyuSite.kUserAgent,
      },
    ),
  );
  final result = response.data;
  final data = result is Map ? result['data'] : null;
  if (data is! Map || data['rl'] is! List) {
    throw const HttpException('斗鱼直播列表返回了无效数据，请重试');
  }
  final rawItems = data['rl'] as List;
  final items = <LiveRoomItem>[];
  for (final item in rawItems) {
    if (item is! Map) {
      throw const HttpException('斗鱼直播列表返回了无效数据，请重试');
    }
    if (item['type'] != 1) continue;
    items.add(
      LiveRoomItem(
        cover: item['rs16'].toString(),
        online: int.tryParse('${item['ol']}') ?? 0,
        roomId: item['rid'].toString(),
        title: item['rn'].toString(),
        userName: item['nn'].toString(),
        isRecord: item['rst']?.toString() == '3',
      ),
    );
  }
  final pageCount = int.tryParse('${data['pgcnt']}');
  // 斗鱼热门列表会在仍有下一页时返回 pgcnt=0，不能将它视为结束。
  // 使用过滤前的列表判断，避免只有非直播条目的页面提前终止分页。
  final hasMore =
      rawItems.isNotEmpty &&
      (pageCount == null || pageCount <= 0 || page < pageCount);
  return LiveCategoryResult(hasMore: hasMore, items: items);
}

Map<String, dynamic> decodeJsonMap(String body) {
  final result = jsonDecode(body);
  if (result is! Map<String, dynamic>) throw const FormatException('请求数据格式无效');
  return result;
}
