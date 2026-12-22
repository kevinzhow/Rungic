// A fill that fades in or out under the pointer never passes outside its two ends. Kevin saw the
// sidebar flash under a moving pointer (2026-12-22): hover fades went to and from transparent
// black, and Color.lerp mixes the colour channels too, so a nav item on the light side went
// 247 → 184 → 240 within its 100 ms (and back on leaving). Frame by frame, at 8 ms, light and dark.

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/rungic/rungic.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';

import 'support/fake_services.dart';

/// What [item]'s fill shows over [ground], per 8-bit channel.
List<int> _shown(WidgetTester tester, Finder item, Color ground) {
  final box = tester.renderObject<RenderDecoratedBox>(find.descendant(of: item, matching: find.byType(DecoratedBox)).first);
  final fill = (box.decoration as BoxDecoration).color!;
  int over(double top, double under) => ((top * fill.a + under * (1 - fill.a)) * 255).round();
  return [over(fill.r, ground.r), over(fill.g, ground.g), over(fill.b, ground.b)];
}

List<int> _rgb(Color c) => [(c.r * 255).round(), (c.g * 255).round(), (c.b * 255).round()];

void main() {
  for (final brightness in Brightness.values) {
    final colors = brightness == Brightness.light ? rungicLight : rungicDark;

    // covers: desktop.rungic-link-mac/E8
    testWidgets('sidebar hover (${brightness.name}): each frame between the side colour and the hover fill', (tester) async {
      tester.view.physicalSize = const Size(1100, 720);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final services = fakeServices();
      await tester.pumpWidget(RungicLinkApp(services: services, home: LinkShell(services: services, initial: Section.sms)));
      await tester.pump(const Duration(milliseconds: 400));

      final items = {for (final label in ['电话', '远程桌面']) label: find.ancestor(of: find.text(label), matching: find.byType(RNavItem))};
      final hover = colors.hover(colors.side, colors.fill2);
      final low = [for (var i = 0; i < 3; i++) [_rgb(colors.side)[i], _rgb(hover)[i]].reduce((a, b) => a < b ? a : b) - 1];
      final high = [for (var i = 0; i < 3; i++) [_rgb(colors.side)[i], _rgb(hover)[i]].reduce((a, b) => a > b ? a : b) + 1];
      final outside = <String>[];
      var hovered = <String>{};
      Future<void> frames(String step) async {
        for (var f = 0; f < 16; f++) {
          await tester.pump(const Duration(milliseconds: 8));
          for (final MapEntry(key: label, value: item) in items.entries) {
            final shown = _shown(tester, item, colors.side);
            if (shown[0] != _rgb(colors.side)[0]) hovered.add(label);
            if ([for (var i = 0; i < 3; i++) shown[i] < low[i] || shown[i] > high[i]].contains(true)) {
              outside.add('$step $label frame $f: $shown');
            }
          }
        }
      }

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(1000, 700));
      await tester.pump();
      await mouse.moveTo(tester.getCenter(items['电话']!));
      await frames('onto 电话');
      expect(_shown(tester, items['电话']!, colors.side), _rgb(hover), reason: 'hover shows');
      await mouse.moveTo(tester.getCenter(items['远程桌面']!));
      await frames('电话 to 远程桌面');
      await mouse.moveTo(const Offset(1000, 700));
      await frames('away');
      expect(hovered, {'电话', '远程桌面'}, reason: 'both faded in');
      expect(outside, isEmpty);
      await mouse.removePointer();
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  }

  // covers: desktop.rungic-link-mac/E8
  test('clear is the colour at alpha 0, never transparent black', () {
    expect(rungicClear(rungicLight.fill2), rungicLight.fill2.withAlpha(0));
    expect(rungicClear(rungicLight.fill2).g, rungicLight.fill2.g);
  });
}
