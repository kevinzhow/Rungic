/// The two raw streams: a call's audio (docs/123 §6) and the remote desktop's RDP bytes (§7).
library;

import 'dart:async';
import 'dart:io';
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
  void play(Uint8List pcm);
  Future<void> stop();

  /// Once started: whether the uplink is a microphone. Without one the phone's side still plays
  /// here and the uplink is silence (the other party hears nothing).
  bool get microphone;
}

/// One call's audio on this computer (§6): the phone's downlink to [device], the microphone to
/// the call's uplink, until either side stops.
class CallAudio {
  CallAudio._(this.link, this.device, this.callId);

  static Future<CallAudio> start(OpenStream open, CallAudioDevice device, String callId) async {
    final link = await open(Alpn.audio, {'call': callId, ...audioFormat});
    final audio = CallAudio._(link, device, callId);
    link.bytes.listen(device.play, onDone: audio.stop, onError: (_) => audio.stop());
    audio._microphone = device.start().listen(link.add, onError: (Object e) {
      audio.failure = e is LinkError ? e : LinkError('audio', '$e');
      unawaited(audio.stop());                  // the call's sound stays on the phone
    });
    return audio;
  }

  final RawLink link;
  final CallAudioDevice device;
  final String callId;
  StreamSubscription<Uint8List>? _microphone;
  bool _stopped = false;

  /// Why this computer's audio device stopped the call's sound, if it did.
  LinkError? failure;

  /// Completes when the phone ends the stream (the call ended) or [stop] was called.
  Future<LinkError?> get done => link.done;

  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    await _microphone?.cancel();
    link.close();
    await device.stop();
  }
}
