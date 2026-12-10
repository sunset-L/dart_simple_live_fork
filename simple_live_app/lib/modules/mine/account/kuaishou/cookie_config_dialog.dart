import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:simple_live_app/services/kuaishou_account_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

class KuaishouCookieConfigDialog extends StatefulWidget {
  const KuaishouCookieConfigDialog({super.key});

  @override
  State<KuaishouCookieConfigDialog> createState() =>
      _KuaishouCookieConfigDialogState();
}

class _KuaishouCookieConfigDialogState
    extends State<KuaishouCookieConfigDialog> {
  final _cookie = TextEditingController();
  final _kww = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _cookie.dispose();
    _kww.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final cookie = _cookie.text
          .trim()
          .replaceFirst(RegExp(r'^cookie:\s*', caseSensitive: false), '');
      final kww = _kww.text
          .trim()
          .replaceFirst(RegExp(r'^kww:\s*', caseSensitive: false), '');
      await KuaishouAccountService.instance.saveAuthorization(
        KuaishouAuthorization(cookie: cookie, kww: kww),
      );
      if (!mounted) return;
      Navigator.of(context).pop();
      SmartDialog.showToast('快手授权已保存');
    } on CoreError catch (error) {
      if (mounted) SmartDialog.showToast(error.message);
    } catch (_) {
      if (mounted) SmartDialog.showToast('保存快手授权失败，请重试');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('填写快手 Cookie'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('在快手官网登录后，从 live.kuaishou.com 的请求复制 Cookie。'),
          const SizedBox(height: 12),
          TextField(
            controller: _cookie,
            enabled: !_saving,
            minLines: 2,
            maxLines: 4,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: 'Cookie',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _kww,
            enabled: !_saving,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: '弹幕请求的 Kww（可选）',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? '正在保存' : '保存'),
        ),
      ],
    );
  }
}
