import 'dart:async';

import 'package:flutter/foundation.dart';

import 'native.dart';

/// The latest [HelperStatus] from the Android side, for every page (null until the first one).
class HelperModel extends ValueNotifier<HelperStatus?> {
  HelperModel(this.native, {DateTime Function()? now}) : now = now ?? DateTime.now, super(null) {
    _sub = native.status.listen((s) => value = s);
  }

  final HelperNative native;

  /// The clock the pages read ("10:41" today, a date another day); renders pin it.
  final DateTime Function() now;
  late final StreamSubscription<HelperStatus> _sub;

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }
}
