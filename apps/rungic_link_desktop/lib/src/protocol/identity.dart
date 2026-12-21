/// This computer's identity (docs/123 §1): one P-256 key and a self-signed certificate made once
/// and never re-issued. The identity is the SHA-256 of the certificate's DER, in lower-case hex;
/// a new certificate is a new computer to every paired phone.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';

/// §1's identity of a certificate.
String certificateId(List<int> der) => sha256.convert(der).toString();

class LinkIdentity {
  const LinkIdentity({required this.certificatePem, required this.privateKeyPem});

  /// A new key and certificate named `CN=rungic-link-<16 random hex digits>`.
  ///
  /// The name must not be another computer's: the phone gateway trusts each paired certificate as
  /// an OpenSSL anchor, and anchors are looked up by subject name, so of two computers both called
  /// `CN=rungic-link` only one gets through the handshake (G100, 2026-12-21).
  ///
  /// §1 asks for 100 years; X.509 writes dates up to 2049 as UTCTime, which is all the
  /// certificate library writes, so this one is valid until the end of 2049.
  factory LinkIdentity.generate({DateTime? now}) {
    final pair = CryptoUtils.generateEcKeyPair(curve: 'prime256v1');
    final privateKey = pair.privateKey as ECPrivateKey;
    final publicKey = pair.publicKey as ECPublicKey;
    final random = Random.secure();
    final name = 'rungic-link-${hex.encode([for (var i = 0; i < 8; i++) random.nextInt(256)])}';
    final csr = X509Utils.generateEccCsrPem({'CN': name}, privateKey, publicKey);
    final from = (now ?? DateTime.now()).toUtc();
    final certificate = X509Utils.generateSelfSignedCertificate(
      privateKey,
      csr,
      DateTime.utc(2049, 12, 31).difference(from).inDays,
      notBefore: from.subtract(const Duration(days: 1)),     // tolerate a phone clock a little behind
      serialNumber: '${DateTime.now().microsecondsSinceEpoch}',
    );
    return LinkIdentity(certificatePem: certificate, privateKeyPem: CryptoUtils.encodeEcPrivateKeyToPem(privateKey));
  }

  factory LinkIdentity.fromJson(Map<String, Object?> json) => LinkIdentity(
    certificatePem: json['certificate'] as String,
    privateKeyPem: json['privateKey'] as String,
  );

  final String certificatePem;
  final String privateKeyPem;

  Map<String, Object?> toJson() => {'certificate': certificatePem, 'privateKey': privateKeyPem};

  Uint8List get der => CryptoUtils.getBytesFromPEMString(certificatePem);

  String get id => certificateId(der);

  /// For `pair.begin.cert`.
  String get certificateBase64 => base64.encode(der);

  /// The TLS settings of one connection: `rl-pair/1` presents no certificate, every other kind
  /// presents this one (§3). The phone is checked by its id afterwards, never by a CA.
  SecurityContext securityContext({required bool presentCertificate}) {
    final context = SecurityContext(withTrustedRoots: false)..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_3;
    if (presentCertificate) {
      context
        ..useCertificateChainBytes(utf8.encode(certificatePem))
        ..usePrivateKeyBytes(utf8.encode(privateKeyPem));
    }
    return context;
  }
}

/// Where the identity's secret lives: the macOS keychain in the app, memory in tests.
abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
}

class MemorySecretStore implements SecretStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

const identityKey = 'identity';

/// The stored identity, made and stored the first time.
Future<LinkIdentity> loadIdentity(SecretStore store) async {
  final stored = await store.read(identityKey);
  if (stored != null) return LinkIdentity.fromJson(jsonDecode(stored) as Map<String, Object?>);
  final identity = LinkIdentity.generate();
  await store.write(identityKey, jsonEncode(identity.toJson()));
  return identity;
}
