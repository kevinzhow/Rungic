import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../platform/native.dart';
import '../protocol/models.dart';
import '../protocol/phone_link.dart';
import '../protocol/streams.dart';
import '../protocol/wire.dart';
import 'recent_calls.dart';

/// Calls on this computer (docs/123 §5.3, §6): the phone's calls, a notification while one rings,
/// answering, hanging up, dialling, keys, and taking the call's sound onto this computer.
class CallCenter extends ChangeNotifier {
  /// [statsLog]: where a call's audio writes its latency counters, a JSON line a second (docs/123
  /// 通话延迟); started afresh once it passes 4 MB. No sound and no numbers go into it.
  /// [recents]: the calls this computer saw end, for the calls page (the protocol has no log).
  /// [systemCallUi]: the system shows the calls (iOS CallKit, LinkCapabilities.systemCallUi).
  CallCenter(this.link, this.native, {this.statsLog, this.recents, this.systemCallUi = false}) {
    _events = link.events.listen(_event);
    _actions = native.notificationActions.listen(_action);
    link.addListener(_linkChanged);
  }

  final PhoneLink link;
  final NativeBridge native;
  final File? statsLog;
  final RecentCalls? recents;
  final bool systemCallUi;
  late final StreamSubscription<Event> _events;
  late final StreamSubscription<NotificationAction> _actions;
  LinkStatus? _seen;
  final _ringing = <String>{};

  List<Call> calls = const [];

  /// The phone's voice SIMs (`call.status`), to choose from when there are several.
  List<VoiceAccount> accounts = const [];
  CallAudio? audio;
  LinkError? error;

  /// Calls whose sound comes here once they connect: the phone takes the sound off a call only
  /// while it is the one active call (CallDaemon: `requires-single-active-call`).
  final _wanted = <String>{};

  /// Whether [callId]'s sound comes here once it connects.
  bool waitingForAudio(String callId) => _wanted.contains(callId);

  /// The call whose sound is on its way here: its audio stream is opening.
  String? _moving;

  /// Whether [callId] is connected and its sound is being moved here (the stream is opening).
  bool movingAudio(String callId) => _moving == callId;

  bool get granted => link.grants.contains('calls');

  List<Call> get live => calls.where((c) => c.live).toList();

  /// The newest VoIP push's number (iOS, [woken]), and the newest one the list was asked for after.
  int _wakes = 0;
  int _listedAfter = 0;

  /// iOS: a VoIP push put a call on CallKit's screen while away (docs/125 §5); the list is asked
  /// for again (now, or when the link is back) so the screen learns whether the call still rings.
  void woken(int seq) {
    if (seq > _wakes) _wakes = seq;
    if (link.status == LinkStatus.online) unawaited(refresh());
  }

  Future<void> refresh() async {
    if (!granted) return;
    final asked = _wakes;
    try {
      final status = await link.request('call.status');
      accounts = [for (final a in status['accounts'] as List? ?? const []) VoiceAccount.fromJson(a as Map<String, Object?>)];
      if (asked > _listedAfter) _listedAfter = asked;
      _update(_calls(status));
      error = null;
    } on LinkError catch (e) {
      error = e;
      notifyListeners();
    }
  }

  /// Dialled here, so talked here: the sound comes to this computer once the call connects.
  /// [account]: one of [accounts], or the phone's default SIM.
  Future<void> dial(String number, {String? account}) => _run(() async {
    final reply = await link.request('call.dial', {'number': number, 'account': ?account});
    if (reply['call'] case final Map<String, Object?> call) await takeOver(Call.fromJson(call).id);
    await refresh();
  });

  /// Answered here, so talked here: chosen from the first moment, so the card never says 在手机上
  /// while the answer and the audio stream are on their way (the call connects before they are).
  Future<void> answer(Call call) => _run(() async {
    _wanted.add(call.id);
    notifyListeners();
    try {
      await link.request('call.answer', {'call': call.id});
    } on LinkError {
      _wanted.remove(call.id);
      rethrow;
    }
    await takeOver(call.id);
  });

  Future<void> hangUp(Call call) => _run(() => link.request('call.hangup', {'call': call.id}));

  Future<void> key(Call call, String digit) => _run(() => link.request('call.dtmf', {'call': call.id, 'digit': digit}));

  /// §6: the call's sound on this computer, now if the call is connected, else once it connects;
  /// [release] gives it back to the phone.
  Future<void> takeOver(String callId) async {
    // Already here, or on its way (the call connecting and the answer's reply both ask).
    if (audio?.callId == callId || _moving == callId) return;
    if (calls.where((c) => c.id == callId).firstOrNull?.state != CallState.active) {
      // Wanted before anything waits: if it connects meanwhile, _update takes it from here.
      _moving = null;
      _wanted
        ..clear()
        ..add(callId);
      await _stopAudio();
      notifyListeners();
      return;
    }
    // Marked before anything waits, so no listener sees the call with its sound nowhere.
    _wanted.clear();
    _moving = callId;
    await _stopAudio();
    notifyListeners();
    try {
      final started = await CallAudio.start(link.openStream, native.callAudio, callId, onStats: _logStats());
      if (_moving != callId) {
        // Given back to the phone (or another call taken) while it opened.
        await started.stop();
        return;
      }
      audio = started;
      unawaited(started.done.whenComplete(() {
        if (identical(audio, started)) {
          audio = null;
          if (started.failure case final failure?) error = failure;
          notifyListeners();
        }
      }));
      error = null;
    } on Object catch (e) {
      error = e is LinkError ? e : LinkError('failed', '$e');
    } finally {
      if (_moving == callId) _moving = null;
      notifyListeners();
    }
  }

  void Function(Map<String, Object?>)? _logStats() {
    final file = statsLog;
    if (file == null) return null;
    try {
      if (file.existsSync() && file.lengthSync() > 4 << 20) file.deleteSync();
    } on FileSystemException {
      return null;
    }
    return (stats) {
      try {
        file.writeAsStringSync('${jsonEncode(stats)}\n', mode: FileMode.append, flush: true);
      } on FileSystemException {
        // the log is for measurement only; the call goes on
      }
    };
  }

  Future<void> release() async {
    _wanted.clear();
    _moving = null;
    await _stopAudio();
    notifyListeners();
  }

  Future<void> _stopAudio() async {
    final current = audio;
    audio = null;
    await current?.stop();
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
      error = null;
    } on LinkError catch (e) {
      error = e;
    }
    notifyListeners();
  }

  List<Call> _calls(Map<String, Object?> frame) =>
      [for (final c in frame['calls'] as List? ?? const []) Call.fromJson(c as Map<String, Object?>)];

  void _update(List<Call> next) {
    calls = next;
    recents?.update(next);
    // With the system's call screen (CallKit) a ringing call is reported there, not notified.
    for (final call in systemCallUi ? const <Call>[] : next) {
      final ringing = call.state == CallState.ringing;
      if (ringing && _ringing.add(call.id)) {
        unawaited(native.notify(id: 'call-${call.id}', kind: 'call', title: '来电', body: call.number.isEmpty ? '未知号码' : call.number,
                                info: {'call': call.id}));
      } else if (!ringing && _ringing.remove(call.id)) {
        unawaited(native.withdraw('call-${call.id}'));
      }
    }
    if (audio case final current? when !next.any((c) => c.id == current.callId && c.live)) unawaited(release());
    _wanted.removeWhere((id) => !next.any((c) => c.id == id && c.live));
    for (final call in next) {
      if (call.state == CallState.active && _wanted.remove(call.id)) unawaited(takeOver(call.id));
    }
    notifyListeners();
  }

  void _event(Event event) {
    if (event.name == 'call.state') _update(_calls(event.body));
  }

  Future<void> _action(NotificationAction action) async {
    final id = action.info['call'];
    if (id == null) return;
    final call = calls.where((c) => c.id == id).firstOrNull ?? Call(id: id, number: '', state: CallState.ringing);
    switch (action.action) {
      case 'answer':
        await answer(call);
      case 'hangup':
        await hangUp(call);
      case 'dtmf' when action.text != null:
        await key(call, action.text!);
      // Android's Telecom held the call for a SIM call: the sound goes back to the phone.
      case 'release' when audio?.callId == id || _wanted.contains(id) || _moving == id:
        await release();
      // Telecom resumed it (a headset, the system): the sound comes here again.
      case 'takeOver':
        await takeOver(id);
    }
  }

  void _linkChanged() {
    if (link.status == _seen) return;
    _seen = link.status;
    switch (link.status) {
      case LinkStatus.online:
        unawaited(refresh());
      case LinkStatus.unpaired:            // the phone was removed: its calls go with it
        error = null;
        accounts = const [];
        _update(const []);
        recents?.clear();
      case LinkStatus.connecting || LinkStatus.offline:
        break;
    }
  }

  bool _disposed = false;

  /// A reply can land after the page or the app let go of this. Every change also goes to the
  /// system's call screen where there is one (CallKit), with the calls whose sound is here.
  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
    if (systemCallUi) {
      unawaited(native.reportCalls(calls, here: {?audio?.callId, ..._wanted}, online: link.status == LinkStatus.online,
                                   seen: _listedAfter).catchError((Object _) {}));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _events.cancel();
    _actions.cancel();
    link.removeListener(_linkChanged);
    unawaited(audio?.stop());
    super.dispose();
  }
}
