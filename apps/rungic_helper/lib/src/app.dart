import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'first_run.dart';
import 'guide.dart';
import 'home.dart';
import 'model.dart';
import 'native.dart';
import 'pair_pages.dart';

/// Rungic 助手's pages (design v4.1, 31–39) in Rungic's design system, the system's light or dark
/// look (as Rungic Link's RungicFrame).
class HelperApp extends StatefulWidget {
  const HelperApp({required this.native, this.now, super.key});

  final HelperNative native;
  final DateTime Function()? now;

  @override
  State<HelperApp> createState() => _HelperAppState();
}

class _HelperAppState extends State<HelperApp> {
  late final model = HelperModel(widget.native, now: widget.now);

  @override
  void dispose() {
    model.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Rungic 助手',
    debugShowCheckedModeBanner: false,
    builder: (context, child) => HelperFrame(child: child ?? const SizedBox.shrink()),
    home: HelperRoot(model: model),
  );
}

/// The confirm page alone (ConfirmActivity, from the pairing notification): a Link computer's six
/// digits; [close] (好, 返回) leaves the activity.
class ConfirmApp extends StatefulWidget {
  const ConfirmApp({required this.native, this.now, this.close = SystemNavigator.pop, super.key});

  final HelperNative native;
  final DateTime Function()? now;
  final Future<void> Function() close;

  @override
  State<ConfirmApp> createState() => _ConfirmAppState();
}

class _ConfirmAppState extends State<ConfirmApp> {
  late final model = HelperModel(widget.native, now: widget.now);

  @override
  void dispose() {
    model.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Rungic 助手',
    debugShowCheckedModeBanner: false,
    builder: (context, child) => HelperFrame(child: child ?? const SizedBox.shrink()),
    home: ValueListenableBuilder<HelperStatus?>(
      valueListenable: model,
      builder: (context, s, _) => s == null
          ? const REdgeFrame(body: SizedBox.expand())
          : PairConfirmPage(model: model, onClose: widget.close),
    ),
  );
}

/// The first page: 31 until it was left (开始 / 以后再说) while nothing is set up, else the home.
/// A Link computer's request opens the confirm page over it as it comes, while the app is in front
/// (behind, the notification does: PairingPrompt).
class HelperRoot extends StatefulWidget {
  const HelperRoot({required this.model, super.key});

  final HelperModel model;

  @override
  State<HelperRoot> createState() => _HelperRootState();
}

class _HelperRootState extends State<HelperRoot> {
  /// Left 31 in this run: the home shows before the Android side reports introSeen.
  bool _introLeft = false;

  /// The last request the confirm page opened for by itself.
  int? _shownRequest;
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(onResume: _showRequest);

  @override
  void initState() {
    super.initState();
    widget.model.addListener(_showRequest);
    _lifecycle;
    WidgetsBinding.instance.addPostFrameCallback((_) => _showRequest());
  }

  @override
  void dispose() {
    widget.model.removeListener(_showRequest);
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _showRequest() async {
    final r = widget.model.value?.pairing.request;
    final state = WidgetsBinding.instance.lifecycleState;
    if (!mounted || r == null || r.id == _shownRequest || (state != null && state != AppLifecycleState.resumed)) return;
    _shownRequest = r.id;
    await openConfirmPage(context, widget.model);
  }

  void _leaveIntro({required bool guide}) {
    setState(() => _introLeft = true);
    widget.model.native.setIntroSeen();
    if (guide) openGuide(context, widget.model);
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<HelperStatus?>(
    valueListenable: widget.model,
    builder: (context, s, _) {
      if (s == null) return const REdgeFrame(body: SizedBox.expand());
      final firstRun = !_introLeft && !s.introSeen && !s.paired && s.hosts.isEmpty && !s.gateway.configured;
      if (firstRun) {
        return FirstRunPage(
          status: s,
          native: widget.model.native,
          onStart: () => _leaveIntro(guide: true),
          onLater: () => _leaveIntro(guide: false),
        );
      }
      return HomePage(status: s, model: widget.model);
    },
  );
}

/// The Rungic tokens of the system's look, the page ground, the system bars' style and the
/// default text under [child] (Rungic Link's RungicFrame, without its remote-desktop hole).
class HelperFrame extends StatelessWidget {
  const HelperFrame({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final tokens = dark ? RungicTokens.darkTokens : RungicTokens.lightTokens;
    return RungicTheme(
      tokens: tokens,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: systemBarsStyle(tokens),
        child: ColoredBox(
          color: tokens.colors.background,
          child: DefaultTextStyle(
            style: tokens.text(RungicTokens.body),
            child: Material(type: MaterialType.transparency, child: child),
          ),
        ),
      ),
    );
  }

  /// See-through system bars over the token ground, icons dark on the light look and light on
  /// the dark one (Link's RungicFrame.systemBarsStyle, docs/123 “边到边”).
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

  /// Draws under the system's bars (REdgeFrame keeps the content clear of them); Android takes
  /// the ask only from a shown activity, so it is asked again on every resume.
  static AppLifecycleListener drawUnderSystemBars() {
    void ask() => SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    ask();
    return AppLifecycleListener(onResume: ask);
  }
}
