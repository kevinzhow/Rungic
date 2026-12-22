// Link's layout follows the window's width, never the platform (RungicWidth, docs/123 “界面”):
// compact (a phone held upright, the Mac's window made narrow), medium (a tablet, a narrower
// window) and expanded (the Mac's main window). These check which panes exist at each width, the
// compact list → conversation → back, that resizing keeps what is open, and that what only a
// native half has (the menu-bar panel) is decided by LinkCapabilities.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/desktop_page.dart';
import 'package:rungic_link_desktop/src/ui/rungic/rungic.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';

import 'support/fake_services.dart';

Map<String, Object?> _sms(Object id, String address, String text, {String box = 'inbox', bool read = true}) =>
    {'id': id, 'address': address, 'text': text, 'date': 1766400000000, 'box': box, 'read': read};

final _fixtures = <String, Map<String, Object?>>{
  'sms.threads': {
    'threads': [
      {'address': '10086', 'last': _sms(41, '10086', '【中国移动】流量已使用 80%', read: false), 'count': 3, 'unread': 1},
      {'address': '+86 138 0013 8000', 'last': _sms(40, '+86 138 0013 8000', '好的，晚上七点楼下见。', box: 'sent'), 'count': 2, 'unread': 0},
    ],
  },
  'sms.list': {
    'messages': [
      _sms(39, '+86 138 0013 8000', '楼下新开的那家湘菜，七点在门口等你。'),
      _sms(40, '+86 138 0013 8000', '好的，晚上七点楼下见。', box: 'sent'),
    ],
  },
  'call.status': {'calls': const [], 'accounts': const []},
};

const _compact = Size(360, 780);
const _medium = Size(800, 1000);
const _expanded = Size(1100, 720);

Future<Services> _show(WidgetTester tester, Size size, {Section? section = Section.sms,
                       LinkCapabilities capabilities = LinkCapabilities.macos}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final services = fakeServices(fixtures: _fixtures, capabilities: capabilities);
  await tester.pumpWidget(RungicLinkApp(services: services, home: LinkShell(services: services, initial: section)));
  await services.sms.refresh();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  return services;
}

Future<void> _resize(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 2));
}

final _list = find.byKey(const ValueKey('sms-list'));
final _conversation = find.byKey(const ValueKey('sms-conversation'));

void main() {
  // covers: desktop.rungic-link-android-client/E2
  test('width classes: compact below 600, expanded from 960, medium between', () {
    expect(RungicWidth.forWidth(360), RungicWidth.compact);
    expect(RungicWidth.forWidth(599), RungicWidth.compact);
    expect(RungicWidth.forWidth(600), RungicWidth.medium);
    expect(RungicWidth.forWidth(959), RungicWidth.medium);
    expect(RungicWidth.forWidth(960), RungicWidth.expanded);
    expect(RungicWidth.forWidth(1100), RungicWidth.expanded);
  });

  // covers: desktop.rungic-link-android-client/E2
  testWidgets('expanded: the sidebar, the list and the conversation side by side', (tester) async {
    await _show(tester, _expanded);
    expect(find.byType(Sidebar), findsOneWidget);
    expect(find.byType(SectionTabs), findsNothing);
    expect(_list, findsOneWidget);
    expect(_conversation, findsOneWidget);
    await _close(tester);
  });

  // covers: desktop.rungic-link-android-client/E2
  testWidgets('medium: a rail of the sections, the list and the conversation side by side', (tester) async {
    await _show(tester, _medium);
    expect(find.byType(Sidebar), findsNothing);
    expect(tester.widget<SectionTabs>(find.byType(SectionTabs)).axis, Axis.vertical);
    expect(tester.getSize(find.byType(SectionTabs)).width, lessThanOrEqualTo(RungicTokens.railWidth));
    expect(_list, findsOneWidget);
    expect(_conversation, findsOneWidget);
    expect(tester.getRect(_list).right, lessThanOrEqualTo(tester.getRect(_conversation).left));
    await _close(tester);
  });

  // covers: desktop.rungic-link-android-client/E2
  testWidgets('compact: one pane, the sections across the bottom; a conversation opens over the list and 返回 closes it', (tester) async {
    await _show(tester, _compact);
    expect(find.byType(Sidebar), findsNothing);
    final tabs = find.byType(SectionTabs);
    expect(tester.widget<SectionTabs>(tabs).axis, Axis.horizontal);
    expect(tester.getRect(tabs).bottom, _compact.height);
    expect(_list, findsOneWidget);
    expect(_conversation, findsNothing);

    await tester.tap(find.text('+86 138 0013 8000'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(_list, findsNothing);
    expect(_conversation, findsOneWidget);
    expect(find.text('楼下新开的那家湘菜，七点在门口等你。'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('返回短信列表'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(_list, findsOneWidget);
    expect(_conversation, findsNothing);
    await _close(tester);
  });

  // covers: desktop.rungic-link-android-client/E2
  testWidgets('compact: the system back closes the conversation before it leaves the app', (tester) async {
    await _show(tester, _compact);
    await tester.tap(find.text('+86 138 0013 8000'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(_conversation, findsOneWidget);
    final handled = await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(handled, isTrue);
    expect(_list, findsOneWidget);
    expect(_conversation, findsNothing);
    await _close(tester);
  });

  // covers: desktop.rungic-link-android-client/E2
  testWidgets('resizing keeps the open conversation: compact → expanded → compact', (tester) async {
    await _show(tester, _compact);
    await tester.tap(find.text('+86 138 0013 8000'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await _resize(tester, _expanded);
    expect(find.byType(Sidebar), findsOneWidget);
    expect(_list, findsOneWidget);
    expect(find.text('楼下新开的那家湘菜，七点在门口等你。'), findsOneWidget);

    await _resize(tester, _compact);
    expect(_list, findsNothing);
    expect(find.text('楼下新开的那家湘菜，七点在门口等你。'), findsOneWidget);
    await _close(tester);
  });

  // covers: desktop.rungic-link-android-client/E2
  testWidgets('compact 电话: the dial pad or the recent calls, one at a time', (tester) async {
    await _show(tester, _compact, section: Section.calls);
    expect(find.byKey(const ValueKey('calls-side')), findsOneWidget);
    expect(find.text('拨打'), findsOneWidget);
    await tester.tap(find.text('最近通话'));
    await tester.pump();
    expect(find.byKey(const ValueKey('calls-side')), findsNothing);
    expect(find.byKey(const ValueKey('calls-recent')), findsOneWidget);
    expect(find.text('还没有通话'), findsOneWidget);
    await _close(tester);
  });

  // covers: desktop.rungic-link-android-client/E2
  testWidgets('the bar at the bottom switches sections and counts the unread', (tester) async {
    await _show(tester, _compact);
    expect(find.descendant(of: find.byKey(const ValueKey('tab-sms')), matching: find.text('1')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tab-settings')));
    await tester.pump();
    expect(LinkNav.of(tester.element(find.byType(SectionTabs))).section, Section.settings);
    await _close(tester);
  });

  // covers: desktop.rungic-link-android-client/E3
  testWidgets('without a menu bar the app opens at its pages, at any width', (tester) async {
    for (final size in [_compact, _expanded]) {
      await _show(tester, size, section: null, capabilities: LinkCapabilities.android);
      expect(find.byType(MenuPanel), findsNothing);
      expect(_list, findsOneWidget);
      await _close(tester);
    }
  });

  // covers: desktop.rungic-link-android-client/E3
  testWidgets('with a menu bar it opens at the panel, and a narrow main window is the phone’s layout', (tester) async {
    final services = await _show(tester, _expanded, section: null);
    expect(find.byType(MenuPanel), findsOneWidget);
    await tester.tap(find.text('短信'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(Sidebar), findsOneWidget);
    await _resize(tester, _compact);
    expect(tester.widget<SectionTabs>(find.byType(SectionTabs)).axis, Axis.horizontal);
    expect(services.link.status, LinkStatus.online);
    await _close(tester);
  });

  // covers: desktop.rungic-link-android-client/E3
  testWidgets('wording follows the device: 这台设备 on Android, 这台电脑 on a Mac', (tester) async {
    for (final (capabilities, here) in [(LinkCapabilities.android, '这台设备'), (LinkCapabilities.macos, '这台电脑')]) {
      await _show(tester, _compact, section: Section.settings, capabilities: capabilities);
      expect(find.text('允许$here使用'), findsOneWidget);
      await _close(tester);
    }
  });

  // covers: desktop.rungic-link-android-client/E4
  // covers: desktop.rungic-link-ios-client/E5
  testWidgets('a remote desktop whose picture lies below Flutter clears the window ground while it shows', (tester) async {
    Color ground() => tester.widget<ColoredBox>(
          find.descendant(of: find.byType(RungicFrame), matching: find.byType(ColoredBox)).first).color;
    // An iPhone's picture is a texture inside Flutter's own, as a Mac's: a cleared ground there
    // would be a hole with nothing under it.
    for (final (capabilities, through) in [
      (LinkCapabilities.android, true),
      (LinkCapabilities.macos, false),
      (LinkCapabilities.ios, false),
    ]) {
      final services = await _show(tester, _compact, section: Section.desktop, capabilities: capabilities);
      final opaque = ground();
      expect(opaque.a, 1.0);
      unawaited(Navigator.of(tester.element(find.byType(LinkShell))).push(
        PageRouteBuilder<void>(pageBuilder: (_, _, _) => DesktopPage(services: services)),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(ground().a, through ? 0.0 : 1.0, reason: capabilities.platform);
      // The page paints its own ground, under its header and around the picture.
      final page = find.descendant(of: find.byType(DesktopPage), matching: find.byType(ColoredBox)).first;
      expect(tester.widget<ColoredBox>(page).color, opaque);
      Navigator.of(tester.element(find.byType(DesktopPage))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(RungicFrame.seeThrough.value, 0);
      expect(ground(), opaque, reason: capabilities.platform);
      await _close(tester);
    }
  });

  // covers: desktop.rungic-link-android-client/E1
  testWidgets('a tap on a text’s notification shows its conversation, from another page', (tester) async {
    // Emulator, 2026-12-22: the tap opened the app at the list. macOS names the tap differently.
    for (final (capabilities, action) in [
      (LinkCapabilities.android, 'open'),
      (LinkCapabilities.macos, 'com.apple.UNNotificationDefaultActionIdentifier'),
    ]) {
      await _show(tester, _compact, section: Section.calls, capabilities: capabilities);
      expect(_list, findsNothing);
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'rungic_link/native',
        const StandardMethodCodec().encodeMethodCall(MethodCall('notificationAction', {
          'id': 'sms-inbox-41',
          'action': action,
          'info': {'address': '10086'},
        })),
        (_) {},
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(_conversation, findsOneWidget, reason: capabilities.platform);
      expect(find.text('【中国移动】流量已使用 80%'), findsNothing, reason: 'the conversation, not the list');
      await _close(tester);
    }
  });

  // covers: desktop.rungic-link-android-client/E1
  testWidgets('a sender named by its 【brand】 keeps the name after a reply from here', (tester) async {
    // Emulator, 2026-12-22: 京东 became 10690000 once the newest message was the reply sent from here.
    tester.view.physicalSize = _compact;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final services = fakeServices(fixtures: {
      'sms.threads': {
        'threads': [
          {'address': '10690000', 'last': _sms(52, '10690000', 'OK', box: 'sent'), 'count': 2, 'unread': 0},
        ],
      },
      'sms.list': {
        'messages': [_sms(51, '10690000', '【京东】验证码 175343，5分钟内有效。'), _sms(52, '10690000', 'OK', box: 'sent')],
      },
      'call.status': {'calls': const [], 'accounts': const []},
    }, capabilities: LinkCapabilities.android);
    await tester.pumpWidget(RungicLinkApp(services: services, home: LinkShell(services: services, initial: Section.sms)));
    await services.sms.refresh();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('京东'), findsOneWidget);
    expect(_list, findsOneWidget);
    await _close(tester);
  });
}
