// One connection to a gateway (docs/123 §3–§7) against a gateway in the test: requests and their
// replies, pushed events, the heartbeat, the phone's id check, stream headers, and pairing.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart';
import 'package:rungic_link_desktop/src/protocol/identity.dart';
import 'package:rungic_link_desktop/src/protocol/pairing.dart';
import 'package:rungic_link_desktop/src/protocol/streams.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';

import 'support/fake_gateway.dart';

final phone = LinkIdentity.generate();
final computer = LinkIdentity.generate();

Future<FakeGateway> gateway(FutureOr<void> Function(GatewayPeer peer) onConnection, {bool paired = true}) async {
  final running = await FakeGateway.start(phone, trusted: paired ? [computer] : const [], onConnection: onConnection);
  addTearDown(running.close);
  return running;
}

Future<LinkConnection> open(FakeGateway running, String alpn, {LinkTimings timings = const LinkTimings()}) async {
  final connection = await LinkConnection.open(
    Endpoint('127.0.0.1', running.port), alpn, computer, phoneId: phone.id, timings: timings);
  addTearDown(connection.close);
  return connection;
}

void main() {
  // covers: desktop.rungic-link-mac/E2
  test('replies find their requests in any order, with events in between', () async {
    final running = await gateway((peer) async {
      final first = (await peer.next())!;
      final second = (await peer.next())!;
      peer.send({'event': 'sms.received', 'message': {'id': 1, 'address': '10086', 'text': 'hi', 'date': 1, 'box': 'inbox'}});
      peer.send({'id': second['id'], 'ok': true, 'echo': second['op']});
      peer.send({'id': first['id'], 'ok': false, 'error': {'code': 'not_granted', 'message': 'calls not allowed'}});
    });
    final connection = await open(running, Alpn.control);
    final calls = connection.request('call.status');
    final device = connection.request('device.status');
    expect((await device)['echo'], 'device.status');
    await expectLater(calls, throwsA(isA<LinkError>().having((e) => e.code, 'code', 'not_granted')));
    expect((await connection.events.first).name, 'sms.received');
  });

  // covers: desktop.rungic-link-mac/E2
  test('answers pings, pings a quiet phone and gives up on a silent one', () async {
    final seen = <Map<String, Object?>>[];
    final running = await gateway((peer) async {
      peer.send({'op': 'ping'});
      await peer.forEach((frame) {
        seen.add(frame);
      });
    });
    final connection = await open(
      running,
      Alpn.control,
      timings: const LinkTimings(pingAfter: Duration(milliseconds: 300), deadAfter: Duration(milliseconds: 900)),
    );
    final error = await connection.done.timeout(const Duration(seconds: 5));
    expect(error?.code, 'timeout');
    expect(seen.first, {'op': 'pong'});
    expect(seen.skip(1), everyElement({'op': 'ping'}));
    expect(seen.length, greaterThan(1));
  });

  // covers: desktop.rungic-link-mac/E2
  test('another phone than the paired one is refused before anything is sent', () async {
    final frames = <Map<String, Object?>>[];
    final running = await gateway((peer) async {
      await peer.forEach((frame) {
        frames.add(frame);
      });
    });
    await expectLater(
      LinkConnection.open(Endpoint('127.0.0.1', running.port), Alpn.control, computer, phoneId: 'ab' * 32),
      throwsA(isA<LinkError>().having((e) => e.code, 'code', 'wrong_phone')),
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(frames, isEmpty);
  });

  // covers: desktop.rungic-link-mac/E4
  test('a stream starts after its header line, even when raw bytes share the segment', () async {
    final uplink = BytesBuilder();
    final running = await gateway((peer) async {
      final header = (await peer.next())!;
      expect(header, {'call': 'c1', 'format': 's16le', 'rate': 24000, 'channels': 1});
      peer.raw = uplink.add;
      peer.socket.add([...encodeFrame({'ok': true, ...audioFormat}), 1, 2, 3, 4]);
    });
    final connection = await open(running, Alpn.audio);
    final link = await connection.startStream({'call': 'c1', ...audioFormat});
    expect(link.header['rate'], 24000);
    final downlink = BytesBuilder();
    link.bytes.listen(downlink.add);
    link.add(List.filled(audioChunkBytes, 7));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(downlink.toBytes(), [1, 2, 3, 4]);
    expect(uplink.length, audioChunkBytes);
  });

  // covers: desktop.rungic-link-mac/E4
  test('call audio whose device cannot start ends the stream and gives the call back', () async {
    final ended = Completer<void>();
    final running = await gateway((peer) async {
      await peer.next();
      peer.raw = (_) {};
      peer.socket.add(encodeFrame({'ok': true, ...audioFormat}));
      await peer.closed.future;
      ended.complete();
    });
    final connection = await open(running, Alpn.audio);
    final device = _FailingDevice();
    final audio = await CallAudio.start((alpn, header) => connection.startStream(header), device, 'c1');
    await ended.future.timeout(const Duration(seconds: 5));
    await audio.done.timeout(const Duration(seconds: 5));
    expect(device.stopped, isTrue);
    expect(audio.failure?.message, 'no device');
  });

  // covers: desktop.rungic-link-mac/E4
  test('a refused stream fails with the phone’s code', () async {
    final running = await gateway((peer) async {
      await peer.next();
      peer.send({'ok': false, 'error': {'code': 'not_granted', 'message': 'desktop'}});
      await peer.socket.close();
    });
    final connection = await open(running, Alpn.rdp);
    await expectLater(
      connection.startStream({'screen': 'desktop'}),
      throwsA(isA<LinkError>().having((e) => e.code, 'code', 'not_granted')),
    );
  });

  group('pairing (§4)', () {
    /// The phone's half: checks the commitment, then answers pair.confirm with [answer].
    Future<FakeGateway> phoneSide({required Map<String, Object?> Function(Map<String, Object?> confirm) answer,
                                   List<int>? phoneNonce, void Function(String computerId, List<int> nM)? revealed}) =>
        gateway(paired: false, (peer) async {
          final info = (await peer.next())!;
          peer.send({'id': info['id'], 'ok': true, 'v': 1, 'product': 'rungic-link', 'name': 'G100', 'phoneId': phone.id, 'pairing': true});
          final begin = (await peer.next())!;
          expect((begin['op'], begin['name'], begin['platform']), ('pair.begin', 'Kevin 的 MacBook', 'macos'));
          final computerId = sha256.convert(base64.decode(begin['cert'] as String)).toString();
          peer.send({'id': begin['id'], 'ok': true, 'nonce': hex.encode(phoneNonce ?? List.filled(32, 9))});
          final reveal = (await peer.next())!;
          final nM = hex.decode(reveal['nonce'] as String);
          expect(sha256.convert(nM).toString(), begin['commit']);
          peer.send({'id': reveal['id'], 'ok': true});
          revealed?.call(computerId, nM);
          final confirm = (await peer.next())!;
          expect(confirm['op'], 'pair.confirm');
          peer.send(answer(confirm));
        });

    // covers: desktop.rungic-link-mac/E1
    test('shows the code both sides compute and keeps the grants the phone gave', () async {
      final nP = List.generate(32, (i) => 200 - i);
      late String phoneCode;
      final running = await phoneSide(
        phoneNonce: nP,
        revealed: (computerId, nM) => phoneCode = pairCode(hex.decode(phone.id), hex.decode(computerId), nP, nM),
        answer: (confirm) => {'id': confirm['id'], 'ok': true, 'grants': ['sms', 'calls']},
      );
      final pending = await PendingPairing.start(Endpoint('127.0.0.1', running.port), computer, name: 'Kevin 的 MacBook');
      expect(pending.info.name, 'G100');
      expect(pending.code, phoneCode);
      final paired = await pending.confirm();
      expect((paired.phoneId, paired.name, paired.endpoint.port), (phone.id, 'G100', running.port));
      expect(paired.grants, ['sms', 'calls']);
    });

    // covers: desktop.rungic-link-mac/E1
    test('ends when the person at the phone says the digits differ', () async {
      final running = await phoneSide(answer: (_) => {'id': null, 'ok': false, 'error': {'code': 'rejected', 'message': 'rejected'}});
      final pending = await PendingPairing.start(Endpoint('127.0.0.1', running.port), computer, name: 'Kevin 的 MacBook');
      await expectLater(pending.confirm(), throwsA(isA<LinkError>().having((e) => e.code, 'code', 'rejected')));
      expect((await pending.ended)?.code, 'rejected');
    });

    test('is refused while the phone is not on its pairing screen', () async {
      final running = await gateway(paired: false, (peer) async {
        final info = (await peer.next())!;
        peer.send({'id': info['id'], 'ok': true, 'v': 1, 'name': 'G100', 'phoneId': phone.id, 'pairing': false});
        final begin = (await peer.next())!;
        peer.send({'id': begin['id'], 'ok': false, 'error': {'code': 'not_pairing', 'message': 'open 连接电脑 first'}});
      });
      await expectLater(
        PendingPairing.start(Endpoint('127.0.0.1', running.port), computer, name: 'Kevin 的 MacBook'),
        throwsA(isA<LinkError>().having((e) => e.code, 'code', 'not_pairing')),
      );
    });
  });
}

/// A computer whose audio device fails to start (no access, no device).
class _FailingDevice implements CallAudioDevice {
  bool stopped = false;

  @override
  bool get microphone => false;

  @override
  Stream<Uint8List> start() => Stream.error(const LinkError('audio', 'no device'));

  @override
  Future<int?> play(Uint8List pcm) async => null;

  @override
  Future<Map<String, Object?>> stats() async => const {};

  @override
  Future<void> stop() async => stopped = true;
}
