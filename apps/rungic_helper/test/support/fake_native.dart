import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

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
  @override
  Future<void> gatewayRegister(String address) => _call('gatewayRegister $address');
  @override
  Future<void> gatewayConfirmRegister() => _call('gatewayConfirmRegister');
  @override
  Future<void> gatewayCancelRegister({bool differ = false}) => _call('gatewayCancelRegister${differ ? ' differ' : ''}');
  @override
  Future<void> gatewayClearRegister() => _call('gatewayClearRegister');
  @override
  Future<void> gatewayRetry() => _call('gatewayRetry');
  @override
  Future<void> gatewayLeave({bool forgetIdentity = false}) => _call('gatewayLeave${forgetIdentity ? ' forget' : ''}');
  @override
  Future<void> pairConfirm(int request, {required bool accept, List<String> grants = const []}) =>
      _call('pairConfirm $request ${accept ? 'accept' : 'decline'} ${grants.join(',')}');
  @override
  Future<void> pairResume() => _call('pairResume');
  @override
  Future<void> pairDone() => _call('pairDone');
  @override
  Future<void> pairForget(String id) => _call('pairForget $id');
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

// ---------------------------------------------------------------- 网关模式 (design §2.2, §2.3)

/// [wiredRunning] with a gateway state, and pairing through it.
HelperStatus withGateway(GatewayStatus g, {PairingStatus pairing = const PairingStatus()}) => HelperStatus(
  phase: LinkPhase.running, introSeen: true, notifications: true, paired: true, developerOptions: true,
  secureSettings: true, onWifi: true, pluggedIntoHost: true, hosts: const ['host-a'],
  startedBy: 'wired', startedByHost: 'host-a', startedAt: at1041, gateway: g, pairing: pairing,
);

const macBook = PairedPeer(id: 'ab12', name: '我的 MacBook', platform: 'macos', grants: ['sms', 'calls'], lastPath: '198.51.100.20', online: true);

/// Paired with the gateway but never connected since: no address (link.peers' lastPath null).
const linuxOffline = PairedPeer(id: 'cd34', name: 'host-b', platform: 'linux', grants: ['sms', 'calls']);

/// The X70 in landscape (2026-12-23 12:57Z): 2780 × 1264 at 3×, the status bar, the camera's
/// cut-out at the left and the gesture bar (from its screenshot's bounds).
const x70Landscape = Size(2780, 1264);
const x70Ratio = 3.0;
const x70LandscapePadding = FakeViewPadding(left: 130, top: 96, bottom: 72);

/// Pairing through host-a while it is connected: open, nothing waiting, the MacBook paired.
const pairingOpen = PairingStatus(configured: true, available: true, address: '192.0.2.5', host: 'host-a', gate: PairGate.open, peers: [macBook]);

/// The MacBook's request (number 3) waiting for 一致 here.
const macRequest = PairRequest(id: 3, name: '我的 MacBook', platform: 'macos', code: '615027', grants: ['sms', 'calls', 'android']);

/// Paused until 11:15 after three failed ones in a row.
final pausedUntil = DateTime(2026, 12, 23, 11, 15);

/// Pairing as [pairingOpen], with [gate], [request] or [outcome] changed.
PairingStatus pairingAt({PairGate gate = PairGate.open, DateTime? until, PairRequest? request, PairOutcome? outcome,
    List<PairedPeer> peers = const [macBook]}) => PairingStatus(
  configured: true, available: true, address: '192.0.2.5', host: 'host-a', gate: gate, until: until, request: request, outcome: outcome,
  peers: peers,
);

/// 连着 host-a over Wi-Fi since 10:41.
final gatewayConnected = GatewayStatus(
  configured: true, address: '192.0.2.5', addressFull: '192.0.2.5:47390', host: 'host-a', phase: GatewayPhase.connected,
  via: 'wifi', since: at1041, token: 'matches',
);

/// 连着 host-a, one MacBook paired.
final gatewayUp = withGateway(gatewayConnected, pairing: pairingOpen);

/// Pairing through host-a while it is out of reach.
const pairingDown = PairingStatus(configured: true, address: '192.0.2.5', host: 'host-a', peers: [macBook]);

/// Cannot reach host-a for 4 minutes: no answer within 10 s.
final gatewayRetrying = withGateway(GatewayStatus(
  configured: true, address: '192.0.2.5', addressFull: '192.0.2.5:47390', host: 'host-a', phase: GatewayPhase.retrying,
  since: DateTime(2026, 12, 23, 11, 1), problem: const GatewayProblem('no_answer', host: '192.0.2.5'),
), pairing: pairingDown);

final gatewayMismatch = withGateway(const GatewayStatus(
  configured: true, address: '192.0.2.5', addressFull: '192.0.2.5:47390', host: 'host-a', phase: GatewayPhase.mismatch,
  problem: GatewayProblem('mismatch'),
), pairing: pairingDown);

final gatewayForgotten = withGateway(const GatewayStatus(
  configured: true, address: '192.0.2.5', addressFull: '192.0.2.5:47390', host: 'host-a', phase: GatewayPhase.notRecognized,
  problem: GatewayProblem('not_recognized'),
), pairing: pairingDown);

final gatewayConnecting = withGateway(const GatewayStatus(
  configured: true, address: '192.0.2.5', addressFull: '192.0.2.5:47390', host: 'host-a', phase: GatewayPhase.connecting,
), pairing: pairingDown);

/// The 登记 under way: [r] on top of no gateway yet.
HelperStatus registering(GatewayRegistration r) => withGateway(GatewayStatus(typed: '192.0.2.5', registration: r));

/// Connected to host-a, pairing as [p].
HelperStatus pairingWith(PairingStatus p) => withGateway(gatewayConnected, pairing: p);
