import 'package:flutter/widgets.dart';

import 'src/app.dart';
import 'src/native.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  HelperFrame.drawUnderSystemBars();
  runApp(HelperApp(native: ChannelHelperNative()));
}

/// ConfirmActivity's entry point: the pairing confirm page alone.
@pragma('vm:entry-point')
void confirmMain() {
  WidgetsFlutterBinding.ensureInitialized();
  HelperFrame.drawUnderSystemBars();
  runApp(ConfirmApp(native: ChannelHelperNative()));
}
