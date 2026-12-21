/// Numeric-comparison pairing on `rl-pair/1` (docs/123 §4), from the computer's side.
///
/// The computer commits to its nonce (`pair.begin`: SHA-256(nM)), learns the phone's (nP), then
/// reveals nM (`pair.reveal`). Both sides show code = uint32_be(SHA-256("rungic-link-pair-v1" ‖
/// phoneId ‖ macId ‖ nP ‖ nM)[0..4]) mod 1000000; the phone remembers this computer only after
/// both people said they match.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';

import 'connection.dart';
import 'identity.dart';
import 'models.dart';
import 'wire.dart';

const _label = 'rungic-link-pair-v1';

/// How long the phone waits for both people (§4 step 7), and a little more for the answer.
const confirmTimeout = Duration(seconds: 130);

/// §4 step 5. Ids are the 32-byte digests, nonces 32 raw bytes.
String pairCode(List<int> phoneId, List<int> computerId, List<int> phoneNonce, List<int> computerNonce) {
  final digest = sha256.convert([...utf8.encode(_label), ...phoneId, ...computerId, ...phoneNonce, ...computerNonce]);
  final value = ByteData.sublistView(Uint8List.fromList(digest.bytes)).getUint32(0);
  return (value % 1000000).toString().padLeft(6, '0');
}

/// §4 step 2: the commitment to the computer's nonce, lower-case hex.
String commitment(List<int> nonce) => sha256.convert(nonce).toString();

/// What the phone said when pairing finished.
class Paired {
  const Paired({required this.phoneId, required this.name, required this.grants, required this.endpoint});

  final String phoneId;
  final String name;
  final List<String> grants;
  final Endpoint endpoint;
}

/// A pairing past `pair.reveal`: both sides show [code] until the person here answers.
class PendingPairing {
  PendingPairing._(this._connection, this.info, this.code);

  /// Steps 1–5: `info`, `pair.begin`, `pair.reveal`, then the code. Fails with `not_pairing`
  /// when the phone is not on its “连接电脑” screen, `busy` while the phone pauses pairing.
  static Future<PendingPairing> start(
    Endpoint endpoint,
    LinkIdentity identity, {
    required String name,
    String platform = 'macos',
    LinkTimings timings = const LinkTimings(),
    Random? random,
  }) async {
    final connection = await LinkConnection.open(endpoint, Alpn.pair, identity, presentCertificate: false, timings: timings);
    try {
      final info = PhoneInfo.fromJson(await connection.request('info'));
      if (info.phoneId != connection.phoneId) {
        throw const LinkError('wrong_phone', 'phoneId differs from the certificate');
      }
      final rng = random ?? Random.secure();
      final computerNonce = Uint8List.fromList([for (var i = 0; i < 32; i++) rng.nextInt(256)]);
      final begun = await connection.request('pair.begin', {
        'name': name,
        'platform': platform,
        'cert': identity.certificateBase64,
        'commit': commitment(computerNonce),
      });
      final phoneNonce = hex.decode(begun['nonce'] as String);
      await connection.request('pair.reveal', {'nonce': hex.encode(computerNonce)});
      final code = pairCode(hex.decode(connection.phoneId), hex.decode(identity.id), phoneNonce, computerNonce);
      return PendingPairing._(connection, info, code);
    } catch (_) {
      connection.close();
      rethrow;
    }
  }

  final LinkConnection _connection;
  final PhoneInfo info;

  /// The six digits to compare with the phone's.
  final String code;

  Endpoint get endpoint => _connection.endpoint;

  /// Completes with `rejected` (or another error) when the phone gives up first: its person
  /// said the digits differ, or 120 s passed.
  Future<LinkError?> get ended => _connection.done;

  /// Steps 6–7: the person here said the digits match. Completes once the person at the phone
  /// answered too.
  Future<Paired> confirm() async {
    try {
      final done = await _connection.request('pair.confirm', const {}, confirmTimeout);
      return Paired(
        phoneId: _connection.phoneId,
        name: info.name,
        grants: [for (final grant in done['grants'] as List? ?? const []) grant as String],
        endpoint: _connection.endpoint,
      );
    } finally {
      _connection.close();
    }
  }

  /// The person here said the digits differ (or left): the phone's pairing ends with them.
  void cancel() => _connection.close();
}
