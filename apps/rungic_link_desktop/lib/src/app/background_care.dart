import 'dart:async';

import 'package:flutter/widgets.dart';

import '../platform/native.dart';
import '../protocol/phone_link.dart';

/// Staying connected while Link is not on screen (Android, LinkCapabilities.backgroundCare; docs/123
/// “Android：常驻”). The foreground service keeps the process; what is left to the person is
/// Android's battery optimisation, which cuts an app's network in Doze, and on some makers' phones
/// an autostart switch of their own. Asked once, in plain words, the first time the phone is online
/// with Link on screen; 设置 › 后台运行 keeps both afterwards. The native half
/// (android/…/BackgroundCare.kt) only reports and opens the system's own pages.
class BackgroundCare extends ChangeNotifier {
  /// One phone's [link].
  BackgroundCare(PhoneLink link, NativeBridge native, {bool Function()? onScreen})
    : this.watching(link, () => link.status == LinkStatus.online, native, onScreen: onScreen);

  /// Every paired phone (app/phones.dart): [changes] when any link changes, [online] when one is.
  BackgroundCare.watching(this.changes, this.online, this.native, {bool Function()? onScreen})
    : _onScreen = onScreen ?? (() => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
    changes.addListener(_linkChanged);
    // Back from the system's dialog or settings page: what changed there shows at once.
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(refresh()));
    unawaited(refresh());
  }

  final Listenable changes;
  final bool Function() online;
  final NativeBridge native;
  final bool Function() _onScreen;
  late final AppLifecycleListener _lifecycle;

  /// Null until the native half answered (and where it has nothing to say).
  BackgroundInfo? info;

  bool _asking = false;

  /// Whether the one-time question should show now: a phone is online, Link is on screen, it is
  /// not exempt yet and was never asked.
  bool get wantsPrompt {
    final known = info;
    return known != null && !known.batteryExempt && !known.prompted && !_asking && online() && _onScreen();
  }

  /// The shell shows the question: true once, so it is never shown twice.
  bool takePrompt() {
    if (!wantsPrompt) return false;
    _asking = true;
    unawaited(native.markBackgroundPrompted());
    info = BackgroundInfo(batteryExempt: info!.batteryExempt, prompted: true, autostart: info!.autostart);
    return true;
  }

  Future<void> refresh() async {
    final next = await native.backgroundInfo();
    if (_disposed) return;
    info = next;
    notifyListeners();
  }

  /// The system's dialog to leave Link out of battery optimisation.
  Future<void> allow() async {
    await native.markBackgroundPrompted();
    await native.askBatteryExemption();
  }

  /// The app's page in Settings, for the maker's autostart switch.
  Future<void> openAppSettings() => native.openAppSettings();

  void _linkChanged() {
    if (online() && wantsPrompt) notifyListeners();
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    changes.removeListener(_linkChanged);
    _lifecycle.dispose();
    super.dispose();
  }
}
