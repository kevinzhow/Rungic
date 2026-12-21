// The computer's half of docs/123 that needs no connection: the pairing math (§4), the identity
// (§1) and the frames and their typed models (§5).
import 'dart:convert';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart';
import 'package:rungic_link_desktop/src/protocol/identity.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/pairing.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';

import 'support/fake_gateway.dart';

void main() {
  group('pairing code (§4 step 5)', () {
    // covers: desktop.rungic-link-mac/E1
    test('matches the gateway on its fixed vectors', () {
      // The same vectors as tools/tests/test_rungic_link.py; 821944 was computed independently
      // there with printf, xxd and openssl dgst.
      final phone = sha256.convert(utf8.encode('phone')).bytes;
      final mac = sha256.convert(utf8.encode('mac')).bytes;
      final up = List.generate(32, (i) => i);
      final upper = List.generate(32, (i) => 32 + i);
      final zero = List.filled(32, 0);
      expect(pairCode(phone, mac, up, upper), '821944');
      expect(pairCode(zero, zero, zero, zero), '335678');
      expect(pairCode(zero, zero, List.filled(32, 3), zero), '041035');        // zero-padded
      expect(pairCode(mac, phone, up, upper), isNot('821944'));                  // order matters
    });

    test('commits to the nonce with its SHA-256 in hex', () {
      expect(commitment(List.filled(32, 0)), sha256.convert(List.filled(32, 0)).toString());
    });
  });

  group('identity (§1)', () {
    // covers: desktop.rungic-link-mac/E1
    test('is the SHA-256 of the certificate DER, the same id a TLS peer sees', () async {
      final computer = LinkIdentity.generate();
      final phone = LinkIdentity.generate();
      expect(computer.id, sha256.convert(computer.der).toString());
      expect(computer.id, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(base64.decode(computer.certificateBase64), computer.der);
      final parsed = X509Utils.x509CertificateFromPem(computer.certificatePem);
      // Its own name: the gateway finds trust anchors by subject (see the two-computer interop test).
      expect(parsed.tbsCertificate?.subject['2.5.4.3'], matches(RegExp(r'^rungic-link-[0-9a-f]{16}$')));
      expect(X509Utils.x509CertificateFromPem(phone.certificatePem).tbsCertificate?.subject['2.5.4.3'],
          isNot(parsed.tbsCertificate?.subject['2.5.4.3']));
      expect(parsed.tbsCertificate?.validity.notAfter.year, 2049);

      String? seen;
      final gateway = await FakeGateway.start(
        phone,
        trusted: [computer],
        onConnection: (peer) {
          seen = peer.computerId;
          peer.send({'event': 'hello', 'v': 1, 'name': 'G100', 'port': 1, 'grants': [], 'device': {}});
        },
      );
      addTearDown(gateway.close);
      final connection = await LinkConnection.open(
        Endpoint('127.0.0.1', gateway.port),
        Alpn.control,
        computer,
        phoneId: phone.id,
      );
      addTearDown(connection.close);
      expect((await connection.events.first).name, 'hello');
      expect(seen, computer.id);
      expect(connection.phoneId, phone.id);
    });

    test('is made once and read back from the secret store', () async {
      final store = MemorySecretStore();
      final first = await loadIdentity(store);
      final again = await loadIdentity(store);
      expect(again.id, first.id);
      expect(store.values.keys, [identityKey]);
    });

    test('presents no certificate on rl-pair/1', () async {
      final phone = LinkIdentity.generate();
      final gateway = await FakeGateway.start(
        phone,
        onConnection: (peer) async {
          final info = (await peer.next())!;
          peer.send({'id': info['id'], 'ok': true, 'v': 1, 'product': 'rungic-link', 'name': 'G100',
                     'phoneId': phone.id, 'pairing': false, 'sawCertificate': peer.computerId != null});
        },
      );
      addTearDown(gateway.close);
      final connection = await LinkConnection.open(
        Endpoint('127.0.0.1', gateway.port), Alpn.pair, LinkIdentity.generate(), presentCertificate: false);
      addTearDown(connection.close);
      final info = await connection.request('info');
      expect(info['sawCertificate'], false);
      expect(PhoneInfo.fromJson(info).phoneId, phone.id);
    });
  });

  group('frames (§5)', () {
    // covers: desktop.rungic-link-mac/E2
    test('a request is one JSON line', () {
      final bytes = encodeFrame({'id': 3, 'op': 'sms.send', 'to': '10086', 'text': '你好\n再见'});
      final text = utf8.decode(bytes);
      expect(text.endsWith('\n'), isTrue);
      expect('\n'.allMatches(text).length, 1);
      expect(decodeFrame(text.trimRight()), {'id': 3, 'op': 'sms.send', 'to': '10086', 'text': '你好\n再见'});
    });

    test('replies, failures, events and pings are told apart', () {
      expect(Incoming.parse({'id': 1, 'ok': true, 'battery': 76}), isA<Reply>().having((r) => r.id, 'id', 1));
      expect(
        Incoming.parse({'id': 2, 'ok': false, 'error': {'code': 'not_granted', 'message': 'no'}}),
        isA<Failure>().having((f) => f.error.code, 'code', 'not_granted'),
      );
      expect(
        Incoming.parse({'id': null, 'ok': false, 'error': {'code': 'rejected'}}),
        isA<Failure>().having((f) => f.id, 'id', null).having((f) => f.error.code, 'code', 'rejected'),
      );
      expect(Incoming.parse({'event': 'call.state', 'calls': []}), isA<Event>().having((e) => e.name, 'name', 'call.state'));
      expect(Incoming.parse({'op': 'ping'}), isA<Ping>());
      expect(Incoming.parse({'op': 'pong'}), isA<Pong>());
      expect(() => decodeFrame('[1]'), throwsFormatException);
    });

    test('the typed models read the doc examples', () {
      final hello = Hello.fromJson({
        'event': 'hello', 'v': 1, 'name': 'G100', 'port': 47391, 'grants': ['sms', 'calls', 'desktop'],
        'device': {'battery': 76, 'charging': true, 'network': 'wifi', 'signal': 3,
                   'sims': [{'subscription': 1, 'label': '中国电信', 'defaultSms': true, 'defaultVoice': true}]},
      });
      expect(hello.grants, ['sms', 'calls', 'desktop']);
      expect((hello.port, hello.device.battery, hello.device.sims.single.label), (47391, 76, '中国电信'));

      final thread = SmsThread.fromJson({
        'address': '10086', 'count': 2, 'unread': 1,
        'last': {'id': 7, 'address': '10086', 'text': '您的验证码是 4821', 'date': 1700000000000, 'box': 'inbox', 'read': false},
      });
      expect((thread.address, thread.unread, thread.last.incoming, thread.last.date.millisecondsSinceEpoch),
          ('10086', 1, true, 1700000000000));

      final call = Call.fromJson({'id': 'c1', 'number': '10086', 'direction': 'in', 'state': 'ringing', 'since': 1700000000000});
      expect((call.id, call.direction, call.state, call.live), ('c1', CallDirection.incoming, CallState.ringing, true));
      // The gateway leaves direction out for a call it found already connected.
      expect(Call.fromJson({'id': 4, 'number': '', 'state': 'active'}).direction, isNull);

      final session = DesktopSession.fromJson({'username': 'rungic', 'password': 'pw', 'certSha256': 'ab' * 32});
      expect((session.username, session.width, session.scalePercent), ('rungic', null, null));
      final sized = DesktopSession.fromJson(
          {'username': 'rungic', 'password': 'pw', 'certSha256': 'ab' * 32, 'width': 1080, 'height': 2400, 'scalePercent': 300});
      expect((sized.width, sized.height, sized.scalePercent), (1080, 2400, 300));
    });
  });
}
