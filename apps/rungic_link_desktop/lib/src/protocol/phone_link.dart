/// The paired phone, kept connected (docs/123 §2, §5) by the route the person chose and no other:
/// a typed address as typed, a phone found on the LAN by its adverts. Reads `hello` (and stores the
/// port it reports), answers pings, reconnects when the connection ends and, on the LAN, when the
/// phone is seen again.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'connection.dart';
import 'identity.dart';
import 'models.dart';
import 'pairing.dart';
import 'race.dart';
import 'store.dart';
import 'wire.dart';

/// A phone seen on the LAN (§2: `_rungic-link._tcp`, TXT `v`, `id` = 16 hex digits, `name`).
class PhoneAdvert {
  const PhoneAdvert({required this.name, required this.idPrefix, required this.hosts, required this.port});

  final String name;
  final String idPrefix;
  final List<String> hosts;
  final int port;
}

enum LinkStatus { unpaired, connecting, online, offline }

class PhoneLink extends ChangeNotifier {
  PhoneLink({
    required this.identity,
    required this.store,
    this.adverts,
    this.timings = const LinkTimings(),
    this.headStart = const Duration(milliseconds: 300),
    this.retryDelays = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 5),
      Duration(seconds: 10),
      Duration(seconds: 30),
    ],
  });

  final LinkIdentity identity;
  final PhoneStore store;

  /// What the LAN shows now; null where nothing browses (tests, mesh-only use).
  final ValueListenable<List<PhoneAdvert>>? adverts;
  final LinkTimings timings;
  final Duration headStart;
  final List<Duration> retryDelays;

  PhoneRecord? _phone;
  LinkConnection? _control;
  Hello? _hello;
  DeviceStatus? _device;
  LinkStatus _status = LinkStatus.unpaired;
  LinkError? _lastError;
  Timer? _retry;
  int _attempt = 0;
  bool _connecting = false;
  bool _disposed = false;
  bool _pairing = false;
  final _events = StreamController<Event>.broadcast();

  PhoneRecord? get phone => _phone;

  /// A pairing is under way here (the pair page, from connecting until it ends). Android keeps its
  /// foreground service for it: Android 15+ cuts a background app without one off the network and
  /// destroys its sockets, which ended pairings whose person switched apps to read the digits.
  bool get pairing => _pairing;
  set pairing(bool on) {
    if (_pairing == on) return;
    _pairing = on;
    if (!_disposed) notifyListeners();
  }
  LinkStatus get status => _status;
  Hello? get hello => _hello;
  DeviceStatus? get device => _device;

  /// Where the control connection is; every stream goes to the same place.
  Endpoint? get endpoint => _control?.endpoint;
  LinkError? get lastError => _lastError;
  List<String> get grants => _hello?.grants ?? _phone?.grants ?? const [];

  /// Pushed events after `hello`: `sms.received`, `sms.sent`, `call.state`, `device.status`.
  Stream<Event> get events => _events.stream;

  Future<void> start() async {
    final stored = (await store.load()).firstOrNull;
    _phone = stored?.chosenOnly();
    if (_phone != null && !identical(_phone, stored)) await store.save([_phone!]);
    adverts?.addListener(_advertsChanged);
    _set(_phone == null ? LinkStatus.unpaired : LinkStatus.offline);
    connectNow();
  }

  /// Remembers a phone just paired with and connects to it.
  Future<void> adopt(Paired paired) async {
    final record = PhoneRecord(
      id: paired.phoneId,
      name: paired.name,
      addresses: [_chosen(paired.endpoint)],
      port: paired.endpoint.port,
      grants: paired.grants,
    );
    await _save(record);
    _control?.close();
    _attempt = 0;
    connectNow();
  }

  /// The address pairing went to, as the person chose it: a LAN phone found by its advert, or
  /// what was typed (its port only when one was typed).
  static PhoneAddress _chosen(Endpoint endpoint) => PhoneAddress(
    endpoint.host,
    endpoint.route,
    port: endpoint.route == LinkRoute.lan || endpoint.port == defaultPort ? null : endpoint.port,
  );

  /// The person chose another way to reach the phone (设置): from now on only [address] (§2).
  Future<void> setAddress(PhoneAddress address) async {
    final phone = _phone;
    if (phone == null) return;
    await _save(phone.copyWith(addresses: [address]));
    final control = _control;
    _control = null;
    _hello = null;
    control?.close();
    _attempt = 0;
    _retry?.cancel();
    _set(LinkStatus.connecting);       // a connection under way to the old address is dropped, then this
    connectNow();
  }

  /// Removes the phone here, and tells it to forget this computer if it is online (§4).
  Future<void> forget() async {
    final control = _control;
    _control = null;
    _retry?.cancel();
    _phone = null;
    _hello = null;
    _device = null;
    await store.save(const []);
    await control?.sendAndClose({'op': 'peer.forget'});
    _set(LinkStatus.unpaired);
  }

  /// This phone's adverts on the LAN now (设置 offers 改用局域网 with them).
  List<PhoneAdvert> get seenOnLan {
    final phone = _phone;
    if (phone == null) return const [];
    return [for (final advert in adverts?.value ?? const <PhoneAdvert>[]) if (advert.idPrefix == phone.idPrefix) advert];
  }

  /// Where to connect (§2), only by the chosen route: a typed address as typed; a LAN phone where
  /// its adverts are now (matched by id), else where it was last seen on the LAN.
  List<Endpoint> candidates() {
    final phone = _phone;
    final address = phone?.addresses.firstOrNull;
    if (phone == null || address == null) return const [];
    if (address.route != LinkRoute.lan) {
      return [Endpoint(address.host, address.port ?? phone.portOrDefault, route: address.route)];
    }
    final advertised = <Endpoint>{
      for (final advert in seenOnLan)
        for (final host in advert.hosts) Endpoint(host, advert.port, route: LinkRoute.lan),
    };
    return advertised.isNotEmpty ? advertised.toList() : [Endpoint(address.host, phone.portOrDefault, route: LinkRoute.lan)];
  }

  Future<Map<String, Object?>> request(String op, [Map<String, Object?> params = const {}]) {
    final control = _control;
    if (control == null || _status != LinkStatus.online) {
      return Future.error(const LinkError('unavailable', '手机不在线'));
    }
    return control.request(op, params);
  }

  /// An `rl-audio/1` or `rl-rdp/1` stream to the phone the control connection reached.
  Future<RawLink> openStream(String alpn, Map<String, Object?> header) async {
    final endpoint = this.endpoint;
    final phone = _phone;
    if (endpoint == null || phone == null) throw const LinkError('unavailable', '手机不在线');
    final connection = await LinkConnection.open(endpoint, alpn, identity, phoneId: phone.id, timings: timings);
    try {
      return await connection.startStream(header);
    } catch (_) {
      connection.close();
      rethrow;
    }
  }

  /// Tries now rather than at the next retry.
  void connectNow() {
    if (_phone == null || _connecting || _disposed || _status == LinkStatus.online) return;
    _retry?.cancel();
    unawaited(_connect());
  }

  Future<void> _connect() async {
    final phone = _phone!;
    _connecting = true;
    _set(LinkStatus.connecting);
    LinkConnection? opened;
    try {
      final control = await race<LinkConnection>(
        candidates(),
        (endpoint) => LinkConnection.open(endpoint, Alpn.control, identity, phoneId: phone.id, timings: timings),
        headStart: headStart,
        discard: (late) => late.close(),
      );
      opened = control;
      final hello = Completer<Hello>();
      control.events.listen((event) {
        if (hello.isCompleted) {
          _onEvent(event);
        } else if (event.name == 'hello') {
          hello.complete(Hello.fromJson(event.body));
        } else {
          hello.completeError(LinkError('invalid', 'expected hello, got ${event.name}'));
        }
      });
      unawaited(control.done.then((error) {
        if (!hello.isCompleted) hello.completeError(error ?? const LinkError('closed', 'closed before hello'));
      }));
      final greeting = await hello.future.timeout(timings.connect);
      if (!identical(_phone, phone)) {
        control.close();                                // forgotten or re-paired meanwhile
        return;
      }
      _control = control;
      _hello = greeting;
      _device = greeting.device;
      _lastError = null;
      _attempt = 0;
      await _save(_updated(phone, greeting, control.endpoint));
      _set(LinkStatus.online);
      unawaited(control.done.then((error) => _lost(control, error)));
    } on Object catch (error) {
      opened?.close();
      _lastError = error is LinkError ? error : LinkError('unavailable', '$error');
      if (identical(_phone, phone)) {
        _set(LinkStatus.offline);
        _scheduleRetry();
      }
    } finally {
      _connecting = false;
    }
    if (_status == LinkStatus.connecting) connectNow();      // abandoned: re-paired meanwhile
  }

  /// The record after a `hello` on [endpoint]: the reported port (§5); a LAN phone's address where
  /// it was reached. A typed address stays as typed.
  PhoneRecord _updated(PhoneRecord phone, Hello hello, Endpoint endpoint) {
    final next = phone.copyWith(port: hello.port, grants: hello.grants, name: hello.name.isEmpty ? null : hello.name);
    final lan = endpoint.route == LinkRoute.lan && next.addresses.firstOrNull?.route == LinkRoute.lan;
    return lan ? next.copyWith(addresses: [PhoneAddress(endpoint.host, LinkRoute.lan)]) : next;
  }

  void _lost(LinkConnection control, LinkError? error) {
    if (!identical(_control, control)) return;
    _control = null;
    _lastError = error;
    if (_phone == null || _disposed) return;
    _set(LinkStatus.offline);
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_disposed) return;
    final delay = retryDelays[_attempt.clamp(0, retryDelays.length - 1)];
    _attempt++;
    _retry?.cancel();
    _retry = Timer(delay, connectNow);
  }

  /// The LAN changed: a LAN phone is tried again; a typed address does not care.
  void _advertsChanged() {
    if (_status == LinkStatus.offline && _phone?.addresses.firstOrNull?.route == LinkRoute.lan) connectNow();
  }

  void _onEvent(Event event) {
    if (event.name == 'device.status' && event.body['device'] is Map<String, Object?>) {
      _device = DeviceStatus.fromJson(event.body['device'] as Map<String, Object?>);
      notifyListeners();
    }
    _events.add(event);
  }

  Future<void> _save(PhoneRecord record) async {
    _phone = record;
    await store.save([record]);
    if (!_disposed) notifyListeners();
  }

  void _set(LinkStatus status) {
    _status = status;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _retry?.cancel();
    adverts?.removeListener(_advertsChanged);
    _control?.close();
    _events.close();
    super.dispose();
  }
}
