/// The wire format every Rungic Link connection shares (docs/123 §3, §5): one JSON object per
/// line, UTF-8, `\n`-terminated. Requests carry an integer `id`; replies repeat it with `ok`;
/// events carry `event` and no `id`; ping and pong carry neither.
library;

import 'dart:convert';

/// The gateway's default port; the phone reports its current one in `hello` (§5).
const defaultPort = 47390;

/// The connection kinds of §3, one TLS connection each.
abstract final class Alpn {
  static const pair = 'rl-pair/1';
  static const control = 'rl-ctl/1';
  static const audio = 'rl-audio/1';
  static const rdp = 'rl-rdp/1';
  static const file = 'rl-file/1';
}

/// What §6 sends and expects on `rl-audio/1`: 24 kHz mono signed 16-bit little-endian PCM.
const audioFormat = <String, Object>{'format': 's16le', 'rate': 24000, 'channels': 1};

/// 20 ms of [audioFormat], the write size §6 suggests.
const audioChunkBytes = 960;

/// One frame as the bytes of its line.
List<int> encodeFrame(Map<String, Object?> frame) => utf8.encode('${jsonEncode(frame)}\n');

/// One received line (without its newline) as a frame.
Map<String, Object?> decodeFrame(String line) {
  final value = jsonDecode(line);
  if (value is! Map<String, Object?>) {
    throw const FormatException('a Rungic Link frame is a JSON object');
  }
  return value;
}

/// A failure as §5 reports it (`code` from its list, `message` for people), or one this side
/// names: `closed` (the connection ended), `timeout`, `wrong_phone` (another certificate than
/// the paired one).
class LinkError implements Exception {
  const LinkError(this.code, [this.message = '', this.reason]);

  factory LinkError.fromJson(Object? json) => switch (json) {
    {'code': final String code, 'message': final String message} =>
      LinkError(code, message, switch (json) { {'reason': final String reason} => reason, _ => null }),
    {'code': final String code} => LinkError(code),
    _ => const LinkError('invalid', 'an error without a code'),
  };

  final String code;
  final String message;

  /// What to act on beyond [code]: `desktop.session` says `locked` (type the PIN, §5.4) or `background`.
  final String? reason;

  @override
  String toString() => message.isEmpty || message == code ? code : '$code: $message';
}

/// A received frame, by kind.
sealed class Incoming {
  const Incoming();

  factory Incoming.parse(Map<String, Object?> frame) {
    if (frame['event'] case final String name) return Event(name, frame);
    if (!frame.containsKey('id') && frame['op'] == 'ping') return const Ping();
    if (!frame.containsKey('id') && frame['op'] == 'pong') return const Pong();
    final id = frame['id'];
    if (frame['ok'] == true) return Reply(id is int ? id : null, frame);
    return Failure(id is int ? id : null, LinkError.fromJson(frame['error']));
  }
}

/// A successful reply; [body] is the whole frame.
class Reply extends Incoming {
  const Reply(this.id, this.body);
  final int? id;
  final Map<String, Object?> body;
}

/// A failed reply. A null [id] answers no request: a refused stream or pairing (§3, §4).
class Failure extends Incoming {
  const Failure(this.id, this.error);
  final int? id;
  final LinkError error;
}

/// A pushed event; [body] is the whole frame.
class Event extends Incoming {
  const Event(this.name, this.body);
  final String name;
  final Map<String, Object?> body;
}

class Ping extends Incoming {
  const Ping();
}

class Pong extends Incoming {
  const Pong();
}
