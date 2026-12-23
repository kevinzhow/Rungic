// Android (docs/123 “Android：系统通话与常驻”): calls go to Android's call system through the same
// `calls` report as CallKit's, Telecom's hold and resume come back as `release` and `takeOver`;
// staying connected in the background is asked once (BackgroundCare) and kept under 设置.

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/background_care.dart';
import 'package:rungic_link_desktop/src/app/call_center.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/platform/native.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/settings_page.dart';

import 'capabilities_test.dart' show press, recordNativeCalls, settle;
import 'support/fake_services.dart';

/// The native channel answering `backgroundInfo` with [info]; every call recorded.
List<String> answerBackground(Map<String, Object?> Function() info) {
  final methods = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel('rungic_link/native'), (call) async {
    methods.add(call.method);
    return call.method == 'backgroundInfo' ? info() : null;
  });
  return methods;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: desktop.rungic-link-android-client/E7
  test('Android shows calls through the system and cares for the background; the Mac and iPhone do not', () {
    const android = LinkCapabilities.android;
    expect([android.systemCallUi, android.backgroundCare], [true, true]);
    expect(android.pushes, isFalse);
    expect([LinkCapabilities.macos.backgroundCare, LinkCapabilities.ios.backgroundCare], [false, false]);
  });

  // covers: desktop.rungic-link-android-client/E7
  test('a SIM call holding a Link call gives its sound back to the phone; resuming takes it again', () async {
    final sent = recordNativeCalls();
    final link = FakeLink(identity: testIdentity());
    final calls = CallCenter(link, QuietNative(), systemCallUi: true);
    addTearDown(calls.dispose);
    final ringing = {'id': 'c1', 'number': '10086', 'direction': 'in', 'state': 'ringing', 'since': 1700000000000};
    link.emit(Event('call.state', {'calls': [ringing]}));
    await settle();
    // No notification from Dart: the native half posts the ringing call with Telecom's.
    expect(sent.where((c) => c.$2 == 'notify'), isEmpty);
    expect(((sent.lastWhere((c) => c.$2 == 'calls').$3 as Map)['calls'] as List).single, containsPair('here', false));

    await press('answer', 'c1');
    await settle();
    expect(calls.waitingForAudio('c1'), isTrue);

    // Telecom's onSetInactive (a SIM call answered): Telecom's call is reported not here any more.
    await press('release', 'c1');
    await settle();
    expect(calls.waitingForAudio('c1'), isFalse);
    expect(((sent.lastWhere((c) => c.$2 == 'calls').$3 as Map)['calls'] as List).single, containsPair('here', false));
    expect(link.requests.where((r) => r.$1 == 'call.hangup'), isEmpty, reason: 'held, not hung up');

    // Resumed (onSetActive): the sound is wanted here again.
    await press('takeOver', 'c1');
    await settle();
    expect(calls.waitingForAudio('c1'), isTrue);
  });

  // covers: desktop.rungic-link-android-client/E7
  test('a release for a call whose sound is elsewhere changes nothing', () async {
    recordNativeCalls();
    final link = FakeLink(identity: testIdentity());
    final calls = CallCenter(link, QuietNative(), systemCallUi: true);
    addTearDown(calls.dispose);
    link.emit(const Event('call.state', {
      'calls': [{'id': 'c1', 'number': '10086', 'direction': 'out', 'state': 'dialing'}, {'id': 'c2', 'number': '10010', 'direction': 'in', 'state': 'ringing'}],
    }));
    await settle();
    await calls.takeOver('c1');
    await press('release', 'c2');
    await settle();
    expect(calls.waitingForAudio('c1'), isTrue);
  });

  group('BackgroundCare', () {
    late FakeLink link;
    late bool onScreen;
    late Map<String, Object?> info;
    late List<String> methods;

    setUp(() {
      link = FakeLink(identity: testIdentity());
      onScreen = true;
      info = {'batteryExempt': false, 'prompted': false, 'autostart': null};
      methods = answerBackground(() => info);
    });

    Future<BackgroundCare> care() async {
      final care = BackgroundCare(link, NativeBridge(), onScreen: () => onScreen);
      addTearDown(care.dispose);
      await settle();
      return care;
    }

    // covers: desktop.rungic-link-android-client/E8
    test('asks once, while the phone is online and Link is on screen', () async {
      final background = await care();
      expect(background.wantsPrompt, isTrue);
      expect(background.takePrompt(), isTrue);
      expect(background.takePrompt(), isFalse);
      expect(methods, contains('backgroundPrompted'));

      await background.allow();
      expect(methods.sublist(methods.length - 2), ['backgroundPrompted', 'backgroundAsk']);
    });

    // covers: desktop.rungic-link-android-client/E8
    test('does not ask when exempt already, asked before, offline or not on screen', () async {
      info = {'batteryExempt': true, 'prompted': false};
      expect((await care()).wantsPrompt, isFalse);
      info = {'batteryExempt': false, 'prompted': true};
      expect((await care()).wantsPrompt, isFalse);
      info = {'batteryExempt': false, 'prompted': false};
      onScreen = false;
      expect((await care()).wantsPrompt, isFalse);
      onScreen = true;
      link.setStatus(LinkStatus.offline);
      final background = await care();
      expect(background.wantsPrompt, isFalse);
      // The phone comes online: now it asks (the shell listens).
      var told = 0;
      background.addListener(() => told++);
      link.setStatus(LinkStatus.online);
      expect(told, 1);
      expect(background.wantsPrompt, isTrue);
    });

    // covers: desktop.rungic-link-android-client/E8
    testWidgets('设置 › 后台运行 says whether Link may stay connected, and where the autostart switch is', (tester) async {
      tester.view.physicalSize = const Size(390, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final base = fakeServices(capabilities: LinkCapabilities.android);
      info = {'batteryExempt': false, 'prompted': true, 'autostart': 'ColorOS 还要在应用信息里打开“耗电管理”'};
      methods = answerBackground(() => info);
      final background = BackgroundCare(base.link, base.native, onScreen: () => true);
      addTearDown(background.dispose);
      final services = Services(identity: base.identity, link: base.link, native: base.native, discovery: base.discovery,
                                sms: base.sms, calls: base.calls, capabilities: LinkCapabilities.android, background: background);
      await tester.pumpWidget(RungicLinkApp(services: services, home: SettingsPage(services: services)));
      await tester.runAsync(settle);
      await tester.pump();
      expect(find.text('后台运行'), findsOneWidget);
      expect(find.text('去允许'), findsOneWidget);
      expect(find.textContaining('ColorOS'), findsOneWidget);
      await tester.tap(find.text('不受电池优化限制'));
      await tester.runAsync(settle);
      expect(methods, contains('backgroundAsk'));

      info = {'batteryExempt': true, 'prompted': true};
      await tester.runAsync(background.refresh);
      await tester.pump();
      expect(find.text('已允许'), findsOneWidget);
      expect(find.text('自启动'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    // covers: desktop.rungic-link-mac/E8
    testWidgets('no 后台运行 on a Mac', (tester) async {
      final services = fakeServices();
      await tester.pumpWidget(RungicLinkApp(services: services, home: SettingsPage(services: services)));
      await tester.pump();
      expect(find.text('后台运行'), findsNothing);
    });
  });
}
