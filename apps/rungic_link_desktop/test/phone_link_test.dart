// Keeping the paired phone connected (docs/123 §2, §5): racing its addresses, the port `hello`
// reports, reconnecting, following the LAN, forgetting.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/call_center.dart';
import 'package:rungic_link_desktop/src/app/sms_center.dart';
import 'package:rungic_link_desktop/src/platform/native.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart';
import 'package:rungic_link_desktop/src/protocol/identity.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/store.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';

import 'support/fake_gateway.dart';

final phone = LinkIdentity.generate();
final computer = LinkIdentity.generate();

/// A gateway that greets with `hello` reporting [reportedPort] (its own port by default) and
/// records what the computer sends.
class Phone {
  Phone._(this.server);

  static Future<Phone> start({LinkIdentity? identity, int? reportedPort, Map<String, Object?>? dialed}) async {
    late Phone running;
    final server = await FakeGateway.start(identity ?? phone, trusted: [computer], onConnection: (peer) async {
      if (peer.alpn == Alpn.audio) {
        final header = (await peer.next())!;
        running.audio.add(header);
        peer.raw = (_) {};
        peer.socket.add(encodeFrame({'ok': true, ...audioFormat}));
        return;
      }
      running.connections++;
      peer.send({'event': 'hello', 'v': 1, 'name': 'G100', 'port': reportedPort ?? running.port,
                 'grants': ['sms', 'calls', 'desktop'], 'device': {'battery': 76, 'network': 'wifi'}});
      await peer.forEach((frame) {
        running.received.add(frame);
        switch (frame['op']) {
          case 'device.status':
            peer.send({'id': frame['id'], 'ok': true, 'battery': 75});
          case 'sms.threads':
            peer.send({'id': frame['id'], 'ok': true, 'threads': [
              {'address': '10086', 'count': 1, 'unread': 1,
               'last': {'id': 7, 'address': '10086', 'text': '您的验证码是 4821', 'date': 1700000000000, 'box': 'inbox', 'read': false}},
            ]});
          case 'sms.list':
            peer.send({'id': frame['id'], 'ok': true, 'messages': [
              {'id': 7, 'address': '10086', 'text': '您的验证码是 4821', 'date': 1700000000000, 'box': 'inbox', 'read': false},
            ]});
          case 'call.status':
            peer.send({'id': frame['id'], 'ok': true, 'calls': running.calls,
                       'accounts': [{'id': '1', 'label': '中国电信'}, {'id': '3', 'label': '中国移动'}]});
          case 'call.dial' when dialed != null:
            peer.send({'id': frame['id'], 'ok': true, 'call': dialed});
          case 'sms.read':
            peer.send({'id': frame['id'], 'ok': true, 'read': (frame['ids']! as List).length});
          case 'call.dial' || 'sms.send':
            peer.send({'id': frame['id'], 'ok': true});
        }
      });
    });
    running = Phone._(server);
    addTearDown(server.close);
    return running;
  }

  final FakeGateway server;
  final received = <Map<String, Object?>>[];
  int connections = 0;
  List<Map<String, Object?>> calls = [
    {'id': 'c1', 'number': '10086', 'direction': 'out', 'state': 'active', 'since': 1700000000000},
  ];

  /// The headers of the call-audio streams the computer opened (§6).
  final audio = <Map<String, Object?>>[];

  int get port => server.port;

  void push(Map<String, Object?> event) {
    for (final peer in server.peers) {
      if (!peer.closed.isCompleted) peer.send(event);
    }
  }

  void dropAll() {
    for (final peer in server.peers) {
      peer.socket.destroy();
    }
  }
}

Future<(PhoneLink, PhoneStore)> link(List<PhoneRecord> records, {ValueListenable<List<PhoneAdvert>>? adverts}) async {
  final folder = await Directory.systemTemp.createTemp('rungic-link-test-');
  addTearDown(() => folder.delete(recursive: true));
  final store = PhoneStore(File('${folder.path}/phones.json'));
  await store.save(records);
  final link = PhoneLink(
    identity: computer,
    store: store,
    adverts: adverts,
    retryDelays: const [Duration(milliseconds: 100)],
    headStart: const Duration(milliseconds: 300),
  );
  addTearDown(link.dispose);
  return (link, store);
}

PhoneRecord record({List<PhoneAddress> addresses = const [], int? port}) =>
    PhoneRecord(id: phone.id, name: 'G100', addresses: addresses, port: port);

Future<void> until(bool Function() condition, {Duration timeout = const Duration(seconds: 10)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) throw TimeoutException('condition not met');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  // covers: desktop.rungic-link-mac/E3
  test('connects, reads hello and stores the port it reports', () async {
    final running = await Phone.start(reportedPort: 47391);
    final (phoneLink, store) = await link([record(addresses: [const PhoneAddress('127.0.0.1', LinkRoute.manual)], port: running.port)]);
    await phoneLink.start();
    await until(() => phoneLink.status == LinkStatus.online);
    expect(phoneLink.hello?.port, 47391);
    expect(phoneLink.device?.battery, 76);
    expect((await store.load()).single.port, 47391);

    expect((await phoneLink.request('device.status'))['battery'], 75);
    running.push({'event': 'device.status', 'device': {'battery': 40, 'network': 'cellular'}});
    final call = phoneLink.events.firstWhere((e) => e.name == 'call.state');
    running.push({'event': 'call.state', 'calls': []});
    await call;
    expect(phoneLink.device?.battery, 40);
  });

  // covers: desktop.rungic-link-mac/E3
  test('reconnects when the connection ends', () async {
    final running = await Phone.start();
    final (phoneLink, _) = await link([record(addresses: [const PhoneAddress('127.0.0.1', LinkRoute.manual)], port: running.port)]);
    await phoneLink.start();
    await until(() => phoneLink.status == LinkStatus.online);
    running.dropAll();
    await until(() => phoneLink.status != LinkStatus.online);
    await until(() => phoneLink.status == LinkStatus.online);
    expect(running.connections, 2);
  });

  // covers: desktop.rungic-link-mac/E3
  test('follows the phone to a new port seen on the LAN', () async {
    final before = await Phone.start();
    final adverts = ValueNotifier<List<PhoneAdvert>>([]);
    final (phoneLink, store) = await link(
      [record(addresses: [const PhoneAddress('127.0.0.1', LinkRoute.mesh)], port: before.port)],
      adverts: adverts,
    );
    await phoneLink.start();
    await until(() => phoneLink.status == LinkStatus.online);

    // The gateway restarts on another port: the stored one no longer answers.
    await before.server.close();
    final after = await Phone.start();
    await until(() => phoneLink.status == LinkStatus.offline);
    adverts.value = [PhoneAdvert(name: 'G100', idPrefix: phone.id.substring(0, 16), hosts: ['127.0.0.1'], port: after.port)];
    await until(() => phoneLink.status == LinkStatus.online);
    expect(phoneLink.endpoint, Endpoint('127.0.0.1', after.port));
    expect(phoneLink.endpoint?.route, LinkRoute.lan);
    expect((await store.load()).single.port, after.port);
  });

  // covers: desktop.rungic-link-mac/E3
  test('races the addresses: LAN goes first and an impostor never wins', () async {
    final lan = await Phone.start();
    final mesh = await Phone.start();
    final impostor = await Phone.start(identity: LinkIdentity.generate());
    final adverts = ValueNotifier([
      PhoneAdvert(name: 'G100', idPrefix: phone.id.substring(0, 16), hosts: ['127.0.0.1'], port: lan.port),
    ]);
    final (phoneLink, _) = await link([record(addresses: [const PhoneAddress('127.0.0.1', LinkRoute.mesh)], port: mesh.port)], adverts: adverts);
    await phoneLink.start();
    await until(() => phoneLink.status == LinkStatus.online);
    expect(phoneLink.endpoint?.route, LinkRoute.lan);
    expect(phoneLink.endpoint?.port, lan.port);

    // Only the impostor on the LAN: the mesh address wins after the head start.
    await phoneLink.forget();
    final (second, _) = await link(
      [record(addresses: [const PhoneAddress('127.0.0.1', LinkRoute.mesh)], port: mesh.port)],
      adverts: ValueNotifier([PhoneAdvert(name: 'G100', idPrefix: phone.id.substring(0, 16), hosts: ['127.0.0.1'], port: impostor.port)]),
    );
    await second.start();
    await until(() => second.status == LinkStatus.online);
    expect(second.endpoint, Endpoint('127.0.0.1', mesh.port));
  });

  // covers: desktop.rungic-link-mac/E3
  test('forgetting tells the phone and clears the record', () async {
    final running = await Phone.start();
    final (phoneLink, store) = await link([record(addresses: [const PhoneAddress('127.0.0.1', LinkRoute.manual)], port: running.port)]);
    await phoneLink.start();
    await until(() => phoneLink.status == LinkStatus.online);
    await phoneLink.forget();
    await until(() => running.received.isNotEmpty);
    expect(running.received.last, {'op': 'peer.forget'});
    expect(phoneLink.status, LinkStatus.unpaired);
    expect(await store.load(), isEmpty);
  });

  // covers: desktop.rungic-link-mac/E3
  test('forgetting the phone clears its messages and calls', () async {
    // Mac mini, 2026-12-21: after removing one phone and pairing another, the panel still showed
    // the first phone's last SMS until the new one answered.
    TestWidgetsFlutterBinding.ensureInitialized();
    final running = await Phone.start();
    final (phoneLink, _) = await link([record(addresses: [const PhoneAddress('127.0.0.1', LinkRoute.manual)], port: running.port)]);
    final native = NativeBridge();
    final sms = SmsCenter(phoneLink, native);
    final calls = CallCenter(phoneLink, native);
    addTearDown(sms.dispose);
    addTearDown(calls.dispose);
    await phoneLink.start();
    await until(() => sms.threads.isNotEmpty && calls.calls.isNotEmpty);
    await sms.open('10086');
    // Opening it marked its unread text read on the phone.
    await until(() => running.received.any((f) => f['op'] == 'sms.read'));
    expect(running.received.firstWhere((f) => f['op'] == 'sms.read')['ids'], [7]);

    await phoneLink.forget();
    expect(sms.threads, isEmpty);
    expect(sms.conversations, isEmpty);
    expect(calls.calls, isEmpty);
  });

  // covers: desktop.rungic-link-mac/E5
  test('the SIM chosen on the computer goes with a call and a message', () async {
    // G100, 2026-12-21: two SIMs, the default for SMS and calls is 中国电信; 10086 is 中国移动's.
    TestWidgetsFlutterBinding.ensureInitialized();
    final running = await Phone.start();
    final (phoneLink, _) = await link([record(addresses: [const PhoneAddress('127.0.0.1', LinkRoute.manual)], port: running.port)]);
    final native = NativeBridge();
    final sms = SmsCenter(phoneLink, native);
    final calls = CallCenter(phoneLink, native);
    addTearDown(sms.dispose);
    addTearDown(calls.dispose);
    await phoneLink.start();
    await until(() => calls.accounts.isNotEmpty);
    expect([for (final a in calls.accounts) (a.id, a.label)], [('1', '中国电信'), ('3', '中国移动')]);

    await calls.dial('10086', account: '3');
    expect(await sms.send('10086', 'CXYE', subscription: calls.accounts.last.subscription), isNull);
    expect(running.received.firstWhere((f) => f['op'] == 'call.dial'), allOf(containsPair('number', '10086'), containsPair('account', '3')));
    expect(running.received.firstWhere((f) => f['op'] == 'sms.send'),
           allOf(containsPair('to', '10086'), containsPair('text', 'CXYE'), containsPair('subscription', 3)));
  });

  // covers: desktop.rungic-link-mac/E4
  test('a call dialled here takes its sound once it connects, not while it dials', () async {
    // Mac mini, 2026-12-21: dialling showed "busy: requires-single-active-call". The phone hands a
    // call's sound over only while it is the one active call; the computer asked while it dialled.
    TestWidgetsFlutterBinding.ensureInitialized();
    final dialing = {'id': 'c2', 'number': '10086', 'direction': 'out', 'state': 'dialing', 'since': 1700000000000};
    final running = await Phone.start(dialed: dialing);
    running.calls = [];
    final (phoneLink, _) = await link([record(addresses: [const PhoneAddress('127.0.0.1', LinkRoute.manual)], port: running.port)]);
    final calls = CallCenter(phoneLink, _SilentNative());
    addTearDown(calls.dispose);
    await phoneLink.start();
    await until(() => phoneLink.status == LinkStatus.online);

    running.calls = [dialing];
    await calls.dial('10086');
    expect(calls.error, isNull);
    expect(calls.waitingForAudio('c2'), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(running.audio, isEmpty);

    running.calls = [{...dialing, 'state': 'active'}];
    running.push({'event': 'call.state', 'calls': running.calls});
    await until(() => running.audio.isNotEmpty);
    expect(running.audio.single['call'], 'c2');
    expect(calls.waitingForAudio('c2'), isFalse);
  });

  // covers: desktop.rungic-link-mac/E4
  test('switching the sound off before the call connects keeps it on the phone', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final dialing = {'id': 'c2', 'number': '10086', 'direction': 'out', 'state': 'dialing', 'since': 1700000000000};
    final running = await Phone.start(dialed: dialing);
    running.calls = [dialing];
    final (phoneLink, _) = await link([record(addresses: [const PhoneAddress('127.0.0.1', LinkRoute.manual)], port: running.port)]);
    final calls = CallCenter(phoneLink, _SilentNative());
    addTearDown(calls.dispose);
    await phoneLink.start();
    await until(() => calls.calls.isNotEmpty);

    await calls.dial('10086');
    await calls.release();
    expect(calls.waitingForAudio('c2'), isFalse);
    running.calls = [{...dialing, 'state': 'active'}];
    running.push({'event': 'call.state', 'calls': running.calls});
    await until(() => calls.calls.single.state == CallState.active);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(running.audio, isEmpty);
  });
}

/// The native bridge with a call-audio device that plays nothing and records silence.
class _SilentNative extends NativeBridge {
  final _device = _SilentDevice();

  @override
  NativeCallAudio get callAudio => _device;
}

class _SilentDevice extends NativeCallAudio {
  final _microphone = StreamController<Uint8List>();

  @override
  bool get microphone => true;

  @override
  Stream<Uint8List> start() => _microphone.stream;

  @override
  Future<int?> play(Uint8List pcm) async => null;

  @override
  Future<Map<String, Object?>> stats() async => const {};

  @override
  Future<void> stop() async {}
}
