/// LAN discovery (docs/123 §2): phones announce `_rungic-link._tcp` through Android's NSD with TXT
/// `v=1`, `id` (the first 16 hex digits of the phone's id) and `name`. Bonjour through bonsoir,
/// as RemoteSurface finds its Hosts.
library;

import 'dart:async';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';

import '../protocol/phone_link.dart';

const serviceType = '_rungic-link._tcp';

class LanDiscovery {
  final adverts = ValueNotifier<List<PhoneAdvert>>(const []);
  final _byName = <String, PhoneAdvert>{};
  BonsoirDiscovery? _browser;
  StreamSubscription<BonsoirDiscoveryEvent>? _events;

  /// Whether browsing failed (no local network permission, no Bonjour); then only typed
  /// addresses and mesh names work.
  final failure = ValueNotifier<Object?>(null);

  Future<void> start() async {
    try {
      final browser = _browser = BonsoirDiscovery(type: serviceType, printLogs: false);
      await browser.initialize();
      _events = browser.eventStream!.listen(_event, onError: (Object error) => failure.value = error);
      await browser.start();
    } on Object catch (error) {
      failure.value = error;
    }
  }

  void _event(BonsoirDiscoveryEvent event) {
    final service = event.service;
    if (service == null) return;
    switch (event) {
      case BonsoirDiscoveryServiceFoundEvent():
        unawaited(Future<void>.sync(() => _browser?.serviceResolver.resolveService(service)).catchError((Object _) {}));
        return;
      case BonsoirDiscoveryServiceLostEvent():
        _byName.remove(service.name);
      case BonsoirDiscoveryServiceResolvedEvent() || BonsoirDiscoveryServiceUpdatedEvent():
        final id = service.attributes['id'] ?? '';
        if (service.attributes['v'] != '1' || !RegExp(r'^[0-9a-f]{16}$').hasMatch(id)) return;
        final hosts = [...service.hostAddresses];
        if (hosts.isEmpty && service.hostname != null) hosts.add(service.hostname!);
        hosts.sort((a, b) => _rank(a).compareTo(_rank(b)));
        _byName[service.name] = PhoneAdvert(
          name: service.attributes['name'] ?? service.name,
          idPrefix: id,
          hosts: hosts.take(4).toList(),
          port: service.port,
        );
      default:
        return;
    }
    adverts.value = _byName.values.toList();
  }

  /// IPv4 first, then routable IPv6, link-local last.
  static int _rank(String value) {
    final address = InternetAddress.tryParse(value);
    if (address?.type == InternetAddressType.IPv4) return 0;
    if (address != null && !address.isLinkLocal) return 1;
    return 2;
  }

  Future<void> stop() async {
    await _events?.cancel();
    final browser = _browser;
    _browser = null;
    if (browser != null && browser.isReady && !browser.isStopped) await browser.stop();
  }
}
