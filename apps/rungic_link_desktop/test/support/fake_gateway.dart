import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:rungic_link_desktop/src/protocol/identity.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';

/// A phone gateway in the test: TLS 1.3 on 127.0.0.1 with the phone's own identity, trusting
/// only the computers in [trusted] (as the real one trusts peers.json, §3), handing each
/// connection to [onConnection] by its ALPN.
class FakeGateway {
  FakeGateway._(this.server, this.phone);

  static Future<FakeGateway> start(
    LinkIdentity phone, {
    List<LinkIdentity> trusted = const [],
    int port = 0,
    required FutureOr<void> Function(GatewayPeer peer) onConnection,
  }) async {
    final context = SecurityContext(withTrustedRoots: false)
      ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_3
      ..useCertificateChainBytes(utf8.encode(phone.certificatePem))
      ..usePrivateKeyBytes(utf8.encode(phone.privateKeyPem))
      ..setAlpnProtocols([Alpn.pair, Alpn.control, Alpn.audio, Alpn.rdp, Alpn.file], true);
    for (final computer in trusted) {
      context.setTrustedCertificatesBytes(utf8.encode(computer.certificatePem));
    }
    final server = await SecureServerSocket.bind(
      InternetAddress.loopbackIPv4,
      port,
      context,
      requestClientCertificate: trusted.isNotEmpty,
    );
    final gateway = FakeGateway._(server, phone);
    server.listen(
      (socket) {
        final peer = GatewayPeer(socket);
        gateway.peers.add(peer);
        onConnection(peer);
      },
      onError: (Object _) {},                        // a refused handshake
    );
    return gateway;
  }

  final SecureServerSocket server;
  final LinkIdentity phone;
  final peers = <GatewayPeer>[];

  int get port => server.port;

  Future<void> close() async {
    await server.close();
    for (final peer in peers) {
      peer.socket.destroy();
    }
  }
}

class GatewayPeer {
  GatewayPeer(this.socket) {
    socket.done.ignore();
    socket.listen(
      (data) {
        if (raw != null) {
          raw!(data);
          return;
        }
        _pending.addAll(data);
        while (raw == null) {
          final end = _pending.indexOf(10);
          if (end < 0) break;
          final line = utf8.decode(_pending.sublist(0, end));
          _pending.removeRange(0, end + 1);
          _frames.add(jsonDecode(line) as Map<String, Object?>);
        }
      },
      onDone: () {
        _frames.close();
        closed.complete();
      },
      onError: (Object _) {},
    );
  }

  final SecureSocket socket;
  final _frames = StreamController<Map<String, Object?>>();
  final _pending = <int>[];
  final closed = Completer<void>();

  /// Once set, every received byte goes here instead of being read as lines.
  void Function(List<int>)? raw;

  String? get alpn => socket.selectedProtocol;

  /// The computer's certificate id, when it presented one.
  String? get computerId => switch (socket.peerCertificate) {
    final certificate? => certificateId(certificate.der),
    null => null,
  };

  late final StreamIterator<Map<String, Object?>> frames = StreamIterator(_frames.stream);

  /// The next frame, or null once the computer closed the connection.
  Future<Map<String, Object?>?> next() async => await frames.moveNext() ? frames.current : null;

  /// Every further frame until the computer closes the connection.
  Future<void> forEach(void Function(Map<String, Object?> frame) action) async {
    for (var frame = await next(); frame != null; frame = await next()) {
      action(frame);
    }
  }

  void send(Map<String, Object?> frame) => socket.add(encodeFrame(frame));
}
