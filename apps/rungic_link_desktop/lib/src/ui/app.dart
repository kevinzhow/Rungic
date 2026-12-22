import 'package:charcoal_ui/charcoal_ui.dart';
import 'package:flutter/material.dart';

import '../app/call_center.dart';
import '../app/sms_center.dart';
import '../platform/discovery.dart';
import '../platform/native.dart';
import '../protocol/connection.dart';
import '../protocol/identity.dart';
import '../protocol/phone_link.dart';
import 'rungic_theme.dart';
import 'shell.dart';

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

/// Rungic Link in Rungic's design system (desktop/design/qml/Theme.qml, docs/87): the system's
/// light or dark look, Charcoal's app shell carrying the same tokens for the few Charcoal widgets
/// left (text editing, tooltips).
class RungicLinkApp extends StatelessWidget {
  const RungicLinkApp({required this.services, this.home, super.key});

  final Services services;

  /// Renders and tests: another first screen.
  final Widget? home;

  @override
  Widget build(BuildContext context) => CharcoalApp(
    title: 'Rungic Link',
    lightPack: rungicCharcoalPack(RungicTokens.lightTokens),
    darkPack: rungicCharcoalPack(RungicTokens.darkTokens),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
    locale: const Locale('zh', 'CN'),
    builder: (context, child) => RungicFrame(child: child ?? const SizedBox.shrink()),
    home: home ?? LinkShell(services: services),
  );
}

/// The Rungic tokens of the system's look, the page ground and the default text under [child].
class RungicFrame extends StatelessWidget {
  const RungicFrame({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final tokens = dark ? RungicTokens.darkTokens : RungicTokens.lightTokens;
    return RungicTheme(
      tokens: tokens,
      child: ColoredBox(
        color: tokens.colors.background,
        child: DefaultTextStyle(
          style: tokens.text(RungicTokens.body),
          child: Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
  }
}

/// How the computer reached the phone, in plain words.
String routeLabel(LinkRoute? route) => switch (route) {
  LinkRoute.lan => '局域网',
  LinkRoute.mesh => 'SwiftWire 组网',
  LinkRoute.manual => '手动添加的地址',
  null => '',
};
