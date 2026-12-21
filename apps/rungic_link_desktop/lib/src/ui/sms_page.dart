import 'package:charcoal_icons/charcoal_icons.dart';
import 'package:charcoal_ui/charcoal_ui.dart';
import 'package:flutter/material.dart';

import '../protocol/models.dart';
import 'app.dart';
import 'sim_choice.dart';

/// SMS (the design's 短信窗口): conversations on the left, the open one on the right with the
/// composer under it. The large window while this page is open.
class SmsPage extends StatefulWidget {
  const SmsPage({required this.services, super.key});

  final Services services;

  @override
  State<SmsPage> createState() => _SmsPageState();
}

class _SmsPageState extends State<SmsPage> {
  final _text = TextEditingController();
  String? _address;
  bool _sending = false;
  String? _account;
  String? _sendProblem;

  @override
  void initState() {
    super.initState();
    widget.services.native.setLargeWindow(true);
    widget.services.sms.refresh();
  }

  @override
  void dispose() {
    widget.services.native.setLargeWindow(false);
    _text.dispose();
    super.dispose();
  }

  void _select(String address) {
    setState(() {
      _address = address;
      _sendProblem = null;
    });
    widget.services.sms.open(address);
  }

  Future<void> _newMessage() async {
    final values = await showCharcoalFormDialog(
      context,
      title: '新短信',
      submitLabel: '写短信',
      cancelLabel: '取消',
      fields: const [CharcoalFormDialogField(key: 'to', label: '号码', required: true, keyboardType: TextInputType.phone)],
    );
    final to = values?['to']?.trim();
    if (to != null && to.isNotEmpty) _select(to);
  }

  Future<void> _send() async {
    final to = _address;
    final text = _text.text.trim();
    if (to == null || text.isEmpty || _sending) return;
    setState(() => _sending = true);
    final sim = widget.services.calls.accounts.where((a) => a.id == _account).firstOrNull;
    final problem = await widget.services.sms.send(to, text, subscription: sim?.subscription);
    if (!mounted) return;
    setState(() {
      _sending = false;
      _sendProblem = problem == null ? null : '没有发出：$problem';
      if (problem == null) _text.clear();
    });
  }

  @override
  Widget build(BuildContext context) => CharcoalScaffold(
    navigationBar: CharcoalNavigationBar(
      leading: CharcoalIconButton(
        icon: const CharcoalIconView(CharcoalIcons.chevronLeft),
        semanticLabel: '返回',
        onPressed: Navigator.of(context).maybePop,
      ),
      title: const Text('短信'),
      trailing: CharcoalIconButton(
        icon: const CharcoalIconView(CharcoalIcons.newPost),
        semanticLabel: '新短信',
        onPressed: _newMessage,
      ),
    ),
    body: ListenableBuilder(
      listenable: widget.services.sms,
      builder: (context, _) {
        final sms = widget.services.sms;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(flex: 2, child: _threads(sms.threads, sms.loading)),
            Expanded(flex: 3, child: _conversation(sms.conversations[_address])),
          ],
        );
      },
    ),
  );

  Widget _threads(List<SmsThread> threads, bool loading) {
    if (threads.isEmpty) {
      return loading ? const CharcoalLoadingState() : const CharcoalEmptyState(message: '手机里最近没有短信');
    }
    return SingleChildScrollView(
      child: CharcoalList(children: [
        for (final thread in threads)
          CharcoalListRow(
            title: thread.address,
            subtitle: thread.last.text,
            subtitleMaxLines: 1,
            details: _when(thread.last.date),
            selected: thread.address == _address,
            showChevron: false,
            trailing: [if (thread.unread > 0) CharcoalBadge('${thread.unread}')],
            onPressed: () => _select(thread.address),
          ),
      ]),
    );
  }

  Widget _conversation(List<SmsMessage>? messages) {
    final address = _address;
    if (address == null) return const CharcoalEmptyState(message: '选一个会话，或写一条新短信');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CharcoalPadding(
          padding: const CharcoalInset.all(CharcoalSpace.md),
          child: CharcoalText(address, role: CharcoalTextRole.sectionTitle),
        ),
        Expanded(
          child: messages == null
              ? const CharcoalLoadingState()
              : ListView(
                  reverse: true,
                  children: [
                    for (final message in messages.reversed)
                      CharcoalPadding(
                        padding: const CharcoalInset.symmetric(horizontal: CharcoalSpace.md, vertical: CharcoalSpace.xs),
                        child: Align(
                          alignment: message.incoming ? Alignment.centerLeft : Alignment.centerRight,
                          child: FractionallySizedBox(
                            widthFactor: 0.8,
                            alignment: message.incoming ? Alignment.centerLeft : Alignment.centerRight,
                            child: CharcoalCard(
                              outlined: message.incoming,
                              padding: const CharcoalInset.all(CharcoalSpace.sm),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  CharcoalText(message.text),
                                  CharcoalText(_when(message.date), role: CharcoalTextRole.caption, tone: CharcoalTextTone.tertiary),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
        ),
        if (_sendProblem case final problem?)
          CharcoalPadding(
            padding: const CharcoalInset.symmetric(horizontal: CharcoalSpace.md),
            child: CharcoalBanner(message: problem, tone: CharcoalTone.negative),
          ),
        if (widget.services.calls.accounts.length > 1)
          CharcoalPadding(
            padding: const CharcoalInset.only(left: CharcoalSpace.md, right: CharcoalSpace.md, top: CharcoalSpace.sm),
            child: Align(
              alignment: Alignment.centerLeft,
              child: SimChoice(
                accounts: widget.services.calls.accounts,
                value: _account,
                onChanged: (id) => setState(() => _account = id),
              ),
            ),
          ),
        CharcoalPadding(
          padding: const CharcoalInset.all(CharcoalSpace.md),
          child: Row(
            children: [
              Expanded(
                child: CharcoalTextField(
                  controller: _text,
                  placeholder: '短信',
                  disabled: _sending,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _send(),
                ),
              ),
              const CharcoalGap.horizontal(CharcoalSpace.sm),
              CharcoalButton(
                variant: CharcoalButtonVariant.primary,
                onPressed: _text.text.trim().isEmpty || _sending ? null : _send,
                child: Text(_sending ? '正在发送…' : '发送'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  static String _when(DateTime date) {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final time = '${two(date.hour)}:${two(date.minute)}';
    if (date.year == now.year && date.month == now.month && date.day == now.day) return time;
    return '${date.month}月${date.day}日 $time';
  }
}
