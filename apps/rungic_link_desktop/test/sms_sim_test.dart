// Which SIM a text came in on (docs/123 §5.2 `subscription`, 2026-12-22): Kevin's conversation
// showed no SIM, and its reply chips started on 「手机的默认卡」 rather than the SIM the
// conversation came in on.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/rungic/rungic.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';
import 'package:rungic_link_desktop/src/ui/sim_choice.dart';

import 'support/fake_services.dart';

const _two = DeviceStatus(battery: 80, sims: [
  Sim(subscription: 1, label: '中国电信', defaultSms: true, defaultVoice: true),
  Sim(subscription: 3, label: '中国移动'),
]);

String _hm(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

Map<String, Object?> _sms(int id, String text, DateTime date, {String box = 'inbox', int? sub}) =>
    {'id': id, 'address': '106302099010322', 'text': text, 'date': date.millisecondsSinceEpoch, 'box': box, 'read': true,
     'subscription': ?sub};

/// The sheet closes a moment after the choice (normal + quick), then slides away.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  // covers: desktop.rungic-link-mac/E8
  test('a message parses its SIM; a gateway before it sends none', () {
    final m = SmsMessage.fromJson({'id': 1, 'address': '10086', 'text': 'x', 'date': 1, 'box': 'inbox', 'subscription': 3});
    expect(m.subscription, 3);
    expect(SmsMessage.fromJson({'id': 1, 'address': '10086', 'text': 'x', 'date': 1, 'box': 'inbox'}).subscription, isNull);
    final thread = SmsThread.fromJson({'address': '10086', 'last': {'id': 1, 'date': 1, 'box': 'inbox', 'subscription': 1}});
    expect(thread.last.subscription, 1);
    final device = DeviceStatus.fromJson({'sims': [{'subscription': 3, 'label': '中国移动', 'defaultSms': true, 'defaultVoice': false}]});
    expect((device.sims.single.subscription, device.sims.single.label, device.sims.single.defaultSms), (3, '中国移动', true));

    // Names: device.status sims first; else call accounts (their id is the subscription id).
    const accounts = [VoiceAccount(id: '1', label: '电信卡'), VoiceAccount(id: '3', label: '移动卡')];
    expect(smsSims(_two.sims, accounts).map((s) => (s.subscription, s.label)), [(1, '中国电信'), (3, '中国移动')]);
    expect(smsSims(const [], accounts), accounts);
    expect(simName(3, smsSims(_two.sims, accounts)), '中国移动');
    expect(simName(3, const [VoiceAccount(id: '3', label: '移动卡')]), isNull, reason: 'one SIM: nothing to tell apart');
    expect(simName(null, accounts), isNull);
    expect(simName(9, accounts), isNull, reason: 'a SIM no longer in the phone');
  });

  Future<Services> open(WidgetTester tester, {DeviceStatus device = _two, List<Map<String, Object?>> accounts = const []}) async {
    tester.view.physicalSize = const Size(1100, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final now = DateTime.now();
    final last = _sms(9, '【华为】验证码 528114', now.subtract(const Duration(minutes: 2)), sub: 3);
    final services = fakeServices(device: device, fixtures: {
      'sms.threads': {
        'threads': [{'address': '106302099010322', 'last': last, 'count': 3, 'unread': 0}],
      },
      'sms.list': {
        'messages': [
          _sms(7, '【华为】您的验证码 100200', now.subtract(const Duration(minutes: 30)), sub: 1),
          _sms(8, '收到', now.subtract(const Duration(minutes: 20)), box: 'sent', sub: 1),
          last,
        ],
      },
      'call.status': {'calls': const [], 'accounts': accounts},
      'sms.send': {'status': 'sent'},
    });
    await tester.pumpWidget(RungicLinkApp(services: services, home: LinkShell(services: services, initial: Section.sms)));
    await services.sms.refresh();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('华为').first);     // the row's title: the brand the texts sign with
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    return services;
  }

  Future<int?> send(WidgetTester tester, Services services) async {
    await tester.enterText(find.descendant(of: find.byType(RField), matching: find.byType(EditableText)).last, '好的');
    await tester.pump();
    await tester.tap(find.byWidgetPredicate((w) => w is RCircleButton && w.label == '发送'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final link = services.link as FakeLink;
    return link.requests.lastWhere((r) => r.$1 == 'sms.send').$2['subscription'] as int?;
  }

  // covers: desktop.rungic-link-mac/E8
  testWidgets('a received text shows its SIM; a reply goes out on the SIM the latest came in on', (tester) async {
    final services = await open(tester);
    final now = DateTime.now();
    // Received bubbles name their SIM; the sent one does not.
    expect(find.text('中国电信 · ${_hm(now.subtract(const Duration(minutes: 30)))}'), findsOneWidget);
    expect(find.text('中国移动 · ${_hm(now.subtract(const Duration(minutes: 2)))}'), findsOneWidget);
    expect(find.text(_hm(now.subtract(const Duration(minutes: 20)))), findsOneWidget);
    // The thread row says it too, as a short tag.
    final row = find.ancestor(of: find.text('验证码 528114').first, matching: find.byType(RPressable)).first;
    expect(find.descendant(of: row, matching: find.widgetWithText(RTag, '移动')), findsOneWidget);

    // The SIM row (one ChoiceSheet row, as on 电话) starts on the latest received text's SIM, not the default.
    expect(find.byType(SimChoice), findsOneWidget);
    expect(find.descendant(of: find.byType(SimChoice), matching: find.text('中国移动')), findsOneWidget);
    expect(await send(tester, services), 3);

    // Chosen in the sheet, it stays for this conversation.
    await tester.tap(find.text('用哪张卡'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('用哪张卡发'), findsOneWidget);
    expect(find.byType(RChoiceRow), findsNWidgets(3));
    await tester.tap(find.descendant(of: find.byType(RChoiceRow), matching: find.text('中国电信')));
    await settle(tester);
    expect(find.text('用哪张卡发'), findsNothing);
    expect(await send(tester, services), 1);

    // The phone's default, by name (device.status sims), sends no subscription.
    await tester.tap(find.text('用哪张卡'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('默认（中国电信）'));
    await settle(tester);
    expect(await send(tester, services), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('one SIM: no SIM names and no SIM row; a gateway without sims names them from the call accounts', (tester) async {
    await open(tester, device: const DeviceStatus(battery: 80, sims: [Sim(subscription: 3, label: '中国移动', defaultSms: true)]));
    expect(find.textContaining('中国移动 ·'), findsNothing);
    expect(find.byType(SimChoice), findsNothing);
    await tester.pumpWidget(const SizedBox());

    final services = await open(tester, device: const DeviceStatus(battery: 80),
                                accounts: const [{'id': '1', 'label': '电信卡'}, {'id': '3', 'label': '移动卡'}]);
    expect(find.textContaining('移动卡 ·'), findsOneWidget);
    expect(find.widgetWithText(RTag, '移动'), findsOneWidget, reason: 'the row: the call account 移动卡 is 中国移动');
    expect(find.descendant(of: find.byType(SimChoice), matching: find.text('移动卡')), findsOneWidget);
    expect(await send(tester, services), 3);
    await tester.pumpWidget(const SizedBox());
  });
}
