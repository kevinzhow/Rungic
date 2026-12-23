// Services for widget tests and the screen renders (test/screens_test.dart): a phone link that is
// online without a network, answering requests from fixtures; the real SMS and call centres on
// top of it; native channels answered with nothing.

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/call_center.dart';
import 'package:rungic_link_desktop/src/app/recent_calls.dart';
import 'package:rungic_link_desktop/src/app/sms_center.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/platform/discovery.dart';
import 'package:rungic_link_desktop/src/platform/native.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart';
import 'package:rungic_link_desktop/src/protocol/identity.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/store.dart';
import 'package:rungic_link_desktop/src/protocol/streams.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';

/// Native channels answer null (no menu bar, no notifications in a test).
void muteNativeChannels() {
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final name in ['rungic_link/native', 'rungic_link/android']) {
    messenger.setMockMethodCallHandler(MethodChannel(name), (call) async => null);
  }
}

/// Online (or [status]) with fixtures instead of a gateway.
class FakeLink extends PhoneLink {
  FakeLink({required super.identity, this.fixtures = const {}, this.statusNow = LinkStatus.online, this.deviceNow, this.grantsNow,
           this.nameNow = 'G100', this.answer, this.idNow = '7c41f09a2be8d3550a1c9e4f6b2d8a17c41f09a2be8d3550a1c9e4f6b2d8a1'})
      : super(store: PhoneStore(File('${Directory.systemTemp.path}/rl-ui-fake-phones.json')));

  /// op → its reply.
  final Map<String, Map<String, Object?>> fixtures;

  /// A phone that changes or fails: its reply (or throw) for a request, null for the fixture's.
  Map<String, Object?>? Function(String op, Map<String, Object?> params)? answer;
  LinkStatus statusNow;
  DeviceStatus? deviceNow;
  List<String>? grantsNow;

  /// What the gateway calls itself (its hostname when nothing is configured).
  final String nameNow;

  /// The phone's id (another one for a second phone).
  final String idNow;

  /// Every request asked, in order: (op, params).
  final requests = <(String, Map<String, Object?>)>[];
  final _events = StreamController<Event>.broadcast();

  @override
  LinkStatus get status => statusNow;

  @override
  PhoneRecord? get phone => statusNow == LinkStatus.unpaired
      ? null
      : PhoneRecord(
          id: idNow,
          name: nameNow,
          port: 47390,
          grants: ['sms', 'calls', 'desktop', 'android'],
          addresses: addressesNow,
        );

  /// The phone's one address (docs/123 §2), and each address chosen in 设置, in order.
  List<PhoneAddress> addressesNow = const [PhoneAddress('192.168.31.86', LinkRoute.lan)];
  final chosen = <PhoneAddress>[];

  @override
  Future<void> setAddress(PhoneAddress address) async {
    chosen.add(address);
    addressesNow = [address];
    notifyListeners();
  }

  @override
  DeviceStatus? get device => statusNow == LinkStatus.online ? deviceNow : null;

  @override
  Endpoint? get endpoint => statusNow == LinkStatus.online ? const Endpoint('192.168.31.86', 47390, route: LinkRoute.lan) : null;

  @override
  List<String> get grants => grantsNow ?? phone?.grants ?? const [];

  @override
  LinkError? get lastError => statusNow == LinkStatus.offline ? const LinkError('unavailable', '连不上 192.168.31.86') : null;

  @override
  Stream<Event> get events => _events.stream;

  /// The gateway pushes [event].
  void emit(Event event) => _events.add(event);

  @override
  Future<Map<String, Object?>> request(String op, [Map<String, Object?> params = const {}]) async {
    if (statusNow != LinkStatus.online) throw const LinkError('unavailable', '手机不在线');
    requests.add((op, params));
    return answer?.call(op, params) ?? fixtures[op] ?? const {};
  }

  /// How often [connectNow] was asked.
  int connectsAsked = 0;

  @override
  void connectNow() => connectsAsked++;

  /// The link goes [to] (listeners told, as PhoneLink does).
  void setStatus(LinkStatus to) {
    statusNow = to;
    notifyListeners();
  }
}

/// A call's sound “on this computer” for renders: only its id is ever read by the pages.
class FakeCallAudio implements CallAudio {
  FakeCallAudio(this.callId);

  @override
  final String callId;

  @override
  Future<void> stop() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// The call device that captures nothing.
class QuietNative extends NativeBridge {
  final _device = _QuietDevice();

  @override
  NativeCallAudio get callAudio => _device;
}

class _QuietDevice extends NativeCallAudio {
  @override
  Stream<Uint8List> start() => const Stream.empty();

  @override
  Future<int?> play(Uint8List pcm) async => null;

  @override
  Future<Map<String, Object?>> stats() async => const {};

  @override
  Future<void> stop() async {}
}

LinkIdentity? _identity;

/// One identity for every test (making one takes a moment).
LinkIdentity testIdentity() => _identity ??= LinkIdentity.generate();

/// Services over a [FakeLink]: the real centres, quiet native, a recent-calls list from [recents].
Services fakeServices({
  Map<String, Map<String, Object?>> fixtures = const {},
  LinkStatus status = LinkStatus.online,
  DeviceStatus? device,
  List<String>? grants,
  RecentCalls? recents,
  String phoneName = 'G100',
  LinkCapabilities capabilities = LinkCapabilities.macos,
}) {
  muteNativeChannels();
  final identity = testIdentity();
  final link = FakeLink(identity: identity, fixtures: fixtures, statusNow: status, deviceNow: device, grantsNow: grants, nameNow: phoneName);
  final native = QuietNative();
  final recent = recents ?? RecentCalls(null);
  return Services(
    identity: identity,
    link: link,
    native: native,
    discovery: LanDiscovery(),
    sms: SmsCenter(link, native),
    calls: CallCenter(link, native, recents: recent),
    capabilities: capabilities,
  );
}
