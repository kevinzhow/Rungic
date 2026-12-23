/// The paired phones (docs/123 §1, computer side): id, name, the one address the person chose
/// (a LAN phone's last LAN address, or what was typed) and the port the phone last reported. Nothing secret: the
/// identity's key is in the [SecretStore].
library;

import 'dart:convert';
import 'dart:io';

import 'connection.dart';
import 'wire.dart';

/// How the person said to reach the phone (§2): one address and its route. A LAN address is where
/// the phone was last seen; it follows the phone's adverts. A typed one ([LinkRoute.mesh] or
/// [LinkRoute.manual]) is used as typed, with its own [port] when one was typed.
class PhoneAddress {
  const PhoneAddress(this.host, this.route, {this.port});

  factory PhoneAddress.fromJson(Map<String, Object?> json) => PhoneAddress(
    json['host'] as String,
    LinkRoute.values.asNameMap()[json['route']] ?? LinkRoute.manual,
    port: json['port'] as int?,
  );

  final String host;
  final LinkRoute route;

  /// The port typed with the address; null: the one the phone last reported.
  final int? port;

  Map<String, Object?> toJson() => {'host': host, 'route': route.name, if (port != null) 'port': port};

  /// What 设置 shows: `局域网 · 192.168.8.207`, `SwiftWire 组网 · 10.77.0.26`.
  String get shown => host.contains(':') && port != null ? '[$host]:$port' : port != null ? '$host:$port' : host;

  @override
  bool operator ==(Object other) => other is PhoneAddress && other.host == host && other.route == route && other.port == port;

  @override
  int get hashCode => Object.hash(host, route, port);

  @override
  String toString() => '${route.name} $shown';
}

/// SwiftWire's addresses (wire net): `*.wire.net` names and 10.77.0.0/16. The range is what the
/// mesh hands out here (10.77.0.10, .20, .22, .26 on sw0, 2026-12-22); a mesh with another range
/// still works, it only reads as a typed address.
bool _onWireNet(String host) {
  if (host.endsWith('.wire.net')) return true;
  final ip = InternetAddress.tryParse(host);
  return ip != null && ip.type == InternetAddressType.IPv4 && ip.rawAddress[0] == 10 && ip.rawAddress[1] == 77;
}

/// What the person typed for the phone (pairing, 设置): `host`, `host:port` or `[v6]:port`; null
/// when it is not an address.
PhoneAddress? typedAddress(String text) {
  final typed = text.trim();
  if (typed.isEmpty || typed.contains(RegExp(r'[\s/?#@%]'))) return null;
  final uri = Uri.tryParse('tcp://$typed');
  if (uri == null || uri.host.isEmpty || uri.path.isNotEmpty || uri.hasQuery) return null;
  final host = uri.host.startsWith('[') ? uri.host.substring(1, uri.host.length - 1) : uri.host;
  return PhoneAddress(host, _onWireNet(host) ? LinkRoute.mesh : LinkRoute.manual, port: uri.hasPort ? uri.port : null);
}

class PhoneRecord {
  const PhoneRecord({
    required this.id,
    required this.name,
    this.addresses = const [],
    this.port,
    this.grants = const [],
  });

  factory PhoneRecord.fromJson(Map<String, Object?> json) => PhoneRecord(
    id: json['id'] as String,
    name: json['name'] as String? ?? '',
    addresses: [
      for (final a in json['addresses'] as List? ?? const []) PhoneAddress.fromJson(a as Map<String, Object?>),
    ],
    port: json['port'] as int?,
    grants: [for (final g in json['grants'] as List? ?? const []) g as String],
  );

  final String id;
  final String name;
  final List<PhoneAddress> addresses;

  /// From the last `hello`; the default port when the phone never reported one.
  final int? port;
  final List<String> grants;

  int get portOrDefault => port ?? defaultPort;

  /// The first 16 hex digits, as the phone's NSD record carries them (§2).
  String get idPrefix => id.substring(0, 16);

  PhoneRecord copyWith({String? name, List<PhoneAddress>? addresses, int? port, List<String>? grants}) => PhoneRecord(
    id: id,
    name: name ?? this.name,
    addresses: addresses ?? this.addresses,
    port: port ?? this.port,
    grants: grants ?? this.grants,
  );

  /// The one address the person chose (§2). Older versions also put every LAN address the phone
  /// was reached on in front of the one stored at pairing (the last), and raced them all; that
  /// last one is the choice. A phone paired on the LAN keeps its newest LAN address.
  PhoneRecord chosenOnly() {
    if (addresses.length <= 1) return this;
    final paired = addresses.last;
    final kept = paired.route == LinkRoute.lan ? addresses.firstWhere((a) => a.route == LinkRoute.lan) : paired;
    return copyWith(addresses: [kept]);
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'addresses': [for (final a in addresses) a.toJson()],
    'port': port,
    'grants': grants,
  };
}

/// `phones.json` in the app's support folder: `phones`, the paired phones in pairing order, and
/// `active`, the id of the one on view (app/phones.dart; absent in a file written by a version
/// that knew one phone, which read only the first record).
class PhoneStore {
  PhoneStore(this.file);

  final File file;

  Future<List<PhoneRecord>> load() async {
    final json = await _read();
    return [for (final p in json['phones'] as List? ?? const []) PhoneRecord.fromJson(p as Map<String, Object?>)];
  }

  /// The phone on view; null before there were several.
  Future<String?> loadActive() async => (await _read())['active'] as String?;

  Future<Map<String, Object?>> _read() async {
    try {
      return jsonDecode(await file.readAsString()) as Map<String, Object?>;
    } on PathNotFoundException {
      return const {};
    }
  }

  Future<void> save(List<PhoneRecord> phones, {String? active}) async {
    await file.parent.create(recursive: true);
    final next = File('${file.path}.new');
    await next.writeAsString(jsonEncode({'phones': [for (final p in phones) p.toJson()], 'active': ?active}), flush: true);
    await next.rename(file.path);
  }
}
