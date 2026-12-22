// docs/123 通话延迟: the computer's bound on the phone's sound waiting to be played here, and the
// call's latency counters. 24 kHz s16le: 48 bytes a millisecond.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart';
import 'package:rungic_link_desktop/src/protocol/identity.dart';
import 'package:rungic_link_desktop/src/protocol/streams.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';

import 'support/fake_gateway.dart';

const ms = 48;
Duration at(int milliseconds) => Duration(milliseconds: milliseconds);

void main() {
  group('PlayoutBound', () {
    // covers: desktop.rungic-link-mac/E7
    test('a queue that keeps pace, or bursts that drain by themselves, lose nothing', () {
      final bound = PlayoutBound(targetBytes: 60 * ms, limitBytes: 200 * ms);
      for (var t = 0; t < 10000; t += 20) {
        expect(bound.admit(20 * ms, 40 * ms, at(t)), 0);          // 40 ms waiting, steady
      }
      for (var t = 0; t < 10000; t += 100) {
        expect(bound.admit(100 * ms, t % 1000 == 0 ? 0 : 20 * ms, at(10000 + t)), 0);  // 100 ms at a time
      }
      expect(bound.dropped, 0);
      expect(bound.drops, 0);
    });

    // covers: desktop.rungic-link-mac/E7
    test('past the limit new sound is dropped until what waits is back at the target', () {
      final bound = PlayoutBound(targetBytes: 60 * ms, limitBytes: 200 * ms);
      expect(bound.admit(100 * ms, 150 * ms, at(0)), 100 * ms);       // 150 + 100 > 200
      expect(bound.admit(100 * ms, 150 * ms, at(1)), 100 * ms);       // nothing played yet
      expect(bound.admit(20 * ms, 50 * ms, at(100)), 10 * ms);        // 50 + 10 = the target
      expect(bound.admit(20 * ms, 50 * ms, at(120)), 0);
      expect(bound.dropped, 210 * ms);
      expect(bound.drops, 1);
      // A whole second in one read: the newest 60 ms are kept.
      expect(PlayoutBound(targetBytes: 60 * ms, limitBytes: 200 * ms).admit(1000 * ms, 0, at(0)), 940 * ms);
    });

    // covers: desktop.rungic-link-mac/E7
    test('a standing queue above the target for a whole window is cut once', () {
      final bound = PlayoutBound(targetBytes: 60 * ms, limitBytes: 200 * ms);
      final dropped = <int>[];
      var queued = 100 * ms;                       // 100 ms wait while sound arrives at the pace it plays
      for (var t = 0; t <= 5000; t += 20) {
        final drop = bound.admit(20 * ms, queued, at(t));
        if (drop > 0) dropped.add(t);
        expect(drop.isEven, isTrue);
        queued += 20 * ms - drop - 20 * ms;
      }
      expect(dropped.first, inInclusiveRange(1000, 1020));
      expect(bound.dropped, 60 * ms);
      expect(bound.drops, 1);
      expect(queued, 40 * ms, reason: 'the target, counting the 20 ms just added');
    });
  });

  // covers: desktop.rungic-link-mac/E7
  test('CallAudio bounds the playout queue, keeps whole samples across odd reads and logs its counters', () async {
    final phone = LinkIdentity.generate();
    final computer = LinkIdentity.generate();
    final sent = Completer<void>();
    final running = await FakeGateway.start(phone, trusted: [computer], onConnection: (peer) async {
      await peer.next();
      peer.raw = (_) {};
      peer.socket.add(encodeFrame({'ok': true, ...audioFormat}));
      // One second of the phone's sound at once (a stall ending), in odd-sized pieces; each
      // sample is its own sequence number.
      final pcm = Uint8List(1000 * ms);
      for (var i = 0; i < pcm.length; i += 2) {
        pcm[i] = (i ~/ 2) & 255;
        pcm[i + 1] = (i ~/ 2) >> 8;
      }
      for (var i = 0; i < pcm.length; i += 961) {
        peer.socket.add(Uint8List.sublistView(pcm, i, i + 961 > pcm.length ? pcm.length : i + 961));
        await peer.socket.flush();
      }
      sent.complete();
      await peer.closed.future;
    });
    addTearDown(running.close);
    final connection = await LinkConnection.open(Endpoint('127.0.0.1', running.port), Alpn.audio, computer, phoneId: phone.id);
    addTearDown(connection.close);
    final device = _QueueDevice();
    final stats = <Map<String, Object?>>[];
    final audio = await CallAudio.start((alpn, header) => connection.startStream(header), device, 'c1',
        onStats: stats.add, bound: PlayoutBound(targetBytes: 60 * ms, limitBytes: 200 * ms));
    device.mic.add(Uint8List(960));
    await sent.future.timeout(const Duration(seconds: 5));
    await until(() => stats.isNotEmpty && stats.last['receivedBytes'] == 1000 * ms);

    // Nothing played meanwhile (the device's clock stands still): what was kept is at most the limit.
    expect(device.queued, lessThanOrEqualTo(200 * ms + 961));
    expect(audio.bound.dropped + device.queued + (audio.receivedBytes.isOdd ? 1 : 0), audio.receivedBytes);
    var previous = -1;
    for (final chunk in device.played) {
      expect(chunk.length.isEven, isTrue);
      for (var i = 0; i < chunk.length; i += 2) {
        final sample = chunk[i] | (chunk[i + 1] << 8);
        expect(sample, greaterThan(previous), reason: 'samples stay whole and in order');
        previous = sample;
      }
    }
    // What was kept filled the queue up to the limit; the rest of the burst was dropped (the
    // player never drained, so the cut never ended).
    expect(device.queued, greaterThan(200 * ms - 2 * 961));
    expect(previous, device.queued ~/ 2 - 1);
    expect(stats.last, containsPair('call', 'c1'));
    expect(stats.last, containsPair('sentBytes', 960));
    expect(stats.last['playDroppedBytes'], audio.bound.dropped);
    expect(stats.last['device'], {'queued': device.queued});
    await audio.stop();
  });
}

Future<void> until(bool Function() condition) async {
  for (var i = 0; i < 300 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue);
}

/// A device whose playback never advances: everything played stays queued.
class _QueueDevice implements CallAudioDevice {
  final mic = StreamController<Uint8List>();
  final played = <Uint8List>[];
  int queued = 0;

  @override
  bool get microphone => true;

  @override
  Stream<Uint8List> start() => mic.stream;

  @override
  Future<int?> play(Uint8List pcm) async {
    if (pcm.isNotEmpty) played.add(Uint8List.fromList(pcm));
    queued += pcm.length;
    return queued;
  }

  @override
  Future<Map<String, Object?>> stats() async => {'queued': queued};

  @override
  Future<void> stop() async {}
}
