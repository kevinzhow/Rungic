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
    this.gateway = const GatewayStatus(),
    this.pairing = const PairingStatus(),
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

  /// 网关模式 (docs/129): the 网关连接 and 登记.
  final GatewayStatus gateway;

  /// A Link computer's pairing (always open), 配对新设备 and the 配对连接 list (PairingSource.kt).
  final PairingStatus pairing;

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
      gateway: map['gateway'] is Map ? GatewayStatus.fromMap(map['gateway'] as Map<Object?, Object?>) : const GatewayStatus(),
      pairing: map['pairing'] is Map ? PairingStatus.fromMap(map['pairing'] as Map<Object?, Object?>) : const PairingStatus(),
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

  /// 登记 at [address] (what the user typed): the 6 digits come as [GatewayRegistration.code].
  Future<void> gatewayRegister(String address);

  /// 一致 on the 登记 page: waits for the gateway's y.
  Future<void> gatewayConfirmRegister();

  /// 不一致 ([differ]), or the page closed: hangs up.
  Future<void> gatewayCancelRegister({bool differ = false});

  /// Forgets a finished or failed 登记 (the address page opened again).
  Future<void> gatewayClearRegister();

  /// 重试: connects now.
  Future<void> gatewayRetry();

  /// 停用网关模式 ([forgetIdentity]) or 换一个网关: tells the gateway (phone.leave), then nothing dials.
  Future<void> gatewayLeave({bool forgetIdentity = false});

  /// 一致 / 不一致 for the computer that asked ([PairRequest.id]), with what it may use. 一致 asks for
  /// the phone to be unlocked first (native).
  Future<void> pairConfirm(int request, {required bool accept, List<String> grants = const []});

  /// 恢复配对: pairing was paused after three failed ones in a row.
  Future<void> pairResume();

  /// 好 on the confirm page: the outcome was seen.
  Future<void> pairDone();

  /// 移除 on a 配对连接 row.
  Future<void> pairForget(String id);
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
  @override
  Future<void> gatewayRegister(String address) => _call('gatewayRegister', {'address': address});
  @override
  Future<void> gatewayConfirmRegister() => _call('gatewayConfirmRegister');
  @override
  Future<void> gatewayCancelRegister({bool differ = false}) => _call('gatewayCancelRegister', {'differ': differ});
  @override
  Future<void> gatewayClearRegister() => _call('gatewayClearRegister');
  @override
  Future<void> gatewayRetry() => _call('gatewayRetry');
  @override
  Future<void> gatewayLeave({bool forgetIdentity = false}) => _call('gatewayLeave', {'forgetIdentity': forgetIdentity});
  @override
  Future<void> pairConfirm(int request, {required bool accept, List<String> grants = const []}) =>
      _call('pairConfirm', {'request': request, 'accept': accept, 'grants': grants});
  @override
  Future<void> pairResume() => _call('pairResume');
  @override
  Future<void> pairDone() => _call('pairDone');
  @override
  Future<void> pairForget(String id) => _call('pairForget', {'peer': id});
}

// ---------------------------------------------------------------- 网关模式 (GatewayHub.kt toMap)

/// Where the 网关连接 is (GatewayLink.kt LinkPhase).
enum GatewayPhase {
  off,
  connecting,
  connected,

  /// Cannot reach the gateway now; tries again by itself ([GatewayStatus.problem] says why).
  retrying,

  /// The gateway's certificate is not the registered one: 身份对不上, not connecting again.
  mismatch,

  /// The gateway said it forgot this phone (forget-phone on its computer): 不认这台手机了.
  notRecognized,
}

/// Why the 网关连接 or 登记 failed (Problem.kt codes, design §2.3).
class GatewayProblem {
  const GatewayProblem(this.code, {this.host, this.port, this.phone, this.message});

  /// no_network, no_answer, name_not_found, refused, not_phone_gateway, not_pairing, has_phone,
  /// busy, declined, mismatch, not_recognized, lost, other, invalid_address.
  final String code;
  final String? host;
  final int? port;

  /// has_phone: the registered phone's name.
  final String? phone;
  final String? message;

  static GatewayProblem? fromMap(Object? value) {
    if (value is! Map) return null;
    return GatewayProblem('${value['code'] ?? 'other'}',
        host: value['host'] as String?, port: value['port'] as int?, phone: value['phone'] as String?, message: value['message'] as String?);
  }
}

/// 登记: idle, connecting (to the address), code (the 6 digits are up), waiting (一致 pressed, the
/// gateway to say y), done, failed.
class GatewayRegistration {
  const GatewayRegistration({this.state = 'idle', this.typed, this.address, this.via, this.code, this.host, this.problem});

  final String state;
  final String? typed;

  /// With the port ("192.0.2.5:47390").
  final String? address;

  /// 'wifi' or 'usb'.
  final String? via;
  final String? code;

  /// The gateway host's own name (info's host, "host-a").
  final String? host;
  final GatewayProblem? problem;

  static GatewayRegistration fromMap(Object? value) {
    if (value is! Map) return const GatewayRegistration();
    return GatewayRegistration(
      state: '${value['state'] ?? 'idle'}',
      typed: value['typed'] as String?,
      address: value['address'] as String?,
      via: value['via'] as String?,
      code: value['code'] as String?,
      host: value['host'] as String?,
      problem: GatewayProblem.fromMap(value['problem']),
    );
  }
}

class GatewayStatus {
  const GatewayStatus({
    this.configured = false,
    this.address,
    this.addressFull,
    this.host,
    this.typed,
    this.phase = GatewayPhase.off,
    this.via,
    this.since,
    this.problem,
    this.token = 'unknown',
    this.registration = const GatewayRegistration(),
    this.leaving = false,
  });

  /// A gateway is registered (网关模式 is on).
  final bool configured;

  /// Without the default port ("192.0.2.5"), and with it.
  final String? address;
  final String? addressFull;

  /// The gateway host's own name (hello's host, "host-a"), else the address's host; never the name
  /// the gateway goes by in Rungic Link (since 登记 the phone's own).
  final String? host;

  /// What was typed in 「网关地址」 last.
  final String? typed;
  final GatewayPhase phase;

  /// 'wifi' or 'usb' while connected.
  final String? via;

  /// Connected since, or disconnected since.
  final DateTime? since;
  final GatewayProblem? problem;

  /// matches, sent (handed over on this connection), none (the helper has no token), unknown.
  final String token;
  final GatewayRegistration registration;

  /// 停用 / 换 under way.
  final bool leaving;

  bool get connected => phase == GatewayPhase.connected;

  static GatewayStatus fromMap(Map<Object?, Object?> m) {
    final since = m['since'];
    return GatewayStatus(
      configured: m['configured'] == true,
      address: m['address'] as String?,
      addressFull: m['addressFull'] as String?,
      host: m['host'] as String?,
      typed: m['typed'] as String?,
      phase: GatewayPhase.values.firstWhere((p) => p.name == m['phase'], orElse: () => GatewayPhase.off),
      via: m['via'] as String?,
      since: since is int && since > 0 ? DateTime.fromMillisecondsSinceEpoch(since) : null,
      problem: GatewayProblem.fromMap(m['problem']),
      token: '${m['token'] ?? 'unknown'}',
      registration: GatewayRegistration.fromMap(m['registration']),
      leaving: m['leaving'] == true,
    );
  }
}

// ---------------------------------------------------------------- pairing (PairingSource.kt toMap)

/// Whether new pairings are taken: unknown while the gateway is out of reach.
enum PairGate { unknown, open, paused }

/// A Rungic Link computer waiting for 一致 / 不一致 here (the gateway's `confirm`).
class PairRequest {
  const PairRequest({required this.id, this.name = '', this.platform, this.code = '', this.grants = const [], this.accepted = false});

  final int id;
  final String name;
  final String? platform;
  final String code;

  /// What the computer may be allowed (sms, calls, android, desktop).
  final List<String> grants;

  /// 一致 pressed here: the computer's 一致 is still to come.
  final bool accepted;

  static PairRequest? fromMap(Object? value) {
    if (value is! Map || value['id'] is! int) return null;
    return PairRequest(
      id: value['id'] as int,
      name: '${value['name'] ?? ''}',
      platform: value['platform'] as String?,
      code: '${value['code'] ?? ''}',
      grants: [for (final g in (value['grants'] as List<Object?>?) ?? const []) '$g'],
      accepted: value['accepted'] == true,
    );
  }
}

/// How the last request ended: paired, declined (不一致 here), failed (on the computer's side or the
/// gateway's 60 s), timeout (nothing within 60 s here), dropped (the gateway went away meanwhile).
class PairOutcome {
  const PairOutcome(this.end, {this.name = ''});

  final String end;
  final String name;

  static PairOutcome? fromMap(Object? value) {
    if (value is! Map) return null;
    return PairOutcome('${value['end'] ?? 'failed'}', name: '${value['name'] ?? ''}');
  }
}

/// A computer (or phone) paired with the gateway: link.peers.
class PairedPeer {
  const PairedPeer({required this.id, required this.name, this.platform, this.grants = const [], this.lastPath, this.online = false});

  final String id;
  final String name;
  final String? platform;
  final List<String> grants;

  /// Where it last connected from (an address).
  final String? lastPath;
  final bool online;

  static PairedPeer fromMap(Map<Object?, Object?> m) => PairedPeer(
    id: '${m['id'] ?? ''}',
    name: '${m['name'] ?? ''}',
    platform: m['platform'] as String?,
    grants: [for (final g in (m['grants'] as List<Object?>?) ?? const []) '$g'],
    lastPath: m['lastPath'] as String?,
    online: m['online'] == true,
  );
}

/// Pairing as the pages see it (PairingSource.kt): only this, not the gateway's fields.
class PairingStatus {
  const PairingStatus({
    this.configured = false,
    this.available = false,
    this.address,
    this.host,
    this.gate = PairGate.unknown,
    this.until,
    this.request,
    this.outcome,
    this.peers = const [],
  });

  /// There is a gateway to pair through.
  final bool configured;

  /// It is reachable now: pairing can happen.
  final bool available;

  /// What Rungic Link types to reach this phone ("192.0.2.5").
  final String? address;

  /// Whose gateway that is, for the sentences ("host-a").
  final String? host;
  final PairGate gate;

  /// Paused until then.
  final DateTime? until;
  final PairRequest? request;
  final PairOutcome? outcome;
  final List<PairedPeer> peers;

  bool get paused => gate == PairGate.paused;

  static PairingStatus fromMap(Map<Object?, Object?> m) {
    final until = m['until'];
    return PairingStatus(
      configured: m['configured'] == true,
      available: m['available'] == true,
      address: m['address'] as String?,
      host: m['host'] as String?,
      gate: PairGate.values.firstWhere((g) => g.name == m['gate'], orElse: () => PairGate.unknown),
      until: until is int && until > 0 ? DateTime.fromMillisecondsSinceEpoch(until) : null,
      request: PairRequest.fromMap(m['request']),
      outcome: PairOutcome.fromMap(m['outcome']),
      peers: [for (final p in (m['peers'] as List<Object?>?) ?? const []) if (p is Map) PairedPeer.fromMap(p)],
    );
  }
}
