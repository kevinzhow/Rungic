import 'package:charcoal_ui/charcoal_ui.dart';
import 'package:flutter/material.dart';

import '../app/call_center.dart';
import '../app/sms_center.dart';
import '../platform/discovery.dart';
import '../platform/native.dart';
import '../protocol/connection.dart';
import '../protocol/identity.dart';
import '../protocol/phone_link.dart';
import 'home_page.dart';
import 'pair_page.dart';

/// What every page uses.
class Services {
  const Services({
    required this.identity,
    required this.link,
    required this.native,
    required this.discovery,
    required this.sms,
    required this.calls,
  });

  final LinkIdentity identity;
  final PhoneLink link;
  final NativeBridge native;
  final LanDiscovery discovery;
  final SmsCenter sms;
  final CallCenter calls;
}

/// Rungic's brand green on Charcoal's own packs.
CharcoalThemePack _branded(CharcoalThemePack pack) => pack.copyWith(
  name: '${pack.name}-rungic',
  colors: pack.colors.copyWith(
    primary: const Color(0xFF28AA4B),
    primaryHover: const Color(0xFF239842),
    primaryPress: const Color(0xFF1E8539),
  ),
);

class RungicLinkApp extends StatelessWidget {
  const RungicLinkApp({required this.services, super.key});

  final Services services;

  @override
  Widget build(BuildContext context) => CharcoalApp(
    title: 'Rungic Link',
    lightPack: _branded(charcoalLightPack),
    darkPack: _branded(charcoalDarkPack),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
    locale: const Locale('zh', 'CN'),
    home: ListenableBuilder(
      listenable: services.link,
      builder: (context, _) => services.link.status == LinkStatus.unpaired
          ? PairPage(services: services)
          : HomePage(services: services),
    ),
  );
}

/// How the computer reached the phone, as the panel says it.
String routeLabel(LinkRoute? route) => switch (route) {
  LinkRoute.lan => '局域网',
  LinkRoute.mesh => 'SwiftWire',
  LinkRoute.manual => '地址',
  null => '',
};
