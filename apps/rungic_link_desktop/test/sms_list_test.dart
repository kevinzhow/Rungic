// The SMS list as Kevin asked (2026-12-22, “你自己想想这个界面怎么设计才符合直觉”): a row says who
// sent it (the 【brand】, the carrier, the formatted number), a compact time, the SIM only when
// there are two, unread in bold with a dot, 复制 for a verification code that copies without opening
// the conversation; the open row's fill is strong and the hovered one light.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/rungic/rungic.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';
import 'package:rungic_link_desktop/src/ui/sms_page.dart';

import 'support/fake_services.dart';

final _now = DateTime(2026, 12, 22, 23, 40);

const _twoSims = DeviceStatus(battery: 80, sims: [
  Sim(subscription: 1, label: '中国电信', defaultSms: true),
  Sim(subscription: 3, label: '中国移动'),
]);
const _oneSim = DeviceStatus(battery: 80, sims: [Sim(subscription: 1, label: '中国电信', defaultSms: true)]);

const _huawei = '1069384151234';
const _huaweiText = '【华为】验证码：175343，用于华为账号登录。转发给他人可能导致账号被盗，请勿泄露。';

Map<String, Object?> _sms(int id, String address, String text, DateTime date,
                         {String box = 'inbox', bool read = true, int sub = 1, String? contact}) =>
    {'id': id, 'address': address, 'text': text, 'date': date.millisecondsSinceEpoch, 'box': box, 'read': read, 'subscription': sub,
     'contact': ?contact};

Map<String, Map<String, Object?>> _fixtures() {
  Map<String, Object?> thread(Map<String, Object?> last, {int unread = 0}) =>
      {'address': last['address'], 'last': last, 'count': 3, 'unread': unread};
  return {
    'sms.threads': {
      'threads': [
        thread(_sms(9, _huawei, _huaweiText, DateTime(2026, 12, 22, 23, 29), read: false), unread: 1),
        thread(_sms(8, '+8613800138000', '好的，晚上七点楼下见。', DateTime(2026, 12, 21, 20, 0), box: 'sent', sub: 3)),
        thread(_sms(7, '10086', '【余额查询】尊敬的客户，您的余额为 56.20 元。', DateTime(2026, 12, 20, 9, 0), sub: 3)),
      ],
    },
    'sms.list': {
      'messages': [
        _sms(4, _huawei, '【华为】验证码：502211，用于华为账号登录。', DateTime(2026, 12, 22, 19, 2), read: false),
        _sms(5, _huawei, '【华为】验证码：416800，用于华为账号登录。', DateTime(2026, 12, 22, 20, 37)),
        _sms(6, _huawei, '好的', DateTime(2026, 12, 22, 21, 0), box: 'sent', read: false),
        _sms(9, _huawei, _huaweiText, DateTime(2026, 12, 22, 23, 29), read: false),
      ],
    },
    'call.status': {'calls': const [], 'accounts': const []},
  };
}

Finder _row(String title) => find.ancestor(of: find.text(title), matching: find.byType(RPressable)).first;

BoxDecoration _fill(WidgetTester tester, Finder row) =>
    tester.widget<AnimatedContainer>(find.descendant(of: row, matching: find.byType(AnimatedContainer)).first).decoration! as BoxDecoration;

bool _hasDot(Finder row) => find
    .descendant(of: row, matching: find.byWidgetPredicate((w) => w is Container && (w.decoration as BoxDecoration?)?.shape == BoxShape.circle))
    .evaluate()
    .isNotEmpty;

void main() {
  late List<String> clipboard;

  Future<FakeLink> open(WidgetTester tester, {DeviceStatus device = _twoSims}) async {
    tester.view.physicalSize = const Size(1100, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final services = fakeServices(device: device, fixtures: _fixtures());
    clipboard = [];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') clipboard.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(RungicLinkApp(services: services, home: SmsPage(services: services, clock: () => _now)));
    await services.sms.refresh();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    return services.link as FakeLink;
  }

  // covers: desktop.rungic-link-mac/E8
  testWidgets('the title is who sent it; the number goes to the header', (tester) async {
    await open(tester);
    // 【华为】 is the title and leaves the preview; the number is not in the list.
    expect(find.text('华为'), findsOneWidget);
    expect(find.text('验证码：175343，用于华为账号登录。转发给他人可能导致账号被盗，请勿泄露。'), findsOneWidget);
    expect(find.text(_huawei), findsNothing);
    // A person: the whole number, formatted. A carrier's own number: the carrier, its 【topic】 kept.
    expect(find.text('+86 138 0013 8000'), findsOneWidget);
    expect(find.text('中国移动'), findsOneWidget);
    expect(find.text('【余额查询】尊敬的客户，您的余额为 56.20 元。'), findsOneWidget);
    // Compact times: today, yesterday, the weekday.
    expect(find.descendant(of: _row('华为'), matching: find.text('23:29')), findsOneWidget);
    expect(find.descendant(of: _row('+86 138 0013 8000'), matching: find.text('昨天')), findsOneWidget);
    expect(find.descendant(of: _row('中国移动'), matching: find.text('周日')), findsOneWidget);

    await tester.tap(find.text('华为'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(_huawei), findsOneWidget, reason: 'under 华为 in the header');
    // The open row is strong; the read time and SIM in the bubbles stay as they were.
    expect(_fill(tester, _row('华为')).color, rungicLight.strong);
    expect(find.text('中国电信 · 23:29'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('the SIM tag only with two SIMs', (tester) async {
    await open(tester);
    expect(find.descendant(of: _row('华为'), matching: find.widgetWithText(RTag, '电信')), findsOneWidget);
    expect(find.descendant(of: _row('+86 138 0013 8000'), matching: find.widgetWithText(RTag, '移动')), findsOneWidget);
    expect(find.textContaining('中国电信 ·'), findsNothing, reason: 'never in the title line');
    await tester.pumpWidget(const SizedBox());

    await open(tester, device: _oneSim);
    expect(find.byType(RTag), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('unread: bold title and a dot; read: regular, no dot', (tester) async {
    await open(tester);
    TextStyle style(String title) => tester.widget<Text>(find.text(title)).style!;
    expect(style('华为').fontWeight, RungicTokens.weightStrong);
    expect(_hasDot(_row('华为')), isTrue);
    expect(style('+86 138 0013 8000').fontWeight, RungicTokens.weightRegular);
    expect(_hasDot(_row('+86 138 0013 8000')), isFalse);
    expect(style('中国移动').fontWeight, RungicTokens.weightRegular);
    expect(_hasDot(_row('中国移动')), isFalse);
    // Rows keep one height, a code or not.
    expect(tester.getSize(_row('华为')).height, tester.getSize(_row('中国移动')).height);
    await tester.pumpWidget(const SizedBox());
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('复制 copies the code and does not open the conversation', (tester) async {
    final link = await open(tester);
    expect(find.text('复制 175343'), findsOneWidget);
    expect(find.textContaining('复制'), findsOneWidget, reason: 'no code in the others');
    await tester.tap(find.text('复制 175343'));
    await tester.pump();
    expect(clipboard, ['175343']);
    expect(find.text('已复制'), findsOneWidget);
    expect(link.requests.where((r) => r.$1 == 'sms.list'), isEmpty);
    expect(find.text('选一个会话，或写一条新短信'), findsOneWidget);
    await tester.pump(CopyCodeButton.shown + const Duration(milliseconds: 100));
    expect(find.text('复制 175343'), findsOneWidget);

    // In the conversation: on each received message with a code.
    await tester.tap(find.text('华为'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('复制 416800'), findsOneWidget);
    expect(find.text('复制 175343'), findsNWidgets(2));
    await tester.tap(find.text('复制 416800'));
    await tester.pump();
    expect(clipboard, ['175343', '416800']);
    await tester.pump(CopyCodeButton.shown);
    await tester.pumpWidget(const SizedBox());
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('selected and hovered rows look apart; hover fades in its own colour', (tester) async {
    await open(tester);
    // A click, not a touch: a touch turns hover highlights off.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(1000, 700));
    await tester.pump();
    await mouse.down(tester.getCenter(find.text('华为')));
    await mouse.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    const c = rungicLight;
    final hover = c.hover(c.background, c.fill2);
    expect(_fill(tester, _row('中国移动')).color, rungicClear(hover));

    await mouse.moveTo(tester.getCenter(_row('中国移动')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(_fill(tester, _row('中国移动')).color, hover);
    expect(_fill(tester, _row('华为')).color, c.strong);
    // Clearly apart: the strong fill is far darker than the hover fill.
    expect((hover.computeLuminance() - c.strong.computeLuminance()).abs(), greaterThan(0.5));
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  /// The main window at 短信, with the sidebar and its count.
  Future<(Services, FakeLink, Map<String, Map<String, Object?>>)> openWindow(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1100, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fixtures = _fixtures();
    final services = fakeServices(device: _twoSims, fixtures: fixtures);
    await tester.pumpWidget(RungicLinkApp(services: services, home: LinkShell(services: services, initial: Section.sms)));
    await services.sms.refresh();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    return (services, services.link as FakeLink, fixtures);
  }

  Finder sidebarCount(String count) => find.descendant(of: find.widgetWithText(RNavItem, '短信'), matching: find.text(count));

  Future<void> openHuawei(WidgetTester tester) async {
    await tester.tap(find.text('华为'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  // covers: desktop.rungic-link-mac/E9
  testWidgets('opening a conversation marks its unread texts read on the phone: the dot and the count go', (tester) async {
    final (services, link, fixtures) = await openWindow(tester);
    link.answer = (op, params) {
      if (op != 'sms.read') return null;
      // The phone writes the flags: from now on it lists them read.
      final threads = fixtures['sms.threads']!['threads']! as List;
      fixtures['sms.threads'] = {'threads': [for (final t in threads) {...t as Map<String, Object?>, 'unread': 0}]};
      return {'read': (params['ids']! as List).length};
    };
    expect(_hasDot(_row('华为')), isTrue);
    expect(sidebarCount('1'), findsOneWidget);
    await openHuawei(tester);
    // Only the received ones that were unread (not the sent one, not the read one), once.
    expect([for (final r in link.requests) if (r.$1 == 'sms.read') r.$2], [
      {'ids': [4, 9]},
    ]);
    expect(_hasDot(_row('华为')), isFalse);
    expect(sidebarCount('1'), findsNothing);
    expect(services.sms.unread, 0);
    expect(find.textContaining('标为已读'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  // covers: desktop.rungic-link-mac/E9
  testWidgets('a phone that cannot mark them read: they stay unread and the conversation says why', (tester) async {
    final (services, link, _) = await openWindow(tester);
    link.answer = (op, params) =>
        op == 'sms.read' ? throw const LinkError('unavailable', "the phone's Rungic app cannot mark messages read yet (update it)") : null;
    await openHuawei(tester);
    expect(link.requests.where((r) => r.$1 == 'sms.read'), hasLength(1));
    expect(_hasDot(_row('华为')), isTrue);
    expect(sidebarCount('1'), findsOneWidget);
    expect(services.sms.unread, 1);
    expect(find.text('手机上的 Rungic 要更新后，才能把这里的短信标为已读'), findsOneWidget);

    // Dropped by Android: its words.
    link.answer = (op, params) => op == 'sms.read' ? throw const LinkError('failed', 'Android did not mark 2 messages read') : null;
    await tester.tap(find.text('中国移动'));
    await tester.pump();
    await openHuawei(tester);
    expect(find.text('没能在手机上标为已读：Android did not mark 2 messages read'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  // covers: desktop.rungic-link-mac/E9
  testWidgets('the menu-bar panel names the latest sender as the list does', (tester) async {
    final services = fakeServices(device: _twoSims, fixtures: _fixtures());
    await tester.pumpWidget(RungicLinkApp(services: services));
    await services.sms.refresh();
    await tester.pump();
    expect(find.text('华为：验证码：175343，用于华为账号登录。转发给他人可能导致账号被盗，请勿泄露。'), findsOneWidget);
    expect(find.textContaining(_huawei), findsNothing);
    expect(find.text('1 条未读'), findsOneWidget);
  });

  // covers: desktop.rungic-link-mac/E9
  testWidgets("a saved contact: the phone's name for the number, the number under it in the header", (tester) async {
    final fixtures = _fixtures();
    final threads = fixtures['sms.threads']!['threads']! as List;
    fixtures['sms.threads'] = {
      'threads': [
        {
          'address': '+8613800138000',
          'contact': '张三',
          'last': _sms(10, '+8613800138000', '【快递】到楼下了', DateTime(2026, 12, 22, 23, 35), read: false, contact: '张三'),
          'count': 1,
          'unread': 1,
        },
        ...threads.skip(0).where((t) => (t as Map)['address'] != '+8613800138000'),
      ],
    };
    fixtures['sms.list'] = {
      'messages': [_sms(10, '+8613800138000', '【快递】到楼下了', DateTime(2026, 12, 22, 23, 35), read: false, contact: '张三')],
    };
    final services = fakeServices(device: _twoSims, fixtures: fixtures);
    await tester.pumpWidget(RungicLinkApp(services: services));
    await services.sms.refresh();
    await tester.pump();
    // The panel: the name, the whole text (a person's 【…】 is not a signature to drop).
    expect(find.text('张三：【快递】到楼下了'), findsOneWidget);

    tester.view.physicalSize = const Size(1100, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(RungicLinkApp(services: services, home: SmsPage(services: services, clock: () => _now)));
    await tester.pump();
    expect(find.text('张三'), findsOneWidget);
    expect(find.text('+86 138 0013 8000'), findsNothing);
    await tester.tap(find.text('张三'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('+86 138 0013 8000'), findsOneWidget, reason: 'under 张三 in the header');
    await tester.pumpWidget(const SizedBox());
  });

  // covers: desktop.rungic-link-mac/E9
  testWidgets("a new text's notification is titled as the list names its sender", (tester) async {
    final services = fakeServices(fixtures: _fixtures());
    final shown = <Map<Object?, Object?>>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('rungic_link/native'), (call) async {
      if (call.method == 'notify') shown.add(call.arguments as Map<Object?, Object?>);
      return null;
    });
    final link = services.link as FakeLink;
    void receive(Map<String, Object?> message) => link.emit(Event('sms.received', {'event': 'sms.received', 'message': message}));
    receive(_sms(11, _huawei, _huaweiText, DateTime(2026, 12, 22, 23, 41), read: false));
    receive(_sms(12, '+8613800138000', '到了', DateTime(2026, 12, 22, 23, 42), read: false, contact: '张三'));
    await tester.pump();
    expect([for (final n in shown) (n['title'], n['body'])], [('华为', _huaweiText), ('张三', '到了')]);
    services.sms.dispose();
  });
}
