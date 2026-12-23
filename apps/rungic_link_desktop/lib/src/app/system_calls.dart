/// Every paired phone's calls as this device's system sees them (docs/123 “几台手机”): one id
/// for each call in the notifications and on the system's call screen (iOS CallKit, Android
/// Telecom), one list of every phone's live calls for that screen, and one call's sound here at a
/// time. Each phone's own [CallCenter] keeps its calls; this only joins them.
///
/// A call keeps the phone's own id (`c-in-3`) unless another phone had a call with that id
/// before: then it is `<the phone's first 8 hex digits>:<id>`. With one phone nothing changes, and
/// an iOS VoIP push, which carries only the phone's id (docs/125 §5), meets the call it announced.
library;

import 'dart:async';
import 'dart:math';

import '../platform/native.dart';
import '../protocol/models.dart';
import 'call_center.dart';

class SystemCalls {
  SystemCalls(this.native);

  final NativeBridge native;
  final _centers = <CallCenter>[];

  /// (phone, the phone's call id) → the id shown, while the call is going on.
  final _shown = <(String, String), String>{};
  final _calls = <String, (String, String)>{};

  /// A phone's call id → the phone that had it first (the last 256 kept).
  final _owners = <String, String>{};       // a LinkedHashMap: the oldest first

  void add(CallCenter center) => _centers.add(center);

  void remove(CallCenter center) => _centers.remove(center);

  /// The id [phone]'s call [call] has in notifications and on the system's call screen.
  String idFor(String phone, String call) {
    final known = _shown[(phone, call)];
    if (known != null) return known;
    final owner = _owners.putIfAbsent(call, () => phone);
    if (_owners.length > 256) _owners.remove(_owners.keys.first);
    final shown = owner == phone ? call : '${phone.substring(0, min(8, phone.length))}:$call';
    _shown[(phone, call)] = shown;
    _calls[shown] = (phone, call);
    return shown;
  }

  /// Whose call [shown] is: (phone, the phone's id); null for an id never given out. A press on a
  /// notification of a call that is over still finds the phone whose id it was.
  (String, String)? resolve(String shown) {
    if (_calls[shown] case final known?) return known;
    if (_owners[shown] case final owner?) return (owner, shown);
    return null;
  }

  /// [phone]'s calls going on now are [live]: the ids of the others are let go (who had them
  /// first is kept).
  void retain(String phone, Set<String> live) {
    final over = [for (final (p, c) in _shown.keys) if (p == phone && !live.contains(c)) (p, c)];
    for (final key in over) {
      _calls.remove(_shown.remove(key));
    }
  }

  /// The phone's name for its calls while several phones are paired; null with one.
  String? labelOf(CallCenter center) => center.label?.call();

  /// [center] takes a call's sound here: any other phone's call gives its sound back (one
  /// microphone, one call at a time).
  void claimAudio(CallCenter center) {
    for (final other in _centers) {
      if (!identical(other, center) && other.hasAudioHere) unawaited(other.release());
    }
  }

  /// Every phone's live calls to the system's call screen. [online]: a phone is up and none with a
  /// call going on is down (CallKit holds a press until then). [seen]: the newest VoIP push every
  /// phone's list was asked for after (a push names no phone, so a pushed call missing from the
  /// lists is over only once all of them were asked).
  void report() {
    final calls = <Call>[];
    final here = <String>{};
    final phones = <String, String>{};
    final paired = [for (final c in _centers) if (c.phoneId != null) c];
    for (final center in paired) {
      final label = labelOf(center);
      for (final call in center.calls.where((c) => c.live)) {
        final id = idFor(center.phoneId!, call.id);
        calls.add(Call(id: id, number: call.number, state: call.state, direction: call.direction, since: call.since));
        if (center.soundHere(call.id)) here.add(id);
        if (label != null) phones[id] = label;
      }
    }
    final online = paired.any((c) => c.online) && paired.where((c) => c.live.isNotEmpty).every((c) => c.online);
    final seen = paired.isEmpty ? 0 : paired.map((c) => c.listedAfter).reduce(min);
    unawaited(native.reportCalls(calls, here: here, online: online, seen: seen, phones: phones).catchError((Object _) {}));
  }
}
