// Edge to edge (docs/123 “边到边”): Android 15 and later draw every app under the status bar, the
// navigation bar and a cut-out, iOS always has, and RungicFrame.drawUnderSystemBars asks the same
// of older Android with one call made on every platform. One rule, REdgeFrame, on every platform: a
// bar with its own ground paints it out to the screen's edges, what is read or touched stays in the
// safe area, nothing is padded twice, the soft keyboard is kept clear. These give the view non-zero
// padding, view padding and insets, as a phone does, and check where the grounds and the controls
// land; a Mac (all zero) keeps its layout.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/platform/capabilities.dart';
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
      {'address': '10086', 'last': _sms(41, '10086', '【中国移动】流量已使用 80%', read: false), 'count': 1, 'unread': 1},
    ],
  },
  'sms.list': {'messages': [_sms(41, '10086', '【中国移动】流量已使用 80%', read: false)]},
  'call.status': {'calls': const [], 'accounts': const []},
};

/// A phone held upright: the status bar, three-button navigation (48) or the gesture bar.
const _portrait = Size(412, 915);
const _statusBar = 24.0;
const _navBar = 48.0;

/// The same phone turned, its cut-out on the left and the navigation bar on the right.
const _landscape = Size(915, 412);
const _cutout = 40.0;

/// An iPhone: the status bar under the Dynamic Island and the home indicator.
const _island = 59.0;
const _homeIndicator = 34.0;

Future<Services> _show(WidgetTester tester, Size size, {
  EdgeInsets padding = EdgeInsets.zero,
  EdgeInsets? viewPadding,
  EdgeInsets insets = EdgeInsets.zero,
  Section section = Section.sms,
  LinkCapabilities capabilities = LinkCapabilities.android,
  Brightness brightness = Brightness.light,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = _fake(padding);
  tester.view.viewPadding = _fake(viewPadding ?? padding);
  tester.view.viewInsets = _fake(insets);
  tester.platformDispatcher.platformBrightnessTestValue = brightness;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  final services = fakeServices(fixtures: _fixtures, capabilities: capabilities);
  await tester.pumpWidget(RungicLinkApp(services: services, home: LinkShell(services: services, initial: section)));
  await services.sms.refresh();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  return services;
}

FakeViewPadding _fake(EdgeInsets e) => FakeViewPadding(left: e.left, top: e.top, right: e.right, bottom: e.bottom);

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

Rect _rect(WidgetTester tester, Finder finder) => tester.getRect(finder);

/// The ground REdgeFrame paints under a bar: the ColoredBox of [color] nearest above [of].
Rect _groundOf(WidgetTester tester, Finder of, Color color) {
  final grounds = find.ancestor(of: of, matching: find.byWidgetPredicate((w) => w is ColoredBox && w.color == color));
  return tester.getRect(grounds.first);
}

RungicColors _colors(WidgetTester tester) => RungicTheme.of(tester.element(find.byType(LinkShell))).colors;

void main() {
  // covers: desktop.rungic-link-android-client/E9
  testWidgets('compact: the sections bar paints under the navigation bar, its buttons stay above it', (tester) async {
    for (final bottom in [_navBar, 24.0]) {                  // three buttons, the gesture bar
      await _show(tester, _portrait, padding: EdgeInsets.only(top: _statusBar, bottom: bottom));
      final c = _colors(tester);
      final tab = find.byKey(const ValueKey('tab-sms'));
      expect(_rect(tester, tab).bottom, _portrait.height - bottom, reason: 'the bar sits on the navigation bar');
      final ground = _groundOf(tester, tab, c.side);
      expect(ground.bottom, _portrait.height, reason: 'its ground reaches the screen edge');
      expect(ground.left, 0);
      expect(ground.right, _portrait.width);
      // The page's header keeps below the status bar; the page ground goes under it.
      expect(_rect(tester, find.text('短信').first).top, greaterThanOrEqualTo(_statusBar));
      expect(_groundOf(tester, find.text('短信').first, c.background).top, 0);
      await _close(tester);
    }
  });

  // covers: desktop.rungic-link-android-client/E9
  testWidgets('a page inside the frame sees no padding the frame has already taken', (tester) async {
    await _show(tester, _portrait, padding: EdgeInsets.only(top: _statusBar, bottom: _navBar));
    final page = tester.element(find.byType(IndexedStack));
    expect(MediaQuery.paddingOf(page), EdgeInsets.zero);
    // The bar at the bottom took the navigation bar; the body only the status bar.
    final bar = tester.element(find.byType(SectionTabs));
    expect(MediaQuery.paddingOf(bar).bottom, 0);
    await _close(tester);
  });

  // covers: desktop.rungic-link-android-client/E9
  testWidgets('landscape with a cut-out: the rail paints under the status bar and the cut-out, the page clears the navigation bar', (tester) async {
    await _show(tester, _landscape,
                padding: const EdgeInsets.only(left: _cutout, top: _statusBar, right: _navBar));
    final c = _colors(tester);
    final tab = find.byKey(const ValueKey('tab-sms'));
    final rail = _groundOf(tester, tab, c.side);
    expect(rail.left, 0, reason: 'the rail ground fills the cut-out');
    expect(rail.top, 0, reason: 'and goes under the status bar');
    expect(rail.bottom, _landscape.height);
    expect(rail.width, _cutout + RungicTokens.railWidth);
    expect(_rect(tester, tab).left, greaterThanOrEqualTo(_cutout));
    expect(_rect(tester, tab).top, greaterThanOrEqualTo(_statusBar));
    // The list and the conversation end before the navigation bar on the right.
    final page = _rect(tester, find.byType(IndexedStack));
    expect(page.right, _landscape.width - _navBar);
    expect(page.top, _statusBar);
    await _close(tester);
  });

  // covers: desktop.rungic-link-android-client/E9
  testWidgets('the keyboard: the composer sits on it, not on it plus the navigation bar', (tester) async {
    const keyboard = 320.0;
    // Android reports the keyboard as a view inset; the navigation bar's padding under it is then
    // zero (MediaQueryData.padding), its view padding stays.
    await _show(tester, _portrait,
                padding: const EdgeInsets.only(top: _statusBar),
                viewPadding: const EdgeInsets.only(top: _statusBar, bottom: _navBar),
                insets: const EdgeInsets.only(bottom: keyboard));
    await tester.tap(find.text('中国移动'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final field = _rect(tester, find.byType(RField));
    expect(field.bottom, _portrait.height - keyboard - RungicTokens.spaceL);
    expect(find.byType(SectionTabs), findsNothing, reason: 'the sections bar hides while the keyboard is up');
    await _close(tester);
  });

  // covers: desktop.rungic-link-android-client/E9
  testWidgets('the remote desktop page: ground to the edges, header and picture in the safe area', (tester) async {
    final services = await _show(tester, _portrait, padding: EdgeInsets.only(top: _statusBar, bottom: _navBar),
                                 section: Section.desktop);
    unawaited(Navigator.of(tester.element(find.byType(LinkShell))).push(
      PageRouteBuilder<void>(pageBuilder: (_, _, _) => DesktopPage(services: services)),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final page = find.byType(DesktopPage);
    final ground = find.descendant(of: page, matching: find.byType(ColoredBox)).first;
    expect(_rect(tester, ground), Offset.zero & _portrait);
    final back = find.descendant(of: page, matching: find.byType(RIconButton)).first;
    expect(_rect(tester, back).top, greaterThanOrEqualTo(_statusBar));
    final body = tester.element(find.descendant(of: page, matching: find.byType(REmptyState)).first);
    expect(MediaQuery.paddingOf(body), EdgeInsets.zero);
    expect(tester.getRect(find.byElementPredicate((e) => e == body)).bottom, lessThanOrEqualTo(_portrait.height - _navBar));
    Navigator.of(tester.element(page)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await _close(tester);
  });

  // covers: desktop.rungic-link-android-client/E9
  testWidgets('the picture takes the screen edges from the back gesture only while the remote desktop page is on screen',
              (tester) async {
    void become(List<AppLifecycleState> states) => states.forEach(tester.binding.handleAppLifecycleStateChanged);
    become([AppLifecycleState.resumed]);
    final asks = <Object?>[];
    final services = await _show(tester, _portrait, padding: EdgeInsets.only(top: _statusBar, bottom: _navBar),
                                 section: Section.desktop);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('rungic_link/native'), (call) async {
      if (call.method == 'edgeGestures') asks.add((call.arguments as Map)['picture']);
      return null;
    });
    addTearDown(muteNativeChannels);
    // The app's start and the shell's pages keep the system's edge swipe.
    expect(asks, isEmpty);
    unawaited(Navigator.of(tester.element(find.byType(LinkShell))).push(
      PageRouteBuilder<void>(pageBuilder: (_, _, _) => DesktopPage(services: services)),
    ));
    await tester.pump();
    expect(asks, [true]);
    await tester.pump(const Duration(milliseconds: 400));
    // Away: the edges are the system's (another app, the launcher); back: the picture's again.
    become([AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
    expect(asks, [true, false]);
    become([AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
    expect(asks, [true, false, true]);
    // 断开并返回: given back at the pop, before the exit transition, and never asked for again.
    await tester.tap(find.descendant(of: find.byType(DesktopPage), matching: find.byType(RIconButton)).first);
    await tester.pump();
    expect(asks.sublist(3), [false]);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(DesktopPage), findsNothing);
    become([AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
    become([AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
    expect(asks.sublist(3), everyElement(isFalse));
    await _close(tester);
  });

  // covers: desktop.rungic-link-android-client/E9
  testWidgets('a choice sheet: its ground under the navigation bar, every choice above it', (tester) async {
    await _show(tester, _portrait, padding: EdgeInsets.only(top: _statusBar, bottom: _navBar));
    unawaited(showRChoiceSheet<int>(
      tester.element(find.byType(LinkShell)),
      title: '用哪张卡发',
      choices: const [RChoice(1, '中国电信'), RChoice(3, '中国移动')],
      current: 1,
      onChosen: (_) {},
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final last = _rect(tester, find.widgetWithText(RChoiceRow, '中国移动'));
    expect(last.bottom, lessThanOrEqualTo(_portrait.height - _navBar));
    final sheet = find.ancestor(of: find.text('用哪张卡发'), matching: find.byType(DecoratedBox)).first;
    expect(_rect(tester, sheet).bottom, _portrait.height);
    await _close(tester);
  });

  // covers: desktop.rungic-link-ios-client/E1
  testWidgets('an iPhone: the same rule under the Dynamic Island and over the home indicator', (tester) async {
    await _show(tester, _portrait, padding: EdgeInsets.only(top: _island, bottom: _homeIndicator),
                capabilities: LinkCapabilities.ios);
    final c = _colors(tester);
    final tab = find.byKey(const ValueKey('tab-sms'));
    expect(_rect(tester, tab).bottom, _portrait.height - _homeIndicator);
    expect(_groundOf(tester, tab, c.side).bottom, _portrait.height);
    expect(_rect(tester, find.text('短信').first).top, greaterThanOrEqualTo(_island));
    await _close(tester);
  });

  // covers: desktop.rungic-link-mac/E8
  testWidgets('a Mac (no insets) keeps its layout: the bar on the window edge, the sidebar at the left', (tester) async {
    await _show(tester, const Size(360, 780), capabilities: LinkCapabilities.macos);
    final tab = find.byKey(const ValueKey('tab-sms'));
    expect(_rect(tester, tab).bottom, 780);
    await _close(tester);
    await _show(tester, const Size(1100, 720), capabilities: LinkCapabilities.macos);
    final sidebar = _rect(tester, find.byType(Sidebar));
    expect(sidebar.left, 0);
    expect(sidebar.top, 0);
    expect(sidebar.width, RungicTokens.sidebarWidth);
    expect(sidebar.height, 720);
    await _close(tester);
  });

  // covers: desktop.rungic-link-android-client/E9
  testWidgets('the system bars are see-through, with icons that read on the light and the dark look', (tester) async {
    for (final (brightness, icons) in [(Brightness.light, Brightness.dark), (Brightness.dark, Brightness.light)]) {
      await _show(tester, _portrait, padding: EdgeInsets.only(top: _statusBar, bottom: _navBar), brightness: brightness);
      final style = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first).value;
      expect(style.statusBarIconBrightness, icons, reason: '$brightness');
      expect(style.systemNavigationBarIconBrightness, icons, reason: '$brightness');
      expect(style.statusBarBrightness, brightness, reason: 'iOS: $brightness');
      expect(style.statusBarColor!.a, 0);
      expect(style.systemNavigationBarColor!.a, 0);
      expect(style.systemNavigationBarContrastEnforced, isFalse);
      expect(style.systemStatusBarContrastEnforced, isFalse);
      // The one Flutter applies: the region over the whole screen.
      expect(_rect(tester, find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first), Offset.zero & _portrait);
      await _close(tester);
    }
  });

  // covers: desktop.rungic-link-android-client/E9
  testWidgets('every platform asks to draw under the system bars, at start and on each return', (tester) async {
    final asks = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setEnabledSystemUIMode') asks.add(call.arguments);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    void become(List<AppLifecycleState> states) => states.forEach(tester.binding.handleAppLifecycleStateChanged);
    become([AppLifecycleState.detached]);
    final listener = RungicFrame.drawUnderSystemBars();
    addTearDown(listener.dispose);
    expect(asks, ['SystemUiMode.edgeToEdge']);
    // Android: the engine runs before any activity; the ask must reach the one that shows the app.
    become([AppLifecycleState.resumed]);
    expect(asks, ['SystemUiMode.edgeToEdge', 'SystemUiMode.edgeToEdge']);
    become([AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
    expect(asks, hasLength(2));
    become([AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
    expect(asks, hasLength(3));
  });
}
