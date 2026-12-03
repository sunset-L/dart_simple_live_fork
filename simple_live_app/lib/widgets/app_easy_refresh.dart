import 'package:flutter/widgets.dart';
import 'package:flutter_easyrefresh/easy_refresh.dart';

/// 保留首次加载动画，但不在加载完成后重置用户已经滚动的位置。
class AppEasyRefresh extends StatefulWidget {
  final EasyRefreshController controller;
  final ScrollController? scrollController;
  final OnRefreshCallback onRefresh;
  final OnLoadCallback? onLoad;
  final Header? header;
  final Footer? footer;
  final bool firstRefresh;
  final Widget child;

  const AppEasyRefresh({
    super.key,
    required this.controller,
    required this.onRefresh,
    required this.child,
    this.scrollController,
    this.onLoad,
    this.header,
    this.footer,
    this.firstRefresh = false,
  });

  @override
  State<AppEasyRefresh> createState() => _AppEasyRefreshState();
}

class _AppEasyRefreshState extends State<AppEasyRefresh> {
  @override
  void initState() {
    super.initState();
    if (widget.firstRefresh) {
      // 与 EasyRefresh 的首次加载保持相同的首帧回调和 400ms 触发动画。
      // 使用普通刷新入口，避开库中首次刷新结束后无条件 jumpTo(0) 的逻辑。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        widget.controller.callRefresh(
          duration: const Duration(milliseconds: 400),
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return EasyRefresh(
      controller: widget.controller,
      scrollController: widget.scrollController,
      onRefresh: widget.onRefresh,
      onLoad: widget.onLoad,
      header: widget.header,
      footer: widget.footer,
      firstRefresh: false,
      child: widget.child,
    );
  }
}
