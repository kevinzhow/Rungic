/// The paired phones (docs/123 §1, computer side): id, name, known addresses (LAN addresses and
/// mesh names, never a mesh IP) and the port the phone last reported. Nothing secret: the
/// identity's key is in the [SecretStore].
library;

import 'dart:convert';
import 'dart:io';

import 'connection.dart';
import 'wire.dart';

class PhoneAddress {
  const PhoneAddress(this.host, this.route);

  factory PhoneAddress.fromJson(Map<String, Object?> json) =>
      PhoneAddress(json['host'] as String, LinkRoute.values.asNameMap()[json['route']] ?? LinkRoute.manual);

  final String host;
  final LinkRoute route;

  Map<String, Object?> toJson() => {'host': host, 'route': route.name};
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

  /// With [address] known, most recent first; at most eight.
  PhoneRecord remember(PhoneAddress address) =>
      copyWith(addresses: [address, ...addresses.where((a) => a.host != address.host)].take(8).toList());

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'addresses': [for (final a in addresses) a.toJson()],
    'port': port,
    'grants': grants,
  };
}

/// `phones.json` in the app's support folder.
class PhoneStore {
  PhoneStore(this.file);

  final File file;

  Future<List<PhoneRecord>> load() async {
    try {
      final json = jsonDecode(await file.readAsString()) as Map<String, Object?>;
      return [for (final p in json['phones'] as List? ?? const []) PhoneRecord.fromJson(p as Map<String, Object?>)];
    } on PathNotFoundException {
      return const [];
    }
  }

  Future<void> save(List<PhoneRecord> phones) async {
    await file.parent.create(recursive: true);
    final next = File('${file.path}.new');
    await next.writeAsString(jsonEncode({'phones': [for (final p in phones) p.toJson()]}), flush: true);
    await next.rename(file.path);
  }
}
