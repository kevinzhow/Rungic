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
    // The six digits of 登记 and 配对新设备 (as the design's renders).
    if (File('$_fonts/NotoSansMono-Regular.ttf').existsSync()) {
      await _family('Noto Sans Mono', ['NotoSansMono-Regular.ttf', 'NotoSansMono-Bold.ttf']);
      RungicTokens.monoFamily = 'Noto Sans Mono';
    }
  });

  /// One picture of the app in [s] after [then] (taps); [long]: also the whole page, the height
  /// grown until the page no longer scrolls.
  /// [size] and [ratio]: the view (390 × 844 at 1× by default, pictures at 2×); [padding]: the
  /// system bars and cut-outs.
  Future<void> shot(WidgetTester tester, String name, HelperStatus s,
      {Future<void> Function(FakeNative native)? then, bool long = true, Brightness look = Brightness.light,
       Size size = _phone, double ratio = 1, FakeViewPadding padding = FakeViewPadding.zero}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = ratio;
    tester.view.padding = padding;
    tester.view.viewPadding = padding;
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
        final image = await boundary.toImage(pixelRatio: ratio == 1 ? 2 : ratio);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$_out/$file.png').writeAsBytesSync(png!.buffer.asUint8List());
        image.dispose();
      });
    }
    await write(name);
    if (long) {
      final extra = tester.state<ScrollableState>(find.byType(Scrollable).last).position.maxScrollExtent;
      if (extra > 0) {
        tester.view.physicalSize = Size(size.width, size.height + extra * ratio);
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

  // 网关模式 (design §2.2, §2.3; its PNGs 1–4).
  testWidgets('Rungic 助手: 网关模式', (tester) async {
    const code = GatewayRegistration(state: 'code', address: '192.0.2.5:47390', via: 'wifi', code: '482913', host: 'host-a');
    await shot(tester, 'g1a-home-unset', withGateway(const GatewayStatus()));
    await shot(tester, 'g1b-home-up', gatewayUp);
    await shot(tester, 'g1c-home-down', gatewayRetrying);
    await shot(tester, 'g1d-home-mismatch', gatewayMismatch);
    await shot(tester, 'g1e-home-forgotten', gatewayForgotten);
    await shot(tester, 'g2a-fill', withGateway(const GatewayStatus()), then: tap(tester, '填写'));
    await shot(tester, 'g2b-register', withGateway(const GatewayStatus()), then: (native) async {
      await tap(tester, '填写')(native);
      await tester.tap(find.text('连接'));
      await tester.pump();
      native.emit(registering(code));
      await tester.pump();
    });
    await shot(tester, 'g2c-detail', gatewayUp, then: tap(tester, '192.0.2.5 · 经 Wi-Fi · 连着'));
    await shot(tester, 'g2d-detail-down', gatewayRetrying, then: tap(tester, 'host-a'));
    for (final (name, problem) in [
      ('g3a-unreachable', const GatewayProblem('no_answer', host: '192.0.2.5')),
      ('g3b-wrong-name', const GatewayProblem('name_not_found', host: 'host-a.example')),
      ('g3c-has-phone', const GatewayProblem('has_phone', phone: 'X60')),
    ]) {
      await shot(tester, name, withGateway(const GatewayStatus()), then: (native) async {
        await tap(tester, '填写')(native);
        await tester.tap(find.text('连接'));
        await tester.pump();
        native.emit(registering(GatewayRegistration(state: 'failed', address: '192.0.2.5:47390', host: 'host-a', problem: problem)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300)); // the field's red edge animates in
      });
    }
  }, skip: skip);

  // The always-open pairing and the title (Kevin 2026-12-23), each light and dark.
  testWidgets('Rungic 助手: 网关模式 pairing, light and dark', (tester) async {
    Future<void> back(FakeNative native) async {
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.byType(RIconButton).first);
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 300));
      }
    }
    Future<void> emit(FakeNative native, HelperStatus s) async {
      await tester.pump(const Duration(milliseconds: 600));
      native.emit(s);
      await tester.pump();
    }
    const accepted = PairRequest(id: 3, name: '我的 MacBook', platform: 'macos', code: '615027',
        grants: ['sms', 'calls', 'android'], accepted: true);
    final paused = pairingWith(pairingAt(gate: PairGate.paused, until: pausedUntil));
    final asking = pairingWith(pairingAt(request: macRequest));
    final shots = <(String, HelperStatus, Future<void> Function(FakeNative)?)>[
      ('g1b-home-up', gatewayUp, null),
      ('g1c-home-down', gatewayRetrying, null),
      ('g1f-home-connecting', gatewayConnecting, null),
      ('g1g-home-paused', paused, null),
      ('g1h-home-request', asking, back),
      ('g4a-pair-open', gatewayUp, tap(tester, '配对新设备')),
      ('g4b-pair-paused', paused, tap(tester, '配对新设备')),
      ('g4c-confirm', asking, null),
      ('g4d-confirm-accepted', pairingWith(pairingAt(request: accepted)), null),
      ('g4e-confirm-paired', asking, (n) => emit(n, pairingWith(pairingAt(outcome: const PairOutcome('paired', name: '我的 MacBook'))))),
      ('g4f-confirm-declined', asking, (n) => emit(n, pairingWith(pairingAt(outcome: const PairOutcome('declined', name: '我的 MacBook'))))),
      ('g4g-confirm-timeout', asking, (n) => emit(n, pairingWith(pairingAt(outcome: const PairOutcome('timeout', name: '我的 MacBook'))))),
    ];
    for (final (name, s, then) in shots) {
      await shot(tester, name, s, then: then);
      await shot(tester, '$name-dark', s, then: then, look: Brightness.dark);
    }
  }, skip: skip);

  // The X70 in landscape (2780 × 1264 at 3×, 2026-12-23 12:57Z): the confirm page's answer in view;
  // a paired computer that never connected (no address).
  testWidgets('Rungic 助手: 网关模式 landscape confirm and an offline peer', (tester) async {
    Future<void> emit(FakeNative native, HelperStatus s) async {
      await tester.pump(const Duration(milliseconds: 600));
      native.emit(s);
      await tester.pump();
    }
    const accepted = PairRequest(id: 3, name: '我的 MacBook', platform: 'macos', code: '615027',
        grants: ['sms', 'calls', 'android'], accepted: true);
    final asking = pairingWith(pairingAt(request: macRequest));
    final shots = <(String, HelperStatus, Future<void> Function(FakeNative)?)>[
      ('g4c-confirm-landscape', asking, null),
      ('g4d-confirm-accepted-landscape', pairingWith(pairingAt(request: accepted)), null),
      ('g4e-confirm-paired-landscape', asking, (n) => emit(n, pairingWith(pairingAt(outcome: const PairOutcome('paired', name: '我的 MacBook'))))),
    ];
    for (final (name, s, then) in shots) {
      for (final look in Brightness.values) {
        await shot(tester, look == Brightness.dark ? '$name-dark' : name, s, then: then, look: look, long: false,
            size: x70Landscape, ratio: x70Ratio, padding: x70LandscapePadding);
      }
    }
    final offline = pairingWith(pairingAt(peers: const [macBook, linuxOffline]));
    await shot(tester, 'g1i-home-offline-peer', offline);
    await shot(tester, 'g1i-home-offline-peer-dark', offline, look: Brightness.dark);
    await shot(tester, 'g1i-home-offline-peer-landscape', offline, long: false, size: x70Landscape, ratio: x70Ratio, padding: x70LandscapePadding);
  }, skip: skip);
}
