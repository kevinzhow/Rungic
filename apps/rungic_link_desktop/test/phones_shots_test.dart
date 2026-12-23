// Renders of several phones on one device (docs/123 “几台手机”), light and dark: the sidebar's
// phone menu button, the menu (ChoiceSheet with 添加手机), 添加手机 beside the sidebar, a call on
// the phone not on view, and on a phone's width the 设置 row that opens the same menu. Offscreen
// with Noto fonts, as test/screens_test.dart; skipped unless RL_SHOTS and RL_FONTS are set.
//
//   RL_SHOTS=out RL_FONTS=fonts flutter test test/phones_shots_test.dart

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/call_center.dart';
import 'package:rungic_link_desktop/src/app/phones.dart';
import 'package:rungic_link_desktop/src/app/recent_calls.dart';
import 'package:rungic_link_desktop/src/app/sms_center.dart';
import 'package:rungic_link_desktop/src/app/system_calls.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/platform/discovery.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart' show LinkRoute;
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/store.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/rungic/rungic.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';

import 'support/fake_services.dart';

final _out = Platform.environment['RL_SHOTS'];
final _fonts = Platform.environment['RL_FONTS'];
const _frame = ValueKey('frame');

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

const _device = DeviceStatus(battery: 82, charging: false, network: 'wifi', sims: [
  Sim(subscription: 1, label: '中国电信', defaultSms: true, defaultVoice: true),
]);

const _threads = {
  'sms.threads': {
    'threads': [
      {'address': '10086', 'count': 3, 'unread': 1,
       'last': {'id': 4, 'address': '10086', 'text': '【中国移动】您本月套餐内通用流量已使用 80%。', 'date': 1766400000000, 'box': 'inbox', 'read': false}},
    ],
  },
  'call.status': {'calls': [], 'accounts': []},
};

/// Two phones: G100 on view (on the LAN), Pixel 9 (by a typed address), as the app builds them.
({Services services, FakeLink b}) _two(LinkCapabilities can) {
  muteNativeChannels();
  final native = QuietNative();
  final system = SystemCalls(native);
  late final Phones phones;
  final a = FakeLink(identity: testIdentity(), idNow: 'aa11' * 16, nameNow: 'G100', deviceNow: _device, fixtures: _threads);
  final b = FakeLink(identity: testIdentity(), idNow: 'bb22' * 16, nameNow: 'Pixel 9', deviceNow: _device, fixtures: _threads)
    ..addressesNow = const [PhoneAddress('10.77.0.31', LinkRoute.mesh)];
  PhoneSession session(FakeLink link) => PhoneSession(
    link: link,
    sms: SmsCenter(link, native, label: () => phones.labelFor(link)),
    calls: CallCenter(link, native, recents: RecentCalls(null), system: system, label: () => phones.labelFor(link)),
  );
  phones = Phones.fixed([session(a), session(b)]);
  return (services: Services(identity: testIdentity(), native: native, discovery: LanDiscovery(), phones: phones, capabilities: can), b: b);
}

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

    Future<({Services services, FakeLink b})> show(WidgetTester tester, Size size, Section section, LinkCapabilities can) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final t = _two(can);
      await tester.pumpWidget(RepaintBoundary(key: _frame, child: RungicLinkApp(services: t.services,
          home: LinkShell(services: t.services, initial: section))));
      await t.services.sms.refresh();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      return t;
    }

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    group('several phones $look', () {
      testWidgets('window: the phone menu, 添加手机, a call on the other phone', (tester) async {
        final t = await show(tester, const Size(1100, 720), Section.sms, LinkCapabilities.macos);
        await _shot(tester, 'phones-window-$look');
        await tester.tap(find.byType(PhoneMenuButton));
        await settle(tester);
        await _shot(tester, 'phones-menu-$look');
        await tester.tap(find.text('添加手机'));
        await settle(tester);
        await _shot(tester, 'phones-add-$look');
        await tester.tap(find.text('取消'));
        await settle(tester);
        t.b.emit(const Event('call.state', {'calls': [{'id': 'c1', 'number': '021 6888 1234', 'direction': 'in', 'state': 'ringing'}]}));
        await settle(tester);
        await _shot(tester, 'phones-other-ringing-$look');
        await tester.pumpWidget(const SizedBox());
      }, skip: skip);

      testWidgets('a phone: 设置 opens the same menu', (tester) async {
        await show(tester, const Size(390, 844), Section.settings, LinkCapabilities.android);
        await _shot(tester, 'phones-compact-settings-$look');
        await tester.tap(find.text('2 台手机'));
        await settle(tester);
        await _shot(tester, 'phones-compact-menu-$look');
        await tester.pumpWidget(const SizedBox());
      }, skip: skip);
    });
  }
}
