/// This iPhone's pushes while it is away (docs/125 §5): on every connection the push tokens and the
/// sealing key go to the phone gateway (`push.register`), going to the background and back is told
/// (`push.away`), and a VoIP push that put a call on CallKit's screen connects now and asks the
/// phone for its calls again. One for each paired phone (app/phones.dart): each phone's gateway
/// pushes on its own, and a push names no phone, so every phone is asked again.
library;

import 'dart:async';

import '../platform/native.dart';
import '../protocol/phone_link.dart';
import '../protocol/wire.dart';
import 'call_center.dart';

class PushRegistration {
  PushRegistration(this.link, this.native, this.calls) {
    link.addListener(_linkChanged);
    _events = native.pushEvents.listen(_event);
    native.pushAway.add(_away);
    // A VoIP push that launched the app came before anyone listened: its call is on CallKit's
    // screen, and the first list (the link connects at start anyway) must count as after it.
    unawaited(native.lastWake().then((wake) {
      if (wake != null) calls.woken(wake.seq);
    }));
  }

  final PhoneLink link;
  final NativeBridge native;
  final CallCenter calls;
  late final StreamSubscription<PushEvent> _events;
  LinkStatus? _seen;

  /// The gateway took a registration on this connection.
  bool registered = false;

  /// Registers if connected with calls or SMS granted and the system has given a token.
  Future<void> register() async {
    if (link.status != LinkStatus.online || !link.grants.any(const {'calls', 'sms'}.contains)) return;
    final info = await native.pushInfo(link.identity.id);
    if (info == null || link.status != LinkStatus.online) return;
    try {
      await link.request('push.register', info);
      registered = true;
    } on LinkError {
      // An older gateway (unknown op) or a refused registration: no pushes, the link works as before.
    }
  }

  void _linkChanged() {
    if (link.status == _seen) return;
    _seen = link.status;
    registered = false;
    if (link.status == LinkStatus.online) unawaited(register());
  }

  void _event(PushEvent event) {
    if (event.wake) {
      calls.woken(event.seq);
      link.connectNow();
    } else {
      unawaited(register());
    }
  }

  Future<void> _away(bool away) async {
    if (!registered || link.status != LinkStatus.online) return;
    try {
      await link.request('push.away', {'away': away});
    } on LinkError {
      // The link went down: the gateway pushes anyway once the session is gone.
    }
  }

  void dispose() {
    link.removeListener(_linkChanged);
    unawaited(_events.cancel());
    native.pushAway.remove(_away);
  }
}
