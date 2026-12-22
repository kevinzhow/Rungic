import 'dart:async';

import 'package:flutter/foundation.dart';

import '../platform/native.dart';
import '../protocol/models.dart';
import '../protocol/phone_link.dart';
import '../protocol/wire.dart';
import 'sms_text.dart';

/// SMS on this computer (docs/123 §5.2): the conversations, one conversation's messages, who each
/// conversation is with, sending, and a notification for each new message (with 回复 in it).
class SmsCenter extends ChangeNotifier {
  SmsCenter(this.link, this.native) {
    _events = link.events.listen(_event);
    _actions = native.notificationActions.listen(_action);
    link.addListener(_linkChanged);
  }

  final PhoneLink link;
  final NativeBridge native;
  late final StreamSubscription<Event> _events;
  late final StreamSubscription<NotificationAction> _actions;
  LinkStatus? _seen;

  List<SmsThread> threads = const [];
  final conversations = <String, List<SmsMessage>>{};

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
  }

  Future<void> open(String address) async {
    try {
      final reply = await link.request('sms.list', {'address': address});
      final messages = [for (final m in reply['messages'] as List? ?? const []) SmsMessage.fromJson(m as Map<String, Object?>)]
        ..sort((a, b) => a.date.compareTo(b.date));
      conversations[address] = messages;
      error = null;
    } on LinkError catch (e) {
      error = e;
    }
    notifyListeners();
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
    final incoming = last != null && last.incoming ? last : messages?.where((m) => m.incoming).lastOrNull;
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
      unawaited(native.notify(
        id: 'sms-${message.box}-${message.id}',
        kind: 'sms',
        // Named as the list names it; the text in full (the code in it too).
        title: smsSender(address: message.address, latestText: message.text, incomingText: message.text,
                         contact: message.contact).title,
        body: message.text,
        info: {'address': message.address},
      ));
    }
    unawaited(refresh());
  }

  Future<void> _action(NotificationAction action) async {
    final address = action.info['address'];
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
