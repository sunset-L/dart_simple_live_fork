import 'dart:ui' as ui;

import 'package:flutter/material.dart';

typedef _InkLayout = ({
  String text,
  TextStyle style,
  TextScaler textScaler,
  TextDirection direction,
  Locale? locale,
  double width,
});

// Center the visible glyphs independently of font baselines and line metrics.
// Preserve line height, ellipsis and text semantics; only translate the paint.
class OpticallyCenteredText extends StatelessWidget {
  final String text;
  final TextStyle style;

  const OpticallyCenteredText({
    required this.text,
    required this.style,
    super.key,
  });

  static final _offsets = <_InkLayout, _InkOffset>{};
  static const _heightBehavior = ui.TextHeightBehavior(
    leadingDistribution: ui.TextLeadingDistribution.even,
  );

  @override
  Widget build(BuildContext context) {
    var effectiveStyle = DefaultTextStyle.of(context).style.merge(style);
    if (MediaQuery.boldTextOf(context)) {
      effectiveStyle = effectiveStyle.merge(
        const TextStyle(fontWeight: FontWeight.bold),
      );
    }
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    return LayoutBuilder(builder: (context, constraints) {
      final label = Text(
        text,
        style: effectiveStyle,
        textScaler: scaler,
        textDirection: direction,
        locale: locale,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textHeightBehavior: _heightBehavior,
      );
      if (text.trim().isEmpty ||
          !constraints.hasBoundedWidth ||
          constraints.maxWidth <= 0) {
        return label;
      }
      final layout = (
        text: text,
        style: effectiveStyle,
        textScaler: scaler,
        direction: direction,
        locale: locale,
        width: constraints.maxWidth,
      );
      final offset = _offsets.remove(layout) ?? _InkOffset(layout);
      _offsets[layout] = offset;
      while (_offsets.length > 128) {
        _offsets.remove(_offsets.keys.first);
      }
      return FutureBuilder<double>(
        key: ValueKey(layout),
        future: offset.future,
        initialData: offset.value,
        builder: (context, snapshot) => Transform.translate(
          offset: Offset(0, snapshot.data ?? 0),
          child: label,
        ),
      );
    });
  }

  static Future<double> _measureInkOffset(_InkLayout layout) async {
    const scale = 2.0;
    const padding = 2.0;
    final painter = TextPainter(
      text: TextSpan(text: layout.text, style: layout.style),
      textScaler: layout.textScaler,
      textDirection: layout.direction,
      locale: layout.locale,
      maxLines: 1,
      ellipsis: '\u2026',
      textHeightBehavior: _heightBehavior,
    );
    ui.Picture? picture;
    ui.Image? image;
    try {
      painter.layout(maxWidth: layout.width);
      final width = ((painter.width + padding * 2) * scale).ceil();
      final height = ((painter.height + padding * 2) * scale).ceil();
      if (width <= 0 || height <= 0) return 0;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..scale(scale);
      painter.paint(canvas, const Offset(padding, padding));
      picture = recorder.endRecording();
      image = await picture.toImage(width, height);
      final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (pixels == null) return 0;
      int? top;
      var bottom = 0;
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          if (pixels.getUint8((y * width + x) * 4 + 3) > 16) {
            top ??= y;
            bottom = y;
            break;
          }
        }
      }
      if (top == null) return 0;
      final inkCenter = (top + bottom + 1) / (2 * scale) - padding;
      return painter.height / 2 - inkCenter;
    } catch (_) {
      return 0;
    } finally {
      image?.dispose();
      picture?.dispose();
      painter.dispose();
    }
  }
}

// Reuse completed offsets immediately when a card is rebuilt.
class _InkOffset {
  double? value;
  late final Future<double> future;

  _InkOffset(_InkLayout layout) {
    future = OpticallyCenteredText._measureInkOffset(layout).then((result) {
      value = result;
      return result;
    });
  }
}
