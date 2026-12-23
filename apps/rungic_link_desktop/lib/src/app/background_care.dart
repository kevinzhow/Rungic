import 'dart:async';

import 'package:flutter/widgets.dart';

import '../platform/native.dart';

/// Staying connected while Link is not on screen (Android, LinkCapabilities.backgroundCare; docs/123
/// “Android：常驻”). The foreground service keeps the process; what is left to the person is
/// Android's battery optimisation, which cuts an app's network in Doze, and on some makers' phones
/// an autostart switch of their own: 设置 › 后台运行 shows both and opens the system's pages. Not
/// asked for on its own: calls and texts reach a Link whose connection was cut through FCM pushes
/// (docs/125), and Google Play lets only apps without FCM ask for the exemption. The native half
/// (android/…/BackgroundCare.kt) only reports and opens the system's own pages.
class BackgroundCare extends ChangeNotifier {
  BackgroundCare(this.native) {
    // Back from the system's settings page: what changed there shows at once.
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(refresh()));
    unawaited(refresh());
  }

  final NativeBridge native;
  late final AppLifecycleListener _lifecycle;

  /// Null until the native half answered (and where it has nothing to say).
  BackgroundInfo? info;

  Future<void> refresh() async {
    final next = await native.backgroundInfo();
    if (_disposed) return;
    info = next;
    notifyListeners();
  }

  /// The system's battery-optimisation list.
  Future<void> openBatterySettings() => native.openBatterySettings();

  /// The app's page in Settings, for the maker's autostart switch.
  Future<void> openAppSettings() => native.openAppSettings();

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _lifecycle.dispose();
    super.dispose();
  }
}
