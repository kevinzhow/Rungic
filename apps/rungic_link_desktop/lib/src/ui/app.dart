import 'package:charcoal_ui/charcoal_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/background_care.dart';
import '../app/call_center.dart';
import '../app/sms_center.dart';
import '../platform/capabilities.dart';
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
    this.capabilities = LinkCapabilities.macos,
    this.background,
  });

  final LinkIdentity identity;
  final PhoneLink link;
  final NativeBridge native;
  final LanDiscovery discovery;
  final SmsCenter sms;
  final CallCenter calls;

  /// What the native half offers (menu bar, file drop, …); never the layout.
  final LinkCapabilities capabilities;

  /// Staying connected in the background (LinkCapabilities.backgroundCare); null elsewhere.
  final BackgroundCare? background;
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

  /// How many pages show a remote desktop whose picture lies below Flutter's
  /// (LinkCapabilities.videoBelow). While any does, the frame paints no ground: the page clears a
  /// hole in its own layer, and a ground under that layer would fill the hole again. Such a page
  /// and the shell paint their own ground instead.
  static final seeThrough = ValueNotifier<int>(0);

  @override
  Widget build(BuildContext context) {
    final dark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final tokens = dark ? RungicTokens.darkTokens : RungicTokens.lightTokens;
    return RungicTheme(
      tokens: tokens,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: systemBarsStyle(tokens),
        child: ValueListenableBuilder<int>(
        valueListenable: seeThrough,
        builder: (context, holes, child) => ColoredBox(
          color: holes > 0 ? tokens.colors.background.withValues(alpha: 0) : tokens.colors.background,
          child: child,
        ),
        child: DefaultTextStyle(
          style: tokens.text(RungicTokens.body),
          child: Material(type: MaterialType.transparency, child: child),
        ),
      ),
      ),
    );
  }

  /// The system's bars over every page (docs/123 “边到边”): see-through, so the grounds REdgeFrame
  /// paints under them show (no scrim on Android's three-button bar either: every page has a
  /// token ground there, never content scrolling under it), with icons dark on the light look and
  /// light on the dark one. iOS reads only statusBarBrightness; a Mac has no such bars.
  static SystemUiOverlayStyle systemBarsStyle(RungicTokens tokens) {
    final dark = tokens.dark;
    final clear = rungicClear(tokens.colors.background);
    final icons = dark ? Brightness.light : Brightness.dark;
    return SystemUiOverlayStyle(
      statusBarColor: clear,
      statusBarIconBrightness: icons,
      statusBarBrightness: dark ? Brightness.dark : Brightness.light,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarColor: clear,
      systemNavigationBarDividerColor: clear,
      systemNavigationBarIconBrightness: icons,
      systemNavigationBarContrastEnforced: false,
    );
  }

  /// Lets the window draw under the system's bars (docs/123 “边到边”), the same ask on every
  /// platform: iOS and Android 15+ draw there anyway, Android 10–14 only once asked, and a Mac has
  /// no bars (the platform channel drops the call there). Android takes the ask only from a shown
  /// activity, which comes after main (the engine starts with the process, LinkApplication), so it
  /// is asked again each time the app is resumed, for as long as the returned listener lives.
  static AppLifecycleListener drawUnderSystemBars() {
    void ask() => SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    ask();
    return AppLifecycleListener(onResume: ask);
  }
}

/// How the computer reached the phone, in plain words.
/// What the person sees as the phone's name. The gateway sends its configured `name` or else
/// `socket.gethostname()` (agent/workspace/rungic_link/gateway.py:100, in pairing and `hello`); in
/// the phone's Linux container that is a bare hex string such as 875835dc9f84 (seen on the Mac
/// mini 2026-12-22), which means nothing to a person. Such names, and none at all, read 我的手机.
/// The phone's own id is shown only under 设置 › 高级.
String phoneName(String? name) {
  final n = name?.trim() ?? '';
  if (n.isEmpty || n == 'localhost' || RegExp(r'^[0-9a-fA-F]{8,64}$').hasMatch(n)) return '我的手机';
  return n;
}

String routeLabel(LinkRoute? route) => switch (route) {
  LinkRoute.lan => '局域网',
  LinkRoute.mesh => 'SwiftWire 组网',
  LinkRoute.manual => '填写的地址',
  null => '',
};
