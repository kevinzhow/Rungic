// The client against the real phone gateway (agent/workspace/rungic_link, Python) on 127.0.0.1:
// pairing with the code the phone shows, the control connection, and the RDP stream to an echo
// server. The gateway's platform bridge is the contracts' stand-in (test/fixtures/gateway.py).
@TestOn('linux || mac-os')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart';
import 'package:rungic_link_desktop/src/protocol/identity.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/pairing.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/store.dart';
import 'package:rungic_link_desktop/src/protocol/streams.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';

final fixture = File('test/fixtures/gateway.py');
final gatewaySource = File('../../agent/workspace/rungic_link/gateway.py');

void main() {
  final skip = gatewaySource.existsSync() ? false : 'the Rungic gateway source is not next to this app';

  // covers: desktop.rungic-link-mac/E1 desktop.rungic-link-mac/E2 desktop.rungic-link-mac/E3 desktop.rungic-link-mac/E4
  test('pairs with the real gateway, then talks to it as the paired computer', () async {
    final gateway = await Process.start('python3', [fixture.path]);
    addTearDown(() async {
      await gateway.stdin.close();
      await gateway.exitCode.timeout(const Duration(seconds: 10), onTimeout: () {
        gateway.kill();
        return -1;
      });
    });
    final errors = StringBuffer();
    gateway.stderr.transform(utf8.decoder).listen(errors.write);
    final lines = StreamIterator(gateway.stdout.transform(utf8.decoder).transform(const LineSplitter()));
    Future<Map<String, Object?>> line() async {
      if (!await lines.moveNext().timeout(const Duration(seconds: 30))) fail('the gateway exited: $errors');
      return jsonDecode(lines.current) as Map<String, Object?>;
    }

    final listening = await line();
    final phoneId = listening['phoneId'] as String;
    final where = Endpoint('127.0.0.1', listening['port'] as int);
    final computer = LinkIdentity.generate();

    // §4: the code here is the one the phone shows; the phone keeps the grants its person ticked.
    final pending = await PendingPairing.start(where, computer, name: 'Kevin 的 MacBook');
    expect(pending.info.phoneId, phoneId);
    final paired = pending.confirm();
    final shown = await line();
    expect(shown, {'code': pending.code, 'computerId': computer.id, 'name': 'Kevin 的 MacBook'});
    expect((await paired).grants, ['sms', 'desktop']);

    // §5: the paired certificate opens the control connection; hello reports the port.
    final folder = await Directory.systemTemp.createTemp('rungic-link-interop-');
    addTearDown(() => folder.delete(recursive: true));
    final link = PhoneLink(identity: computer, store: PhoneStore(File('${folder.path}/phones.json')));
    addTearDown(link.dispose);
    await link.start();
    await link.adopt(await paired);
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (link.status != LinkStatus.online) {
      if (DateTime.now().isAfter(deadline)) fail('not online: ${link.lastError} $errors');
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(link.hello?.port, where.port);
    expect(link.grants, ['sms', 'desktop']);
    expect((link.device?.battery, link.device?.network), (76, 'wifi'));
    // The SIMs from the telephony state (its contract's example), by subscription id and name.
    expect([for (final s in link.device!.sims) (s.subscription, s.label, s.defaultSms)], [(1, '中国联通', true)]);

    final threads = [
      for (final t in (await link.request('sms.threads'))['threads'] as List) SmsThread.fromJson(t as Map<String, Object?>),
    ];
    expect((threads.single.address, threads.single.unread, threads.single.last.text), ('10086', 1, '您的验证码是 4821'));
    expect(threads.single.last.subscription, 3, reason: 'the SIM it came in on (§5.2)');
    final listed = await link.request('sms.list', {'address': '10086'});
    expect((listed['messages'] as List).single, containsPair('id', 7));
    await expectLater(link.request('call.status'), throwsA(isA<LinkError>().having((e) => e.code, 'code', 'not_granted')));

    // §7: a loopback port for the RDP engine, carried to the phone's RDP target (an echo here).
    final bridge = await RdpBridge.start(link.openStream);
    addTearDown(bridge.close);
    final local = await Socket.connect(InternetAddress.loopbackIPv4, bridge.port);
    final payload = List.generate(300000, (i) => i * 7 % 256);
    final echoed = BytesBuilder();
    final all = Completer<void>();
    local.listen((data) {
      echoed.add(data);
      if (echoed.length >= payload.length && !all.isCompleted) all.complete();
    });
    local.add(payload);
    await all.future.timeout(const Duration(seconds: 15));
    expect(echoed.toBytes(), payload);
    local.destroy();

    // §6: a stream the phone did not grant is refused with its code.
    await expectLater(
      link.openStream(Alpn.audio, {'call': '1', ...audioFormat}),
      throwsA(isA<LinkError>().having((e) => e.code, 'code', 'not_granted')),
    );
  }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));

  // covers: desktop.rungic-link-mac/E1 desktop.rungic-link-mac/E2
  test('two computers paired with one phone both get their control connection', () async {
    // G100, 2026-12-21: the gateway trusts each paired certificate as an OpenSSL anchor, and anchors
    // are found by subject name. Two computers both named CN=rungic-link: only the first one listed
    // verified, the Mac's handshake failed with CERTIFICATE_VERIFY_FAILED right after pairing.
    final gateway = await Process.start('python3', [fixture.path]);
    addTearDown(() async {
      await gateway.stdin.close();
      await gateway.exitCode.timeout(const Duration(seconds: 10), onTimeout: () {
        gateway.kill();
        return -1;
      });
    });
    final errors = StringBuffer();
    gateway.stderr.transform(utf8.decoder).listen(errors.write);
    final lines = StreamIterator(gateway.stdout.transform(utf8.decoder).transform(const LineSplitter()));
    Future<Map<String, Object?>> line() async {
      if (!await lines.moveNext().timeout(const Duration(seconds: 30))) fail('the gateway exited: $errors');
      return jsonDecode(lines.current) as Map<String, Object?>;
    }

    final listening = await line();
    final phoneId = listening['phoneId'] as String;
    final where = Endpoint('127.0.0.1', listening['port'] as int);
    final computers = [LinkIdentity.generate(), LinkIdentity.generate()];
    for (final (i, computer) in computers.indexed) {
      final pending = await PendingPairing.start(where, computer, name: 'computer $i');
      final paired = pending.confirm();
      await line();
      await paired;
    }
    for (final computer in computers) {
      final control = await LinkConnection.open(where, Alpn.control, computer, phoneId: phoneId);
      addTearDown(control.close);
      final hello = await control.events.firstWhere((e) => e.name == 'hello').timeout(const Duration(seconds: 10));
      expect(hello.body['grants'], ['sms', 'desktop'], reason: errors.toString());
    }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));
}
