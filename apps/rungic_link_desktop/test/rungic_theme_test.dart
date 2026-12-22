// Link's copy of Rungic's tokens (lib/src/ui/rungic_theme.dart) against the original
// (desktop/design/qml/Theme.qml): every number and colour there has its twin here, equal; and the
// contrast the theme promises (docs/87) holds for the colours as Link uses them.

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/ui/rungic_theme.dart';

const _themeQml = '../../desktop/design/qml/Theme.qml';

/// Theme.qml's numeric tokens by name, as Link holds them (durations in ms).
final Map<String, num> _numbers = {
  'headingSize': RungicTokens.headingSize, 'headingLine': RungicTokens.headingLine,
  'heroSize': RungicTokens.heroSize, 'heroLine': RungicTokens.heroLine,
  'liveSize': RungicTokens.liveSize, 'liveLine': RungicTokens.liveLine,
  'titleSize': RungicTokens.titleSize, 'titleLine': RungicTokens.titleLine,
  'bodySize': RungicTokens.bodySize, 'bodyLine': RungicTokens.bodyLine,
  'calloutSize': RungicTokens.calloutSize, 'calloutLine': RungicTokens.calloutLine,
  'metaSize': RungicTokens.metaSize, 'metaLine': RungicTokens.metaLine,
  'labelSize': RungicTokens.labelSize, 'labelLine': RungicTokens.labelLine,
  'footSize': RungicTokens.footSize, 'footLine': RungicTokens.footLine,
  'codeLine': RungicTokens.codeLine,
  'spaceXxs': RungicTokens.spaceXxs, 'spaceXs': RungicTokens.spaceXs, 'spaceS': RungicTokens.spaceS,
  'spaceM': RungicTokens.spaceM, 'spaceL': RungicTokens.spaceL, 'spaceXl': RungicTokens.spaceXl,
  'spaceXxl': RungicTokens.spaceXxl, 'space3xl': RungicTokens.space3xl, 'space4xl': RungicTokens.space4xl,
  'inset': RungicTokens.inset, 'gutter': RungicTokens.gutter, 'groupMargin': RungicTokens.groupMargin,
  'touch': RungicTokens.touch, 'controlS': RungicTokens.controlS, 'controlCompact': RungicTokens.controlCompact,
  'controlM': RungicTokens.controlM, 'controlL': RungicTokens.controlL, 'topBar': RungicTokens.topBar,
  'row': RungicTokens.row, 'field': RungicTokens.field, 'fieldHot': RungicTokens.fieldHot, 'tile': RungicTokens.tile,
  'drawerWidth': RungicTokens.drawerWidth, 'readingWidth': RungicTokens.readingWidth,
  'radiusXs': RungicTokens.radiusXs, 'radiusS': RungicTokens.radiusS, 'radiusM': RungicTokens.radiusM,
  'radiusL': RungicTokens.radiusL, 'radiusXl': RungicTokens.radiusXl, 'radiusItem': RungicTokens.radiusItem,
  'radiusInput': RungicTokens.radiusInput, 'radiusGroup': RungicTokens.radiusGroup,
  'radiusSheet': RungicTokens.radiusSheet, 'radiusPill': RungicTokens.radiusPill, 'radiusField': RungicTokens.radiusField,
  'iconXs': RungicTokens.iconXs, 'iconS': RungicTokens.iconS, 'iconM': RungicTokens.iconM, 'iconL': RungicTokens.iconL,
  'icon': RungicTokens.icon, 'iconXl': RungicTokens.iconXl, 'iconHero': RungicTokens.iconHero,
  'disabledOpacity': RungicTokens.disabledOpacity, 'pressScale': RungicTokens.pressScale,
  'pressScaleWide': RungicTokens.pressScaleWide, 'pressShade': RungicTokens.pressShade,
  'focusWidth': RungicTokens.focusWidth, 'focusGap': RungicTokens.focusGap,
  'tapShown': RungicTokens.tapShown.inMilliseconds,
  'quick': RungicTokens.quick.inMilliseconds, 'brisk': RungicTokens.brisk.inMilliseconds,
  'normal': RungicTokens.normal.inMilliseconds, 'slide': RungicTokens.slide.inMilliseconds,
};

final Map<String, FontWeight> _weights = {
  'weightRegular': RungicTokens.weightRegular,
  'weightMedium': RungicTokens.weightMedium,
  'weightStrong': RungicTokens.weightStrong,
};

Map<String, (Color, Color)> _colors() {
  (Color, Color) pair(Color Function(RungicColors c) f) => (f(rungicLight), f(rungicDark));
  return {
    'background': pair((c) => c.background), 'side': pair((c) => c.side), 'fill': pair((c) => c.fill),
    'fill2': pair((c) => c.fill2), 'line': pair((c) => c.line), 'text': pair((c) => c.text), 'dim': pair((c) => c.dim),
    'faint': pair((c) => c.faint), 'strong': pair((c) => c.strong), 'strongInk': pair((c) => c.strongInk),
    'link': pair((c) => c.link), 'negative': pair((c) => c.negative), 'negativeInk': pair((c) => c.negativeInk),
    'positive': pair((c) => c.positive), 'attention': pair((c) => c.attention),
    'attentionFill': pair((c) => c.attentionFill), 'attentionLine': pair((c) => c.attentionLine),
    'scrim': pair((c) => c.scrim),
  };
}

/// `readonly property <type> <name>: <expression>` of Theme.qml.
Map<String, (String, String)> _qmlProperties() {
  final text = File(_themeQml).readAsStringSync();
  return {
    for (final m in RegExp(r'^\s*readonly property (\w+) (\w+):\s*(.+?)\s*(?://.*)?$', multiLine: true).allMatches(text))
      m.group(2)!: (m.group(1)!, m.group(3)!),
  };
}

/// A QML colour: "#rrggbb" or Qt.rgba(r, g, b, a).
Color _qmlColor(String expr) {
  final hex = RegExp(r'^"#([0-9a-fA-F]{6})"$').firstMatch(expr.trim());
  if (hex != null) return Color(0xFF000000 | int.parse(hex.group(1)!, radix: 16));
  final rgba = RegExp(r'^Qt\.rgba\(([^)]*)\)$').firstMatch(expr.trim());
  if (rgba == null) throw FormatException('not a colour', expr);
  final v = rgba.group(1)!.split(',').map((p) => double.parse(p.trim())).toList();
  return Color.from(alpha: v[3], red: v[0], green: v[1], blue: v[2]);
}

/// Splits `dark ? A : B` into (light, dark).
(String, String) _byLook(String expr) {
  final m = RegExp(r'^dark \? (.+?) : (.+)$').firstMatch(expr);
  if (m == null) throw FormatException('not dark ? … : …', expr);
  return (m.group(2)!, m.group(1)!);
}

/// A number, a token name, or + − × ÷ and brackets over them.
num _evaluate(String expr, Map<String, (String, String)> props) {
  final tokens = RegExp(r'\d+(?:\.\d+)?|\w+|[()+\-*/]').allMatches(expr).map((m) => m.group(0)!).toList();
  var i = 0;
  late num Function() sum;
  num atom() {
    final t = tokens[i++];
    if (t == '(') {
      final v = sum();
      i++;                                    // ')'
      return v;
    }
    final n = num.tryParse(t);
    if (n != null) return n;
    return _evaluate(props[t]!.$2, props);
  }

  num product() {
    var v = atom();
    while (i < tokens.length && (tokens[i] == '*' || tokens[i] == '/')) {
      final op = tokens[i++];
      final r = atom();
      v = op == '*' ? v * r : v / r;
    }
    return v;
  }

  sum = () {
    var v = product();
    while (i < tokens.length && (tokens[i] == '+' || tokens[i] == '-')) {
      final op = tokens[i++];
      final r = product();
      v = op == '+' ? v + r : v - r;
    }
    return v;
  };
  return sum();
}

double _contrast(Color a, Color b) {
  double lum(Color c) {
    double ch(double v) => v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
    return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
  }

  final la = lum(a), lb = lum(b);
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  final props = _qmlProperties();

  // covers: desktop.rungic-link-mac/E8
  test('Theme.qml is where the test looks for it', () => expect(props, isNotEmpty));

  // covers: desktop.rungic-link-mac/E8
  test('every colour of Theme.qml, both looks, is the same in Link', () {
    final colors = _colors();
    final qmlColors = {for (final e in props.entries) if (e.value.$1 == 'color') e.key: e.value.$2};
    expect(qmlColors.keys.toSet(), colors.keys.toSet());
    for (final MapEntry(key: name, value: expr) in qmlColors.entries) {
      final (light, dark) = _byLook(expr);
      for (final (look, qml, mine) in [('light', light, colors[name]!.$1), ('dark', dark, colors[name]!.$2)]) {
        final want = _qmlColor(qml);
        // Qt.rgba's alpha becomes 8 bits: within one step.
        expect((mine.a - want.a).abs(), lessThanOrEqualTo(1 / 255), reason: '$name ($look) alpha');
        expect((mine.r - want.r).abs() + (mine.g - want.g).abs() + (mine.b - want.b).abs(), lessThan(3 / 255),
               reason: '$name ($look): $mine, Theme.qml $qml');
      }
    }
  });

  // covers: desktop.rungic-link-mac/E8
  test('every size, space, radius, icon size, state and duration of Theme.qml is the same in Link', () {
    final numeric = {for (final e in props.entries) if (e.value.$1 == 'int' || e.value.$1 == 'real') e.key: e.value.$2};
    final weights = numeric.keys.where((k) => k.startsWith('weight')).toSet();
    expect(numeric.keys.toSet().difference(weights), _numbers.keys.toSet());
    for (final name in _numbers.keys) {
      expect(_numbers[name], closeTo(_evaluate(numeric[name]!, props), 1e-9), reason: name);
    }
    // Font.Normal, Font.Medium, Font.DemiBold.
    expect(weights, _weights.keys.toSet());
    const qtWeights = {'Font.Normal': FontWeight.w400, 'Font.Medium': FontWeight.w500, 'Font.DemiBold': FontWeight.w600};
    for (final name in weights) {
      expect(_weights[name], qtWeights[numeric[name]], reason: name);
    }
  });

  // covers: desktop.rungic-link-mac/E8
  test('the easing curve is Theme.qml’s', () {
    final m = RegExp(r'\[([^\]]*)\]').firstMatch(props['easing']!.$2)!;
    final v = m.group(1)!.split(',').map((p) => double.parse(p.trim())).toList();
    expect([RungicTokens.easing.a, RungicTokens.easing.b, RungicTokens.easing.c, RungicTokens.easing.d], v.sublist(0, 4));
  });

  // covers: desktop.rungic-link-mac/E8
  test('type steps carry their line heights and weights', () {
    expect(RungicTokens.body.style(rungicLight.text).height! * RungicTokens.bodySize, closeTo(RungicTokens.bodyLine, 1e-9));
    expect(RungicTokens.title.weight, RungicTokens.weightStrong);
    expect(RungicTokens.hero.weight, RungicTokens.weightStrong);
    expect(RungicTokens.live.weight, RungicTokens.weightMedium);
    expect(RungicTokens.label.line, RungicTokens.labelLine);
  });

  // covers: desktop.rungic-link-mac/E8
  test('contrast as Link uses the colours: text 4.5:1, marks 3:1 (docs/87)', () {
    for (final (look, c) in [('light', rungicLight), ('dark', rungicDark)]) {
      final grounds = {'background': c.background, 'side': c.side, 'fill': c.fill, 'fill2': c.fill2};
      for (final (name, ink) in [('text', c.text), ('dim', c.dim), ('link', c.link), ('negative', c.negative), ('positive', c.positive)]) {
        for (final MapEntry(key: ground, value: g) in grounds.entries) {
          expect(_contrast(ink, g), greaterThanOrEqualTo(4.5), reason: '$look $name on $ground');
        }
      }
      // attention: on the page and on its own fill (CallBar ringing, notices). Light attention on
      // fill2 is 4.46:1 (Theme.qml claims 4.5 on all four grounds); Link never puts it there.
      for (final g in [c.background, c.side, c.fill, Color.alphaBlend(c.attentionFill, c.background)]) {
        expect(_contrast(c.attention, g), greaterThanOrEqualTo(4.5), reason: '$look attention');
      }
      for (final MapEntry(key: ground, value: g) in grounds.entries) {
        expect(_contrast(c.faint, g), greaterThanOrEqualTo(3), reason: '$look faint on $ground');
      }
      // Primary buttons, enabled and disabled (the dial button), and hang up.
      expect(_contrast(c.strongInk, c.strong), greaterThanOrEqualTo(4.5), reason: '$look strongInk on strong');
      expect(_contrast(c.strongInk, c.strongHover), greaterThanOrEqualTo(4.5), reason: '$look strongInk on hover');
      expect(_contrast(c.strongDim, c.strong), greaterThanOrEqualTo(4.5), reason: '$look strongDim on strong');
      expect(_contrast(c.dim, c.fill2), greaterThanOrEqualTo(4.5), reason: '$look disabled primary');
      expect(_contrast(c.negativeInk, c.negative), greaterThanOrEqualTo(4.5), reason: '$look negativeInk');
      expect(_contrast(c.negativeInk, c.negativeHover), greaterThanOrEqualTo(4.5), reason: '$look negativeInk on hover');
      // Link's hover fills keep the text readable.
      expect(_contrast(c.text, c.hover(c.fill, c.fill2)), greaterThanOrEqualTo(4.5));
      expect(_contrast(c.dim, c.hover(c.fill, c.fill2)), greaterThanOrEqualTo(4.5));
    }
  });
}
