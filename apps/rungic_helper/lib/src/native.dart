import 'dart:async';

import 'package:flutter/services.dart';

/// What the helper's Android side (HelperChannel.kt) reports and does. The pages only read
/// [HelperStatus] and call [HelperNative]; every adb step, setting and notification is native.

/// Where the 本机服务 and the helper's 无线授权 are (HelperState.kt, LinkState).
enum LinkPhase {
  /// Not paired: the guide (33–35) starts here.
  off,

  /// The pairing-code notification (36) is up; [HelperStatus.pairingWorking] while the code is checked.
  pairing,
  starting,

  /// The 本机服务 run ([HelperStatus.startedBy], [HelperStatus.startedByHost], [HelperStatus.startedAt]).
  running,

  /// After a reboot without Wi-Fi: 无线授权 waits for it.
  waitingWifi,

  /// 只用有线授权, or plugged into a host after a reboot: the host is to start the 本机服务.
  waitingWired,

  /// The user pressed 停止: nothing starts the 本机服务 until the user does here.
  stoppedByUser,

  /// On a Wi-Fi network wireless debugging was never allowed on (40).
  paused,
  failed,
  closing,
}

/// 启动方式 (terms.txt).
enum StartMode {
  /// 自动（有线优先）
  auto,

  /// 只用有线授权
  wired,

  /// 只用无线授权
  wireless,
}

class HelperStatus {
  const HelperStatus({
    this.phase = LinkPhase.off,
    this.pairingWorking = false,
    this.message,
    this.paired = false,
    this.developerOptions = false,
    this.wirelessDebugging = false,
    this.secureSettings = false,
    this.notifications = false,
    this.onWifi = false,
    this.startMode = StartMode.auto,
    this.stoppedByUser = false,
    this.pluggedIntoHost = false,
    this.hosts = const [],
    this.refusedHosts = const [],
    this.startedBy,
    this.startedByHost,
    this.startedAt,
    this.servicesBundled = true,
    this.introSeen = false,
    this.wiredSilent = false,
    this.heartbeatHost,
    this.heartbeatAt,
  });

  final LinkPhase phase;
  final bool pairingWorking;

  /// The last failure (pairing, starting), as the system or adb said it.
  final String? message;

  /// The helper's key is paired with this phone's wireless debugging (无线授权 is set up).
  final bool paired;

  /// 开发者选项 is on (guide step 1).
  final bool developerOptions;

  /// 无线调试 is on right now (guide step 2). The helper switches it off after a start it
  /// checked and on again only to start or stop the 本机服务.
  final bool wirelessDebugging;

  /// The helper holds WRITE_SECURE_SETTINGS (助手借授权给自己开的: 重启后自己打开无线调试).
  final bool secureSettings;

  /// Android lets the helper post notifications (the pairing code is typed into one).
  final bool notifications;
  final bool onWifi;
  final StartMode startMode;
  final bool stoppedByUser;

  /// USB is plugged into a computer with USB debugging on (the system's USB state). Whether that
  /// computer is a registered wired host is known only once it calls the helper.
  final bool pluggedIntoHost;

  /// Wired hosts that asked to start the 本机服务 here, by the name they gave ("host-a").
  final List<String> hosts;

  /// Hosts the user pressed 取消 on: the helper tells them no.
  final List<String> refusedHosts;

  /// 'wired' or 'wireless': who started the 本机服务 that run now, or last.
  final String? startedBy;
  final String? startedByHost;
  final DateTime? startedAt;

  /// The services APK is inside this build (a build without it cannot start them).
  final bool servicesBundled;

  /// The first-run page (31) was shown and left with 开始 or 以后再说.
  final bool introSeen;

  /// Plugged into a computer with USB debugging on, 启动方式 lets a host start the 本机服务, a host
  /// is registered, but no host said "I still have this phone in my adb" (wired_heartbeat, every
  /// 60 s) for over two minutes: the 有线授权 row says the host stopped answering over the cable.
  final bool wiredSilent;

  /// The last host that sent a heartbeat, and when.
  final String? heartbeatHost;
  final DateTime? heartbeatAt;

  bool get running => phase == LinkPhase.running;

  static HelperStatus fromMap(Map<Object?, Object?> map) {
    T pick<T>(String key, T fallback) => map[key] is T ? map[key] as T : fallback;
    List<String> names(String key) => [for (final name in pick<List<Object?>>(key, const [])) '$name'];
    final at = pick<int>('startedAt', 0);
    final beat = pick<int>('heartbeatAt', 0);
    return HelperStatus(
      phase: LinkPhase.values.firstWhere((p) => p.name == map['phase'], orElse: () => LinkPhase.off),
      pairingWorking: pick('pairingWorking', false),
      message: map['message'] as String?,
      paired: pick('paired', false),
      developerOptions: pick('developerOptions', false),
      wirelessDebugging: pick('wirelessDebugging', false),
      secureSettings: pick('secureSettings', false),
      notifications: pick('notifications', false),
      onWifi: pick('onWifi', false),
      startMode: StartMode.values.firstWhere((m) => m.name == map['startMode'], orElse: () => StartMode.auto),
      stoppedByUser: pick('stoppedByUser', false),
      pluggedIntoHost: pick('pluggedIntoHost', false),
      hosts: names('hosts'),
      refusedHosts: names('refusedHosts'),
      startedBy: map['startedBy'] as String?,
      startedByHost: map['startedByHost'] as String?,
      startedAt: at > 0 ? DateTime.fromMillisecondsSinceEpoch(at) : null,
      servicesBundled: pick('servicesBundled', true),
      introSeen: pick('introSeen', false),
      wiredSilent: pick('wiredSilent', false),
      heartbeatHost: map['heartbeatHost'] as String?,
      heartbeatAt: beat > 0 ? DateTime.fromMillisecondsSinceEpoch(beat) : null,
    );
  }
}

/// The actions the pages can ask for. Each returns at once; the outcome arrives as a new
/// [HelperStatus].
abstract class HelperNative {
  Stream<HelperStatus> get status;

  /// Opens Settings › 关于手机 (tap 版本号 seven times: 开发者选项).
  Future<void> openAboutPhone();

  /// Opens 开发者选项 at 无线调试.
  Future<void> openWirelessDebugging();

  /// Puts the pairing-code notification up (36) and opens 开发者选项 at 无线调试.
  Future<void> startPairing();

  /// Asks Android to let the helper post notifications: its prompt, or the app's notification
  /// settings once Android no longer shows the prompt (asked twice).
  Future<void> requestNotifications();

  /// Starts the 本机服务 now (also ends 停止).
  Future<void> start();

  /// Paused (40): switches 无线调试 off and on, so Android asks again whether to allow this Wi-Fi,
  /// then starts the 本机服务 (also ends 停止).
  Future<void> promptAgain();

  /// 只停止: the 本机服务 stop, the key and the grant stay.
  Future<void> stop();

  /// 停止并撤销: also takes WRITE_SECURE_SETTINGS back, switches 无线调试 off and forgets the key.
  Future<void> stopAndRevoke();
  Future<void> setStartMode(StartMode mode);

  /// 取消 on a host's row: the helper tells that host no from now on.
  Future<void> refuseHost(String host);

  /// Lets a host the user refused start the 本机服务 again.
  Future<void> allowHost(String host);

  /// Opens the vendor's autostart page when the helper knows it (moto: 应用自启), else app info.
  Future<void> openAutostart();
  Future<void> setIntroSeen();
}

/// The real one: HelperChannel.kt.
class ChannelHelperNative implements HelperNative {
  static const _actions = MethodChannel('com.rungic.helper/actions');
  static const _status = EventChannel('com.rungic.helper/status');

  @override
  late final Stream<HelperStatus> status = _status
      .receiveBroadcastStream()
      .map((event) => HelperStatus.fromMap(event as Map<Object?, Object?>));

  Future<void> _call(String method, [Map<String, Object?>? arguments]) => _actions.invokeMethod<void>(method, arguments);

  @override
  Future<void> openAboutPhone() => _call('openAboutPhone');
  @override
  Future<void> openWirelessDebugging() => _call('openWirelessDebugging');
  @override
  Future<void> startPairing() => _call('startPairing');
  @override
  Future<void> requestNotifications() => _call('requestNotifications');
  @override
  Future<void> start() => _call('start');
  @override
  Future<void> promptAgain() => _call('promptAgain');
  @override
  Future<void> stop() => _call('stop');
  @override
  Future<void> stopAndRevoke() => _call('stopAndRevoke');
  @override
  Future<void> setStartMode(StartMode mode) => _call('setStartMode', {'mode': mode.name});
  @override
  Future<void> refuseHost(String host) => _call('refuseHost', {'host': host});
  @override
  Future<void> allowHost(String host) => _call('allowHost', {'host': host});
  @override
  Future<void> openAutostart() => _call('openAutostart');
  @override
  Future<void> setIntroSeen() => _call('setIntroSeen');
}
