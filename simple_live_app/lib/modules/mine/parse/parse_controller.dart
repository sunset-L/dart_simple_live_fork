import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/constant.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/routes/app_navigation.dart';
import 'package:simple_live_app/services/douyu_account_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

class ParseController extends GetxController {
  final TextEditingController roomJumpToController = TextEditingController();
  final TextEditingController getUrlController = TextEditingController();

  bool _closed = false;
  bool _jumpingToRoom = false;
  bool _gettingPlayUrl = false;
  bool _urlLoading = false;
  Route<dynamic>? _urlDialog;
  LiveRequestScope? _urlScope;
  LiveRequestScope? _jumpScope;

  Future<void> jumpToRoom(String e) async {
    if (_closed || _jumpingToRoom || _gettingPlayUrl) return;
    if (e.trim().isEmpty) {
      SmartDialog.showToast("链接不能为空");
      return;
    }
    _jumpingToRoom = true;
    final scope = LiveRequestScope();
    _jumpScope = scope;
    final page = Get.currentRoute;
    bool isCurrent() => !_closed && !isClosed && Get.currentRoute == page;
    try {
      FocusManager.instance.primaryFocus?.unfocus();
      final parseResult =
          await scope.run(() => parse(e), timeout: const Duration(seconds: 20));
      if (!isCurrent()) return;
      if (parseResult.isEmpty ||
          parseResult.first == "" ||
          parseResult.length < 2) {
        SmartDialog.showToast("无法解析此链接");
        return;
      }
      // 等键盘隐藏后再跳转，并取消已离开页面的旧请求。
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (!isCurrent()) return;
      AppNavigator.toLiveRoomDetail(
          site: parseResult[1] as Site, roomId: parseResult.first);
    } catch (_) {
      if (isCurrent()) SmartDialog.showToast("无法解析此链接");
    } finally {
      scope.cancel();
      if (identical(_jumpScope, scope)) _jumpScope = null;
      _jumpingToRoom = false;
    }
  }

  void _setUrlLoading(bool loading) {
    if (_urlLoading == loading) return;
    _urlLoading = loading;
    if (loading) {
      SmartDialog.showLoading(msg: "");
    } else {
      SmartDialog.dismiss(status: SmartStatus.loading);
    }
  }

  Future<T?> _chooseUrlValue<T>(String title, List<T> items,
      String Function(T) label, bool Function() isCurrent,
      {String? Function(T)? subtitle}) async {
    final navigator = Get.key.currentState;
    final context = Get.context;
    if (!isCurrent() || navigator == null || context == null) return null;
    late final DialogRoute<T> route;
    route = DialogRoute<T>(
      context: context,
      builder: (_) => SimpleDialog(
        title: Text(title),
        children: items
            .map((item) => ListTile(
                  title: Text(label(item), textAlign: TextAlign.center),
                  subtitle: subtitle?.call(item) == null
                      ? null
                      : Text(subtitle!.call(item)!,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () {
                    // 只关闭本次选择弹窗，不能误弹出后来打开的路由。
                    if (route.isCurrent) {
                      navigator.pop(isCurrent() ? item : null);
                    }
                  },
                ))
            .toList(),
      ),
    );
    _urlDialog = route;
    try {
      return await navigator.push<T>(route);
    } finally {
      if (identical(_urlDialog, route)) _urlDialog = null;
    }
  }

  Future<void> getPlayUrl(String e) async {
    if (_closed || _gettingPlayUrl || _jumpingToRoom) return;
    if (e.trim().isEmpty) {
      SmartDialog.showToast("链接不能为空");
      return;
    }
    _gettingPlayUrl = true;
    final page = Get.currentRoute;
    final scope = LiveRequestScope();
    _urlScope = scope;
    int? douyuAccountEpoch;
    bool isCurrent() =>
        !_closed &&
        !isClosed &&
        identical(_urlScope, scope) &&
        Get.currentRoute == page &&
        (douyuAccountEpoch == null ||
            douyuAccountEpoch == DouyuAccountService.instance.accountEpoch);
    try {
      final parseResult =
          await scope.run(() => parse(e), timeout: const Duration(seconds: 20));
      if (!isCurrent()) return;
      if (parseResult.isEmpty ||
          parseResult.first == "" ||
          parseResult.length < 2) {
        SmartDialog.showToast("无法解析此链接");
        return;
      }
      final site = parseResult[1] as Site;
      final liveSite = site.liveSite;
      final douyuAccount =
          liveSite is DouyuSite ? DouyuAccountService.instance : null;
      _setUrlLoading(true);
      if (douyuAccount != null) {
        douyuAccountEpoch = douyuAccount.accountEpoch;
        await scope
            .run(douyuAccount.prepareProjectionSession)
            .timeout(const Duration(seconds: 20));
        if (!isCurrent()) return;
      }
      final detail = await scope
          .run(() => site.liveSite.getRoomDetail(roomId: parseResult.first))
          .timeout(const Duration(seconds: 20));
      if (!isCurrent()) return;
      final qualities = await scope
          .run(() => liveSite.getPlayQualites(detail: detail))
          .timeout(const Duration(seconds: 20));
      _setUrlLoading(false);
      if (!isCurrent()) return;
      if (qualities.isEmpty) {
        SmartDialog.showToast(
            "\u8bfb\u53d6\u76f4\u94fe\u5931\u8d25\uff0c\u65e0\u6cd5\u8bfb\u53d6\u6e05\u6670\u5ea6");
        return;
      }
      final quality = await _chooseUrlValue<LivePlayQuality>(
          liveSite is DouyuSite
              ? "\u9009\u62e9\u6597\u9c7c\u76f4\u94fe\u753b\u8d28"
              : "\u9009\u62e9\u6e05\u6670\u5ea6",
          qualities,
          (item) => item.quality,
          isCurrent,
          subtitle: (item) =>
              liveSite is DouyuSite && identical(item, qualities.first)
                  ? '最高画质（需有效授权）'
                  : null);
      if (!isCurrent() || quality == null) return;
      _setUrlLoading(true);
      final LivePlayUrl playUrl = await scope
          .run(() => liveSite is BiliBiliSite
              ? liveSite.getCastPlayUrlsByRoomId(
                  roomId: detail.roomId, quality: quality)
              : douyuAccount != null
                  ? douyuAccount.getProjectionPlayUrls(
                      roomId: detail.roomId,
                      quality: quality,
                    )
                  : liveSite.getPlayUrls(detail: detail, quality: quality))
          .timeout(const Duration(seconds: 20));
      _setUrlLoading(false);
      if (!isCurrent()) return;
      if (playUrl.urls.isEmpty) {
        SmartDialog.showToast("读取直链失败，没有可用线路");
        return;
      }
      String? url;
      if (liveSite is DouyuSite) {
        url = playUrl.urls.first;
      } else {
        url = await _chooseUrlValue<String>(
            "\u9009\u62e9\u7ebf\u8def",
            playUrl.urls,
            (item) => "\u7ebf\u8def${playUrl.urls.indexOf(item) + 1}",
            isCurrent,
            subtitle: (item) => item);
      }
      if (!isCurrent() || url == null) return;
      await Clipboard.setData(ClipboardData(text: url));
      if (isCurrent()) {
        SmartDialog.showToast(liveSite is DouyuSite
            ? "\u5df2\u590d\u5236\u6597\u9c7c ${quality.quality} FLV \u76f4\u94fe\uff0c\u8bf7\u5c3d\u5feb\u4f7f\u7528"
            : "\u5df2\u590d\u5236\u76f4\u94fe");
      }
    } on TimeoutException {
      if (isCurrent()) SmartDialog.showToast("读取直链超时，请稍后重试");
    } on PlatformException {
      if (isCurrent()) SmartDialog.showToast("复制直链失败，请重试");
    } on CoreError catch (error) {
      if (isCurrent()) {
        final message = error.message;
        SmartDialog.showToast((message.contains('画质') ||
                    message.contains('清晰度') ||
                    message.contains('授权')) &&
                !message.contains('://') &&
                !message.contains('\n')
            ? message.replaceAll('投屏', '直链')
            : "读取直链失败，请检查网络或当前清晰度");
      }
    } catch (_) {
      if (isCurrent()) SmartDialog.showToast("读取或复制直链失败，请重试");
    } finally {
      scope.cancel();
      if (identical(_urlScope, scope)) {
        _urlScope = null;
        _setUrlLoading(false);
      }
      _gettingPlayUrl = false;
    }
  }

  @override
  void onClose() {
    _closed = true;
    _jumpScope?.cancel();
    _jumpScope = null;
    _urlScope?.cancel();
    _urlScope = null;
    _setUrlLoading(false);
    final dialog = _urlDialog;
    _urlDialog = null;
    if (dialog != null) {
      // 页面销毁可能发生在 Navigator 更新栈时，下一帧仅移除本次弹窗。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final navigator = dialog.navigator;
        if (dialog.isActive && navigator != null && navigator.mounted) {
          navigator.removeRoute(dialog);
        }
      });
    }
    roomJumpToController.dispose();
    getUrlController.dispose();
    super.onClose();
  }

  Future<List> parse(String url) async {
    final kuaishouUrl = KuaishouLiveLink.parseHttpUrl(url);
    if (kuaishouUrl != null) {
      final roomId =
          await KuaishouLiveLink.resolveRoomId(kuaishouUrl.toString());
      return roomId == null
          ? []
          : [roomId, Sites.allSites[Constant.kKuaishou]!];
    }

    var id = "";
    if (url.contains("bilibili.com")) {
      var regExp = RegExp(r"bilibili\.com/([\d|\w]+)");
      id = regExp.firstMatch(url)?.group(1) ?? "";
      return [id, Sites.allSites[Constant.kBiliBili]!];
    }

    if (url.contains("b23.tv")) {
      var btvReg = RegExp(r"https?:\/\/b23.tv\/[0-9a-z-A-Z]+");
      var u = btvReg.firstMatch(url)?.group(0) ?? "";
      var location = await getLocation(u);

      return await parse(location);
    }

    if (url.contains("douyu.com")) {
      var regExp = RegExp(r"douyu\.com/([\d|\w]+)");
      // 适配 topic_url
      if (url.contains("topic")) {
        regExp = RegExp(r"[?&]rid=([\d]+)");
      }
      id = regExp.firstMatch(url)?.group(1) ?? "";

      return [id, Sites.allSites[Constant.kDouyu]!];
    }
    if (url.contains("huya.com")) {
      var regExp = RegExp(r"huya\.com/([\d|\w]+)");
      id = regExp.firstMatch(url)?.group(1) ?? "";

      return [id, Sites.allSites[Constant.kHuya]!];
    }
    if (url.contains("live.douyin.com")) {
      var regExp = RegExp(r"live\.douyin\.com/([\d|\w]+)");
      id = regExp.firstMatch(url)?.group(1) ?? "";

      return [id, Sites.allSites[Constant.kDouyin]!];
    }
    if (url.contains("webcast.amemv.com")) {
      var regExp = RegExp(r"reflow/(\d+)");
      id = regExp.firstMatch(url)?.group(1) ?? "";
      return [id, Sites.allSites[Constant.kDouyin]!];
    }
    if (url.contains("v.douyin.com")) {
      var regExp = RegExp(r"http.?://v.douyin.com/[\d\w]+/");
      var u = regExp.firstMatch(url)?.group(0) ?? "";
      var location = await getLocation(u);
      return await parse(location);
    }

    return [];
  }

  Future<String> getLocation(String url) async {
    try {
      if (url.isEmpty) return "";
      await Dio().get(
        url,
        options: Options(
          followRedirects: false,
        ),
      );
    } on DioException catch (e) {
      if (e.response?.statusCode == 302) {
        var redirectUrl = e.response?.headers.value("Location");
        if (redirectUrl != null) {
          return redirectUrl;
        }
      }
    } catch (e) {
      Log.logPrint(e);
    }
    return "";
  }
}
