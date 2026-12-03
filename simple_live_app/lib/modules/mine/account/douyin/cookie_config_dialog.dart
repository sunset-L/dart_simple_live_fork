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
        final hasLogin = await service.saveManualCookie(_textController.text);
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
