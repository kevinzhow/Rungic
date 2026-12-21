/// The paired phone, kept connected (docs/123 §2, §5): races its known addresses, reads `hello`
/// (and stores the port it reports), answers pings, reconnects when the connection ends and
/// re-races when the LAN shows the phone again.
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
  final _events = StreamController<Event>.broadcast();

  PhoneRecord? get phone => _phone;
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
    _phone = (await store.load()).firstOrNull;
    adverts?.addListener(_advertsChanged);
    _set(_phone == null ? LinkStatus.unpaired : LinkStatus.offline);
    connectNow();
  }

  /// Remembers a phone just paired with and connects to it.
  Future<void> adopt(Paired paired) async {
    final record = PhoneRecord(
      id: paired.phoneId,
      name: paired.name,
      addresses: [PhoneAddress(paired.endpoint.host, paired.endpoint.route)],
      port: paired.endpoint.port,
      grants: paired.grants,
    );
    await _save(record);
    _control?.close();
    _attempt = 0;
    connectNow();
  }

  /// Adds a mesh name or a typed address to the paired phone.
  Future<void> addAddress(PhoneAddress address) async {
    final phone = _phone;
    if (phone == null) return;
    await _save(phone.remember(address));
    if (_status != LinkStatus.online) connectNow();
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

  /// The addresses to race: the LAN's adverts of this phone, then the stored ones.
  List<Endpoint> candidates() {
    final phone = _phone;
    if (phone == null) return const [];
    final seen = <Endpoint>{
      for (final advert in adverts?.value ?? const <PhoneAdvert>[])
        if (advert.idPrefix == phone.idPrefix)
          for (final host in advert.hosts) Endpoint(host, advert.port, route: LinkRoute.lan),
      for (final address in phone.addresses) Endpoint(address.host, phone.portOrDefault, route: address.route),
    };
    return seen.toList();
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

  /// The record after a `hello` on [endpoint]: the reported port (§5), the LAN address used.
  PhoneRecord _updated(PhoneRecord phone, Hello hello, Endpoint endpoint) {
    var next = phone.copyWith(port: hello.port, grants: hello.grants, name: hello.name.isEmpty ? null : hello.name);
    if (endpoint.route == LinkRoute.lan) next = next.remember(PhoneAddress(endpoint.host, LinkRoute.lan));
    return next;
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

  void _advertsChanged() {
    if (_status == LinkStatus.offline) connectNow();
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
