/// The two raw streams: a call's audio (docs/123 §6) and the remote desktop's RDP bytes (§7).
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'connection.dart';
import 'wire.dart';

typedef OpenStream = Future<RawLink> Function(String alpn, Map<String, Object?> header);

/// §7 step 4: a loopback port whose every connection becomes one `rl-rdp/1` stream, for the RDP
/// engine to connect to.
class RdpBridge {
  RdpBridge._(this._server, this._open, this.screen, this.profile) {
    _server.listen(_accept);
  }

  /// [profile] (Android's screen, docs/124): `lan` or `mesh`, the picture size and rate the phone sends.
  static Future<RdpBridge> start(OpenStream open, {String screen = 'desktop', String? profile}) async =>
      RdpBridge._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0), open, screen, profile);

  final ServerSocket _server;
  final OpenStream _open;
  final String screen;
  final String? profile;
  final _links = <RawLink>{};

  int get port => _server.port;

  Future<void> _accept(Socket local) async {
    local.setOption(SocketOption.tcpNoDelay, true);
    final RawLink remote;
    try {
      remote = await _open(Alpn.rdp, {'screen': screen, 'profile': ?profile});
    } on Object {
      local.destroy();
      return;
    }
    _links.add(remote);
    splice(local, remote);
    unawaited(remote.done.whenComplete(() => _links.remove(remote)));
  }

  Future<void> close() async {
    await _server.close();
    for (final link in [..._links]) {
      link.close();
    }
  }
}

/// Bytes both ways until either side ends.
void splice(Socket local, RawLink remote) {
  local.done.then((_) {}, onError: (Object _) => remote.close());
  remote.bytes.listen(local.add, onDone: local.destroy, onError: (_) => local.destroy());
  local.listen(remote.add, onDone: remote.close, onError: (_) => remote.close());
}

/// Where call audio is played and recorded: AVAudioEngine with voice processing on macOS.
abstract interface class CallAudioDevice {
  /// The microphone, as 24 kHz mono s16le chunks (§6).
  Stream<Uint8List> start();

  /// Plays [pcm] (whole samples; empty: nothing) and says how many bytes of the phone's sound now
  /// wait to be played here, null when the device cannot tell.
  Future<int?> play(Uint8List pcm);
  Future<void> stop();

  /// The device's own latency counters for the call's stats log (docs/123 通话延迟).
  Future<Map<String, Object?>> stats();

  /// Once started: whether the uplink is a microphone. Without one the phone's side still plays
  /// here and the uplink is silence (the other party hears nothing).
  bool get microphone;
}

/// docs/123 通话延迟: the computer's bound on the phone's sound waiting to be played here (the
/// same rule as the phone's JitterBuffer for the other direction). A standing queue, the least
/// that waited during a [window], above [targetBytes] is latency never needed again; so is more
/// than [limitBytes] at any moment (a burst after a stall). Either starts a cut: new sound is
/// dropped until what waits, with what is kept, is back at [targetBytes] (sound already handed to
/// the player cannot be taken back, so the newest is dropped instead of the oldest: the latency
/// that follows is the same). Bursts that drain by themselves are kept. Bytes are 24 kHz s16le
/// (48 a ms).
class PlayoutBound {
  /// The defaults sit above what the player itself keeps queued (measured on calls 2026-12-22:
  /// 100–140 ms counted at .dataRendered over SwiftWire), so only a build-up is cut, not jitter.
  PlayoutBound({this.targetBytes = 120 * 48, this.limitBytes = 300 * 48, this.window = const Duration(seconds: 1)});

  final int targetBytes;
  final int limitBytes;
  final Duration window;

  /// Bytes dropped so far, and how many cuts.
  int dropped = 0;
  int drops = 0;

  Duration? _windowStart;
  int? _windowMin;
  bool _cutting = false;

  /// How many bytes at the front of [incoming] new bytes (whole samples) to drop, while [queued]
  /// bytes still wait to be played at [now].
  int admit(int incoming, int queued, Duration now) {
    final start = _windowStart ??= now;
    _windowMin = math.min(_windowMin ?? queued, queued);
    if (!_cutting) {
      if (queued + incoming > limitBytes) {
        _cutting = true;
      } else if (now - start >= window) {
        _cutting = _windowMin! > targetBytes;
        _windowStart = now;
        _windowMin = queued;
      }
      if (!_cutting) return 0;
      drops++;
    }
    final keep = math.max(0, math.min(incoming, targetBytes - queued)) & ~1;
    if (keep > 0) {
      _cutting = false;
      _windowStart = now;
      _windowMin = queued + keep;
    }
    dropped += incoming - keep;
    return incoming - keep;
  }
}

/// One call's audio on this computer (§6): the phone's downlink to [device], the microphone to
/// the call's uplink, until either side stops. With [onStats], once a second this computer's
/// counters (docs/123 通话延迟): bytes each way, what waits to be played and was dropped, the
/// socket's unsent bytes and the device's own counters.
class CallAudio {
  CallAudio._(this.link, this.device, this.callId);

  static Future<CallAudio> start(OpenStream open, CallAudioDevice device, String callId,
      {void Function(Map<String, Object?> stats)? onStats, PlayoutBound? bound}) async {
    final link = await open(Alpn.audio, {'call': callId, ...audioFormat});
    final audio = CallAudio._(link, device, callId);
    if (bound != null) audio.bound = bound;
    audio._clock.start();
    link.bytes.listen(audio._downlink, onDone: audio.stop, onError: (_) => audio.stop());
    audio._microphone = device.start().listen((chunk) {
      audio.sentBytes += chunk.length;
      link.add(chunk);
    }, onError: (Object e) {
      audio.failure = e is LinkError ? e : LinkError('audio', '$e');
      unawaited(audio.stop());                  // the call's sound stays on the phone
    });
    if (onStats != null) {
      audio._stats = Timer.periodic(const Duration(seconds: 1), (_) async {
        try {
          onStats(await audio.stats());
        } on Object {
          // a stats read failing never touches the call
        }
      });
    }
    return audio;
  }

  final RawLink link;
  final CallAudioDevice device;
  final String callId;
  StreamSubscription<Uint8List>? _microphone;
  Timer? _stats;
  bool _stopped = false;
  final _clock = Stopwatch();
  PlayoutBound bound = PlayoutBound();

  /// Bytes sent up (the microphone's chunks) and received from the phone.
  int sentBytes = 0;
  int receivedBytes = 0;

  /// What waits to be played here: what the device last said, plus what was handed to it since
  /// (its answers come back later than the next reads).
  int get queuedBytes => _reported + _inFlight;
  int _reported = 0;
  int _inFlight = 0;
  int? _carry;

  void _downlink(Uint8List data) {
    receivedBytes += data.length;
    var pcm = data;
    if (_carry case final carry?) {               // keep whole samples across reads
      pcm = Uint8List(data.length + 1)
        ..[0] = carry
        ..setRange(1, data.length + 1, data);
      _carry = null;
    }
    if (pcm.length.isOdd) {
      _carry = pcm.last;
      pcm = Uint8List.sublistView(pcm, 0, pcm.length - 1);
    }
    final drop = bound.admit(pcm.length, queuedBytes, _clock.elapsed);
    // Even with everything dropped the device is asked, so the queue it reports stays current.
    final kept = pcm.length - drop;
    _inFlight += kept;
    unawaited(device.play(Uint8List.sublistView(pcm, drop)).then((queued) {
      _inFlight -= kept;
      if (queued != null) _reported = queued;
    }, onError: (Object _) => _inFlight -= kept));
  }

  /// This computer's side of the call's latency now (see [start]'s onStats).
  Future<Map<String, Object?>> stats() async {
    int? unsent;
    if (Platform.isMacOS || Platform.isIOS) {
      try {
        // SO_NWRITE (SOL_SOCKET 0xffff, 0x1024): bytes in the TCP send buffer not yet acknowledged.
        final value = link.connection.socket.getRawOption(RawSocketOption(0xffff, 0x1024, Uint8List(4)));
        unsent = ByteData.sublistView(value).getInt32(0, Endian.host);
      } on Object {
        unsent = null;
      }
    }
    return {
      'time': DateTime.now().toUtc().toIso8601String(),
      'call': callId,
      'seconds': _clock.elapsedMilliseconds / 1000,
      'sentBytes': sentBytes,
      'tcpUnsent': unsent,
      'receivedBytes': receivedBytes,
      'playQueuedBytes': queuedBytes,
      'playDroppedBytes': bound.dropped,
      'playDrops': bound.drops,
      'device': await device.stats(),
    };
  }

  /// Why this computer's audio device stopped the call's sound, if it did.
  LinkError? failure;

  /// Completes when the phone ends the stream (the call ended) or [stop] was called.
  Future<LinkError?> get done => link.done;

  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    _stats?.cancel();
    await _microphone?.cancel();
    link.close();
    await device.stop();
  }
}
