// Several phones on one device (docs/123 “几台手机”): phones.json from a version that knew one
// phone is taken as it is; every phone stays connected by its own route; switching changes only
// which one is on view and is remembered; removing one leaves the others; a call on a phone that
// is not on view still rings (notification, system call screen) and its buttons reach that phone;
// the phone menu switches and adds.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/call_center.dart';
import 'package:rungic_link_desktop/src/app/phones.dart';
import 'package:rungic_link_desktop/src/app/recent_calls.dart';
import 'package:rungic_link_desktop/src/app/sms_center.dart';
import 'package:rungic_link_desktop/src/app/system_calls.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/platform/discovery.dart';
import 'package:rungic_link_desktop/src/protocol/connection.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/store.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';

import 'capabilities_test.dart' show press, recordNativeCalls, settle;
import 'support/fake_services.dart';

const _idA = 'aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11';
const _idB = 'bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22';

PhoneRecord _record(String id, String name, String host, LinkRoute route) =>
    PhoneRecord(id: id, name: name, addresses: [PhoneAddress(host, route)], port: 47390, grants: const ['sms', 'calls']);

/// Phones over real links and centres in [folder], as main.dart builds them. The addresses are
/// TEST-NET ones: every link tries and stays offline, retrying only after an hour.
Phones _phones(Directory folder, {List<String>? removed}) {
  final native = QuietNative();
  late final Phones phones;
  phones = Phones(
    store: PhoneStore(File('${folder.path}/phones.json')),
    newLink: (slot) => PhoneLink(identity: testIdentity(), store: slot, retryDelays: const [Duration(hours: 1)],
                                 timings: const LinkTimings(connect: Duration(milliseconds: 200))),
    open: (link, phoneId) => PhoneSession(
      link: link,
      sms: SmsCenter(link, native, label: () => phones.labelFor(link), takesUnmarked: () => phones.takesUnmarked(link)),
      calls: CallCenter(link, native, recents: RecentCalls(phoneId == null ? null : RecentCalls.fileFor(folder.path, phoneId))),
    ),
    migrated: (phoneId) => RecentCalls.adoptOld(folder.path, phoneId),
    removed: (phoneId) {
      removed?.add(phoneId);
      RecentCalls.removeFor(folder.path, phoneId);
    },
  );
  return phones;
}

Map<String, Object?> _file(Directory folder) =>
    jsonDecode(File('${folder.path}/phones.json').readAsStringSync()) as Map<String, Object?>;

/// Two phones on view one at a time, their calls joined for the system ([SystemCalls]).
({Services services, FakeLink a, FakeLink b, CallCenter callsA, CallCenter callsB}) _two({bool systemCallUi = true}) {
  final native = QuietNative();
  final system = SystemCalls(native);
  late final Phones phones;
  final a = FakeLink(identity: testIdentity(), idNow: _idA, nameNow: 'G100');
  final b = FakeLink(identity: testIdentity(), idNow: _idB, nameNow: 'Pixel 9');
  PhoneSession session(FakeLink link) => PhoneSession(
    link: link,
    sms: SmsCenter(link, native, label: () => phones.labelFor(link), takesUnmarked: () => phones.takesUnmarked(link)),
    calls: CallCenter(link, native, recents: RecentCalls(null), systemCallUi: systemCallUi, system: system,
                      label: () => phones.labelFor(link)),
  );
  final sa = session(a);
  final sb = session(b);
  phones = Phones.fixed([sa, sb]);
  final services = Services(identity: testIdentity(), native: native, discovery: LanDiscovery(), phones: phones);
  return (services: services, a: a, b: b, callsA: sa.calls, callsB: sb.calls);
}

Future<void> _settleBusy(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

const _ringing = {'id': 'c1', 'number': '10086', 'direction': 'in', 'state': 'ringing', 'since': 1700000000000};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('phones.json', () {
    late Directory folder;
    setUp(() => folder = Directory.systemTemp.createTempSync('rl-phones-'));
    tearDown(() => folder.deleteSync(recursive: true));

    // covers: desktop.rungic-link-mac/E10
    test('a file from the one-phone version is taken as it is: same phone, same route, its recent calls', () async {
      // What the one-phone version wrote: one record, no `active`, its calls in recent-calls.json.
      await PhoneStore(File('${folder.path}/phones.json')).save([_record(_idA, 'G100', 'g100.wire.net', LinkRoute.mesh)]);
      File('${folder.path}/recent-calls.json')
          .writeAsStringSync(jsonEncode([{'number': '10086', 'direction': 'in', 'started': 1700000000000, 'talked': 12}]));
      final phones = _phones(folder);
      addTearDown(phones.dispose);
      await phones.start();

      expect(phones.sessions, hasLength(1));
      final link = phones.active.link;
      expect(link.phone!.id, _idA, reason: 'not paired again');
      expect(link.phone!.addresses.single, const PhoneAddress('g100.wire.net', LinkRoute.mesh));
      expect(link.candidates(), [const Endpoint('g100.wire.net', 47390, route: LinkRoute.mesh)], reason: 'the route chosen, only');
      expect(link.status, isNot(LinkStatus.unpaired));
      expect(_file(folder)['active'], _idA);
      expect((_file(folder)['phones'] as List).single['addresses'], [{'host': 'g100.wire.net', 'route': 'mesh'}]);
      expect(File('${folder.path}/recent-calls.json').existsSync(), isFalse);
      expect(phones.active.calls.recents!.calls.single.number, '10086', reason: 'its recent calls stay its own');
    });

    // covers: desktop.rungic-link-mac/E10
    test('every phone is connected by its own route; switching only changes the one on view, and is remembered', () async {
      await PhoneStore(File('${folder.path}/phones.json')).save([
        _record(_idA, 'G100', 'g100.wire.net', LinkRoute.mesh),
        _record(_idB, 'Pixel 9', '192.0.2.9', LinkRoute.manual),
      ], active: _idB);
      final phones = _phones(folder);
      addTearDown(phones.dispose);
      await phones.start();

      expect([for (final s in phones.sessions) s.id], [_idA, _idB]);
      expect(phones.active.id, _idB, reason: 'the phone on view last time');
      final [a, b] = phones.sessions;
      expect(a.link.candidates(), [const Endpoint('g100.wire.net', 47390, route: LinkRoute.mesh)]);
      expect(b.link.candidates(), [const Endpoint('192.0.2.9', 47390, route: LinkRoute.manual)]);
      for (final s in phones.sessions) {
        expect(s.link.status, anyOf(LinkStatus.connecting, LinkStatus.offline), reason: 'both are being connected');
      }

      var told = 0;
      phones.addListener(() => told++);
      await phones.show(a);
      expect(phones.active, same(a));
      expect(told, greaterThan(0));
      expect(_file(folder)['active'], _idA);
      expect(b.link.status, isNot(LinkStatus.unpaired), reason: 'the other one stays');
      expect((_file(folder)['phones'] as List).length, 2);
    });

    // covers: desktop.rungic-link-mac/E10
    test('removing one phone leaves the others; the one on view goes to the next', () async {
      await PhoneStore(File('${folder.path}/phones.json')).save([
        _record(_idA, 'G100', 'g100.wire.net', LinkRoute.mesh),
        _record(_idB, 'Pixel 9', '192.0.2.9', LinkRoute.manual),
      ], active: _idB);
      File('${folder.path}/recent-calls-${_idB.substring(0, 16)}.json').writeAsStringSync('[]');
      File('${folder.path}/recent-calls-${_idA.substring(0, 16)}.json').writeAsStringSync('[]');
      final removed = <String>[];
      final phones = _phones(folder, removed: removed);
      addTearDown(phones.dispose);
      await phones.start();
      final a = phones.sessions.first;

      await phones.forget(phones.active);
      expect(removed, [_idB]);
      expect(phones.sessions, [a]);
      expect(phones.active, same(a));
      expect(a.link.phone!.id, _idA);
      expect(a.link.status, isNot(LinkStatus.unpaired));
      final file = _file(folder);
      expect([for (final p in file['phones'] as List) p['id']], [_idA]);
      expect(file['active'], _idA);
      expect(File('${folder.path}/recent-calls-${_idB.substring(0, 16)}.json').existsSync(), isFalse);
      expect(File('${folder.path}/recent-calls-${_idA.substring(0, 16)}.json').existsSync(), isTrue);

      // The last one: the pair page again (a session without a phone).
      await phones.forget(a);
      expect(phones.sessions, isEmpty);
      expect(phones.active.link.status, LinkStatus.unpaired);
      expect(_file(folder)['phones'], isEmpty);
    });
  });

  group('calls on a phone not on view', () {
    // covers: desktop.rungic-link-mac/E10
    test('ring on the system call screen, named by their phone; buttons reach that phone only', () async {
      final sent = recordNativeCalls();
      final t = _two();
      expect(t.services.phones.active.link, same(t.a));

      // Both phones have a call with the same id: the second phone's is told apart.
      t.a.emit(const Event('call.state', {'calls': [{'id': 'c1', 'number': '10010', 'direction': 'out', 'state': 'dialing'}]}));
      t.b.emit(const Event('call.state', {'calls': [_ringing]}));
      await settle();
      final listed = ((sent.lastWhere((c) => c.$2 == 'calls').$3 as Map)['calls'] as List).cast<Map<Object?, Object?>>();
      expect([for (final c in listed) c['id']], ['c1', '${_idB.substring(0, 8)}:c1']);
      expect([for (final c in listed) c['phone']], ['G100', 'Pixel 9']);
      expect(listed.last['state'], 'ringing');

      await press('answer', '${_idB.substring(0, 8)}:c1');
      await settle();
      expect(t.b.requests.where((r) => r.$1 == 'call.answer').single.$2, {'call': 'c1'});
      expect(t.a.requests.where((r) => r.$1 == 'call.answer'), isEmpty);
      expect(t.callsB.waitingForAudio('c1'), isTrue);

      // Taking the dialled call's sound on the first phone gives the second one's back.
      await t.callsA.takeOver('c1');
      expect(t.callsB.waitingForAudio('c1'), isFalse);
      expect(t.callsA.waitingForAudio('c1'), isTrue);
    });

    // covers: desktop.rungic-link-mac/E10
    test('without a system call screen (a Mac) the notification names the phone', () async {
      final sent = recordNativeCalls();
      final t = _two(systemCallUi: false);
      t.b.emit(const Event('call.state', {'calls': [_ringing]}));
      await settle();
      final notified = sent.where((c) => c.$2 == 'notify').single.$3 as Map;
      expect(notified['title'], '来电 · Pixel 9');
      expect(notified['id'], 'call-c1');
      t.b.emit(const Event('call.state', {'calls': []}));
      await settle();
      expect(sent.where((c) => c.$2 == 'unnotify').single.$3, {'id': 'call-c1'});
    });

    // covers: desktop.rungic-link-mac/E10
    testWidgets('the call bar shows it beside the phone on view; opening it shows that phone', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      muteNativeChannels();
      final t = _two(systemCallUi: false);
      await tester.pumpWidget(RungicLinkApp(services: t.services, home: LinkShell(services: t.services, initial: Section.sms)));
      await tester.runAsync(settle);
      t.b.emit(const Event('call.state', {'calls': [_ringing]}));
      await tester.runAsync(settle);
      await tester.pump();
      expect(find.text('来电 · Pixel 9'), findsOneWidget);
      await tester.tap(find.text('10086'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(t.services.phones.active.link, same(t.b));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('texts on a phone not on view', () {
    // covers: desktop.rungic-link-mac/E10
    test('are notified named by their phone; 回复 goes out on that phone; an old notification goes to the first phone', () async {
      final sent = recordNativeCalls();
      final t = _two(systemCallUi: false);
      t.b.emit(const Event('sms.received', {'message': {'id': 7, 'box': 'inbox', 'address': '10690000', 'text': '【京东】验证码 123456',
                                                       'date': 1700000000000, 'read': false}}));
      await settle();
      final notified = sent.where((c) => c.$2 == 'notify').single.$3 as Map;
      expect(notified['title'], '京东 · Pixel 9');
      expect(notified['id'], 'sms-${_idB.substring(0, 8)}-inbox-7');
      expect((notified['info'] as Map)['phone'], _idB);

      Future<void> reply(Map<String, String> info) => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
        'rungic_link/native',
        const StandardMethodCodec().encodeMethodCall(MethodCall('notificationAction', {'id': 'x', 'action': 'reply', 'text': '好', 'info': info})),
        (_) {},
      );
      await reply({'address': '10690000', 'phone': _idB});
      await settle();
      expect(t.b.requests.where((r) => r.$1 == 'sms.send'), hasLength(1));
      expect(t.a.requests.where((r) => r.$1 == 'sms.send'), isEmpty);

      await reply({'address': '10690000'});
      await settle();
      expect(t.a.requests.where((r) => r.$1 == 'sms.send'), hasLength(1), reason: 'no phone named: the first paired');
      expect(t.b.requests.where((r) => r.$1 == 'sms.send'), hasLength(1));
    });
  });

  group('the phone menu', () {
    // covers: desktop.rungic-link-mac/E10
    testWidgets('switches the phone on view and opens 添加手机; the same on every platform', (tester) async {
      for (final can in [LinkCapabilities.macos, LinkCapabilities.android, LinkCapabilities.ios]) {
        tester.view.physicalSize = const Size(1200, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        muteNativeChannels();
        final t = _two(systemCallUi: false);
        final services = Services(identity: t.services.identity, native: t.services.native, discovery: t.services.discovery,
                                  phones: t.services.phones, capabilities: can);
        await tester.pumpWidget(RungicLinkApp(services: services, home: LinkShell(services: services, initial: Section.settings)));
        await tester.pump();
        expect(find.byType(PhoneMenuButton), findsOneWidget, reason: can.platform);

        await tester.tap(find.byType(PhoneMenuButton));
        await tester.pumpAndSettle();
        expect(find.text('添加手机'), findsOneWidget);
        await tester.tap(find.text('Pixel 9').last);
        await tester.pumpAndSettle();
        expect(services.phones.active.link, same(t.b), reason: can.platform);
        expect(find.descendant(of: find.byType(PhoneMenuButton), matching: find.text('Pixel 9')), findsOneWidget);
        expect(services.link, same(t.b));

        await tester.tap(find.byType(PhoneMenuButton));
        await tester.pumpAndSettle();
        await tester.tap(find.text('添加手机'));
        await _settleBusy(tester);           // the pair page's ring turns while it looks for phones
        expect(find.text('取消'), findsOneWidget, reason: 'the pair page under 添加手机, with 取消');
        expect(t.a.status, LinkStatus.online, reason: 'the phones stay connected meanwhile');
        await tester.tap(find.text('取消'));
        await _settleBusy(tester);
        expect(find.text('取消'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });
}
