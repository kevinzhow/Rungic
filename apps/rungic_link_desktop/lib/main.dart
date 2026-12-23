import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import 'src/app/call_center.dart';
import 'src/app/push_registration.dart';
import 'src/app/recent_calls.dart';
import 'src/app/sms_center.dart';
import 'src/platform/capabilities.dart';
import 'src/platform/discovery.dart';
import 'src/platform/native.dart';
import 'src/protocol/identity.dart';
import 'src/protocol/phone_link.dart';
import 'src/protocol/store.dart';
import 'src/ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final native = NativeBridge();
  final can = LinkCapabilities.current();
  // Edge to edge on every Android the app runs on (minSdk 29), as Android 15 and later already are.
  if (can.askEdgeToEdge) await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  final identity = await loadIdentity(native.keychain);
  final support = await getApplicationSupportDirectory();
  final discovery = LanDiscovery();
  final link = PhoneLink(identity: identity, store: PhoneStore(File('${support.path}/phones.json')), adverts: discovery.adverts);
  final services = Services(
    identity: identity,
    link: link,
    native: native,
    discovery: discovery,
    sms: SmsCenter(link, native),
    calls: CallCenter(link, native, statsLog: File('${support.path}/call-audio.log'),
                      recents: RecentCalls(File('${support.path}/recent-calls.json')), systemCallUi: can.systemCallUi),
    capabilities: can,
  );
  if (can.pushes) PushRegistration(link, native, services.calls);
  await discovery.start();
  await link.start();
  runApp(RungicLinkApp(services: services));
  await native.showWindow();
}
