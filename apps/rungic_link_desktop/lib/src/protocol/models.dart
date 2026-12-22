/// The typed results and events of docs/123 §4–§5. Each reads the frame's map with `fromJson`;
/// requests are typed maps sent through [encodeFrame].
library;

/// `info` on `rl-pair/1` (§4 step 1).
class PhoneInfo {
  const PhoneInfo({required this.name, required this.phoneId, required this.pairing, this.version = 1});

  factory PhoneInfo.fromJson(Map<String, Object?> json) => PhoneInfo(
    name: json['name'] as String? ?? '',
    phoneId: json['phoneId'] as String,
    pairing: json['pairing'] as bool? ?? false,
    version: json['v'] as int? ?? 1,
  );

  final String name;
  final String phoneId;

  /// Whether the phone is on its “连接电脑” screen right now.
  final bool pairing;
  final int version;
}

/// `device.status`, and the `device` of `hello` (§5.1). Every field may be missing: the
/// gateway gives only what it can read.
class DeviceStatus {
  const DeviceStatus({this.battery, this.charging, this.network, this.signal, this.sims = const []});

  factory DeviceStatus.fromJson(Map<String, Object?> json) => DeviceStatus(
    battery: json['battery'] as int?,
    charging: json['charging'] as bool?,
    network: json['network'] as String?,
    signal: json['signal'] as int?,
    sims: [
      for (final sim in json['sims'] as List? ?? const []) Sim.fromJson(sim as Map<String, Object?>),
    ],
  );

  final int? battery;
  final bool? charging;

  /// `wifi`, `cellular` or `none`.
  final String? network;

  /// 0–4.
  final int? signal;
  final List<Sim> sims;
}

class Sim {
  const Sim({required this.subscription, this.label = '', this.defaultSms = false, this.defaultVoice = false});

  factory Sim.fromJson(Map<String, Object?> json) => Sim(
    subscription: json['subscription'] as int,
    label: json['label'] as String? ?? '',
    defaultSms: json['defaultSms'] as bool? ?? false,
    defaultVoice: json['defaultVoice'] as bool? ?? false,
  );

  final int subscription;
  final String label;
  final bool defaultSms;
  final bool defaultVoice;
}

/// The first frame on `rl-ctl/1` (§5).
class Hello {
  const Hello({required this.name, required this.port, required this.grants, required this.device, this.version = 1});

  factory Hello.fromJson(Map<String, Object?> json) => Hello(
    name: json['name'] as String? ?? '',
    port: json['port'] as int?,
    grants: [for (final grant in json['grants'] as List? ?? const []) grant as String],
    device: DeviceStatus.fromJson(json['device'] as Map<String, Object?>? ?? const {}),
    version: json['v'] as int? ?? 1,
  );

  final String name;

  /// The gateway's current port; the computer stores it in the pairing record.
  final int? port;
  final List<String> grants;
  final DeviceStatus device;
  final int version;
}

/// One SMS (§5.2), the fields of 107's `list`.
class SmsMessage {
  const SmsMessage({
    required this.id,
    required this.address,
    required this.text,
    required this.date,
    required this.box,
    this.read = true,
    this.subscription,
    this.contact,
  });

  factory SmsMessage.fromJson(Map<String, Object?> json) => SmsMessage(
    id: json['id'] as Object,
    address: json['address'] as String? ?? '',
    text: json['text'] as String? ?? '',
    date: DateTime.fromMillisecondsSinceEpoch(json['date'] as int? ?? 0),
    box: json['box'] as String? ?? 'inbox',
    read: json['read'] as bool? ?? true,
    subscription: json['subscription'] as int?,
    contact: json['contact'] as String?,
  );

  /// The phone's row id: unique together with [box].
  final Object id;
  final String address;
  final String text;
  final DateTime date;

  /// `inbox` or `sent`.
  final String box;
  final bool read;

  /// The SIM it came in or went out on (Android's sub_id); null from a gateway before it, or when
  /// Android recorded none.
  final int? subscription;

  /// The name the phone's contacts give [address]; null when they give none, or from a gateway before it.
  final String? contact;

  bool get incoming => box == 'inbox';
}

/// One conversation in `sms.threads` (§5.2).
class SmsThread {
  const SmsThread({required this.address, required this.last, this.count = 0, this.unread = 0, this.contact});

  factory SmsThread.fromJson(Map<String, Object?> json) => SmsThread(
    address: json['address'] as String,
    last: SmsMessage.fromJson(json['last'] as Map<String, Object?>),
    count: json['count'] as int? ?? 0,
    unread: json['unread'] as int? ?? 0,
    contact: json['contact'] as String?,
  );

  final String address;
  final SmsMessage last;
  final int count;
  final int unread;

  /// The phone's contact name for the conversation (its newest message's that has one).
  final String? contact;
}

enum CallDirection { incoming, outgoing }

enum CallState { ringing, dialing, active, holding, ended }

/// One call (§5.3).
class Call {
  const Call({required this.id, required this.number, required this.state, this.direction, this.since});

  factory Call.fromJson(Map<String, Object?> json) => Call(
    id: '${json['id']}',
    number: json['number'] as String? ?? '',
    state: CallState.values.asNameMap()[json['state']] ?? CallState.ended,
    direction: switch (json['direction']) {
      'in' => CallDirection.incoming,
      'out' => CallDirection.outgoing,
      _ => null,
    },
    since: switch (json['since']) {
      final int ms => DateTime.fromMillisecondsSinceEpoch(ms),
      _ => null,
    },
  );

  final String id;
  final String number;
  final CallState state;

  /// Missing for a call the gateway found already connected when it started.
  final CallDirection? direction;
  final DateTime? since;

  bool get live => state != CallState.ended;
}

/// `desktop.session` (§5.4): the RDP login the phone's RemoteSurface Host expects.
class DesktopSession {
  const DesktopSession({
    required this.username,
    required this.password,
    required this.certSha256,
    this.width,
    this.height,
    this.scalePercent,
    this.state,
  });

  factory DesktopSession.fromJson(Map<String, Object?> json) => DesktopSession(
    username: json['username'] as String,
    password: json['password'] as String,
    certSha256: json['certSha256'] as String,
    width: json['width'] as int?,
    height: json['height'] as int?,
    scalePercent: json['scalePercent'] as int?,
    state: json['state'] as String?,
  );

  final String username;
  final String password;

  /// The RDP server certificate's SHA-256, lower-case hex; pinned without asking the user.
  final String certSha256;

  /// The phone's own screen in pixels and its display scale in percent, once the gateway sends them.
  final int? width;
  final int? height;
  final int? scalePercent;

  /// Android's screen (docs/124): `awake`, `asleep`, `locked` or `unavailable`; null for the Linux desktop.
  final String? state;
}

/// One of the phone's voice SIMs as `call.status` lists them (§5.3 `accounts`).
class VoiceAccount {
  const VoiceAccount({required this.id, required this.label});

  factory VoiceAccount.fromJson(Map<String, Object?> json) =>
      VoiceAccount(id: '${json['id']}', label: json['label'] as String? ?? '${json['id']}');

  final String id;
  final String label;

  /// The same SIM for `sms.send`: Android names a SIM's phone account by its subscription id (G100,
  /// 2026-12-21: 1 中国电信, 3 中国移动 in both `dumpsys isub` and `dumpsys telecom`). What a gateway
  /// without `device.status` sims has to go on (smsSims).
  int? get subscription => int.tryParse(id);
}
