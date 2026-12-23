import 'dart:async';

import 'package:flutter/foundation.dart';

import '../platform/native.dart';
import '../protocol/models.dart';
import '../protocol/phone_link.dart';
import '../protocol/wire.dart';
import 'sms_text.dart';

/// SMS on this computer (docs/123 §5.2): the conversations, one conversation's messages (marked read
/// on the phone when opened), who each conversation is with, sending, and a notification for each new
/// message (with 回复 in it).
class SmsCenter extends ChangeNotifier {
  /// [label]: the phone's name for its notifications while several phones are paired.
  /// [takesUnmarked]: whether a notification's button that names no phone is this phone's (one
  /// posted before there were several phones; app/phones.dart: the phone paired first).
  SmsCenter(this.link, this.native, {this.label, this.takesUnmarked}) {
    _events = link.events.listen(_event);
    _actions = native.notificationActions.listen(_action);
    link.addListener(_linkChanged);
  }

  final PhoneLink link;
  final NativeBridge native;
  final String? Function()? label;
  final bool Function()? takesUnmarked;
  late final StreamSubscription<Event> _events;
  late final StreamSubscription<NotificationAction> _actions;
  LinkStatus? _seen;

  List<SmsThread> threads = const [];
  final conversations = <String, List<SmsMessage>>{};

  /// Why the phone did not mark a conversation's texts read, by address (they stay unread here too).
  final readProblems = <String, LinkError>{};
  LinkError? error;
  bool loading = false;

  bool get granted => link.grants.contains('sms');

  int get unread => threads.fold(0, (sum, t) => sum + t.unread);

  Future<void> refresh() async {
    if (!granted) return;
    loading = true;
    notifyListeners();
    try {
      final reply = await link.request('sms.threads');
      threads = [for (final t in reply['threads'] as List? ?? const []) SmsThread.fromJson(t as Map<String, Object?>)];
      error = null;
    } on LinkError catch (e) {
      error = e;
    } finally {
      loading = false;
      notifyListeners();
    }
    unawaited(_learnSenders());
  }

  /// The latest text each service number sent, for conversations whose newest message is one sent
  /// from here and that are not loaded: the 【brand】 that names them is in what *they* sent, which
  /// `sms.threads` does not carry. Without it a sender named 京东 turned into its number after a
  /// reply (emulator, 2026-12-22).
  final _lastIncoming = <String, SmsMessage>{};

  /// At most this many conversations are looked up per refresh (`sms.list`, the newest few).
  static const _learnAtMost = 10;
  bool _learning = false;

  Future<void> _learnSenders() async {
    if (_learning) return;
    _learning = true;
    try {
      final unknown = [
        for (final t in threads)
          if (!t.last.incoming && t.contact == null && isServiceNumber(t.address) &&
              !conversations.containsKey(t.address) && !_lastIncoming.containsKey(t.address))
            t.address,
      ].take(_learnAtMost);
      var learned = false;
      for (final address in unknown) {
        try {
          final reply = await link.request('sms.list', {'address': address, 'limit': 20});
          final incoming = [
            for (final m in reply['messages'] as List? ?? const []) SmsMessage.fromJson(m as Map<String, Object?>),
          ].where((m) => m.incoming && sameNumber(m.address, address)).fold<SmsMessage?>(null, (a, m) => a == null || m.date.isAfter(a.date) ? m : a);
          if (incoming != null) {
            _lastIncoming[address] = incoming;
            learned = true;
          }
        } on LinkError {
          break;                             // offline or not allowed: the numbers stay
        }
      }
      if (learned) notifyListeners();
    } finally {
      _learning = false;
    }
  }

  Future<void> open(String address) async {
    try {
      final reply = await link.request('sms.list', {'address': address});
      final messages = [for (final m in reply['messages'] as List? ?? const []) SmsMessage.fromJson(m as Map<String, Object?>)]
        ..sort((a, b) => a.date.compareTo(b.date));
      conversations[address] = messages;
      error = null;
      // Not awaited: a reply sent from here (send) does not wait for it.
      unawaited(_markRead(address, messages));
    } on LinkError catch (e) {
      error = e;
    }
    notifyListeners();
  }

  /// The person opened [address]: the received texts it shows that are unread become read on the phone
  /// (§5.2 sms.read), then here. When the phone does not write them they stay unread here as well, and
  /// [readProblems] says why.
  Future<void> _markRead(String address, List<SmsMessage> shown) async {
    final ids = [for (final m in shown) if (m.incoming && !m.read) m.id];
    if (ids.isEmpty) return;
    try {
      await link.request('sms.read', {'ids': ids});
    } on LinkError catch (e) {
      readProblems[address] = e;
      notifyListeners();
      return;
    }
    readProblems.remove(address);
    threads = [
      for (final t in threads)
        t.address == address ? SmsThread(address: t.address, last: t.last, count: t.count, contact: t.contact) : t,
    ];
    notifyListeners();
    unawaited(refresh());
  }

  /// Who [address] is, as the list, the conversation's header, the menu-bar panel and the
  /// notifications show it ([smsSender]): from its row in the list and the messages loaded for it,
  /// the latest text for the preview, the latest one *they* sent for the 【brand】, the phone's name
  /// for the number.
  SmsSender sender(String address) {
    final thread = threads.where((t) => t.address == address).firstOrNull;
    final last = thread?.last;
    final messages = conversations[address];
    final latest = messages?.lastOrNull ?? last;
    final incoming = last != null && last.incoming ? last : messages?.where((m) => m.incoming).lastOrNull ?? _lastIncoming[address];
    final contact = thread?.contact ?? messages?.reversed.map((m) => m.contact).nonNulls.firstOrNull;
    return smsSender(address: address, latestText: latest?.text ?? '', incomingText: incoming?.text, contact: contact);
  }

  /// Only when the person pressed 发送: the gateway does not retry (§5.2), nor does this.
  Future<LinkError?> send(String to, String text, {int? subscription}) async {
    try {
      await link.request('sms.send', {'to': to, 'text': text, 'subscription': ?subscription});
      await open(to);
      unawaited(refresh());
      return null;
    } on LinkError catch (e) {
      return e;
    }
  }

  void _event(Event event) {
    if (event.name != 'sms.received' && event.name != 'sms.sent') return;
    final body = event.body['message'];
    if (body is! Map<String, Object?>) return;
    final message = SmsMessage.fromJson(body);
    final conversation = conversations[message.address];
    if (conversation != null && !conversation.any((m) => m.id == message.id && m.box == message.box)) {
      conversation.add(message);
    }
    if (event.name == 'sms.received') {
      _lastIncoming[message.address] = message;
      // Named as the list names it (and, with several phones, which phone it came to); the text in
      // full (the code in it too). The id and the buttons carry the phone: two phones' texts with
      // the same number in their own boxes are two notifications, and 回复 goes out on the right one.
      final sender = smsSender(address: message.address, latestText: message.text, incomingText: message.text,
                               contact: message.contact).title;
      final phone = link.phone?.id;
      final name = label?.call();
      unawaited(native.notify(
        id: 'sms-${phone == null ? '' : '${phone.substring(0, 8)}-'}${message.box}-${message.id}',
        kind: 'sms',
        title: name == null ? sender : '$sender · $name',
        body: message.text,
        info: {'address': message.address, 'phone': ?phone},
      ));
    }
    unawaited(refresh());
  }

  /// A conversation a tap on its notification asked to show; the SMS page takes it
  /// ([takeOpening]), the shell goes to the SMS page while it is set.
  String? opening;

  String? takeOpening() {
    final address = opening;
    opening = null;
    return address;
  }

  /// A notification's button is this phone's: it names this phone, or names none and this phone
  /// takes those.
  bool _mine(NotificationAction action) => switch (action.info['phone']) {
    null => takesUnmarked?.call() ?? true,
    final phone => phone == link.phone?.id,
  };

  Future<void> _action(NotificationAction action) async {
    if (!_mine(action)) return;
    final address = action.info['address'];
    if (action.action == 'open' && address != null) {
      opening = address;
      notifyListeners();
      return;
    }
    if (action.action == 'reply' && address != null && (action.text ?? '').trim().isNotEmpty) {
      final failed = await send(address, action.text!.trim());
      if (failed != null) {
        await native.notify(id: 'sms-failed-${DateTime.now().millisecondsSinceEpoch}', kind: '',
                            title: '短信没有发出', body: '$address：$failed');
      }
    }
  }

  void _linkChanged() {
    if (link.status == _seen) return;
    _seen = link.status;
    switch (link.status) {
      case LinkStatus.online:
        unawaited(refresh());
      case LinkStatus.unpaired:            // the phone was removed: its messages go with it
        threads = const [];
        conversations.clear();
        _lastIncoming.clear();
        readProblems.clear();
        error = null;
        notifyListeners();
      case LinkStatus.connecting || LinkStatus.offline:
        break;
    }
  }

  bool _disposed = false;

  /// A reply can land after the page or the app let go of this.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _events.cancel();
    _actions.cancel();
    link.removeListener(_linkChanged);
    super.dispose();
  }
}
