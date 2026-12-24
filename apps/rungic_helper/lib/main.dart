import 'package:flutter/widgets.dart';

import 'src/app.dart';
import 'src/native.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  HelperFrame.drawUnderSystemBars();
  runApp(HelperApp(native: ChannelHelperNative()));
}
