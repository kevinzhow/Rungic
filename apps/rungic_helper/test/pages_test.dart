// covers: desktop.rungic-helper/E6
//
// The pages against a fake HelperNative: what each state shows and which action each button asks
// for (design v4.1, 31–39).

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_helper/src/app.dart';
import 'package:rungic_helper/src/guide.dart';
import 'package:rungic_helper/src/native.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'support/fake_native.dart';

Future<FakeNative> pumpHelper(WidgetTester tester, HelperStatus s, {Brightness brightness = Brightness.light}) async {
  tester.view.physicalSize = const Size(390, 2600);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.platformBrightnessTestValue = brightness;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  final native = FakeNative(s);
  await tester.pumpWidget(HelperApp(native: native, now: fixedNow));
  await tester.pump();
  return native;
}

/// Lets a status reach the pages (and a route transition finish).
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

/// Lets an emitted status reach the pages: the stream delivers it in a microtask after the frame.
Future<void> shown(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

Finder inNotice(String text) => find.descendant(of: find.byType(RNotice), matching: find.text(text));

/// Every text on screen, for the term checks.
List<String> shownTexts(WidgetTester tester) => [
  for (final w in tester.widgetList<Text>(find.byType(Text))) ?w.data,
];

void main() {
  group('31 first run', () {
    testWidgets('notifications, then 开始 opens the guide and marks the intro seen', (tester) async {
      final native = await pumpHelper(tester, firstRun);
      expect(find.text('第一步：基本权限（在手机设置里点允许）'), findsOneWidget);
      expect(find.text('通知'), findsOneWidget);
      await tester.tap(find.text('开启'));
      expect(native.calls, ['requestNotifications']);
      await tester.tap(find.text('开始'));
      await settle(tester);
      expect(native.calls, ['requestNotifications', 'setIntroSeen']);
      expect(find.text('开启无线授权'), findsOneWidget);
      expect(find.text('第 1 步：打开开发者选项'), findsOneWidget);
    });

    testWidgets('以后再说 goes to the home', (tester) async {
      final native = await pumpHelper(tester, firstRun);
      await tester.tap(find.text('以后再说'));
      await settle(tester);
      expect(native.calls, ['setIntroSeen']);
      expect(find.text('授权方式'), findsOneWidget);
      expect(find.text('第一步：基本权限（在手机设置里点允许）'), findsNothing);
    });

    testWidgets('not shown once paired or a host registered', (tester) async {
      await pumpHelper(tester, const HelperStatus(hosts: ['host-a']));
      expect(find.text('开始'), findsNothing);
      expect(find.text('host-a 登记了这台手机'), findsOneWidget);
    });
  });

  group('home', () {
    testWidgets('32 not paired: 开启 opens the guide', (tester) async {
      final native = await pumpHelper(tester, notPaired);
      expect(find.text('基本权限开好了'), findsOneWidget);
      expect(find.text('没插在主机上'), findsOneWidget);
      expect(find.text('没配对'), findsOneWidget);
      expect(find.text('没在运行'), findsOneWidget);
      expect(find.text('启动'), findsNothing, reason: 'not paired: 启动 cannot start anything');
      expect(find.text('重启后自己打开无线调试'), findsNothing);
      await tester.tap(find.text('开启'));
      await settle(tester);
      expect(find.text('第 2 步：打开无线调试'), findsOneWidget);
      expect(native.calls, isEmpty);
    });

    testWidgets('37 wired running', (tester) async {
      await pumpHelper(tester, wiredRunning);
      expect(find.text('都开好了'), findsOneWidget);
      expect(find.text('自动（有线优先）'), findsOneWidget);
      expect(find.text('插在 host-a（Linux 主机）上 · 正在用'), findsOneWidget);
      expect(find.text('host-a 登记了这台手机'), findsOneWidget);
      expect(find.text('已配对「Rungic助手」· 备用\n「无线调试」现在关着：助手只在启动、停止本机服务或补取它们的令牌时打开它'), findsOneWidget);
      expect(find.text('运行中 · 10:41 经有线授权（host-a）启动'), findsOneWidget);
      expect(find.text('重启后自己打开无线调试'), findsOneWidget);
      expect(find.textContaining('不想让 host-a 再启动它们'), findsOneWidget);
      expect(find.text('读短信'), findsNothing);
      expect(find.text('接听和管理通话'), findsNothing);
      // 网关模式 (design §2.2): the 网关 and 配对连接 groups sit above 授权方式, the gateway not filled in.
      expect(find.text('配对连接：经网关连这台手机的设备'), findsOneWidget);
      expect(find.text('没填 · 电脑和手机上的 Rungic Link 都经网关连这台手机'), findsOneWidget);
    });

    testWidgets('37g wired silent: the host stopped answering over the cable', (tester) async {
      final native = await pumpHelper(tester, wiredSilent);
      expect(find.text('插着线，但 host-a 已经 7 分钟没回应：host-a 那边的 adb 可能断了'), findsOneWidget);
      expect(find.text('插在 host-a（Linux 主机）上 · 正在用'), findsNothing);
      native.emit(const HelperStatus(phase: LinkPhase.running, introSeen: true, pluggedIntoHost: true, hosts: ['host-b'],
                                     startedBy: 'wired', wiredSilent: true));
      await shown(tester);
      expect(find.text('插着线，但 host-b 已经没回应：host-b 那边的 adb 可能断了'), findsOneWidget);
    });

    testWidgets('37c unplugged and 37d wireless', (tester) async {
      await pumpHelper(tester, unplugged);
      expect(find.text('没插在主机上'), findsOneWidget);
      expect(find.text('运行中 · 10:41 经有线授权（host-a）启动；拔线不影响'), findsOneWidget);
      final native = FakeNative(wirelessRunning);
      await tester.pumpWidget(HelperApp(key: UniqueKey(), native: native, now: fixedNow));
      await tester.pump();
      expect(find.text('已配对「Rungic助手」· 正在用\n「无线调试」现在关着：助手只在启动、停止本机服务或补取它们的令牌时打开它'), findsOneWidget);
      expect(find.text('运行中 · 10:41 经无线授权启动'), findsOneWidget);
    });

    testWidgets('运行中 alone when the helper does not know who started them; a date another day', (tester) async {
      final native = await pumpHelper(tester, const HelperStatus(phase: LinkPhase.running, introSeen: true));
      expect(find.text('运行中'), findsOneWidget);
      native.emit(HelperStatus(phase: LinkPhase.running, introSeen: true, startedBy: 'wireless', startedAt: DateTime(2026, 12, 22, 9, 3)));
      await shown(tester);
      expect(find.text('运行中 · 12月22日 09:03 经无线授权启动'), findsOneWidget);
    });

    testWidgets('a 停止 that did not stop them: still 运行中, why, and 停止 again', (tester) async {
      await pumpHelper(tester, const HelperStatus(phase: LinkPhase.running, introSeen: true, paired: true, stoppedByUser: true,
          startedBy: 'wireless', message: '停止没成功：启动器说还有服务在运行（退出码 1）'));
      expect(find.textContaining('停止没成功：启动器说还有服务在运行（退出码 1）'), findsOneWidget);
      expect(find.text('停止'), findsOneWidget);
    });

    testWidgets('37e neither: the orange notice, and 启动 asks the system again', (tester) async {
      final native = await pumpHelper(tester, neither);
      expect(find.text('本机服务停着'), findsOneWidget);
      expect(find.textContaining('现在的 Wi-Fi 还没允许过无线调试'), findsNWidgets(2));
      expect(find.text('远程画面、剪贴板、取放文件、通话声音停着。插回 host-a，或者在系统弹框里允许现在的 Wi-Fi；弹框没了就点「启动」，助手再让它弹一次。'),
             findsOneWidget);
      await tester.tap(find.text('启动'));
      expect(native.calls, ['promptAgain']);
      native.emit(const HelperStatus(phase: LinkPhase.waitingWifi, introSeen: true, paired: true, hosts: ['host-a']));
      await shown(tester);
      expect(find.text('没在运行 · 等手机连上允许过无线调试的 Wi-Fi'), findsOneWidget);
      expect(find.textContaining('连上允许过无线调试的 Wi-Fi，就会自己恢复'), findsOneWidget);
      expect(find.text('启动'), findsNothing, reason: 'without Wi-Fi 启动 only waits again');
    });

    testWidgets('stopped by the user, failed, starting, closing', (tester) async {
      final native = await pumpHelper(tester, stoppedByUser);
      expect(find.text('本机服务已停止'), findsOneWidget);
      expect(find.text('已停止：在这里重新开以前，主机和助手都不会启动它们'), findsOneWidget);
      await tester.tap(find.text('启动'));
      expect(native.calls, ['start']);
      native.emit(failed);
      await shown(tester);
      expect(find.text('没成功：本机服务启动了，但 30 秒内没有全部回应。'), findsOneWidget);
      expect(find.text('启动'), findsOneWidget);
      native.emit(const HelperStatus(phase: LinkPhase.starting, introSeen: true, paired: true));
      await shown(tester);
      expect(find.text('正在启动…'), findsOneWidget);
      expect(find.byType(RBusyRing), findsOneWidget);
      native.emit(const HelperStatus(phase: LinkPhase.closing, introSeen: true, paired: true));
      await shown(tester);
      expect(find.text('正在停止…'), findsOneWidget);
    });

    testWidgets('只用有线授权 waiting, unplugged: plug back in, no 启动', (tester) async {
      await pumpHelper(tester, const HelperStatus(phase: LinkPhase.waitingWired, startMode: StartMode.wired, introSeen: true,
                                                  paired: true, hosts: ['host-a'], startedByHost: 'host-a'));
      expect(find.text('没在运行 · 等插回 host-a'), findsOneWidget);
      expect(find.text('远程画面、剪贴板、取放文件、通话声音停着。启动方式是「只用有线授权」：插回 host-a，由它启动本机服务。'), findsOneWidget);
      expect(find.text('启动'), findsNothing);
      expect(find.textContaining('「无线调试」关着：只用有线授权时助手不打开它'), findsOneWidget);
    });

    testWidgets('no services APK in this build', (tester) async {
      await pumpHelper(tester, const HelperStatus(introSeen: true, paired: true, servicesBundled: false));
      expect(find.text('这个版本的助手没带本机服务，不能启动它们。'), findsOneWidget);
      expect(find.text('启动'), findsNothing);
    });
  });

  group('39 stop panel', () {
    testWidgets('停止 shows the panel; 只停止 calls stop', (tester) async {
      final native = await pumpHelper(tester, wiredRunning);
      expect(find.textContaining('停止本机服务：'), findsNothing);
      await tester.tap(find.text('停止'));
      await settle(tester);
      expect(find.textContaining('停止本机服务：远程画面、剪贴板、取放文件、通话声音马上停，host-a 和无线调试都不会再自己启动它们'), findsOneWidget);
      await tester.tap(inNotice('只停止'));
      await tester.pump();
      expect(native.calls, ['stop']);
      expect(find.textContaining('停止本机服务：'), findsNothing);
    });

    testWidgets('停止并撤销 calls stopAndRevoke; 取消 calls nothing', (tester) async {
      final native = await pumpHelper(tester, wiredRunning);
      await tester.tap(find.text('停止'));
      await settle(tester);
      await tester.tap(inNotice('取消'));
      await tester.pump();
      expect(native.calls, isEmpty);
      expect(find.textContaining('停止本机服务：'), findsNothing);
      await tester.tap(find.text('停止'));
      await settle(tester);
      await tester.tap(inNotice('停止并撤销'));
      await tester.pump();
      expect(native.calls, ['stopAndRevoke']);
    });

    testWidgets('without the key (有线授权 only) there is nothing to revoke', (tester) async {
      await pumpHelper(tester, const HelperStatus(phase: LinkPhase.running, introSeen: true, pluggedIntoHost: true,
                                                  hosts: ['host-a'], startedBy: 'wired', startedByHost: 'host-a'));
      await tester.tap(find.text('停止'));
      await settle(tester);
      expect(inNotice('停止并撤销'), findsNothing);
      expect(inNotice('只停止'), findsOneWidget);
    });

    testWidgets('the panel closes when the services stop running', (tester) async {
      final native = await pumpHelper(tester, wiredRunning);
      await tester.tap(find.text('停止'));
      await settle(tester);
      native.emit(stoppedByUser);
      await shown(tester);
      expect(find.textContaining('停止本机服务：'), findsNothing);
    });
  });

  group('授权方式 actions', () {
    testWidgets('37f: a pick calls setStartMode', (tester) async {
      final native = await pumpHelper(tester, wiredRunning);
      await tester.tap(find.text('启动方式'));
      await settle(tester);
      expect(find.text('插在 host-a 上就用有线授权，没插就用无线授权'), findsOneWidget);
      expect(find.text('手机长期插在 Linux 主机（比如 host-a）上；关掉这台手机的无线调试，不用 Wi-Fi'), findsOneWidget);
      expect(find.text('要连 Wi-Fi；插在主机上也不用有线授权'), findsOneWidget);
      await tester.tap(find.text('只用有线授权'));
      await settle(tester);
      expect(native.calls, ['setStartMode wired']);
      expect(find.text('要连 Wi-Fi；插在主机上也不用有线授权'), findsNothing, reason: 'the sheet closed');
    });

    testWidgets('取消 on a host calls refuseHost; 允许 on a refused one calls allowHost', (tester) async {
      final native = await pumpHelper(tester, wiredRunning);
      await tester.tap(find.text('取消'));
      expect(native.calls, ['refuseHost host-a']);
      native.emit(HelperStatus(
        phase: LinkPhase.running, introSeen: true, paired: true, pluggedIntoHost: true, hosts: const ['host-a', 'host-b'],
        refusedHosts: const ['host-a'], startedBy: 'wired', startedByHost: 'host-a', startedAt: at1041,
      ));
      await shown(tester);
      expect(find.text('host-a 登记了这台手机'), findsNothing);
      expect(find.text('host-b 登记了这台手机'), findsOneWidget);
      expect(find.text('已取消 host-a'), findsOneWidget);
      await tester.tap(find.text('允许'));
      expect(native.calls, ['refuseHost host-a', 'allowHost host-a']);
    });

    testWidgets('基本权限: 通知 and 应用自启', (tester) async {
      final native = await pumpHelper(tester, const HelperStatus(introSeen: true, paired: true));
      await tester.tap(find.text('开启'));
      await tester.tap(find.text('去系统设置'));
      expect(native.calls, ['requestNotifications', 'openAutostart']);
      expect(find.textContaining('moto 在 设置 › 应用 › 应用运行 › 应用自启；'), findsOneWidget);
    });
  });

  group('guide 开启无线授权', () {
    testWidgets('the steps tick from the status; pairing ends it', (tester) async {
      final native = await pumpHelper(tester, notPaired.withDeveloperOptions(developerOptions: false));
      await tester.tap(find.text('开启'));
      await settle(tester);
      expect(find.text('第 1 步：打开开发者选项'), findsOneWidget);
      await tester.tap(find.text('打开「关于手机」'));
      native.emit(guide2);
      await shown(tester);
      expect(find.text('第 2 步：打开无线调试'), findsOneWidget);
      expect(find.text('开发者选项已打开'), findsOneWidget);
      expect(find.text('手机要连着 Wi-Fi。现在连着。'), findsOneWidget);
      await tester.tap(find.text('打开「开发者选项」'));
      native.emit(guide3);
      await shown(tester);
      expect(find.text('第 3 步：用配对码配对'), findsOneWidget);
      expect(find.text('无线调试已打开'), findsOneWidget);
      expect(find.text('在「无线调试」里点「输入配对码配对设备」'), findsOneWidget);
      expect(find.textContaining('「已配对的设备」里会多一个「Rungic助手」'), findsOneWidget);
      await tester.tap(find.text('打开「无线调试」'));
      expect(native.calls, ['openAboutPhone', 'openWirelessDebugging', 'startPairing']);
      native.emit(guide3Waiting);
      await shown(tester);
      expect(find.text('已在通知栏里放好输入框'), findsOneWidget);
      expect(find.text('正在等配对码…'), findsOneWidget);
      native.emit(guide3Pairing);
      await shown(tester);
      expect(find.text('正在配对…'), findsOneWidget);
      native.emit(const HelperStatus(phase: LinkPhase.pairing, message: 'bad code', introSeen: true, notifications: true,
                                     developerOptions: true, wirelessDebugging: true));
      await shown(tester);
      expect(find.text('配对没成功（bad code）。在「无线调试」里重新点「输入配对码配对设备」，再填一次。'), findsOneWidget);
      native.emit(const HelperStatus(phase: LinkPhase.starting, paired: true, introSeen: true, notifications: true, developerOptions: true));
      await settle(tester);
      expect(find.text('开启无线授权'), findsNothing);
      expect(find.text('正在启动…'), findsOneWidget);
    });

    testWidgets('step 3 asks for notifications when they are off', (tester) async {
      final native = await pumpHelper(tester, const HelperStatus(introSeen: true, developerOptions: true, wirelessDebugging: true));
      await tester.tap(find.text('开启').first); // 无线授权's; the other is 通知's
      await settle(tester);
      expect(find.text('先允许助手发通知：配对码要填在助手的通知里。'), findsOneWidget);
      await tester.tap(inNotice('开启'));
      expect(native.calls, ['requestNotifications']);
    });

    test('a finished step stays finished once a later one is done', () {
      expect(currentGuideStep(guide1), 0);
      expect(currentGuideStep(guide2), 1);
      expect(currentGuideStep(guide3), 2);
      // After pairing the helper switches 无线调试 off again: still finished.
      expect(currentGuideStep(const HelperStatus(paired: true, developerOptions: true)), isNull);
      // A later step slotted in (应用自启) keeps the guide open after pairing.
      final more = [...guideSteps, GuideStep(done: (_) => false, body: (_, _, _, _) => const [])];
      expect(currentGuideStep(const HelperStatus(paired: true), more), 3);
    });
  });

  group('look and words', () {
    testWidgets('dark mode follows the system', (tester) async {
      await pumpHelper(tester, wiredRunning, brightness: Brightness.dark);
      final context = tester.element(find.text('都开好了'));
      expect(RungicTheme.of(context).dark, isTrue);
    });

    testWidgets('terms: no 调试连接, no bare 连接 (网关连接, 配对连接 are terms), the paired name without a space', (tester) async {
      final seen = <String>[];
      for (final s in [firstRun, notPaired, wiredRunning, unplugged, wirelessRunning, neither, stoppedByUser, failed]) {
        final native = FakeNative(s);
        await tester.pumpWidget(HelperApp(key: UniqueKey(), native: native, now: fixedNow));
        await tester.pump();
        seen.addAll(shownTexts(tester));
      }
      expect(seen.where((t) => t.contains('调试连接')), isEmpty);
      final bare = seen.map((t) => t.replaceAll('网关连接', '').replaceAll('配对连接', ''));
      expect(bare.where((t) => t.contains('连接')), isEmpty);
      expect(seen.where((t) => t.contains('「Rungic 助手」')), isEmpty);
      expect(seen.where((t) => t.replaceAll('Rungic Link', '').contains('Link')), isEmpty);
    });
  });
}

extension on HelperStatus {
  /// [notPaired] with another 开发者选项 state (HelperStatus has no copyWith).
  HelperStatus withDeveloperOptions({required bool developerOptions}) =>
      HelperStatus(introSeen: introSeen, notifications: notifications, developerOptions: developerOptions, onWifi: true);
}
