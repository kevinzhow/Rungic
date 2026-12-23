import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../protocol/models.dart';

/// One call this computer saw from start to end (docs/123 §5.3 has no call log: `call.status` lists
/// only the calls going on now). Calls made or taken while this computer was not connected are not
/// here; a call that ended while the link was down is closed when the computer next hears of the
/// phone's calls, so its length may be long.
@immutable
class RecentCall {
  const RecentCall({required this.number, required this.started, this.direction, this.talked});

  factory RecentCall.fromJson(Map<String, Object?> json) => RecentCall(
    number: json['number'] as String? ?? '',
    direction: switch (json['direction']) { 'in' => CallDirection.incoming, 'out' => CallDirection.outgoing, _ => null },
    started: DateTime.fromMillisecondsSinceEpoch(json['started'] as int? ?? 0),
    talked: json['talked'] is int ? Duration(seconds: json['talked'] as int) : null,
  );

  final String number;
  final CallDirection? direction;
  final DateTime started;

  /// How long it was connected; null if it never was (missed, refused, not answered).
  final Duration? talked;

  bool get missed => direction == CallDirection.incoming && talked == null;

  Map<String, Object?> toJson() => {
    'number': number,
    'direction': ?switch (direction) { CallDirection.incoming => 'in', CallDirection.outgoing => 'out', null => null },
    'started': started.millisecondsSinceEpoch,
    'talked': ?talked?.inSeconds,
  };
}

/// The calls this computer saw, newest first, at most [limit], kept in [file] (Application
/// Support, beside phones.json; one list for each paired phone, [fileFor]). [CallCenter] feeds it
/// from `call.state`.
class RecentCalls extends ChangeNotifier {
  /// [phoneId]'s list in [folder].
  static File fileFor(String folder, String phoneId) => File('$folder/recent-calls-${phoneId.substring(0, 16)}.json');

  /// A version that knew one phone kept its list in recent-calls.json: it becomes [phoneId]'s.
  static void adoptOld(String folder, String phoneId) {
    final old = File('$folder/recent-calls.json');
    final next = fileFor(folder, phoneId);
    try {
      if (old.existsSync() && !next.existsSync()) old.renameSync(next.path);
    } on FileSystemException {
      // the list is a convenience: it starts afresh
    }
  }

  /// [phoneId] was removed: its list goes with it.
  static void removeFor(String folder, String phoneId) {
    try {
      fileFor(folder, phoneId).deleteSync();
    } on FileSystemException {
      // never written
    }
  }

  RecentCalls(this.file, {this.limit = 100, DateTime Function()? clock}) : _clock = clock ?? DateTime.now {
    try {
      final raw = file?.existsSync() ?? false ? jsonDecode(file!.readAsStringSync()) : null;
      if (raw is List) {
        _calls.addAll([for (final c in raw) if (c is Map<String, Object?>) RecentCall.fromJson(c)]);
      }
    } on FormatException {
      // a damaged file starts the list afresh
    } on FileSystemException {
      // no list yet
    }
  }

  final File? file;
  final int limit;
  final DateTime Function() _clock;
  final _calls = <RecentCall>[];
  final _open = <String, _Seen>{};

  List<RecentCall> get calls => List.unmodifiable(_calls);

  /// The phone's calls now (every `call.state` and `call.status`): calls that were going on and
  /// are gone or ended are recorded.
  void update(List<Call> calls) {
    final now = _clock();
    final live = {for (final c in calls) if (c.live) c.id: c};
    for (final call in live.values) {
      final seen = _open.putIfAbsent(call.id, () => _Seen(call.number, call.direction, call.since ?? now));
      if (call.number.isNotEmpty) seen.number = call.number;
      seen.direction ??= call.direction;
      if (call.state == CallState.active) seen.connected ??= call.since ?? now;
    }
    final ended = [for (final id in _open.keys) if (!live.containsKey(id)) id];
    for (final id in ended) {
      final seen = _open.remove(id)!;
      _calls.insert(0, RecentCall(
        number: seen.number,
        direction: seen.direction,
        started: seen.started,
        talked: seen.connected == null ? null : now.difference(seen.connected!),
      ));
    }
    if (ended.isEmpty) return;
    if (_calls.length > limit) _calls.removeRange(limit, _calls.length);
    _save();
    notifyListeners();
  }

  /// The phone was removed: its calls go with it.
  void clear() {
    _open.clear();
    _calls.clear();
    _save();
    notifyListeners();
  }

  void _save() {
    final target = file;
    if (target == null) return;
    try {
      target.writeAsStringSync(jsonEncode([for (final c in _calls) c.toJson()]), flush: true);
    } on FileSystemException {
      // the list is a convenience; the calls go on
    }
  }
}

class _Seen {
  _Seen(this.number, this.direction, this.started);

  String number;
  CallDirection? direction;
  final DateTime started;
  DateTime? connected;
}
