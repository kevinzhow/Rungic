// MOCK, NOT WIRED: renders of the 添加手机 / switch-phone mock-ups (pair_mock.dart), light and dark,
// in the main window's default size (1100 × 720 inside, 1100 × 752 with the title bar) at 2×, with
// the same fonts and offscreen setup as test/screens_test.dart. Skipped unless RL_SHOTS names the
// output directory and RL_FONTS the fonts directory.
//
//   RL_SHOTS=out RL_FONTS=fonts flutter test test/mock_pair/pair_mock_shots_test.dart

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/rungic/rungic.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';

import '../support/fake_services.dart';
import 'pair_mock.dart';

final _out = Platform.environment['RL_SHOTS'];
final _fonts = Platform.environment['RL_FONTS'];
const _frame = ValueKey('frame');
const _window = Size(1100, 720);

Future<void> _family(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final file in files) {
    loader.addFont(Future.value(ByteData.sublistView(File('$_fonts/$file').readAsBytesSync())));
  }
  await loader.load();
}

Future<void> _shot(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_out/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    image.dispose();
  });
}

Map<String, Object?> _sms(Object id, String address, String text, Duration ago, {bool read = true}) => {
  'id': id, 'address': address, 'text': text, 'box': 'inbox', 'read': read, 'subscription': 1,
  'date': DateTime.now().subtract(ago).millisecondsSinceEpoch,
};

Map<String, Map<String, Object?>> _fixtures(bool newPhone) => {
  'sms.threads': {
    'threads': newPhone
        ? [
            {'address': '10000', 'last': _sms(9, '10000', '【中国电信】您的话费余额为 48.30 元。', const Duration(minutes: 30), read: false), 'count': 3, 'unread': 1},
            {'address': '+86 139 1234 5678', 'last': _sms(8, '+86 139 1234 5678', '明天上午十点开会，别忘了。', const Duration(hours: 5)), 'count': 4, 'unread': 0},
          ]
        : [
            {'address': '10086', 'last': _sms(41, '10086', '【中国移动】您本月套餐内通用流量已使用 80%，剩余 4.1 GB。', const Duration(minutes: 12), read: false), 'count': 14, 'unread': 2},
            {'address': '+86 138 0013 8000', 'last': _sms(40, '+86 138 0013 8000', '好的，晚上七点楼下见。', const Duration(hours: 3)), 'count': 6, 'unread': 0},
          ],
  },
  'sms.list': {'messages': const []},
  'call.status': {'calls': const [], 'accounts': const []},
};

void main() {
  final skip = _out == null || _fonts == null;

  setUpAll(() async {
    if (skip) return;
    Directory(_out!).createSync(recursive: true);
    await _family('Noto Sans', ['NotoSans-Regular.ttf', 'NotoSans-Bold.ttf']);
    await _family('Noto Sans CJK SC', ['NotoSansCJKsc-Regular.otf', 'NotoSansCJKsc-Medium.otf', 'NotoSansCJKsc-Bold.otf']);
    await _family('Noto Sans Mono', ['NotoSansMono-Regular.ttf', 'NotoSansMono-Bold.ttf']);
    RungicTokens.fontFamilyOverride = 'Noto Sans';
    RungicTokens.fontFallbackOverride = ['Noto Sans CJK SC'];
    RungicTokens.monoFamily = 'Noto Sans Mono';
  });

  for (final brightness in Brightness.values) {
    final look = brightness.name;

    Future<void> show(WidgetTester tester, Widget Function(Services s) build, {String phone = 'G100'}) async {
      tester.view.physicalSize = _window;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final services = fakeServices(fixtures: _fixtures(phone != 'G100'), device: mockOnline, phoneName: phone);
      await tester.pumpWidget(RepaintBoundary(key: _frame, child: RungicLinkApp(services: services, home: build(services))));
      await services.sms.refresh();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    }

    group('pair mock $look', () {
      testWidgets('1 phone menu', (tester) async {
        await show(tester, (s) => Stack(fit: StackFit.expand, children: [
          MockMainWindow(services: s, section: Section.sms, forcedHeader: RVisual.pressed),
          const MockPhoneMenu(current: 'G100', phones: [
            MockPhone('G100', '局域网 · 电量 82%'),
            MockPhone('G100 S', '不在线'),
          ]),
        ]));
        await _shot(tester, 'mac-1-menu-$look');
        await close(tester);
      }, skip: skip);

      testWidgets('2 choose', (tester) async {
        await show(tester, (s) => MockMainWindow(services: s, pane: const MockAddPhonePane(step: AddStep.choose, found: [
          MockFound('G100 S', '192.168.31.120'),
          MockFound('G100', '192.168.31.86', added: true),
        ])));
        await _shot(tester, 'mac-2-choose-$look');
        await close(tester);
      }, skip: skip);

      testWidgets('3 compare', (tester) async {
        await show(tester, (s) => MockMainWindow(services: s, pane: const MockAddPhonePane(step: AddStep.compare)));
        await _shot(tester, 'mac-3-compare-$look');
        await close(tester);
      }, skip: skip);

      testWidgets('4 waiting', (tester) async {
        await show(tester, (s) => MockMainWindow(services: s, pane: const MockAddPhonePane(step: AddStep.waiting)));
        await _shot(tester, 'mac-4-waiting-$look');
        await close(tester);
      }, skip: skip);

      testWidgets('5 paired, the new phone in use', (tester) async {
        await show(tester, (s) => MockMainWindow(services: s, section: Section.sms), phone: 'G100 S');
        await _shot(tester, 'mac-5-paired-$look');
        await close(tester);
      }, skip: skip);
    });
  }
}
