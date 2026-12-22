// Renders of every main screen and of Link's Rungic components, light and dark, for review and
// for the side-by-side with Rungic's QML state gallery (tools/design_gallery.py). Offscreen with
// real fonts (Noto Sans, Noto Sans CJK SC, Noto Sans Mono): not the Mac's PingFang / SF, so the
// type is close, not identical. Skipped unless RL_SHOTS names the output directory; RL_FONTS names
// the directory with the fonts.
//
//   RL_SHOTS=out RL_FONTS=fonts flutter test test/screens_test.dart

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' show DefaultMaterialLocalizations;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/recent_calls.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/rungic/rungic.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';

import 'support/fake_services.dart';

final _out = Platform.environment['RL_SHOTS'];
final _fonts = Platform.environment['RL_FONTS'];
const _frame = ValueKey('frame');
const _panel = Size(380, 560);
const _window = Size(1100, 720);

Future<void> _family(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final file in files) {
    loader.addFont(Future.value(ByteData.sublistView(File('$_fonts/$file').readAsBytesSync())));
  }
  await loader.load();
}

Future<void> _shot(WidgetTester tester, String name, {Finder? of}) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(of ?? find.byKey(_frame));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_out/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    image.dispose();
  });
}

DateTime _ago(Duration d) => DateTime.now().subtract(d);

Map<String, Object?> _sms(Object id, String address, String text, Duration ago, {String box = 'inbox', bool read = true, int? sub}) =>
    {'id': id, 'address': address, 'text': text, 'date': _ago(ago).millisecondsSinceEpoch, 'box': box, 'read': read, 'subscription': ?sub};

const _accounts = [{'id': '1', 'label': '中国电信'}, {'id': '3', 'label': '中国移动'}];

Map<String, Map<String, Object?>> _fixtures({List<Map<String, Object?>> calls = const []}) => {
  'sms.threads': {
    'threads': [
      {'address': '10086', 'last': _sms(41, '10086', '【中国移动】您本月套餐内通用流量已使用 80%，剩余 4.1 GB。', const Duration(minutes: 12), read: false, sub: 3), 'count': 14, 'unread': 2},
      {'address': '+86 138 0013 8000', 'last': _sms(40, '+86 138 0013 8000', '好的，晚上七点楼下见。', const Duration(hours: 3), box: 'sent', sub: 3), 'count': 6, 'unread': 0},
      {'address': '95588', 'last': _sms(37, '95588', '您尾号 4521 的卡 12月21日 18:02 消费 86.00 元。', const Duration(days: 1), sub: 1), 'count': 31, 'unread': 0},
      {'address': '106980095188', 'last': _sms(30, '106980095188', '【顺丰速运】您的快件已到达丰巢柜，取件码 528114。', const Duration(days: 3), sub: 3), 'count': 3, 'unread': 0},
    ],
  },
  'sms.list': {
    'messages': [
      _sms(36, '+86 138 0013 8000', '今天还去吃饭吗？', const Duration(hours: 5), sub: 1),
      _sms(38, '+86 138 0013 8000', '去，我六点半下班。你订哪家？', const Duration(hours: 4, minutes: 40), box: 'sent', sub: 1),
      _sms(39, '+86 138 0013 8000', '楼下新开的那家湘菜，七点在门口等你。', const Duration(hours: 3, minutes: 10), sub: 3),
      _sms(40, '+86 138 0013 8000', '好的，晚上七点楼下见。', const Duration(hours: 3), box: 'sent', sub: 3),
    ],
  },
  'call.status': {'calls': calls, 'accounts': _accounts},
  'desktop.screens': {
    'screens': [{'id': 'desktop', 'state': 'ready'}, {'id': 'android', 'state': 'locked'}],
  },
};

// A gateway with `sims` (docs/123 §5.1): the SMS default is 中国电信.
const _online = DeviceStatus(battery: 82, charging: false, network: 'wifi', sims: [
  Sim(subscription: 1, label: '中国电信', defaultSms: true, defaultVoice: true),
  Sim(subscription: 3, label: '中国移动'),
]);

const _oneSim = DeviceStatus(battery: 82, charging: false, network: 'wifi', sims: [
  Sim(subscription: 1, label: '中国电信', defaultSms: true, defaultVoice: true),
]);

/// The threads of Kevin's screenshot (2026-12-22, e.png), 中国电信 as subscription 1 and 中国移动 as
/// 3; the open conversation (any address: the fake answers every sms.list alike) is 华为's.
Map<String, Map<String, Object?>> _kevinSms() {
  Map<String, Object?> thread(int id, String address, String text, Duration ago, {int unread = 0, int sub = 1, String box = 'inbox'}) =>
      {'address': address, 'last': _sms(id, address, text, ago, read: unread == 0, sub: sub, box: box), 'count': unread + 2, 'unread': unread};
  const huawei = '1069384151234';
  return {
    'sms.threads': {
      'threads': [
        thread(60, huawei, '【华为】验证码：175343，用于华为账号登录。转发给他人可能导致账号被盗，请勿泄露。', const Duration(minutes: 12), unread: 1),
        thread(59, '1068496310001', '【荣耀】尊敬的开发者，您好！您于2026-12-21提交的应用已通过审核。', const Duration(minutes: 70), unread: 1),
        thread(58, '1068947210002', '【小米】您的验证码：934958，本验证码5分钟内有效，请勿泄露。', const Duration(minutes: 90)),
        thread(57, '+8613800138000', '好的，晚上七点楼下见。', const Duration(hours: 3), box: 'sent', sub: 3),
        thread(56, '10086900', '尊敬的客户，您好！您于12月22日拨打了10086，如对服务满意请回复1。', const Duration(hours: 26), unread: 1, sub: 3),
        thread(55, '1063020990103', '【vivo】开放平台短信验证码：851673，有效期10分钟。', const Duration(days: 2)),
        thread(54, '1068501030002', '【OPPO】验证码：519912，30分钟内有效，请勿告知他人。', const Duration(days: 3)),
        thread(53, '1063020990104', '【小米】小米账号10*****292登录验证码218846，请勿泄露。', const Duration(days: 4)),
        thread(52, '10086', '【余额查询】尊敬的客户，您的138****1234账户余额为 56.20 元。', const Duration(days: 10), sub: 3),
        thread(51, '1068479720001', '【妙见岛】您的验证码为：4575，请勿泄露于他人。', const Duration(days: 400), sub: 3),
      ],
    },
    'sms.list': {
      'messages': [
        _sms(45, huawei, '【华为】验证码：416800，用于华为账号登录。转发给他人可能导致账号被盗，请勿泄露。', const Duration(hours: 3), sub: 1),
        _sms(60, huawei, '【华为】验证码：175343，用于华为账号登录。转发给他人可能导致账号被盗，请勿泄露。', const Duration(minutes: 12), read: false, sub: 1),
      ],
    },
    'call.status': {'calls': const [], 'accounts': _accounts},
    'desktop.screens': {'screens': [{'id': 'desktop', 'state': 'ready'}]},
  };
}

RecentCalls _recents(Directory dir) {
  final file = File('${dir.path}/recent-calls.json');
  RecentCall call(String number, String dir, Duration ago, int? talked) => RecentCall(
    number: number,
    direction: dir == 'in' ? CallDirection.incoming : CallDirection.outgoing,
    started: _ago(ago),
    talked: talked == null ? null : Duration(seconds: talked),
  );
  file.writeAsStringSync(jsonEncode([
    for (final c in [
      call('+86 138 0013 8000', 'out', const Duration(minutes: 35), 252),
      call('021 6888 1234', 'in', const Duration(hours: 2), null),
      call('10086', 'out', const Duration(hours: 26), 95),
      call('+86 139 1234 5678', 'in', const Duration(days: 2, hours: 3), 1384),
      call('400 820 8820', 'out', const Duration(days: 4), null),
    ]) c.toJson(),
  ]));
  return RecentCalls(file);
}

void main() {
  final skip = _out == null || _fonts == null;
  late Directory tmp;

  setUpAll(() async {
    if (skip) return;
    Directory(_out!).createSync(recursive: true);
    tmp = Directory.systemTemp.createTempSync('rl-ui-shots');
    await _family('Noto Sans', ['NotoSans-Regular.ttf', 'NotoSans-Bold.ttf']);
    await _family('Noto Sans CJK SC', ['NotoSansCJKsc-Regular.otf', 'NotoSansCJKsc-Medium.otf', 'NotoSansCJKsc-Bold.otf']);
    await _family('Noto Sans Mono', ['NotoSansMono-Regular.ttf', 'NotoSansMono-Bold.ttf']);
    RungicTokens.fontFamilyOverride = 'Noto Sans';
    RungicTokens.fontFallbackOverride = ['Noto Sans CJK SC'];
    RungicTokens.monoFamily = 'Noto Sans Mono';
  });

  tearDownAll(() {
    if (!skip) tmp.deleteSync(recursive: true);
  });

  for (final brightness in Brightness.values) {
    final look = brightness.name;

    Future<Services> show(WidgetTester tester, Size size, {
      Section? section,
      LinkStatus status = LinkStatus.online,
      List<Map<String, Object?>> calls = const [],
      DeviceStatus? device = _online,
      String phoneName = 'G100',
      LinkCapabilities capabilities = LinkCapabilities.macos,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final services = fakeServices(fixtures: _fixtures(calls: calls), status: status, device: device, recents: _recents(tmp),
                                  phoneName: phoneName, capabilities: capabilities);
      await tester.pumpWidget(RepaintBoundary(key: _frame, child: RungicLinkApp(services: services, home: LinkShell(services: services, initial: section))));
      // The real centres load when the link comes online; this one is online from the start.
      await services.calls.refresh();
      await services.sms.refresh();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      return services;
    }

    // Timers (the pressed fill kept 150 ms) fire inside a pump; the animation they start needs
    // frames of its own.
    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
    }

    final active = {'id': 'c1', 'number': '+86 138 0013 8000', 'direction': 'out', 'state': 'active',
                    'since': _ago(const Duration(minutes: 4, seconds: 12)).millisecondsSinceEpoch};
    final ringing = {'id': 'c2', 'number': '021 6888 1234', 'direction': 'in', 'state': 'ringing',
                     'since': _ago(const Duration(seconds: 8)).millisecondsSinceEpoch};

    group('screens $look', () {
      testWidgets('menu-bar panel', (tester) async {
        await show(tester, _panel);
        await _shot(tester, 'panel-$look');
        await close(tester);
      }, skip: skip);

      testWidgets('menu-bar panel, the gateway named by its hex hostname', (tester) async {
        await show(tester, _panel, device: null, phoneName: '875835dc9f84');
        await _shot(tester, 'panel-hexname-$look');
        await close(tester);
      }, skip: skip);

      testWidgets('menu-bar panel, a call ringing', (tester) async {
        await show(tester, _panel, calls: [ringing]);
        await _shot(tester, 'panel-ringing-$look');
        await close(tester);
      }, skip: skip);

      testWidgets('menu-bar panel, phone offline', (tester) async {
        await show(tester, _panel, status: LinkStatus.offline, device: null);
        await _shot(tester, 'panel-offline-$look');
        await close(tester);
      }, skip: skip);

      testWidgets('pairing', (tester) async {
        await show(tester, _panel, status: LinkStatus.unpaired, device: null);
        await _shot(tester, 'pair-$look');
        await close(tester);
      }, skip: skip);

      testWidgets('短信', (tester) async {
        await show(tester, _window, section: Section.sms);
        await _shot(tester, 'sms-list-$look');
        await tester.tap(find.text('+86 138 0013 8000'));
        await settle(tester);
        await _shot(tester, 'sms-$look');
        // The reply's SIM: one row, the ChoiceSheet as on 电话.
        await tester.tap(find.text('用哪张卡'));
        await settle(tester);
        await _shot(tester, 'sms-sim-sheet-$look');
        await close(tester);
      }, skip: skip);

      // Kevin's list on the Mac mini (2026-12-22, e.png): service numbers that sign with 【brand】,
      // verification codes, two SIMs, unread and read. The open conversation is 华为's; the pointer
      // rests on 小米's row, so the selected and the hovered row show together.
      for (final (name, device) in [('sms-kevin', _online), ('sms-kevin-onesim', _oneSim)]) {
        testWidgets('短信 as Kevin has it ($name)', (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;     // hover highlights: a mouse platform
          final services = fakeServices(fixtures: _kevinSms(), device: device, recents: _recents(tmp));
          tester.view.physicalSize = _window;
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.platformBrightnessTestValue = brightness;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
          await tester.pumpWidget(RepaintBoundary(key: _frame, child: RungicLinkApp(services: services, home: LinkShell(services: services, initial: Section.sms))));
          await services.calls.refresh();
          await services.sms.refresh();
          await settle(tester);
          await _shot(tester, '$name-list-$look');
          // A click, not a touch: a touch would turn hover highlights off.
          final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
          await mouse.addPointer(location: const Offset(1000, 700));
          await tester.pump();
          await mouse.down(tester.getCenter(find.textContaining('用于华为账号登录').first));
          await mouse.up();
          await settle(tester);
          await mouse.moveTo(tester.getCenter(find.textContaining('本验证码5分钟内有效').first));
          await settle(tester);
          await _shot(tester, '$name-open-$look');
          await mouse.removePointer();
          await close(tester);
          debugDefaultTargetPlatformOverride = null;
        }, skip: skip);
      }

      // A pointer that has just come onto 电话: the frame 40 ms into its 100 ms fade, where the
      // fade from transparent black showed a grey darker than the hover fill (the flicker).
      testWidgets('sidebar hover, mid-fade', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;     // hover highlights: a mouse platform
        await show(tester, _window, section: Section.sms);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(1000, 700));
        await tester.pump();
        await mouse.moveTo(tester.getCenter(find.text('电话')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        await _shot(tester, 'sidebar-hover-mid-$look');
        await tester.pump(const Duration(milliseconds: 200));
        await _shot(tester, 'sidebar-hover-end-$look');
        await mouse.removePointer();
        await close(tester);
        debugDefaultTargetPlatformOverride = null;
      }, skip: skip);

      testWidgets('电话: recent calls and the dial pad', (tester) async {
        await show(tester, _window, section: Section.calls);
        await _shot(tester, 'calls-empty-$look');
        for (final digit in '13800138000'.split('')) {
          await tester.tap(find.descendant(of: find.byType(RDialPad), matching: find.text(digit)).first);
          await tester.pump(const Duration(milliseconds: 200));
        }
        await settle(tester);
        await _shot(tester, 'calls-$look');
        await close(tester);
      }, skip: skip);

      // The Mac mini on 2026-12-22 (real-1..3.png): the window's default size (1100×752 with the title
      // bar, 1100×720 inside), two SIMs and no SIM list, the gateway named by its hex hostname.
      testWidgets('电话 at the default window, as on the Mac mini', (tester) async {
        await show(tester, _window, section: Section.calls, device: null, phoneName: '875835dc9f84');
        await _shot(tester, 'calls-default-$look');
        if (find.text('用哪张卡').evaluate().isNotEmpty) {
          await tester.tap(find.text('用哪张卡'));
          await settle(tester);
          await _shot(tester, 'calls-default-sheet-$look');
        }
        await close(tester);
      }, skip: skip);

      testWidgets('电话 at the smallest main window, the phone naming its default SIM', (tester) async {
        await show(tester, const Size(960, 640), section: Section.calls, device: const DeviceStatus(
          battery: 82, network: 'wifi',
          sims: [Sim(subscription: 1, label: '中国电信'), Sim(subscription: 3, label: '中国移动', defaultVoice: true)],
        ));
        await _shot(tester, 'calls-small-sims-$look');
        await close(tester);
      }, skip: skip);

      testWidgets('电话: a call on this computer', (tester) async {
        final services = await show(tester, _window, section: Section.calls, calls: [active]);
        services.native.callAudio
          ..microphone = true
          ..started = const {'voiceProcessing': true, 'auto': true};
        services.calls.audio = FakeCallAudio('c1');
        services.calls.notifyListeners();
        await settle(tester);
        await _shot(tester, 'call-active-$look');
        await tester.tap(find.text('按键'));
        await settle(tester);
        await _shot(tester, 'call-keys-$look');
        services.calls.audio = null;
        await close(tester);
      }, skip: skip);

      testWidgets('电话: a call ringing', (tester) async {
        await show(tester, _window, section: Section.calls, calls: [ringing]);
        await _shot(tester, 'call-ringing-$look');
        await close(tester);
      }, skip: skip);

      testWidgets('远程桌面', (tester) async {
        await show(tester, _window, section: Section.desktop);
        await _shot(tester, 'desktop-$look');
        await close(tester);
      }, skip: skip);

      testWidgets('设置, 高级 and 调试 open, 麦克风测试', (tester) async {
        await show(tester, const Size(1100, 1180), section: Section.settings);
        await _shot(tester, 'settings-$look');
        await tester.tap(find.text('高级'));
        await settle(tester);
        await tester.tap(find.text('调试'));
        await settle(tester);
        await _shot(tester, 'settings-open-$look');
        await tester.tap(find.text('麦克风测试'));
        await settle(tester);
        await _shot(tester, 'mic-test-$look');
        await close(tester);
      }, skip: skip);
    });

    // Kevin 2026-12-22 “我们的界面要响应式”: every main screen at the three width classes, the Mac's
    // window (its capabilities) at each, and a phone (Android's) at compact: the same layout.
    group('responsive $look', () {
      for (final (width, size, capabilities) in [
        ('compact', const Size(393, 852), LinkCapabilities.macos),
        ('compact-android', const Size(393, 852), LinkCapabilities.android),
        ('medium', const Size(820, 1000), LinkCapabilities.macos),
        ('expanded', _window, LinkCapabilities.macos),
      ]) {
        testWidgets('短信 and 会话 ($width)', (tester) async {
          await show(tester, size, section: Section.sms, capabilities: capabilities);
          await _shot(tester, 'r-$width-sms-$look');
          await tester.tap(find.text('+86 138 0013 8000'));
          await settle(tester);
          await _shot(tester, 'r-$width-conversation-$look');
          await close(tester);
        }, skip: skip);

        testWidgets('电话 ($width)', (tester) async {
          await show(tester, size, section: Section.calls, capabilities: capabilities);
          await _shot(tester, 'r-$width-calls-$look');
          await close(tester);
        }, skip: skip);

        testWidgets('远程桌面 ($width)', (tester) async {
          await show(tester, size, section: Section.desktop, capabilities: capabilities);
          await _shot(tester, 'r-$width-desktop-$look');
          await close(tester);
        }, skip: skip);

        testWidgets('设置 ($width)', (tester) async {
          await show(tester, size, section: Section.settings, capabilities: capabilities);
          await _shot(tester, 'r-$width-settings-$look');
          await close(tester);
        }, skip: skip);

        testWidgets('配对 ($width)', (tester) async {
          await show(tester, size, status: LinkStatus.unpaired, device: null, capabilities: capabilities);
          await _shot(tester, 'r-$width-pair-$look');
          await close(tester);
        }, skip: skip);
      }
    });

    group('components $look', () {
      for (final (index, name, variants) in _gallery()) {
        testWidgets(name, (tester) async {
          tester.view.physicalSize = const Size(390, 2400);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final tokens = brightness == Brightness.dark ? RungicTokens.darkTokens : RungicTokens.lightTokens;
          await tester.pumpWidget(Localizations(
            locale: const Locale('en'),
            delegates: const [DefaultMaterialLocalizations.delegate, DefaultWidgetsLocalizations.delegate],
            child: MediaQuery(
              data: MediaQueryData(platformBrightness: brightness),
              child: RungicTheme(
                tokens: tokens,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: RepaintBoundary(key: _frame, child: _GalleryPage(name: name, variants: variants)),
                ),
              ),
            ),
          ));
          await tester.pump(const Duration(milliseconds: 400));
          await _shot(tester, 'component-$index-$look');
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 1));
        }, skip: skip);
      }
    });
  }
}

void _none() {}

/// Link's components in the QML gallery's sections (desktop/design/qml/Gallery.qml), numbered as
/// its pages are (01 Icon colours … 29 Progress): the same sample content and forced states, plus
/// the states only a Mac has (hover, keyboard focus), marked “(Link)”.
List<(String, String, List<(String, Widget)>)> _gallery() {
  const states = [('normal', RVisual.normal), ('pressed', RVisual.pressed), ('disabled', RVisual.disabled), ('hover (Link)', RVisual.hover)];
  final field = TextEditingController(text: 'sk-proj-xxxxxxxx3f9a');
  return [
    ('02', 'IconButton', [
      for (final (label, v) in states) (label, RIconButton(icon: 'keyboard', label: 'Keyboard', onPressed: _none, forced: v)),
      ('checked', const RIconButton(icon: 'keyboard', label: 'Keyboard', onPressed: _none, checked: true)),
      ('focus (Link)', const RIconButton(icon: 'keyboard', label: 'Keyboard', onPressed: _none, forcedFocus: true)),
      for (final (label, v) in states) ('small $label', RIconButton(icon: 'copy', label: 'Copy', small: true, onPressed: _none, forced: v)),
    ]),
    ('03', 'CircleButton', [
      for (final (label, v) in states) ('stop $label', RCircleButton(icon: 'stop', label: 'Stop', onPressed: _none, forced: v)),
      for (final (label, v) in states) ('send $label', RCircleButton(icon: 'send', label: 'Send', onPressed: _none, forced: v)),
    ]),
    ('04', 'PillButton', [
      for (final (label, v) in states) (label, RPillButton(icon: 'headset', label: 'Listen in', onPressed: _none, forced: v)),
      ('checked', const RPillButton(icon: 'headset', label: 'Listen in', onPressed: _none, checked: true)),
      ('focus (Link)', const RPillButton(icon: 'headset', label: 'Listen in', onPressed: _none, forcedFocus: true)),
      for (final (label, v) in states)
        ('negative $label', RPillButton(icon: 'hang-up', label: 'Hang up', negative: true, onPressed: _none, forced: v)),
    ]),
    ('05', 'PrimaryButton', [
      for (final (label, v) in states)
        (label, SizedBox(width: 300, child: RPrimaryButton(icon: 'download', label: 'Install Codex', expand: true, onPressed: _none, forced: v))),
      ('busy', const SizedBox(width: 300, child: RPrimaryButton(icon: 'download', label: 'Install Codex', expand: true, busy: true, onPressed: _none))),
      ('focus (Link)', const SizedBox(width: 300, child: RPrimaryButton(icon: 'download', label: 'Install Codex', expand: true, onPressed: _none, forcedFocus: true))),
    ]),
    ('06', 'SecondaryButton', [
      for (final (label, v) in states)
        (label, SizedBox(width: 300, child: RSecondaryButton(label: 'Remove key', negative: true, expand: true, onPressed: _none, forced: v))),
      ('focus (Link)', const SizedBox(width: 300, child: RSecondaryButton(label: 'Remove key', negative: true, expand: true, onPressed: _none, forcedFocus: true))),
    ]),
    ('07', 'NavItem', [
      for (final (label, v) in states)
        (label, SizedBox(width: 300, child: RNavItem(icon: 'settings', label: 'Settings', onTap: _none, enabled: v != RVisual.disabled, forced: v))),
      ('current', const SizedBox(width: 300, child: RNavItem(icon: 'settings', label: 'Settings', onTap: _none, current: true))),
      ('count (Link)', const SizedBox(width: 300, child: RNavItem(icon: 'message', label: '短信', onTap: _none, count: 2))),
      ('focus (Link)', const SizedBox(width: 300, child: RNavItem(icon: 'settings', label: 'Settings', onTap: _none, forcedFocus: true))),
    ]),
    ('08', 'ListRow', [
      for (final (label, v) in states)
        (label, SizedBox(width: 300, child: RListGroup(children: [
          RListRow(title: 'Codex', value: 'Installed', dot: RDot.positive, accessory: RAccessory.chevron, onTap: _none, enabled: v != RVisual.disabled, forced: v),
          RListRow(title: 'API Key', value: 'sk-…3f9a', valueMono: true, accessory: RAccessory.chevron, onTap: _none, enabled: v != RVisual.disabled, forced: v),
        ]))),
    ]),
    ('09', 'ChoiceRow', [
      for (final on in [false, true])
        for (final (label, v) in states)
          if (!(on && v == RVisual.disabled))
            ('$label · ${on ? 'on' : 'off'}', SizedBox(width: 300, child: RListGroup(children: [
              RChoiceRow(title: 'GPT-6.1-Sol', subtitle: 'Latest workhorse model for coding and everyday work.', checked: on, onTap: _none,
                         enabled: v != RVisual.disabled, forced: v),
            ]))),
    ]),
    ('10', 'ToggleRow', [
      for (final on in [false, true])
        for (final (label, v) in states)
          if (on == (v == RVisual.disabled) || v != RVisual.disabled)
            ('$label · ${on ? 'on' : 'off'}', SizedBox(width: 300, child: RListGroup(children: [
              RToggleRow(title: 'Read answers aloud', value: on, onChanged: (_) {}, enabled: v != RVisual.disabled, forced: v),
            ]))),
    ]),
    ('12', 'Toggle', [
      ('off', const RToggle(value: false)),
      ('on', const RToggle(value: true)),
      ('pressed-off', const RToggle(value: false, pressed: true)),
      ('pressed-on', const RToggle(value: true, pressed: true)),
      ('disabled-off', const RToggle(value: false, enabled: false)),
      ('disabled-on', const RToggle(value: true, enabled: false)),
    ]),
    ('13', 'RadioMark', [
      ('off', const RRadioMark(on: false)),
      ('on', const RRadioMark(on: true)),
      ('disabled-off', const RRadioMark(on: false, enabled: false)),
      ('disabled-on', const RRadioMark(on: true, enabled: false)),
    ]),
    ('25', 'CallBar', [
      ('connecting', const SizedBox(width: 330, child: RCallBar(mode: RCallMode.connecting, label: '+86 138 0013 8000', detail: '正在拨号', onOpen: _none, onHangUp: _none))),
      ('ringing (Link)', const SizedBox(width: 330, child: RCallBar(mode: RCallMode.ringing, label: '021 6888 1234', detail: '来电', onOpen: _none, onHangUp: _none, onAnswer: _none))),
      ('active', const SizedBox(width: 330, child: RCallBar(mode: RCallMode.active, label: '+86 138 0013 8000', detail: '04:12 · 通话中', onOpen: _none, onHangUp: _none))),
      ('holding', const SizedBox(width: 330, child: RCallBar(mode: RCallMode.holding, label: '+86 138 0013 8000', detail: '保持中', onOpen: _none, onHangUp: _none))),
    ]),
    ('26', 'CallPanel', [
      for (final (mode, label, detail) in [
        (RCallMode.active, '通话中', '04:12 · 去电'),
        (RCallMode.ringing, '来电', '00:08 · 来电'),
        (RCallMode.holding, '保持中', '04:12 · 去电'),
        (RCallMode.connecting, '正在拨号', ''),
      ])
        (mode.name, _CallCard(child: RCallPanel(
          mode: mode,
          title: '+86 138 0013 8000',
          detail: detail,
          label: label,
          controls: mode == RCallMode.ringing
              ? const [RCallControl(icon: 'phone', label: '接听', on: true, onTap: _none), RCallControl(icon: 'hang-up', label: '挂断', danger: true, onTap: _none)]
              : const [RCallControl(icon: 'dialpad', label: '按键', onTap: _none), RCallControl(icon: 'hang-up', label: '挂断', danger: true, onTap: _none)],
        ))),
    ]),
    ('27', 'SecretField', [
      for (final s in RFieldState.values)
        (s.name, SizedBox(width: 300, child: RField(controller: field, mono: true, forced: s, enabled: s != RFieldState.disabled))),
    ]),
    ('28', 'Note', [
      for (final tone in RTone.values)
        (tone == RTone.attention ? 'attention (Link)' : tone.name,
         SizedBox(width: 300, child: RNote('The key works. Connected to OpenAI.', tone: tone))),
    ]),
    ('29', 'Progress · BusyRing · ShineText', [
      ('progress', const SizedBox(width: 300, child: RProgress(value: 0.59))),
      ('busy ring', const RBusyRing()),
    ]),
  ];
}

/// The sheet the QML gallery puts a CallPanel on: 358 wide, background, a line around it.
class _CallCard extends StatelessWidget {
  const _CallCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    return Container(
      width: 358,
      padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceL, vertical: RungicTokens.spaceXl),
      decoration: BoxDecoration(
        color: c.background,
        borderRadius: BorderRadius.circular(RungicTokens.radiusSheet),
        border: Border.all(color: c.line),
      ),
      child: child,
    );
  }
}

/// One page of the gallery as Gallery.qml lays it out: the title row, the section's name in mono,
/// then each state above its name.
class _GalleryPage extends StatelessWidget {
  const _GalleryPage({required this.name, required this.variants});

  final String name;
  final List<(String, Widget)> variants;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    return Container(
      width: 390,
      constraints: const BoxConstraints(minHeight: 844),
      color: c.background,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(children: [
            Expanded(child: Text(t.dark ? 'States · Dark' : 'States · Light', style: t.text(RungicTokens.heading))),
            RPillButton(label: t.dark ? 'Light' : 'Dark', onPressed: _none),
          ]),
          const SizedBox(height: 20),
          Text(name, style: t.text(RungicTokens.label, color: c.dim, mono: true)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final (label, widget) in variants)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(label, style: t.text(RungicTokens.label, color: c.faint, mono: true).copyWith(fontSize: 11)),
                    const SizedBox(height: 4),
                    widget,
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }
}
