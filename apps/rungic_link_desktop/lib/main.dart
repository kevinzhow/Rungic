import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import 'src/app/background_care.dart';
import 'src/app/call_center.dart';
import 'src/app/phones.dart';
import 'src/app/push_registration.dart';
import 'src/app/recent_calls.dart';
import 'src/app/sms_center.dart';
import 'src/app/system_calls.dart';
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
  RungicFrame.drawUnderSystemBars();
  final identity = await loadIdentity(native.keychain);
  final folder = (await getApplicationSupportDirectory()).path;
  final discovery = LanDiscovery();
  final system = SystemCalls(native);
  // Every paired phone connected at once, each with its own centres (docs/123 “几台手机”).
  late final Phones phones;
  phones = Phones(
    store: PhoneStore(File('$folder/phones.json')),
    newLink: (slot) => PhoneLink(identity: identity, store: slot, adverts: discovery.adverts),
    open: (link, phoneId) {
      String? label() => phones.labelFor(link);
      final calls = CallCenter(link, native, statsLog: File('$folder/call-audio.log'),
                               recents: RecentCalls(phoneId == null ? null : RecentCalls.fileFor(folder, phoneId)),
                               systemCallUi: can.systemCallUi, system: system, label: label);
      return PhoneSession(
        link: link,
        sms: SmsCenter(link, native, label: label, takesUnmarked: () => phones.takesUnmarked(link)),
        calls: calls,
        push: can.pushes ? PushRegistration(link, native, calls) : null,
      );
    },
    migrated: (phoneId) => RecentCalls.adoptOld(folder, phoneId),
    removed: (phoneId) => RecentCalls.removeFor(folder, phoneId),
  );
  final services = Services(
    identity: identity,
    native: native,
    discovery: discovery,
    phones: phones,
    capabilities: can,
    background: can.backgroundCare
        ? BackgroundCare.watching(phones.activity, () => phones.anyOnline, native)
        : null,
  );
  await discovery.start();
  await phones.start();
  runApp(RungicLinkApp(services: services));
  await native.showWindow();
}
