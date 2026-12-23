/// The phones paired with this device (docs/123 “几台手机”). Every one stays connected at once,
/// each by the route the person chose for it and no other (§2), with its own texts, calls, recent
/// calls and (iOS) push registration: a call or a text on a phone that is not on view still rings
/// or is notified here. One phone is on view ([Phones.active]); the pages show only it, and
/// switching changes nothing but what is shown.
///
/// phones.json keeps the records in pairing order and, since there may be several, which one is on
/// view (`active`). A file from a version that knew one phone has no `active`: its phone is taken
/// as it is, connected by the address it had, and nothing is paired again ([Phones.start]).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../protocol/pairing.dart';
import '../protocol/phone_link.dart';
import '../protocol/store.dart';
import 'call_center.dart';
import 'push_registration.dart';
import 'sms_center.dart';

/// What the person sees as the phone's name. The gateway sends its configured `name` or else
/// `socket.gethostname()` (agent/workspace/rungic_link/gateway.py:100, in pairing and `hello`); in
/// the phone's Linux container that is a bare hex string such as 875835dc9f84 (seen on the Mac
/// mini 2026-12-22), which means nothing to a person. Such names, and none at all, read 我的手机.
/// The phone's own id is shown only under 设置 › 高级.
String phoneName(String? name) {
  final n = name?.trim() ?? '';
  if (n.isEmpty || n == 'localhost' || RegExp(r'^[0-9a-fA-F]{8,64}$').hasMatch(n)) return '我的手机';
  return n;
}

/// One paired phone and what this device does with it. The session shown while nothing is paired
/// has a link without a phone (LinkStatus.unpaired).
class PhoneSession {
  PhoneSession({required this.link, required this.sms, required this.calls, this.push});

  final PhoneLink link;
  final SmsCenter sms;
  final CallCenter calls;
  final PushRegistration? push;

  String? get id => link.phone?.id;

  void dispose() {
    push?.dispose();
    sms.dispose();
    calls.dispose();
    link.dispose();
  }
}

/// The centres for [link] ([phoneId]: its phone; null for the session shown while nothing is paired).
typedef OpenPhone = PhoneSession Function(PhoneLink link, String? phoneId);

class Phones extends ChangeNotifier {
  /// [store]: phones.json. [newLink]: a link that keeps its phone's record in the store it is
  /// given. [open]: the centres for a link. [migrated]: once, with the phone of a file written
  /// by a version that knew one phone (its recent calls become this phone's). [removed]: a phone
  /// was removed here (its recent calls go with it).
  Phones({
    required PhoneStore store,
    required this._newLink,
    required this._open,
    this._migrated,
    this._removed,
  }) : _book = _Book(store);

  /// Tests and renders: these sessions (the first on view), nothing stored. With none paired the
  /// one given is the session shown while nothing is paired.
  Phones.fixed(List<PhoneSession> sessions)
    : _book = null,
      _newLink = null,
      _open = null,
      _migrated = null,
      _removed = null {
    for (final session in sessions) {
      _watch(session);
      if (session.link.phone != null) _sessions.add(session);
    }
    _active = sessions.first;
  }

  final _Book? _book;
  final PhoneLink Function(PhoneStore slot)? _newLink;
  final OpenPhone? _open;
  final void Function(String phoneId)? _migrated;
  final void Function(String phoneId)? _removed;

  final _sessions = <PhoneSession>[];
  late PhoneSession _active;
  bool _pairing = false;
  bool _disposed = false;

  /// Any phone's link or calls changed (the phone menu, the call bar, the background care).
  final activity = _Activity();

  /// The paired phones, in pairing order.
  List<PhoneSession> get sessions => List.unmodifiable(_sessions);

  /// The phone on view; while nothing is paired, a session without a phone.
  PhoneSession get active => _active;

  /// A pairing is under way here (the pair page, from connecting until it ends). Android keeps its
  /// foreground service for it: Android 15+ cuts a background app without one off the network and
  /// destroys its sockets, which ended pairings whose person switched apps to read the digits.
  bool get pairing => _pairing;
  set pairing(bool on) {
    if (_pairing == on) return;
    _pairing = on;
    _changed();
  }

  /// Some phone is online.
  bool get anyOnline => _sessions.any((s) => s.link.status == LinkStatus.online);

  /// Whose call the call bar shows: the phone on view if it has a call going on, else the first
  /// other phone that has one (a call on a phone not on view is still answered here).
  PhoneSession? get callSession {
    if (_active.calls.live.isNotEmpty) return _active;
    return _sessions.where((s) => s.calls.live.isNotEmpty).firstOrNull;
  }

  /// [link]'s phone's name for notifications while several phones are paired (null with one: the
  /// notifications read as they always did).
  String? labelFor(PhoneLink link) => _sessions.length > 1 && link.phone != null ? phoneName(link.phone!.name) : null;

  /// Whether [link] takes a notification's button that names no phone (one posted before there
  /// were several): the phone paired first.
  bool takesUnmarked(PhoneLink link) => identical(_sessions.firstOrNull?.link, link);

  /// Loads phones.json and connects every phone in it, each by its own route.
  Future<void> start() async {
    final book = _book!;
    final records = await book.store.load();
    final active = await book.store.loadActive();
    book.records.addAll(records);
    // Written by a version that knew one phone: that phone, as it was (its address, its grants,
    // its recent calls); nothing is paired again. Before its centres read their files.
    final old = active == null && records.isNotEmpty;
    if (old) _migrated?.call(records.first.id);
    for (final record in records) {
      _sessions.add(await _start(record.id));
    }
    _active = _sessions.where((s) => s.id == active).firstOrNull ?? _sessions.firstOrNull ?? await _start(null);
    book.active = _active.id;
    if (old) await book.write();
    _changed();
  }

  /// Shows [session]'s phone; the others stay connected.
  Future<void> show(PhoneSession session) async {
    if (identical(session, _active) || !_sessions.contains(session)) return;
    _active = session;
    _changed();
    if (_book case final book?) {
      book.active = session.id;
      await book.write();
    }
  }

  /// A phone just paired (the pair page): a phone already here is paired again in place, a new one
  /// joins the others; either way it is shown.
  Future<void> adopt(Paired paired) async {
    final known = _sessions.where((s) => s.id == paired.phoneId).firstOrNull;
    if (known != null) {
      await known.link.adopt(paired);
      await show(known);
      return;
    }
    final book = _book;
    if (book == null) {
      await _active.link.adopt(paired);
      if (!_sessions.contains(_active)) _sessions.add(_active);
      _changed();
      return;
    }
    final session = _open!(_newLink!(_Slot(book, null)), paired.phoneId);
    _watch(session);
    await session.link.start();
    await session.link.adopt(paired);
    final empty = _sessions.contains(_active) ? null : _active;
    _sessions.add(session);
    _active = session;
    book.active = session.id;
    await book.write();
    _changed();
    empty?.dispose();
  }

  /// Removes [session]'s phone here and tells it to forget this device if it is online (§4); the
  /// other phones stay. When the one on view goes, the first other one is shown.
  Future<void> forget(PhoneSession session) async {
    final id = session.id;
    await session.link.forget();
    _sessions.remove(session);
    final book = _book;
    if (identical(_active, session)) {
      _active = _sessions.firstOrNull ?? (book == null ? session : await _start(null));
    }
    if (book != null) {
      book.active = _active.id;
      await book.write();
    }
    _changed();
    if (id != null) _removed?.call(id);
    if (!identical(_active, session)) session.dispose();
  }

  Future<PhoneSession> _start(String? id) async {
    final session = _open!(_newLink!(_Slot(_book!, id)), id);
    _watch(session);
    await session.link.start();
    return session;
  }

  void _watch(PhoneSession session) {
    session.link.addListener(activity._ping);
    session.calls.addListener(activity._ping);
    session.sms.addListener(() => _smsChanged(session));
  }

  /// A text's notification was tapped ([SmsCenter.opening]): its phone is shown, and the shell
  /// (listening here, before any page) goes to its SMS page.
  void _smsChanged(PhoneSession session) {
    if (session.sms.opening == null || _disposed) return;
    if (!identical(session, _active) && _sessions.contains(session)) {
      unawaited(show(session));                       // notifies at once
      return;
    }
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final session in {..._sessions, _active}) {
      session.dispose();
    }
    activity.dispose();
    super.dispose();
  }
}

class _Activity extends ChangeNotifier {
  void _ping() => notifyListeners();
}

/// phones.json as every link shares it: the records in pairing order and the phone on view,
/// written one write after another.
class _Book {
  _Book(this.store);

  final PhoneStore store;
  final records = <PhoneRecord>[];
  String? active;
  Future<void> _writing = Future.value();

  Future<void> write() {
    final phones = [...records];
    final shown = active;
    return _writing = _writing.then((_) => store.save(phones, active: shown));
  }
}

/// One link's view of phones.json: its own record. A link adopting a phone adds it; one forgetting
/// its phone removes it.
class _Slot extends PhoneStore {
  _Slot(this.book, this.id) : super(book.store.file);

  final _Book book;
  String? id;

  @override
  Future<List<PhoneRecord>> load() async => [...book.records.where((r) => r.id == id)];

  @override
  Future<String?> loadActive() async => book.active;

  @override
  Future<void> save(List<PhoneRecord> phones, {String? active}) {
    final record = phones.firstOrNull;
    final at = id == null ? -1 : book.records.indexWhere((r) => r.id == id);
    if (record == null) {
      if (at >= 0) book.records.removeAt(at);
    } else if (at >= 0) {
      book.records[at] = record;
    } else {
      book.records.add(record);
    }
    id = record?.id;
    return book.write();
  }
}
