// The iPhone's pushes while away (lib/src/app/push_registration.dart, docs/125 §5): the tokens and
// sealing key go to the gateway on every connection, the background is told, and a VoIP push
// connects and asks the phone for its calls again so CallKit learns whether the call still rings.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/call_center.dart';
import 'package:rungic_link_desktop/src/app/push_registration.dart';
import 'package:rungic_link_desktop/src/platform/native.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';

import 'support/fake_services.dart';

const info = {
  'voipToken': 'ab12',
  'alertToken': 'cd34',
  'topic': 'com.kevinzhow.rungiclink',
  'environment': 'production',
  'sealKey': 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=',
  'away': false,
};

/// The native half: `pushInfo` gives [info] (null: no token yet), `pushWoken` gives [woken];
/// every call is recorded.
List<MethodCall> nativeWithPushes({Map<String, Object?>? Function()? give, Map<String, Object?>? woken}) {
  final calls = <MethodCall>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel('rungic_link/native'), (call) async {
    calls.add(call);
    return switch (call.method) {
      'pushInfo' => give == null ? info : give(),
      'pushWoken' => woken,
      _ => null,
    };
  });
  return calls;
}

/// The native half calls Flutter, and waits for the answer.
Future<void> fromNative(String method, [Object? arguments]) async {
  final reply = Completer<void>();
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
    'rungic_link/native',
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)),
    (_) => reply.complete(),
  );
  await reply.future;
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: desktop.rungic-link-push/E4
  test('an iPhone registers on every connection and says when it goes away and comes back', () async {
    final native = nativeWithPushes();
    final link = FakeLink(identity: testIdentity(), statusNow: LinkStatus.connecting);
    final bridge = NativeBridge();
    final calls = CallCenter(link, bridge, systemCallUi: true);
    final push = PushRegistration(link, bridge, calls);
    addTearDown(() {
      push.dispose();
      calls.dispose();
    });

    await fromNative('pushAway', {'away': true});            // not connected: nothing to tell
    expect(link.requests.where((r) => r.$1 == 'push.away'), isEmpty);

    link.setStatus(LinkStatus.online);
    await settle();
    expect(native.where((c) => c.method == 'pushInfo').single.arguments, {'device': link.identity.id});
    expect(link.requests.where((r) => r.$1 == 'push.register').single.$2, info);
    expect(push.registered, isTrue);

    await fromNative('pushAway', {'away': true});
    await fromNative('pushAway', {'away': false});
    expect([for (final r in link.requests.where((r) => r.$1 == 'push.away')) r.$2], [{'away': true}, {'away': false}]);

    // A new token, and a new connection: registered again each time.
    await fromNative('pushChanged');
    await settle();
    link.setStatus(LinkStatus.offline);
    link.setStatus(LinkStatus.online);
    await settle();
    expect(link.requests.where((r) => r.$1 == 'push.register'), hasLength(3));
  });

  // covers: desktop.rungic-link-push/E4
  test('without a token, or without calls and SMS granted, nothing is registered', () async {
    Map<String, Object?>? token;
    nativeWithPushes(give: () => token);
    final link = FakeLink(identity: testIdentity(), statusNow: LinkStatus.connecting, grantsNow: ['desktop']);
    final bridge = NativeBridge();
    final calls = CallCenter(link, bridge, systemCallUi: true);
    final push = PushRegistration(link, bridge, calls);
    addTearDown(() {
      push.dispose();
      calls.dispose();
    });
    link.setStatus(LinkStatus.online);
    await settle();
    link.grantsNow = ['sms'];
    await fromNative('pushChanged');                        // granted now, but no token yet
    await settle();
    expect(link.requests.where((r) => r.$1 == 'push.register'), isEmpty);
    token = info;
    await fromNative('pushChanged');
    await settle();
    expect(link.requests.where((r) => r.$1 == 'push.register'), hasLength(1));
  });

  // covers: desktop.rungic-link-push/E4
  test('a VoIP push connects, and only a list asked for after it may end its call on CallKit', () async {
    final native = nativeWithPushes();
    final ringing = {'id': 'c7', 'number': '10086', 'direction': 'in', 'state': 'ringing', 'since': 1700000000000};
    final link = FakeLink(identity: testIdentity(), fixtures: {
      'call.status': {'calls': [ringing], 'accounts': <Object?>[]},
    });
    final bridge = NativeBridge();
    final calls = CallCenter(link, bridge, systemCallUi: true);
    final push = PushRegistration(link, bridge, calls);
    addTearDown(() {
      push.dispose();
      calls.dispose();
    });
    Map<Object?, Object?> lastReport() => native.lastWhere((c) => c.method == 'calls').arguments as Map;

    // Still listed as online from before the app was suspended: an old list says 0.
    calls.notifyListeners();
    expect(lastReport(), containsPair('seen', 0));

    await fromNative('pushWake', {'call': 'c7', 'seq': 3});
    await settle();
    expect(link.connectsAsked, 1);
    expect(link.requests.where((r) => r.$1 == 'call.status'), hasLength(1));
    expect(lastReport(), allOf(containsPair('seen', 3), containsPair('online', true)));
    expect((lastReport()['calls'] as List).single, containsPair('id', 'c7'));

    // Woken while offline: asked once the link is back.
    link.setStatus(LinkStatus.offline);
    await fromNative('pushWake', {'call': 'c8', 'seq': 4});
    await settle();
    expect(link.requests.where((r) => r.$1 == 'call.status'), hasLength(1));
    calls.notifyListeners();
    expect(lastReport(), allOf(containsPair('seen', 3), containsPair('online', false)));
    link.setStatus(LinkStatus.online);
    await settle();
    expect(lastReport(), allOf(containsPair('seen', 4), containsPair('online', true)));
  });

  // covers: desktop.rungic-link-push/E4
  test('a VoIP push that launched the app, before Flutter listened, still counts for the first list', () async {
    final native = nativeWithPushes(woken: {'call': 'c9', 'seq': 2});
    final ringing = {'id': 'c9', 'number': '10086', 'direction': 'in', 'state': 'ringing', 'since': 1700000000000};
    final link = FakeLink(identity: testIdentity(), statusNow: LinkStatus.connecting, fixtures: {
      'call.status': {'calls': [ringing], 'accounts': <Object?>[]},
    });
    final bridge = NativeBridge();
    final calls = CallCenter(link, bridge, systemCallUi: true);
    final push = PushRegistration(link, bridge, calls);
    addTearDown(() {
      push.dispose();
      calls.dispose();
    });
    await settle();
    expect(native.where((c) => c.method == 'pushWoken'), hasLength(1));
    link.setStatus(LinkStatus.online);
    await settle();
    final report = native.lastWhere((c) => c.method == 'calls').arguments as Map;
    expect(report, allOf(containsPair('seen', 2), containsPair('online', true)));
  });

  // covers: desktop.rungic-link-push/E6
  test('an Android device registers its FCM token through the same flow, and its FCM wake is the VoIP wake', () async {
    const android = {
      'platform': 'android',
      'fcmToken': 'dQw4w9WgXcQ:APA91bFx',
      'topic': 'com.rungic.link',
      'sealKey': 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=',
      'away': false,
    };
    final native = nativeWithPushes(give: () => android);
    final ringing = {'id': 'in-7', 'number': '10086', 'direction': 'in', 'state': 'ringing', 'since': 1700000000000};
    final link = FakeLink(identity: testIdentity(), fixtures: {
      'call.status': {'calls': [ringing], 'accounts': <Object?>[]},
    });
    final bridge = NativeBridge();
    final calls = CallCenter(link, bridge, systemCallUi: true);
    final push = PushRegistration(link, bridge, calls);
    addTearDown(() {
      push.dispose();
      calls.dispose();
    });
    await fromNative('pushChanged');
    await settle();
    expect(link.requests.where((r) => r.$1 == 'push.register').last.$2, android);

    await fromNative('pushWake', {'call': 'in-7', 'seq': 1});
    await settle();
    expect(link.connectsAsked, 1);
    final report = native.lastWhere((c) => c.method == 'calls').arguments as Map;
    expect(report, allOf(containsPair('seen', 1), containsPair('online', true)));
    expect((report['calls'] as List).single, containsPair('id', 'in-7'));
  });
}
