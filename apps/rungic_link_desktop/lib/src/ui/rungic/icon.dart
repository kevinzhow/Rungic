/// Icon.qml for Link: one of the design's stroke icons in an exact colour. The SVG bodies
/// (icon_data.dart) are drawn here, synchronously, on the 24 px grid scaled to [size], with the
/// stroke scaled alike (1.7 at 24 px), round caps and joins; `fill="#000"` parts (stop) are filled.
library;

import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:path_parsing/path_parsing.dart';

import '../rungic_theme.dart';
import 'icon_data.dart';

class RIcon extends StatelessWidget {
  const RIcon(this.name, {this.color, this.size = RungicTokens.icon, this.semanticLabel, super.key});

  final String name;

  /// Null: the look's text colour.
  final Color? color;
  final double size;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final ink = color ?? RungicTheme.of(context).colors.text;
    final icon = SizedBox.square(
      dimension: size,
      child: CustomPaint(painter: _IconPainter(_shapes(name), ink)),
    );
    return semanticLabel == null ? ExcludeSemantics(child: icon) : Semantics(label: semanticLabel, child: icon);
  }

  static final _cache = <String, List<_Shape>>{};

  static List<_Shape> _shapes(String name) => _cache.putIfAbsent(name, () {
    final body = rungicIconBodies[name]?.body;
    if (body == null) return const [];
    final shapes = <_Shape>[];
    for (final m in RegExp(r'<(path|circle|rect)\s([^>]*?)/?>').allMatches(body)) {
      final attrs = {for (final a in RegExp(r'([a-z-]+)="([^"]*)"').allMatches(m.group(2)!)) a.group(1)!: a.group(2)!};
      double n(String key) => double.tryParse(attrs[key] ?? '') ?? 0;
      final path = ui.Path();
      switch (m.group(1)) {
        case 'path':
          writeSvgPathDataToPath(attrs['d'], _Proxy(path));
        case 'circle':
          path.addOval(Rect.fromCircle(center: Offset(n('cx'), n('cy')), radius: n('r')));
        case 'rect':
          path.addRRect(RRect.fromRectAndRadius(Rect.fromLTWH(n('x'), n('y'), n('width'), n('height')), Radius.circular(n('rx'))));
      }
      shapes.add(_Shape(path, filled: attrs['fill'] == '#000', stroked: attrs['stroke'] != 'none'));
    }
    return shapes;
  });
}

class _Shape {
  const _Shape(this.path, {required this.filled, required this.stroked});

  final ui.Path path;
  final bool filled;
  final bool stroked;
}

class _Proxy extends PathProxy {
  _Proxy(this.path);

  final ui.Path path;

  @override
  void moveTo(double x, double y) => path.moveTo(x, y);

  @override
  void lineTo(double x, double y) => path.lineTo(x, y);

  @override
  void cubicTo(double x1, double y1, double x2, double y2, double x3, double y3) => path.cubicTo(x1, y1, x2, y2, x3, y3);

  @override
  void close() => path.close();
}

class _IconPainter extends CustomPainter {
  const _IconPainter(this.shapes, this.color);

  final List<_Shape> shapes;
  final Color color;

  /// The design's grid and stroke (desktop/design/icons/*.svg).
  static const _grid = 24.0;
  static const _stroke = 1.7;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / _grid, size.height / _grid);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true
      ..color = color;
    final fill = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true
      ..color = color;
    for (final shape in shapes) {
      if (shape.filled) canvas.drawPath(shape.path, fill);
      if (shape.stroked && !shape.filled) canvas.drawPath(shape.path, stroke);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_IconPainter old) => old.color != color || !identical(old.shapes, shapes);
}
