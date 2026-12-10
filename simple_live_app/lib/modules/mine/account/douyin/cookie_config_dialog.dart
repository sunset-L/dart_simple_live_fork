import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/services/douyin_account_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

/// 手动 Cookie 与网页授权共用同一快照；用途仍由三个开关独立控制。
class DouyinCookieConfigDialog extends StatefulWidget {
  const DouyinCookieConfigDialog({super.key});

  @override
  State<DouyinCookieConfigDialog> createState() =>
      _DouyinCookieConfigDialogState();
}

class _DouyinCookieConfigDialogState extends State<DouyinCookieConfigDialog> {
  late final TextEditingController _textController;
  final _searchUrlController = TextEditingController();
  final _userAgentController = TextEditingController(
    text: DouyinSearchBrowser.defaultUserAgent,
  );
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(
      text: DouyinAccountService.instance.manualCookieInput,
    );
  }

  @override
  void dispose() {
    _textController.dispose();
    _searchUrlController.dispose();
    _userAgentController.dispose();
    super.dispose();
  }

  Future<void> _save({bool restore = false}) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final service = DouyinAccountService.instance;
      if (restore) {
        final refreshed = await service.restoreDefaultTtwid();
        if (!mounted) return;
        SmartDialog.showToast(refreshed
            ? '已恢复默认 Cookie，授权已关闭，游客凭证已刷新'
            : '已恢复游客模式，当前暂未获取到游客 ttwid，请稍后重试');
      } else {
        final hasLogin = await service.saveManualCookie(
          _textController.text,
          searchBrowser: _readSearchBrowser(),
        );
        if (!mounted) return;
        SmartDialog.showToast(
            hasLogin ? '完整 Cookie 已保存，请按需启用授权' : 'Cookie 已保存；未包含登录凭证，暂不能启用授权');
      }
      if (mounted) Get.back();
    } on CoreError catch (error) {
      if (mounted) SmartDialog.showToast(error.message);
    } catch (_) {
      if (mounted) {
        SmartDialog.showToast(
            restore ? '恢复默认 Cookie 失败，请稍后重试' : '保存 Cookie 失败，请稍后重试');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Map<String, String> _readSearchBrowser() {
    final input = _searchUrlController.text.trim();
    if (input.isEmpty) return {};
    Uri? uri;
    try {
      uri = Uri.tryParse(input);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host != 'www.douyin.com' ||
          uri.port != 443 ||
          uri.userInfo.isNotEmpty ||
          !const {
            '/aweme/v1/web/live/search/',
            '/aweme/v1/web/discover/search/',
          }.contains(uri.path)) {
        throw CoreError('请粘贴抖音网页直播或主播搜索接口的完整 HTTPS 请求地址');
      }
      final browser = DouyinSearchBrowser.sanitize(uri.queryParameters);
      final userAgent = _userAgentController.text.trim();
      if (userAgent.isEmpty ||
          userAgent.length > 4096 ||
          userAgent.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
        throw CoreError('请输入有效的浏览器 User-Agent');
      }
      browser['userAgent'] = userAgent;
      return browser;
    } on FormatException {
      throw CoreError('搜索请求地址格式不正确，请重新复制完整地址');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('手动填写 Cookie'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _textController,
              enabled: !_saving,
              minLines: 2,
              maxLines: 4,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: '粘贴完整 Cookie，也兼容单独的 ttwid 值',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _searchUrlController,
              enabled: !_saving,
              minLines: 2,
              maxLines: 4,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: '网页直播搜索请求地址（可选）',
                hintText: '粘贴浏览器开发者工具中的完整搜索请求 URL',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _userAgentController,
              enabled: !_saving,
              minLines: 1,
              maxLines: 3,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: '浏览器 User-Agent（与请求地址配套）',
              ),
            ),
            const SizedBox(height: 12),
            const Text(
                '如网页登录未取得搜索参数，可同时粘贴电脑浏览器的完整搜索请求地址，并填写同次请求的 User-Agent。只提取搜索所需的参数，随账号授权保存和同步。',
                style: TextStyle(fontSize: 12)),
            const SizedBox(height: 8),
            const Text(
                '完整 Cookie 供三个授权开关使用，单独 ttwid 只能用于游客取流。恢复默认会清除已保存 Cookie、关闭授权并自动获取游客 ttwid。',
                style: TextStyle(fontSize: 12)),
            TextButton.icon(
              onPressed: _saving ? null : () => _save(restore: true),
              icon: const Icon(Icons.restore),
              label: const Text('恢复默认 Cookie（游客模式）'),
            ),
            if (_saving) const LinearProgressIndicator(),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: _saving ? null : Get.back, child: const Text('取消')),
        TextButton(onPressed: _saving ? null : _save, child: const Text('保存')),
      ],
    );
  }
}
