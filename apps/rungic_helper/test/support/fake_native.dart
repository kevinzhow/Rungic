import 'dart:async';

import 'package:rungic_helper/src/native.dart';

/// A HelperNative for tests: the status is whatever [emit] last sent (also to a late listener),
/// and every action is recorded in [calls] ("setStartMode wired", "refuseHost host-a").
class FakeNative implements HelperNative {
  FakeNative([this.current = const HelperStatus()]);

  HelperStatus current;
  final calls = <String>[];
  late final StreamController<HelperStatus> _status = StreamController(onListen: () => _status.add(current));

  void emit(HelperStatus s) {
    current = s;
    if (_status.hasListener) _status.add(s);
  }

  Future<void> _call(String name) async => calls.add(name);

  @override
  Stream<HelperStatus> get status => _status.stream;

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
  Future<void> setStartMode(StartMode mode) => _call('setStartMode ${mode.name}');
  @override
  Future<void> refuseHost(String host) => _call('refuseHost $host');
  @override
  Future<void> allowHost(String host) => _call('allowHost $host');
  @override
  Future<void> openAutostart() => _call('openAutostart');
  @override
  Future<void> setIntroSeen() => _call('setIntroSeen');
}

/// The states the tests and renders show (design v4.1 numbers).
final at1041 = DateTime(2026, 12, 23, 10, 41);
DateTime fixedNow() => DateTime(2026, 12, 23, 11, 5);

const firstRun = HelperStatus();
const notPaired = HelperStatus(introSeen: true, notifications: true, developerOptions: true);

/// 37: plugged into host-a, which started the 本机服务; 无线授权 paired as the spare.
final wiredRunning = HelperStatus(
  phase: LinkPhase.running, introSeen: true, notifications: true, paired: true, developerOptions: true,
  secureSettings: true, onWifi: true, pluggedIntoHost: true, hosts: const ['host-a'],
  startedBy: 'wired', startedByHost: 'host-a', startedAt: at1041,
);

/// 37c: as 37, then the cable was pulled.
final unplugged = HelperStatus(
  phase: LinkPhase.running, introSeen: true, notifications: true, paired: true, developerOptions: true,
  secureSettings: true, onWifi: true, hosts: const ['host-a'],
  startedBy: 'wired', startedByHost: 'host-a', startedAt: at1041,
);

/// 37d: the helper started them over its own wireless debugging.
final wirelessRunning = HelperStatus(
  phase: LinkPhase.running, introSeen: true, notifications: true, paired: true, developerOptions: true,
  secureSettings: true, onWifi: true, startedBy: 'wireless', startedAt: at1041,
);

/// 37e: after a reboot on a Wi-Fi never allowed, not plugged in.
const neither = HelperStatus(
  phase: LinkPhase.paused, introSeen: true, notifications: true, paired: true, developerOptions: true,
  secureSettings: true, onWifi: true, hosts: ['host-a'], startedBy: 'wired', startedByHost: 'host-a',
);

const stoppedByUser = HelperStatus(
  phase: LinkPhase.stoppedByUser, stoppedByUser: true, introSeen: true, notifications: true, paired: true,
  developerOptions: true, secureSettings: true, onWifi: true, startedBy: 'wireless',
);

const failed = HelperStatus(
  phase: LinkPhase.failed, message: '本机服务启动了，但 30 秒内没有全部回应。', introSeen: true, notifications: true,
  paired: true, developerOptions: true, secureSettings: true, onWifi: true, wirelessDebugging: true,
);

/// The guide's three steps.
const guide1 = HelperStatus(introSeen: true, notifications: true, onWifi: true);
const guide2 = HelperStatus(introSeen: true, notifications: true, onWifi: true, developerOptions: true);
const guide3 = HelperStatus(introSeen: true, notifications: true, onWifi: true, developerOptions: true, wirelessDebugging: true);
const guide3Waiting = HelperStatus(
  phase: LinkPhase.pairing, introSeen: true, notifications: true, onWifi: true, developerOptions: true, wirelessDebugging: true,
);
const guide3Pairing = HelperStatus(
  phase: LinkPhase.pairing, pairingWorking: true, introSeen: true, notifications: true, onWifi: true,
  developerOptions: true, wirelessDebugging: true,
);

/// 37g: plugged in, host-a registered, but its heartbeat stopped 7 minutes ago.
final wiredSilent = HelperStatus(
  phase: LinkPhase.running, introSeen: true, notifications: true, paired: true, developerOptions: true,
  secureSettings: true, onWifi: true, pluggedIntoHost: true, hosts: const ['host-a'],
  startedBy: 'wired', startedByHost: 'host-a', startedAt: at1041,
  wiredSilent: true, heartbeatHost: 'host-a', heartbeatAt: DateTime(2026, 12, 23, 10, 58),
);
