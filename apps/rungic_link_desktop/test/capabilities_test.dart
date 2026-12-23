// The iPhone's capabilities (lib/src/platform/capabilities.dart): no menu bar, drag and drop, key
// capture or file manager, and calls go to CallKit (`calls`) instead of notifications; on a Mac
// nothing changes.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/call_center.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/platform/native.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';

import 'support/fake_services.dart';

/// Every call Flutter makes on the two native channels, as (channel, method, arguments).
List<(String, String, Object?)> recordNativeCalls() {
  final calls = <(String, String, Object?)>[];
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final name in ['rungic_link/native', 'rungic_link/android']) {
    messenger.setMockMethodCallHandler(MethodChannel(name), (call) async {
      calls.add((name, call.method, call.arguments));
      return null;
    });
  }
  return calls;
}

/// The platform side presses a button (a notification's, or CallKit's).
Future<void> press(String action, String callId, {String? text}) async {
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  await messenger.handlePlatformMessage(
    'rungic_link/native',
    const StandardMethodCodec().encodeMethodCall(MethodCall('notificationAction', {
      'id': 'callkit-$callId',
      'action': action,
      'info': {'call': callId},
      'text': ?text,
    })),
    (_) {},
  );
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: desktop.rungic-link-ios-client/E1
  test('an iPhone shows calls on CallKit and has no menu bar, file drop, key capture or file manager', () {
    const ios = LinkCapabilities.ios;
    expect(ios.platform, 'ios');
    expect([ios.menuBar, ios.fileDrop, ios.keyCapture, ios.revealFiles], everyElement(isFalse));
    expect([ios.touchFirst, ios.systemCallUi], everyElement(isTrue));
    expect(ios.here, '这台设备');
    // Android shows calls through its own call system too (Telecom, test/android_calls_test.dart).
    expect([LinkCapabilities.macos.systemCallUi, LinkCapabilities.android.systemCallUi], [false, true]);
    // Pushes while away: APNs on the iPhone, FCM on Android (docs/125); the Mac stays connected.
    expect([ios.pushes, LinkCapabilities.macos.pushes, LinkCapabilities.android.pushes], [true, false, true]);
  });

  // covers: desktop.rungic-link-ios-client/E2
  test('on an iPhone a ringing call goes to CallKit, not a notification, and its buttons reach the phone', () async {
    final sent = recordNativeCalls();
    final link = FakeLink(identity: testIdentity());
    final calls = CallCenter(link, NativeBridge(), systemCallUi: true);
    addTearDown(calls.dispose);
    final ringing = {'id': 'c1', 'number': '10086', 'direction': 'in', 'state': 'ringing', 'since': 1700000000000};
    link.emit(Event('call.state', {'calls': [ringing]}));
    await settle();

    expect(sent.where((c) => c.$2 == 'notify'), isEmpty);
    expect(sent.lastWhere((c) => c.$2 == 'calls').$3, {
      'online': true,
      'seen': 0,
      'calls': [{'id': 'c1', 'number': '10086', 'state': 'ringing', 'incoming': true, 'here': false}],
    });

    // CallKit's 接听: the phone answers, and the call's sound is wanted here once it connects.
    await press('answer', 'c1');
    await settle();
    expect(link.requests.map((r) => r.$1), contains('call.answer'));
    expect(calls.waitingForAudio('c1'), isTrue);
    expect(((sent.lastWhere((c) => c.$2 == 'calls').$3 as Map)['calls'] as List).single, containsPair('here', true));

    // CallKit's keypad and 结束.
    await press('dtmf', 'c1', text: '5');
    await press('hangup', 'c1');
    await settle();
    expect(link.requests.where((r) => r.$1 == 'call.dtmf').single.$2, {'call': 'c1', 'digit': '5'});
    expect(link.requests.where((r) => r.$1 == 'call.hangup').single.$2, {'call': 'c1'});

    // The phone says the call is over: CallKit is told it has no live call.
    link.emit(const Event('call.state', {'calls': []}));
    await settle();
    expect(sent.lastWhere((c) => c.$2 == 'calls').$3, {'online': true, 'seen': 0, 'calls': <Object?>[]});
  });

  // covers: desktop.rungic-link-mac/E5
  test('on a Mac a ringing call is still a notification with 接听 and 挂断', () async {
    final sent = recordNativeCalls();
    final link = FakeLink(identity: testIdentity());
    final calls = CallCenter(link, NativeBridge());
    addTearDown(calls.dispose);
    link.emit(Event('call.state', {
      'calls': [{'id': 'c1', 'number': '10086', 'direction': 'in', 'state': 'ringing'}],
    }));
    await settle();
    expect(sent.where((c) => c.$2 == 'notify').single.$3, containsPair('kind', 'call'));
    expect(sent.where((c) => c.$2 == 'calls'), isEmpty);
  });
}
