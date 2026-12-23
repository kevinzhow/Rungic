// Link's Rungic components keep the QML components' states (docs/87, docs/102), and the pages say
// what Kevin asked for (docs/123 “界面：Rungic 设计系统”).

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/store.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/calls_page.dart';
import 'package:rungic_link_desktop/src/ui/rungic/rungic.dart';
import 'package:rungic_link_desktop/src/ui/settings_page.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';
import 'package:rungic_link_desktop/src/ui/sim_choice.dart';

import 'support/fake_services.dart';

Widget _host(Widget child, {Brightness brightness = Brightness.light}) => MediaQuery(
  data: MediaQueryData(platformBrightness: brightness),
  child: Directionality(
    textDirection: TextDirection.ltr,
    // Tab traversal and Enter come from WidgetsApp's shortcuts and actions.
    child: Shortcuts(
      shortcuts: WidgetsApp.defaultShortcuts,
      child: Actions(
        actions: WidgetsApp.defaultActions,
        // Key events reach the shortcuts from the focused node; start with one under them.
        child: FocusScope(
          autofocus: true,
          child: RungicTheme(
            tokens: brightness == Brightness.dark ? RungicTokens.darkTokens : RungicTokens.lightTokens,
            child: Center(child: SizedBox(width: 360, child: child)),
          ),
        ),
      ),
    ),
  ),
);

/// The fill a row (or nav item) is heading to: its AnimatedContainer's decoration.
Color? _fill(WidgetTester tester, Finder of) {
  final box = tester.widget<AnimatedContainer>(find.descendant(of: of, matching: find.byType(AnimatedContainer)).first);
  return (box.decoration as BoxDecoration?)?.color;
}

void main() {
  // covers: desktop.rungic-link-mac/E8
  testWidgets('a row keeps its pressed fill 150 ms after a quick tap (docs/102)', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _host(
        RListGroup(
          children: [RListRow(title: '麦克风测试', onTap: () => taps++)],
        ),
      ),
    );
    final row = find.byType(RListRow);
    expect(_fill(tester, row), rungicClear(rungicLight.fill2));
    await tester.tap(row);
    await tester.pump();
    expect(taps, 1);
    expect(_fill(tester, row), rungicLight.fill2);
    await tester.pump(const Duration(milliseconds: 140));
    expect(_fill(tester, row), rungicLight.fill2);
    await tester.pump(const Duration(milliseconds: 20));
    expect(_fill(tester, row), rungicClear(rungicLight.fill2));
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('a row that cannot be tapped has no pressed state; a disabled one is dim', (tester) async {
    await tester.pumpWidget(
      _host(
        RListGroup(
          children: const [
            RListRow(title: '端口', value: '47390'),
            RListRow(title: '关', enabled: false),
          ],
        ),
      ),
    );
    await tester.tap(find.text('端口'));
    await tester.pump();
    expect(_fill(tester, find.byType(RListRow).first), rungicClear(rungicLight.fill2));
    expect(tester.widget<Text>(find.text('关')).style!.color, rungicLight.dim);
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('ChoiceRow is a radio button; ToggleRow flips on a tap of the row', (tester) async {
    final semantics = tester.ensureSemantics();
    var chosen = 'a';
    var on = false;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => _host(
          Column(
            children: [
              RListGroup(
                children: [
                  RChoiceRow(title: '中国电信', checked: chosen == 'a', onTap: () => setState(() => chosen = 'a')),
                  RChoiceRow(title: '中国移动', checked: chosen == 'b', onTap: () => setState(() => chosen = 'b')),
                ],
              ),
              RListGroup(
                children: [RToggleRow(title: '回声消除', value: on, onChanged: (v) => setState(() => on = v))],
              ),
            ],
          ),
        ),
      ),
    );
    expect(
      tester.getSemantics(find.byType(RChoiceRow).first),
      matchesSemantics(
        label: '中国电信',
        isButton: true,
        hasCheckedState: true,
        isChecked: true,
        isInMutuallyExclusiveGroup: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
        isFocusable: true,
      ),
    );
    await tester.tap(find.text('中国移动'));
    await tester.pump();
    expect(chosen, 'b');
    await tester.tap(find.text('回声消除'));
    await tester.pump();
    expect(on, isTrue);
    expect(
      tester.getSemantics(find.byType(RToggleRow)),
      matchesSemantics(
        label: '回声消除',
        isButton: true,
        hasToggledState: true,
        isToggled: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
        isFocusable: true,
      ),
    );
    // The switch is strong when on.
    final track = tester.widget<AnimatedContainer>(
      find.descendant(of: find.byType(RToggle), matching: find.byType(AnimatedContainer)),
    );
    expect((track.decoration! as BoxDecoration).color, rungicLight.strong);
    await tester.pump(const Duration(milliseconds: 300));
    semantics.dispose();
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('primary buttons are strong; disabled ones fill2 with dim ink, no green anywhere', (tester) async {
    for (final brightness in Brightness.values) {
      final c = brightness == Brightness.dark ? rungicDark : rungicLight;
      await tester.pumpWidget(
        _host(
          const Column(
            children: [
              RPrimaryButton(label: '拨打', onPressed: null),
              RPrimaryButton(label: '连接', onPressed: _noop),
            ],
          ),
          brightness: brightness,
        ),
      );
      final boxes = tester
          .widgetList<AnimatedContainer>(
            find.descendant(of: find.byType(RPrimaryButton), matching: find.byType(AnimatedContainer)),
          )
          .toList();
      expect((boxes[0].decoration! as BoxDecoration).color, c.fill2);
      expect(tester.widget<Text>(find.text('拨打')).style!.color, c.dim);
      expect((boxes[1].decoration! as BoxDecoration).color, c.strong);
      expect(tester.widget<Text>(find.text('连接')).style!.color, c.strongInk);
    }
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('Tab shows the focus ring (link, outside the shape); Enter activates', (tester) async {
    var pressed = 0;
    await tester.pumpWidget(_host(RPrimaryButton(label: '一致', onPressed: () => pressed++)));
    bool ring() => tester
        .widgetList<CustomPaint>(find.descendant(of: find.byType(RPrimaryButton), matching: find.byType(CustomPaint)))
        .any((p) => p.foregroundPainter is FocusRingPainter);
    expect(ring(), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(ring(), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(pressed, 1);
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('a progress bar fills its share of the track', (tester) async {
    await tester.pumpWidget(_host(const RProgress(value: 0.5)));
    final fill = find.descendant(of: find.byType(RProgress), matching: find.byType(DecoratedBox));
    expect(tester.getSize(fill), const Size(180, RungicTokens.progressHeight));
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('the SIM choice: one row, a ChoiceSheet with the default SIM by name', (tester) async {
    tester.view.physicalSize = const Size(1100, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const accounts = [VoiceAccount(id: '1', label: '中国电信'), VoiceAccount(id: '3', label: '中国移动')];
    final chosen = <String?>[];
    Widget choice(List<Sim> sims, String? value) {
      final services = fakeServices();
      return RungicLinkApp(
        services: services,
        home: Center(child: SizedBox(width: 320, child: SimChoice(accounts: accounts, sims: sims, value: value, onChanged: chosen.add))),
      );
    }

    await tester.pumpWidget(choice(const [Sim(subscription: 1, label: '中国电信'), Sim(subscription: 3, label: '中国移动', defaultVoice: true)], null));
    expect(find.byType(RChoiceRow), findsNothing);
    expect(find.widgetWithText(RListRow, '用哪张卡'), findsOneWidget);
    expect(find.text('默认（中国移动）'), findsOneWidget);
    await tester.tap(find.text('用哪张卡'));
    await tester.pumpAndSettle();
    expect(find.text('用哪张卡打'), findsOneWidget);
    expect(find.byType(RChoiceRow), findsNWidgets(3));
    expect(tester.widget<RChoiceRow>(find.widgetWithText(RChoiceRow, '默认（中国移动）')).checked, isTrue);
    await tester.tap(find.widgetWithText(RChoiceRow, '中国电信'));
    await tester.pump();
    expect(chosen, ['1']);
    // Marked at once, closed normal + quick later (ChoiceSheet.qml).
    expect(tester.widget<RChoiceRow>(find.widgetWithText(RChoiceRow, '中国电信')).checked, isTrue);
    await tester.pumpAndSettle();
    expect(find.byType(RChoiceRow), findsNothing);

    // The gateway sends no sims yet: the phone's own setting decides, and the sheet says so.
    await tester.pumpWidget(choice(const [], '3'));
    expect(find.text('中国移动'), findsOneWidget);
    await tester.tap(find.text('用哪张卡'));
    await tester.pumpAndSettle();
    expect(find.text('手机的默认卡'), findsOneWidget);
    expect(find.text('按手机设置里选的卡'), findsOneWidget);
    // Esc closes it without choosing.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(RChoiceRow), findsNothing);
    expect(chosen, ['1']);
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('the call card: two sound choices, 回声消除 a switch row, no mute, keys on demand', (tester) async {
    tester.view.physicalSize = const Size(1100, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final since = DateTime.now().subtract(const Duration(minutes: 4, seconds: 12));
    final services = fakeServices(
      fixtures: {
        'call.status': {
          'calls': [
            {
              'id': 'c1',
              'number': '138 0013 8000',
              'direction': 'in',
              'state': 'active',
              'since': since.millisecondsSinceEpoch,
            },
          ],
          'accounts': const [],
        },
      },
    );
    services.native.callAudio
      ..microphone = true
      ..started = const {'voiceProcessing': true, 'auto': true};
    await tester.pumpWidget(
      RungicLinkApp(
        services: services,
        home: CallsPage(services: services),
      ),
    );
    await tester.pump();
    services.calls.audio = FakeCallAudio('c1');
    services.calls.notifyListeners();
    await tester.pump();
    expect(find.text('138 0013 8000'), findsOneWidget);
    // Wall-clock time: under load the card can build a second later.
    final clock = RegExp(r'^04:1[23] · 来电$');
    expect(find.byWidgetPredicate((w) => w is Text && clock.hasMatch(w.data ?? '')), findsOneWidget);
    expect(find.widgetWithText(RChoiceRow, '在这台电脑上'), findsOneWidget);
    expect(find.widgetWithText(RChoiceRow, '在手机上'), findsOneWidget);
    expect(find.widgetWithText(RToggleRow, '回声消除'), findsOneWidget);
    expect(find.textContaining('静音'), findsNothing);
    expect(find.textContaining('测试语音'), findsNothing); // debug lives in 设置 › 调试
    expect(find.byType(RDialPad), findsNothing);
    await tester.tap(find.text('按键'));
    await tester.pump();
    expect(find.byType(RDialPad), findsOneWidget);
    services.calls.audio = null;
    await tester.pumpWidget(const SizedBox());
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('settings: 高级 and 调试 folded, plain words; no port or id until 高级 opens', (tester) async {
    tester.view.physicalSize = const Size(1100, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final services = fakeServices();
    await tester.pumpWidget(
      RungicLinkApp(
        services: services,
        home: SettingsPage(services: services),
      ),
    );
    await tester.pump();
    expect(find.text('高级'), findsOneWidget);
    expect(find.text('调试'), findsOneWidget);
    expect(find.text('连接端口'), findsNothing);
    expect(find.text('麦克风测试'), findsNothing);
    expect(find.textContaining('SwiftWire 组网名或 IP'), findsNothing);
    await tester.tap(find.text('高级'));
    await tester.pump();
    expect(find.text('连接端口'), findsOneWidget);
    expect(find.text('编号'), findsNWidgets(2));            // the phone's and this computer's
    await tester.tap(find.text('调试'));
    await tester.pump();
    expect(find.text('麦克风测试'), findsOneWidget);
    expect(find.text('用测试语音代替麦克风'), findsOneWidget);
  });

  // covers: desktop.rungic-link-mac/E3
  testWidgets('settings shows how the phone is reached, and changing the address is a choice made there', (tester) async {
    for (final (size, capabilities) in [(const Size(1100, 1400), LinkCapabilities.macos), (const Size(390, 844), LinkCapabilities.android)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final services = fakeServices(capabilities: capabilities);
      final link = services.link as FakeLink;
      await tester.pumpWidget(RungicLinkApp(services: services, home: SettingsPage(services: services)));
      await tester.pump();
      expect(find.text('连接方式'), findsOneWidget);
      expect(find.text('局域网 · 192.168.31.86'), findsOneWidget, reason: '$size');

      await tester.tap(find.text('高级'));
      await tester.pump();
      await tester.enterText(find.descendant(of: find.byWidgetPredicate((w) => w is RField && w.label == '换一个地址'), matching: find.byType(EditableText)), '10.77.0.26');
      await tester.pump();
      await tester.ensureVisible(find.widgetWithText(RPillButton, '改用这个地址'));
      await tester.tap(find.widgetWithText(RPillButton, '改用这个地址'));
      await tester.pump();
      expect(link.chosen, [const PhoneAddress('10.77.0.26', LinkRoute.mesh)]);
      expect(find.text('SwiftWire 组网 · 10.77.0.26'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });

  // covers: desktop.rungic-link-android-client/E5
  testWidgets('a pairing under way keeps the app on the network in the background, until the attempt ends', (tester) async {
    // Android 15+ cuts a background app without a foreground service off the network and destroys
    // its sockets (seen on the emulator: blocked=APP_BACKGROUND, the gateway's pairing ended 7 s
    // after Home). The foreground service runs while Dart's `status` says paired.
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final services = fakeServices(status: LinkStatus.unpaired, capabilities: LinkCapabilities.android);
    final statuses = <Map<Object?, Object?>>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('rungic_link/native'), (call) async {
      if (call.method == 'status') statuses.add(call.arguments as Map<Object?, Object?>);
      return null;
    });
    // A phone that takes the connection and says nothing: the attempt stays under way.
    final server = (await tester.runAsync(() => ServerSocket.bind('127.0.0.1', 0)))!;
    final held = <Socket>[];
    server.listen(held.add);
    await tester.pumpWidget(RungicLinkApp(services: services));
    await tester.pump();
    expect(statuses.last['paired'], false);

    await tester.enterText(find.descendant(of: find.byWidgetPredicate((w) => w is RField && w.label == '手机地址'),
        matching: find.byType(EditableText)), '127.0.0.1:${server.port}');
    await tester.pump();
    await tester.tap(find.widgetWithText(RPrimaryButton, '连接'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    expect(statuses.last['paired'], true);
    expect(statuses.last['tooltip'], contains('正在配对'));

    // The phone goes away: the attempt ends, and with it the service.
    await tester.runAsync(() async {
      for (final socket in held) {
        socket.destroy();
      }
      await server.close();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    expect(statuses.last['paired'], false);
    expect(find.widgetWithText(RPrimaryButton, '连接'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('the panel and the sidebar: no 相册, no protocol words', (tester) async {
    tester.view.physicalSize = const Size(1100, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final services = fakeServices(device: const DeviceStatus(battery: 82, network: 'wifi'));
    await tester.pumpWidget(RungicLinkApp(services: services));
    await tester.pump();
    expect(find.text('短信'), findsOneWidget);
    expect(find.text('相册'), findsNothing);
    expect(find.textContaining('rl-media'), findsNothing);
    expect(find.textContaining('第二期'), findsNothing);
    expect(find.textContaining('局域网 · 电量 82%'), findsOneWidget);
    await tester.tap(find.text('电话'));
    await tester.pump();
    expect(find.byType(Sidebar), findsOneWidget);
    expect(find.byType(RNavItem), findsNWidgets(4));
    expect(tester.widget<RNavItem>(find.widgetWithText(RNavItem, '电话')).current, isTrue);
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('offline: the panel says so with 重试', (tester) async {
    final services = fakeServices(status: LinkStatus.offline);
    await tester.pumpWidget(RungicLinkApp(services: services));
    await tester.pump();
    expect(find.textContaining('手机不在线'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });
}

void _noop() {}
