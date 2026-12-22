/// One TLS connection to a phone's gateway (docs/123 §3): the ALPN names its use, the phone is
/// identified by the SHA-256 of its certificate rather than by a CA, and the bytes are lines of
/// JSON (§5) or, after a stream's header line, raw (§6, §7).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'identity.dart';
import 'wire.dart';

/// How an address was learned; LAN addresses are tried first (§2).
enum LinkRoute { lan, mesh, manual }

class Endpoint {
  const Endpoint(this.host, this.port, {this.route = LinkRoute.manual});

  final String host;
  final int port;
  final LinkRoute route;

  @override
  bool operator ==(Object other) => other is Endpoint && other.host == host && other.port == port;

  @override
  int get hashCode => Object.hash(host, port);

  @override
  String toString() => host.contains(':') ? '[$host]:$port' : '$host:$port';
}

/// Timings of one connection; tests shorten them.
class LinkTimings {
  const LinkTimings({
    this.connect = const Duration(seconds: 10),
    this.request = const Duration(seconds: 60),
    this.pingAfter = const Duration(seconds: 30),
    this.deadAfter = const Duration(seconds: 90),
  });

  final Duration connect;

  /// How long a request waits for its reply; `pair.confirm` waits for a person and has its own.
  final Duration request;

  /// §5: a ping after this long without receiving anything; closed after [deadAfter].
  final Duration pingAfter;
  final Duration deadAfter;
}

class LinkConnection {
  LinkConnection._(this.socket, this.endpoint, this.phoneId, this.timings, {required bool heartbeat}) {
    _subscription = socket.listen(_receive, onError: (Object error) => _finish(error), onDone: () => _finish(null));
    socket.done.then((_) {}, onError: (Object error) => _finish(error));     // a failed write
    if (heartbeat) {
      _heartbeat = Timer.periodic(timings.pingAfter ~/ 3, (_) => _beat());
    }
  }

  /// Connects with [alpn]. [phoneId] is the paired phone's id: another certificate fails with
  /// `wrong_phone` before anything is sent. [presentCertificate] is false only for `rl-pair/1`.
  static Future<LinkConnection> open(
    Endpoint endpoint,
    String alpn,
    LinkIdentity identity, {
    String? phoneId,
    bool presentCertificate = true,
    LinkTimings timings = const LinkTimings(),
  }) async {
    final socket = await SecureSocket.connect(
      endpoint.host,
      endpoint.port,
      context: identity.securityContext(presentCertificate: presentCertificate),
      supportedProtocols: [alpn],
      onBadCertificate: (_) => true,           // self-signed by design: checked by id below
      timeout: timings.connect,
    );
    socket.setOption(SocketOption.tcpNoDelay, true);
    final der = socket.peerCertificate?.der;
    final id = der == null ? null : certificateId(der);
    if (id == null || (phoneId != null && id != phoneId)) {
      socket.destroy();
      throw LinkError('wrong_phone', 'the phone at $endpoint is ${id?.substring(0, 16)}, not ${phoneId?.substring(0, 16)}');
    }
    if (socket.selectedProtocol != alpn) {
      socket.destroy();
      throw LinkError('invalid', '$endpoint did not agree to $alpn');
    }
    return LinkConnection._(socket, endpoint, id, timings, heartbeat: alpn == Alpn.control);
  }

  final SecureSocket socket;
  final Endpoint endpoint;

  /// §1: the SHA-256 of the phone's certificate.
  final String phoneId;
  final LinkTimings timings;

  late final StreamSubscription<Uint8List> _subscription;
  final _buffer = BytesBuilder(copy: false);
  final _pending = <int, Completer<Map<String, Object?>>>{};
  final _events = StreamController<Event>();
  final _done = Completer<LinkError?>();
  StreamController<Uint8List>? _raw;
  Timer? _heartbeat;
  int _nextId = 1;
  DateTime _received = DateTime.now();
  bool _closed = false;
  bool _streaming = false;

  /// Pushed events, the first being `hello` on `rl-ctl/1`; buffered until listened to.
  Stream<Event> get events => _events.stream;

  /// Completes when the connection ends: null when closed cleanly, else why.
  Future<LinkError?> get done => _done.future;

  bool get isOpen => !_closed;

  void send(Map<String, Object?> frame) {
    if (!_closed) socket.add(encodeFrame(frame));
  }

  /// One request; its successful reply's frame, or the [LinkError] of a failed one.
  Future<Map<String, Object?>> request(String op, [Map<String, Object?> params = const {}, Duration? timeout]) {
    if (_closed) return Future.error(const LinkError('closed', 'not connected'));
    final id = _nextId++;
    final reply = Completer<Map<String, Object?>>();
    _pending[id] = reply;
    send({'id': id, 'op': op, ...params});
    return reply.future.timeout(
      timeout ?? timings.request,
      onTimeout: () {
        _pending.remove(id);
        throw LinkError('timeout', '$op had no answer');
      },
    );
  }

  /// §6 step 1–2 and §7 step 1–2: sends [header], waits for its `ok`, then hands over the raw
  /// bytes. The connection is then a byte stream until either side closes it.
  Future<RawLink> startStream(Map<String, Object?> header) async {
    final reply = Completer<Map<String, Object?>>();
    _pending[0] = reply;                               // the header's answer carries no id
    send(header);
    final ok = await reply.future.timeout(timings.connect, onTimeout: () => throw const LinkError('timeout', 'no answer to the stream header'));
    final raw = _raw = StreamController<Uint8List>(onCancel: close);
    _heartbeat?.cancel();
    final rest = _buffer.takeBytes();
    if (rest.isNotEmpty) raw.add(rest);
    return RawLink._(this, raw.stream, ok);
  }

  void close() => _finish(null);

  /// Sends a last frame and closes once it is on its way.
  Future<void> sendAndClose(Map<String, Object?> frame) async {
    send(frame);
    try {
      await socket.flush();
    } on Object {
      // closing anyway
    }
    close();
  }

  void _receive(Uint8List data) {
    _received = DateTime.now();
    final raw = _raw;
    if (raw != null) {
      raw.add(data);
      return;
    }
    _buffer.add(data);
    while (!_streaming && !_closed) {
      final bytes = _buffer.toBytes();
      final end = bytes.indexOf(10);
      if (end < 0) break;
      _buffer.clear();
      if (end + 1 < bytes.length) _buffer.add(Uint8List.sublistView(bytes, end + 1));
      _line(Uint8List.sublistView(bytes, 0, end));
    }
  }

  void _line(Uint8List line) {
    final Incoming frame;
    try {
      frame = Incoming.parse(decodeFrame(utf8.decode(line)));
    } on FormatException {
      return;                                         // a bad line is skipped, as the gateway does
    }
    switch (frame) {
      case Ping():
        send({'op': 'pong'});
      case Pong():
        break;
      case Event():
        _events.add(frame);
      case Reply(:final id):
        // A stream header's `ok` has no id: it answers the header (pending 0), and what follows
        // it is raw.
        if (id == null && _pending.containsKey(0)) _streaming = true;
        _pending.remove(id ?? 0)?.complete(frame.body);
      case Failure(:final id, :final error):
        if (id != null && _pending.containsKey(id)) {
          _pending.remove(id)!.completeError(error);
        } else {
          // No request of ours: the phone refused a stream or a pairing, then closes (§3, §4).
          _finish(error);
        }
    }
  }

  void _beat() {
    final quiet = DateTime.now().difference(_received);
    if (quiet >= timings.deadAfter) {
      _finish(const LinkError('timeout', 'nothing from the phone for too long'));
    } else if (quiet >= timings.pingAfter) {
      send({'op': 'ping'});
    }
  }

  void _finish(Object? why) {
    if (_closed) return;
    _closed = true;
    _heartbeat?.cancel();
    final error = switch (why) {
      null => null,
      final LinkError e => e,
      final e => LinkError('closed', '$e'),
    };
    for (final reply in _pending.values) {
      reply.completeError(error ?? const LinkError('closed', 'the connection ended'));
    }
    _pending.clear();
    _events.close();
    _raw?.close();
    _subscription.cancel();
    socket.destroy();
    _done.complete(error);
  }
}

/// A connection past its stream header: raw bytes both ways (§6 step 3, §7 step 3).
class RawLink {
  RawLink._(this.connection, this.bytes, this.header);

  final LinkConnection connection;

  /// What the phone sends.
  final Stream<Uint8List> bytes;

  /// The phone's `ok` line, e.g. the agreed audio format.
  final Map<String, Object?> header;

  void add(List<int> data) {
    if (connection.isOpen) connection.socket.add(data);
  }

  /// Waits until what was [add]ed is handed to the network, so a large upload does not pile up in
  /// memory (docs/123 §7a).
  Future<void> flush() async {
    if (connection.isOpen) await connection.socket.flush();
  }

  Future<LinkError?> get done => connection.done;

  void close() => connection.close();
}
