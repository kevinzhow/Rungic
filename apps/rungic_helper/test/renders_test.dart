// covers: desktop.rungic-helper/E6
//
// Renders of every page and state at phone width (390 × 844, and `-long`: the whole page), with
// real fonts (Noto Sans, Noto Sans CJK SC), written only when asked:
//
//   RUNGIC_HELPER_RENDERS=out RUNGIC_HELPER_FONTS=fonts flutter test test/renders_test.dart

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_helper/src/app.dart';
import 'package:rungic_helper/src/native.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'support/fake_native.dart';

final _out = Platform.environment['RUNGIC_HELPER_RENDERS'];
final _fonts = Platform.environment['RUNGIC_HELPER_FONTS'];
const _frame = ValueKey('frame');
const _phone = Size(390, 844);

Future<void> _family(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final file in files) {
    loader.addFont(Future.value(ByteData.sublistView(File('$_fonts/$file').readAsBytesSync())));
  }
  await loader.load();
}

void main() {
  final skip = _out == null || _fonts == null;

  setUpAll(() async {
    if (skip) return;
    Directory(_out!).createSync(recursive: true);
    await _family('Noto Sans', ['NotoSans-Regular.ttf', 'NotoSans-Bold.ttf']);
    await _family('Noto Sans CJK SC', ['NotoSansCJKsc-Regular.otf', 'NotoSansCJKsc-Medium.otf', 'NotoSansCJKsc-Bold.otf']);
    RungicTokens.fontFamilyOverride = 'Noto Sans';
    RungicTokens.fontFallbackOverride = ['Noto Sans CJK SC'];
  });

  /// One picture of the app in [s] after [then] (taps); [long]: also the whole page, the height
  /// grown until the page no longer scrolls.
  Future<void> shot(WidgetTester tester, String name, HelperStatus s,
      {Future<void> Function(FakeNative native)? then, bool long = true, Brightness look = Brightness.light}) async {
    tester.view.physicalSize = _phone;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.platformBrightnessTestValue = look;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final native = FakeNative(s);
    await tester.pumpWidget(RepaintBoundary(key: _frame, child: HelperApp(key: UniqueKey(), native: native, now: fixedNow)));
    await tester.pump();
    if (then != null) await then(native);
    await tester.pump(const Duration(milliseconds: 600));
    Future<void> write(String file) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$_out/$file.png').writeAsBytesSync(png!.buffer.asUint8List());
        image.dispose();
      });
    }
    await write(name);
    if (long) {
      final extra = tester.state<ScrollableState>(find.byType(Scrollable).last).position.maxScrollExtent;
      if (extra > 0) {
        tester.view.physicalSize = Size(_phone.width, _phone.height + extra);
        await tester.pump(const Duration(milliseconds: 600));
      }
      await write('$name-long');
    }
    await tester.pumpWidget(const SizedBox());
  }

  Future<void> Function(FakeNative) tap(WidgetTester tester, String text, [List<HelperStatus> after = const []]) => (native) async {
    await tester.tap(find.text(text).first);
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    for (final s in after) {
      native.emit(s);
      await tester.pump();
    }
  };

  testWidgets('Rungic 助手: every page and state', (tester) async {
    await shot(tester, '31-first-run', firstRun);
    await shot(tester, '31-first-run-notifications-on', const HelperStatus(notifications: true));
    await shot(tester, '32-home-not-paired', notPaired);
    await shot(tester, '37-home-wired-running', wiredRunning);
    await shot(tester, '37-home-wired-running-dark', wiredRunning, look: Brightness.dark);
    await shot(tester, '37c-home-unplugged', unplugged);
    await shot(tester, '37d-home-wireless-running', wirelessRunning);
    await shot(tester, '37e-home-neither', neither);
    await shot(tester, '37g-helper-home-wired-silent', wiredSilent);
    await shot(tester, '37f-start-mode-sheet', wiredRunning, then: tap(tester, '启动方式'), long: false);
    await shot(tester, '39-stop-panel', wiredRunning, then: tap(tester, '停止'));
    await shot(tester, 'home-stopped-by-user', stoppedByUser);
    await shot(tester, 'home-failed', failed);
    await shot(tester, '33-guide-developer-options', guide1, then: tap(tester, '开启'));
    await shot(tester, '34-guide-wireless-debugging', guide2, then: tap(tester, '开启'));
    await shot(tester, '35-guide-pairing', guide3, then: tap(tester, '开启'));
    await shot(tester, '35-guide-pairing-waiting', guide3, then: tap(tester, '开启', [guide3Waiting]));
    await shot(tester, '35-guide-pairing-working', guide3, then: tap(tester, '开启', [guide3Pairing]));
  }, skip: skip);
}
