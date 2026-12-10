import 'package:flutter/material.dart';
import 'package:simple_live_app/app/app_style.dart';

class SettingsCard extends StatelessWidget {
  final Widget child;
  const SettingsCard({required this.child, Key? key}) : super(key: key);

  static ShapeDecoration decorationOf(BuildContext context) {
    return ShapeDecoration(
      color: Theme.of(context).brightness == Brightness.dark
          ? Colors.grey.withAlpha(50)
          : Colors.white70,
      shape: RoundedRectangleBorder(
        borderRadius: AppStyle.radius8,
        side: BorderSide(
          color: Colors.grey.withAlpha(25),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final decoration = decorationOf(context);
    return Material(
      color: decoration.color,
      shape: decoration.shape,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: AppStyle.radius8,
        ),
        child: child,
      ),
    );
  }
}
