// Nothing the person needs is cut off at the window sizes Link really has (docs/123 “界面”): the
// main window opens at 1100×720 content (1100×752 with the title bar, real-3.png on the Mac mini,
// 2026-12-22) and shrinks to 960×640. A row half under the 拨打 button there was missed by
// renders taken at a larger size, so these check every control's box against every clip above it.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/rungic/rungic.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';

import 'support/fake_services.dart';

/// Controls under [scope] that are not wholly visible: cut by a scroll view, a clip or the window.
List<String> clipped(WidgetTester tester, Finder scope) {
  final window = Offset.zero & (tester.view.physicalSize / tester.view.devicePixelRatio);
  final found = <String>[];
  for (final type in [RListRow, RPrimaryButton, RField, RDialPad, RCallPanel, RSectionLabel, RNote]) {
    for (final element in find.descendant(of: scope, matching: find.byType(type)).evaluate()) {
      final box = element.renderObject! as RenderBox;
      final rect = MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size);
      var visible = window;
      RenderObject child = box;
      for (var parent = box.parent; parent != null; child = parent, parent = parent.parent) {
        final clip = parent.describeApproximatePaintClip(child);
        if (clip != null) visible = visible.intersect(MatrixUtils.transformRect(parent.getTransformTo(null), clip));
      }
      final room = visible.inflate(0.5);
      if (!room.contains(rect.topLeft) || !room.contains(rect.bottomRight)) {
        final words = find.descendant(of: find.byElementPredicate((e) => e == element), matching: find.byType(Text))
            .evaluate().map((e) => (e.widget as Text).data).whereType<String>().take(2).join(' ');
        found.add('$type「$words」 $rect, visible $visible');
      }
    }
  }
  return found;
}

const _accounts = {'accounts': [{'id': '1', 'label': '中国电信'}, {'id': '3', 'label': '中国移动'}]};

void main() {
  // The content sizes: the default window, the same with its title bar counted, the smallest.
  for (final size in const [Size(1100, 720), Size(1100, 752), Size(960, 640)]) {
    final name = '${size.width.toInt()}x${size.height.toInt()}';

    // covers: desktop.rungic-link-mac/E8
    testWidgets('电话 at $name: number, keys, SIM and 拨打 all in view', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final services = fakeServices(fixtures: {'call.status': {'calls': const [], ..._accounts}});
      await tester.pumpWidget(RungicLinkApp(services: services, home: LinkShell(services: services, initial: Section.calls)));
      await services.calls.refresh();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('拨打'), findsOneWidget);
      expect(clipped(tester, find.byKey(const ValueKey('calls-side'))), isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    // covers: desktop.rungic-link-mac/E8
    testWidgets('电话 at $name: the call card in view', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final since = DateTime.now().subtract(const Duration(minutes: 4)).millisecondsSinceEpoch;
      final services = fakeServices(fixtures: {
        'call.status': {
          'calls': [{'id': 'c1', 'number': '+86 138 0013 8000', 'direction': 'out', 'state': 'active', 'since': since}],
          ..._accounts,
        },
      });
      services.native.callAudio
        ..microphone = true
        ..started = const {'voiceProcessing': true, 'auto': true};
      await tester.pumpWidget(RungicLinkApp(services: services, home: LinkShell(services: services, initial: Section.calls)));
      await services.calls.refresh();
      services.calls.audio = FakeCallAudio('c1');
      services.calls.notifyListeners();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('回声消除'), findsOneWidget);
      expect(clipped(tester, find.byKey(const ValueKey('calls-side'))), isEmpty);
      services.calls.audio = null;
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    });
  }

  // covers: desktop.rungic-link-mac/E8
  testWidgets('the phone header shows a name, never the gateway\'s hex hostname', (tester) async {
    final services = fakeServices(device: const DeviceStatus(battery: 82, network: 'wifi'), phoneName: '875835dc9f84');
    await tester.pumpWidget(RungicLinkApp(services: services, home: LinkShell(services: services)));
    await tester.pump();
    expect(find.text('我的手机'), findsOneWidget);
    expect(find.textContaining('875835dc9f84'), findsNothing);
    expect(phoneName('G100'), 'G100');
    expect(phoneName(''), '我的手机');
    expect(phoneName(null), '我的手机');
    expect(phoneName('7e4ca9dbc0936b01'), '我的手机');
  });
}
