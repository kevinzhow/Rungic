// 网关模式's pages against a fake HelperNative (design §2.2, §2.3 and its PNGs 1–4): each state of
// the 网关 row, 填地址 → 登记 → 登记好了, the errors, the title, the gateway host's name, and the
// always-open pairing (Kevin 2026-12-23): 配对新设备's explanation, the confirm page, the pause.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_helper/src/app.dart';
import 'package:rungic_helper/src/home.dart';
import 'package:rungic_helper/src/native.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'support/fake_native.dart';

Future<FakeNative> pumpHelper(WidgetTester tester, HelperStatus s) async {
  tester.view.physicalSize = const Size(390, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final native = FakeNative(s);
  await tester.pumpWidget(HelperApp(native: native, now: fixedNow));
  await tester.pump();
  return native;
}

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> shown(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

List<String> shownTexts(WidgetTester tester) => [for (final w in tester.widgetList<Text>(find.byType(Text))) ?w.data];

const _unset = GatewayStatus();

void main() {
  group('home: the 网关 row', () {
    testWidgets('没填: 填写 opens the address page; 配对新设备 waits for a gateway', (tester) async {
      final native = await pumpHelper(tester, withGateway(_unset));
      expect(find.text('网关'), findsWidgets);
      expect(find.text('没填 · 电脑和手机上的 Rungic Link 都经网关连这台手机'), findsOneWidget);
      expect(find.text('要先连上网关'), findsOneWidget);
      expect(find.text('授权方式'), findsOneWidget, reason: 'the 授权方式 group stays');
      expect(find.text('都开好了'), findsOneWidget, reason: 'no gateway: the title is the 本机服务\'s, as before');
      await tester.tap(find.text('填写'));
      await settle(tester);
      expect(find.text('填网关的地址'), findsOneWidget);
      expect(find.text('比如 192.0.2.5'), findsOneWidget);
      expect(native.calls, contains('gatewayClearRegister'));
    });

    testWidgets('连着: address, Wi-Fi, green dot; the paired computer; 移除 and 配对新设备', (tester) async {
      final native = await pumpHelper(tester, gatewayUp);
      expect(find.text('都开好了'), findsOneWidget);
      expect(find.text('host-a'), findsOneWidget);
      expect(find.text('192.0.2.5 · 经 Wi-Fi · 连着'), findsOneWidget);
      expect(find.text('我的 MacBook'), findsOneWidget);
      expect(find.text('198.51.100.20 · 在线 · 短信、电话'), findsOneWidget);
      expect(find.textContaining('电脑和手机上的 Rungic Link 都连 host-a'), findsOneWidget);
      await tester.tap(find.text('移除'));
      expect(native.calls.last, 'pairForget ab12');
      expect(find.text('随时能配：在 Rungic Link 里添加这台手机，这里弹出数字'), findsOneWidget);
    });

    testWidgets('经数据线 when plugged into host-a', (tester) async {
      await pumpHelper(tester, withGateway(const GatewayStatus(configured: true, address: '192.0.2.5', host: 'host-a',
          phase: GatewayPhase.connected, via: 'usb')));
      expect(find.text('192.0.2.5 · 经数据线 · 连着'), findsOneWidget);
    });

    testWidgets('正在连', (tester) async {
      await pumpHelper(tester, gatewayConnecting);
      expect(find.text('192.0.2.5 · 正在连…'), findsOneWidget);
      expect(find.byType(RBusyRing), findsWidgets);
    });

    testWidgets('连不上: since when, the reason, 重试; the title and the notice say so', (tester) async {
      final native = await pumpHelper(tester, gatewayRetrying);
      expect(find.text('网关没连上'), findsOneWidget);
      expect(find.text('192.0.2.5 · 断开 4 分钟 · 正在重试\n等了 10 秒没回应：手机现在的网络到不了这个地址'), findsOneWidget);
      expect(find.text('电话、短信、通话声音都到不了电脑：这台手机连不上 host-a。连回能到 host-a 的 Wi-Fi，或者插回 host-a，就会自己连上。'), findsOneWidget);
      expect(find.text('连着 host-a · 这台手机连不上 host-a，它收不到来电和短信'), findsOneWidget);
      expect(find.text('要先连上网关'), findsOneWidget);
      await tester.tap(find.text('重试'));
      expect(native.calls.last, 'gatewayRetry');
    });

    testWidgets('身份对不上: no retry, 重新登记 opens the address with the registered one', (tester) async {
      await pumpHelper(tester, gatewayMismatch);
      expect(find.text('网关身份对不上'), findsOneWidget);
      expect(find.textContaining('身份对不上'), findsWidgets);
      expect(find.text('重试'), findsNothing);
      await tester.tap(find.text('重新登记'));
      await settle(tester);
      expect(find.text('填网关的地址'), findsOneWidget);
      expect(find.text('192.0.2.5'), findsOneWidget);
    });

    testWidgets('host-a 不认这台手机了: 重新登记', (tester) async {
      await pumpHelper(tester, gatewayForgotten);
      expect(find.text('192.0.2.5 · host-a 不认这台手机了\n在 host-a 上移除过：要用就重新登记'), findsOneWidget);
      expect(find.text('重新登记'), findsOneWidget);
    });
  });

  group('填地址, 登记, 登记好了', () {
    Future<FakeNative> openSetup(WidgetTester tester) async {
      final native = await pumpHelper(tester, withGateway(_unset));
      await tester.tap(find.text('填写'));
      await settle(tester);
      await tester.enterText(find.byType(EditableText), '192.0.2.5');
      await tester.tap(find.text('连接'));
      await tester.pump();
      return native;
    }

    testWidgets('连接 registers at what was typed; the six digits; 一致 waits for host-a\'s y; then 登记好了', (tester) async {
      final native = await openSetup(tester);
      expect(native.calls.last, 'gatewayRegister 192.0.2.5');
      native.emit(registering(const GatewayRegistration(state: 'connecting', address: '192.0.2.5:47390')));
      await shown(tester);
      expect(find.text('正在连…'), findsOneWidget);
      native.emit(registering(const GatewayRegistration(state: 'code', address: '192.0.2.5:47390', via: 'wifi', code: '482913', host: 'host-a')));
      await shown(tester);
      expect(find.text('host-a 要当这台手机的网关'), findsOneWidget);
      expect(find.text('192.0.2.5:47390 · 经 Wi-Fi'), findsOneWidget);
      expect(find.text('482 913'), findsOneWidget);
      await tester.tap(find.text('一致'));
      expect(native.calls.last, 'gatewayConfirmRegister');
      native.emit(registering(const GatewayRegistration(state: 'waiting', address: '192.0.2.5:47390', via: 'wifi', code: '482913', host: 'host-a')));
      await shown(tester);
      expect(find.text('等 host-a 上输 y'), findsOneWidget);
      native.emit(withGateway(GatewayStatus(configured: true, address: '192.0.2.5', addressFull: '192.0.2.5:47390', host: 'host-a',
          phase: GatewayPhase.connected, via: 'wifi', since: at1041, token: 'matches',
          registration: const GatewayRegistration(state: 'done', host: 'host-a'))));
      await shown(tester);
      expect(find.text('登记好了：电脑和手机上的 Rungic Link 填 192.0.2.5 就能配对这台手机。'), findsOneWidget);
      expect(find.text('192.0.2.5:47390'), findsOneWidget);
      expect(find.text('Wi-Fi'), findsOneWidget);
      expect(find.text('10:41 起 · 每次连都核对 host-a 的身份（登记时比过数字）'), findsOneWidget);
      expect(find.text('host-a 经这条连接用它们 · 令牌对得上'), findsOneWidget);
      expect(find.textContaining('谁管着 host-a，谁就能用这台手机的电话、短信和屏幕'), findsOneWidget);
      expect(find.text('换一个网关…'), findsOneWidget);
      expect(find.text('停用网关模式…'), findsOneWidget);
    });

    testWidgets('不一致 hangs up', (tester) async {
      final native = await openSetup(tester);
      native.emit(registering(const GatewayRegistration(state: 'code', address: '192.0.2.5:47390', via: 'usb', code: '012345', host: 'host-a')));
      await shown(tester);
      expect(find.text('192.0.2.5:47390 · 经数据线'), findsOneWidget);
      await tester.tap(find.text('不一致'));
      expect(native.calls.last, 'gatewayCancelRegister differ');
      native.emit(registering(const GatewayRegistration(state: 'failed', address: '192.0.2.5:47390', host: 'host-a',
          problem: GatewayProblem('declined'))));
      await shown(tester);
      expect(find.text('没登记：两边数字不一样，说明连到的不是 host-a，或者中间有东西改了连接。检查地址后再试。'), findsOneWidget);
    });

    testWidgets('the design\'s errors under the field', (tester) async {
      final native = await openSetup(tester);
      final cases = {
        const GatewayProblem('no_answer', host: '192.0.2.5'):
            '等了 10 秒，192.0.2.5 没回应：手机现在的网络到不了这个地址。手机要和 网关主机 在同一个局域网里，或者插在 网关主机 上。',
        const GatewayProblem('name_not_found', host: 'host-a.example'):
            '这台手机找不到 host-a.example 这个名字：检查有没有写错，或者填 网关主机 的局域网地址，比如 192.0.2.5。',
        const GatewayProblem('refused', host: '192.0.2.5', port: 47390):
            '192.0.2.5 到得了，但端口 47390 上没有程序：在 网关主机 上运行 rungic-gateway status 看网关开没开。',
        const GatewayProblem('not_phone_gateway', host: '192.0.2.5', port: 47390):
            '192.0.2.5:47390 上不是能收手机的 Rungic 网关：要填装了 rungic-gateway 的 Linux 主机。',
        const GatewayProblem('not_pairing'): '网关主机 现在没在等手机登记：在 网关主机 上运行 rungic-gateway pair-phone，再点「连接」。',
        const GatewayProblem('has_phone', phone: 'X60'):
            '网关主机 上的网关已经登记了「X60」，一个网关只接一台手机。在 网关主机 上先运行 rungic-gateway forget-phone，'
            '或者给这台手机另装一个网关（install --port 47391），这里填 192.0.2.5:47391。',
        const GatewayProblem('no_network'): '手机现在没有网络：连上 Wi-Fi 或插在 网关主机 上，就会自己连。',
      };
      for (final MapEntry(key: problem, value: text) in cases.entries) {
        native.emit(registering(GatewayRegistration(state: 'failed', address: '192.0.2.5:47390', problem: problem)));
        await shown(tester);
        expect(find.text(text), findsOneWidget, reason: problem.code);
        expect(tester.widget<RField>(find.byType(RField)).error, isTrue, reason: 'the field shows the error too');
      }
      // With the gateway host's name known (from info), the sentence names it.
      native.emit(registering(const GatewayRegistration(state: 'failed', address: '192.0.2.5:47390', host: 'host-a',
          problem: GatewayProblem('not_pairing'))));
      await shown(tester);
      expect(find.text('host-a 现在没在等手机登记：在 host-a 上运行 rungic-gateway pair-phone，再点「连接」。'), findsOneWidget);
    });

    testWidgets('换一个网关… and 停用网关模式… each ask once more', (tester) async {
      final native = await pumpHelper(tester, gatewayUp);
      await tester.tap(find.text('192.0.2.5 · 经 Wi-Fi · 连着'));
      await settle(tester);
      await tester.tap(find.text('停用网关模式…'));
      await tester.pump();
      expect(native.calls.where((c) => c.startsWith('gatewayLeave')), isEmpty);
      await tester.tap(find.text('取消'));
      await tester.pump();
      await tester.tap(find.text('换一个网关…'));
      await tester.pump();
      await tester.tap(find.text('换'));
      await settle(tester);
      expect(native.calls, containsAllInOrder(['gatewayLeave', 'gatewayClearRegister']));
      expect(find.text('填网关的地址'), findsOneWidget);
    });

    testWidgets('停用网关模式 after the confirm', (tester) async {
      final native = await pumpHelper(tester, gatewayUp);
      await tester.tap(find.text('192.0.2.5 · 经 Wi-Fi · 连着'));
      await settle(tester);
      await tester.tap(find.text('停用网关模式…'));
      await tester.pump();
      await tester.tap(find.text('停用'));
      await settle(tester);
      expect(native.calls.last, 'gatewayLeave forget');
      expect(find.text('授权方式'), findsOneWidget, reason: 'back on the home');
    });

    testWidgets('the 网关 page while it cannot connect', (tester) async {
      await pumpHelper(tester, gatewayRetrying);
      await tester.tap(find.text('host-a'));
      await settle(tester);
      expect(find.text('没连着'), findsWidgets);
      expect(find.text('断开 4 分钟 · 正在重试\n等了 10 秒没回应：手机现在的网络到不了这个地址'), findsOneWidget);
    });
  });

  group('the title (Kevin 2026-12-23)', () {
    test('no gateway, or connected: the 本机服务\'s title; registered and not connected: that', () {
      expect(homeTitle(withGateway(_unset)), '都开好了');
      expect(homeTitle(gatewayUp), '都开好了');
      expect(homeTitle(gatewayConnecting), '正在连网关');
      expect(homeTitle(gatewayRetrying), '网关没连上');
      expect(homeTitle(gatewayMismatch), '网关身份对不上');
      expect(homeTitle(gatewayForgotten), '网关不认这台手机了');
    });

    testWidgets('the three on the home', (tester) async {
      for (final (s, title) in [(withGateway(_unset), '都开好了'), (gatewayRetrying, '网关没连上'), (gatewayUp, '都开好了')]) {
        await tester.pumpWidget(HelperApp(key: UniqueKey(), native: FakeNative(s), now: fixedNow));
        await tester.pump();
        expect(find.text(title), findsOneWidget);
      }
    });
  });

  group('the gateway host\'s name, never the phone\'s (bug 2)', () {
    // As the Android side sends it after 登记: the gateway's `name` is this phone's own name.
    Map<String, Object?> status({String? host}) => {
      'phase': 'running', 'introSeen': true, 'notifications': true, 'paired': true, 'hosts': ['host-a'],
      'gateway': {
        'configured': true, 'address': '192.0.2.5', 'addressFull': '192.0.2.5:47390', 'name': 'moto X70 Air Pro',
        'host': ?host, 'phase': 'connected', 'via': 'wifi', 'since': at1041.millisecondsSinceEpoch, 'token': 'matches',
      },
      'pairing': {'configured': true, 'available': true, 'address': '192.0.2.5', 'host': ?host, 'gate': 'open'},
    };

    testWidgets('hello\'s host on the 网关 row, its note and 配对新设备', (tester) async {
      await pumpHelper(tester, HelperStatus.fromMap(status(host: 'host-a-pc')));
      expect(find.text('host-a-pc'), findsOneWidget);
      expect(find.textContaining('都连 host-a-pc'), findsOneWidget);
      expect(shownTexts(tester).where((t) => t.contains('moto X70 Air Pro')), isEmpty);
      await tester.tap(find.text('配对新设备'));
      await settle(tester);
      expect(find.textContaining('host-a-pc'), findsWidgets);
      expect(shownTexts(tester).where((t) => t.contains('moto X70 Air Pro')), isEmpty);
    });

    testWidgets('without a host: the address', (tester) async {
      await pumpHelper(tester, HelperStatus.fromMap(status()));
      expect(find.text('192.0.2.5'), findsOneWidget);
      expect(shownTexts(tester).where((t) => t.contains('moto X70 Air Pro')), isEmpty);
    });
  });

  group('配对新设备: always open', () {
    testWidgets('the row opens the explanation; nothing to start or stop', (tester) async {
      final native = await pumpHelper(tester, gatewayUp);
      await tester.tap(find.text('配对新设备'));
      await settle(tester);
      expect(find.text('在 Rungic Link 里添加这台手机'), findsOneWidget);
      expect(find.text('地址填 192.0.2.5'), findsOneWidget);
      expect(find.text('随时能配对'), findsOneWidget);
      expect(find.text('恢复配对'), findsNothing);
      await tester.tap(find.byType(RIconButton).first);
      await settle(tester);
      expect(native.calls, isEmpty, reason: 'no link.pair / link.pair.stop any more');
      expect(find.text('授权方式'), findsOneWidget);
    });

    testWidgets('paused: until when, 恢复配对 on the home row and on the page', (tester) async {
      final native = await pumpHelper(tester, pairingWith(pairingAt(gate: PairGate.paused, until: pausedUntil)));
      expect(find.text('暂停到 11:15：连着 3 次没配上'), findsOneWidget);
      await tester.tap(find.text('恢复配对'));
      expect(native.calls.last, 'pairResume');
      await tester.tap(find.text('配对新设备'));
      await settle(tester);
      expect(find.text('暂停配对到 11:15'), findsOneWidget);
      await tester.tap(find.text('恢复配对'));
      expect(native.calls.last, 'pairResume');
      native.emit(pairingWith(pairingAt()));
      await shown(tester);
      expect(find.text('随时能配对'), findsOneWidget);
      expect(find.text('恢复配对'), findsNothing);
    });

    testWidgets('the gateway out of reach: 现在配不了', (tester) async {
      await pumpHelper(tester, gatewayRetrying);
      expect(find.text('要先连上网关'), findsOneWidget);
    });

    testWidgets('a request opens the confirm page by itself: digits, the grants, 一致 sends the ticked ones', (tester) async {
      final native = await pumpHelper(tester, gatewayUp);
      native.emit(pairingWith(pairingAt(request: macRequest)));
      await settle(tester);
      expect(find.text('我的 MacBook 想连这台手机'), findsOneWidget);
      expect(find.text('Mac · 经 host-a'), findsOneWidget);
      expect(find.text('615 027'), findsOneWidget);
      expect(tester.widget<RToggleRow>(find.widgetWithText(RToggleRow, '短信')).value, isTrue);
      expect(tester.widget<RToggleRow>(find.widgetWithText(RToggleRow, '电话和通话声音')).value, isTrue);
      expect(tester.widget<RToggleRow>(find.widgetWithText(RToggleRow, 'Android 画面')).value, isFalse);
      await tester.tap(find.text('一致'));
      expect(native.calls.last, 'pairConfirm 3 accept sms,calls');
      // Android 画面 switched on, 短信 off, before 一致 goes along.
      await tester.tap(find.text('Android 画面'));
      await tester.tap(find.text('短信'));
      await tester.pump();
      await tester.tap(find.text('一致'));
      expect(native.calls.last, 'pairConfirm 3 accept calls,android');
      native.emit(pairingWith(pairingAt(request: const PairRequest(id: 3, name: '我的 MacBook', platform: 'macos',
          code: '615027', grants: ['sms', 'calls', 'android'], accepted: true))));
      await shown(tester);
      expect(find.text('等 我的 MacBook 也点「一致」'), findsOneWidget);
      expect(find.text('一致'), findsNothing);
      native.emit(pairingWith(pairingAt(outcome: const PairOutcome('paired', name: '我的 MacBook'))));
      await shown(tester);
      expect(find.text('配对好了：「我的 MacBook」能经 host-a 用这台手机了。'), findsOneWidget);
      await tester.tap(find.text('好'));
      await settle(tester);
      expect(native.calls.last, 'pairDone');
      expect(find.text('授权方式'), findsOneWidget, reason: 'back on the home');
    });

    testWidgets('不一致 sends no grants; the outcome says so', (tester) async {
      final native = await pumpHelper(tester, pairingWith(pairingAt(request: macRequest)));
      await settle(tester);
      await tester.tap(find.text('不一致'));
      expect(native.calls.last, 'pairConfirm 3 decline ');
      native.emit(pairingWith(pairingAt(outcome: const PairOutcome('declined', name: '我的 MacBook'))));
      await shown(tester);
      expect(find.text('没配对「我的 MacBook」：数字不一样。'), findsOneWidget);
    });

    testWidgets('each way a request can end', (tester) async {
      final native = await pumpHelper(tester, pairingWith(pairingAt(request: macRequest)));
      await settle(tester);
      for (final (end, text) in [
        ('timeout', '没配对「我的 MacBook」：60 秒内没点「一致」。'),
        ('dropped', '没配对「我的 MacBook」：和 host-a 的网关连接断了。'),
        ('failed', '没配对「我的 MacBook」：可以在 Rungic Link 里再试一次。'),
      ]) {
        native.emit(pairingWith(pairingAt(outcome: PairOutcome(end, name: '我的 MacBook'))));
        await shown(tester);
        expect(find.text(text), findsOneWidget, reason: end);
      }
    });

    testWidgets('in the back: no page until the app comes to the front; then once', (tester) async {
      final native = await pumpHelper(tester, gatewayUp);
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      native.emit(pairingWith(pairingAt(request: macRequest)));
      await settle(tester);
      expect(find.text('615 027'), findsNothing);
      expect(find.text('「我的 MacBook」想连这台手机'), findsOneWidget, reason: 'the home\'s row');
      for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await settle(tester);
      expect(find.text('615 027'), findsOneWidget);
      // 返回 without a choice: the request stays on the home's row; the page does not come back by itself.
      await tester.tap(find.byType(RIconButton).first);
      await settle(tester);
      expect(find.text('「我的 MacBook」想连这台手机'), findsOneWidget);
      native.emit(pairingWith(pairingAt(request: macRequest)));
      await settle(tester);
      expect(find.text('615 027'), findsNothing);
      await tester.tap(find.text('「我的 MacBook」想连这台手机'));
      await settle(tester);
      expect(find.text('615 027'), findsOneWidget);
    });

    testWidgets('the confirm page alone (ConfirmActivity): 好 closes it', (tester) async {
      tester.view.physicalSize = const Size(390, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final native = FakeNative(pairingWith(pairingAt(request: macRequest)));
      var closed = 0;
      await tester.pumpWidget(ConfirmApp(native: native, now: fixedNow, close: () async => closed++));
      await shown(tester);
      expect(find.text('615 027'), findsOneWidget);
      expect(find.text('授权方式'), findsNothing, reason: 'nothing but the request there');
      native.emit(pairingWith(pairingAt(outcome: const PairOutcome('paired', name: '我的 MacBook'))));
      await shown(tester);
      await tester.tap(find.text('好'));
      await tester.pump();
      expect(native.calls, ['pairDone']);
      expect(closed, 1);
    });
  });

  group('the confirm page keeps 一致 / 不一致 in view (X70 landscape, 2026-12-23 12:57Z)', () {
    Future<FakeNative> pumpAt(WidgetTester tester, Size physical, double ratio, FakeViewPadding padding, HelperStatus s) async {
      tester.view.physicalSize = physical;
      tester.view.devicePixelRatio = ratio;
      tester.view.padding = padding;
      tester.view.viewPadding = padding;
      addTearDown(tester.view.reset);
      final native = FakeNative(s);
      await tester.pumpWidget(HelperApp(native: native, now: fixedNow));
      await settle(tester);
      return native;
    }

    /// [f] lies wholly on the screen, clear of the bars, with nothing scrolled.
    void inView(WidgetTester tester, Finder f) {
      final view = tester.view;
      final ratio = view.devicePixelRatio;
      final screen = Rect.fromLTRB(view.padding.left / ratio, view.padding.top / ratio,
          (view.physicalSize.width - view.padding.right) / ratio, (view.physicalSize.height - view.padding.bottom) / ratio);
      final at = tester.getRect(f);
      expect(screen.contains(at.topLeft) && screen.contains(at.bottomRight - const Offset(0.01, 0.01)), isTrue,
          reason: '$f at $at, the screen $screen');
    }

    for (final (name, size, ratio, padding) in [
      ('X70 landscape', x70Landscape, x70Ratio, x70LandscapePadding),
      ('X70 portrait', const Size(1264, 2780), x70Ratio, const FakeViewPadding(top: 130, bottom: 72)),
      ('a short phone', const Size(720, 1280), 2.0, const FakeViewPadding(top: 48, bottom: 32)),
    ]) {
      testWidgets('$name: the digits, 一致 and 不一致 without scrolling', (tester) async {
        final native = await pumpAt(tester, size, ratio, padding, pairingWith(pairingAt(request: macRequest)));
        for (final text in ['615 027', '一致', '不一致']) {
          inView(tester, find.text(text));
        }
        await tester.tap(find.text('一致'));
        expect(native.calls.last, 'pairConfirm 3 accept sms,calls');
        await tester.tap(find.text('不一致'));
        expect(native.calls.last, 'pairConfirm 3 decline ');
      });
    }

    testWidgets('X70 landscape: the grants beside the digits, and the wait and the end in view too', (tester) async {
      final native = await pumpAt(tester, x70Landscape, x70Ratio, x70LandscapePadding, pairingWith(pairingAt(request: macRequest)));
      for (final text in ['短信', '电话和通话声音']) {
        inView(tester, find.text(text));
      }
      expect(tester.getRect(find.text('短信')).left, greaterThan(tester.getRect(find.text('615 027')).right),
          reason: 'what it may use stands beside the digits');
      native.emit(pairingWith(pairingAt(request: const PairRequest(id: 3, name: '我的 MacBook', platform: 'macos',
          code: '615027', grants: ['sms', 'calls', 'android'], accepted: true))));
      await shown(tester);
      inView(tester, find.text('等 我的 MacBook 也点「一致」'));
      native.emit(pairingWith(pairingAt(outcome: const PairOutcome('paired', name: '我的 MacBook'))));
      await shown(tester);
      inView(tester, find.text('好'));
    });
  });

  testWidgets('a paired computer that never connected: no address and no "null" (X70 2026-12-23 13:02Z)', (tester) async {
    await pumpHelper(tester, pairingWith(pairingAt(peers: const [macBook, linuxOffline])));
    expect(find.text('host-b'), findsOneWidget);
    expect(find.text('不在线 · 短信、电话'), findsOneWidget);
    // As the Android side sends it now: lastPath null.
    await tester.pumpWidget(HelperApp(key: UniqueKey(), native: FakeNative(HelperStatus.fromMap({
      'phase': 'running', 'introSeen': true, 'notifications': true,
      'gateway': {'configured': true, 'address': '192.0.2.5', 'host': 'host-a', 'phase': 'connected', 'via': 'wifi'},
      'pairing': {'configured': true, 'available': true, 'host': 'host-a', 'gate': 'open', 'peers': [
        {'id': 'cd34', 'name': 'host-b', 'platform': 'linux', 'grants': ['sms', 'calls'], 'lastPath': null, 'online': false},
      ]},
    })), now: fixedNow));
    await tester.pump();
    expect(find.text('不在线 · 短信、电话'), findsOneWidget);
    expect(shownTexts(tester).where((t) => t.contains('null')), isEmpty);
  });

  testWidgets('terms: never 调试连接; 网关模式 words only', (tester) async {
    final seen = <String>[];
    for (final s in [withGateway(_unset), gatewayUp, gatewayRetrying, gatewayMismatch, gatewayForgotten, gatewayConnecting,
        pairingWith(pairingAt(request: macRequest)), pairingWith(pairingAt(gate: PairGate.paused, until: pausedUntil))]) {
      await tester.pumpWidget(HelperApp(key: UniqueKey(), native: FakeNative(s), now: fixedNow));
      await tester.pump();
      seen.addAll(shownTexts(tester));
    }
    expect(seen.where((t) => t.contains('调试连接')), isEmpty);
    expect(seen.where((t) => t.contains('配对') && t.contains('登记网关')), isEmpty);
  });
}
