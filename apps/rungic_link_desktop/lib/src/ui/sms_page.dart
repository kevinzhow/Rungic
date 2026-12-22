import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../protocol/models.dart';
import 'app.dart';
import 'rungic/rungic.dart';
import 'sim_choice.dart';

/// 短信: conversations on the left, the open one on the right with the composer under it.
class SmsPage extends StatefulWidget {
  const SmsPage({required this.services, this.initialAddress, super.key});

  final Services services;

  /// Renders and tests: the conversation open at first.
  final String? initialAddress;

  @override
  State<SmsPage> createState() => _SmsPageState();
}

class _SmsPageState extends State<SmsPage> {
  final _text = TextEditingController();
  final _to = TextEditingController();
  late String? _address = widget.initialAddress;

  /// Writing to a number that has no conversation yet: the 收件人 field shows.
  bool _composing = false;
  bool _sending = false;

  /// The SIM the person chose for this conversation (null: the phone's default). Until they choose,
  /// a reply goes out on the SIM the latest received text came in on ([_replySim]).
  String? _account;
  bool _accountChosen = false;
  String? _sendProblem;

  @override
  void initState() {
    super.initState();
    // refresh() notifies at once; the sidebar listening to it may be building in this same frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(widget.services.sms.refresh());
      if (_address case final address?) unawaited(widget.services.sms.open(address));
    });
  }

  @override
  void dispose() {
    _text.dispose();
    _to.dispose();
    super.dispose();
  }

  void _select(String address) {
    setState(() {
      _address = address;
      _composing = false;
      _sendProblem = null;
      _account = null;
      _accountChosen = false;
    });
    unawaited(widget.services.sms.open(address));
  }

  void _newMessage() => setState(() {
    _composing = true;
    _address = null;
    _to.clear();
    _sendProblem = null;
    _account = null;
    _accountChosen = false;
  });

  List<VoiceAccount> get _sims => smsSims(widget.services.link.device?.sims ?? const [], widget.services.calls.accounts);

  /// The SIM a reply goes out on: the person's choice, else the one the latest received text in this
  /// conversation came in on (when the phone still has it), else the phone's default.
  String? _replySim(List<SmsMessage>? messages) {
    if (_accountChosen || _composing) return _account;
    final received = messages?.where((m) => m.incoming && m.subscription != null).lastOrNull;
    if (received == null) return null;
    return _sims.where((s) => s.subscription == received.subscription).firstOrNull?.id;
  }

  Future<void> _send() async {
    final to = _composing ? _to.text.trim() : _address;
    final text = _text.text.trim();
    if (to == null || to.isEmpty || text.isEmpty || _sending) return;
    setState(() => _sending = true);
    final account = _replySim(_address == null ? null : widget.services.sms.conversations[_address]);
    final sim = _sims.where((a) => a.id == account).firstOrNull;
    final problem = await widget.services.sms.send(to, text, subscription: sim?.subscription);
    if (!mounted) return;
    setState(() {
      _sending = false;
      _sendProblem = problem == null ? null : '没有发出：${problem.message.isEmpty ? problem : problem.message}';
      if (problem == null) {
        _text.clear();
        if (_composing) {
          _composing = false;
          _address = to;
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.services.sms, widget.services.calls, widget.services.link]),
      builder: (context, _) {
        final sms = widget.services.sms;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: RungicTokens.drawerWidth,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  RPageHeader(
                    title: '短信',
                    actions: [RIconButton(icon: 'compose', label: '新短信', onPressed: _newMessage)],
                  ),
                  Expanded(child: _threads(sms.threads, sms.loading)),
                ],
              ),
            ),
            Container(width: RungicTokens.hairline, color: c.line),
            Expanded(child: _conversation(sms.conversations[_address])),
          ],
        );
      },
    );
  }

  Widget _threads(List<SmsThread> threads, bool loading) {
    if (threads.isEmpty) {
      return loading ? const REmptyState(busy: true, message: '正在读取短信…') : const REmptyState(icon: 'message', message: '手机里最近没有短信');
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(RungicTokens.spaceS, 0, RungicTokens.spaceS, RungicTokens.spaceL),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final thread in threads) ...[
            _ThreadRow(
              thread: thread,
              when: [?simName(thread.last.subscription, _sims), _when(thread.last.date)].join(' · '),
              current: thread.address == _address && !_composing,
              onTap: () => _select(thread.address),
            ),
            const SizedBox(height: RungicTokens.spaceXxs),
          ],
        ],
      ),
    );
  }

  Widget _conversation(List<SmsMessage>? messages) {
    final t = RungicTheme.of(context);
    final address = _address;
    if (address == null && !_composing) {
      return REmptyState(
        icon: 'message',
        message: '选一个会话，或写一条新短信',
        action: RPillButton(label: '新短信', icon: 'compose', onPressed: _newMessage),
      );
    }
    final s = widget.services;
    final sims = _sims;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_composing)
          Padding(
            padding: const EdgeInsets.fromLTRB(RungicTokens.gutter, RungicTokens.spaceS, RungicTokens.gutter, RungicTokens.spaceS),
            child: RField(
              controller: _to,
              label: '收件人',
              placeholder: '收件人号码',
              autofocus: true,
              keyboardType: TextInputType.phone,
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9+ \-]'))],
              onChanged: (_) => setState(() {}),
            ),
          )
        else
          RPageHeader(title: address!),
        Container(height: RungicTokens.hairline, color: t.colors.line),
        Expanded(
          child: _composing
              ? const SizedBox.shrink()
              : messages == null
              ? const REmptyState(busy: true, message: '正在读取…')
              : ListView(
                  reverse: true,
                  padding: const EdgeInsets.symmetric(horizontal: RungicTokens.gutter, vertical: RungicTokens.spaceL),
                  children: [
                    for (final message in messages.reversed)
                      Padding(
                        padding: const EdgeInsets.only(top: RungicTokens.spaceS),
                        child: RBubble(
                          text: message.text,
                          mine: !message.incoming,
                          // Which SIM it came in on, when the phone has more than one: 「中国移动 · 00:40」.
                          time: [if (message.incoming) ?simName(message.subscription, sims), _when(message.date)].join(' · '),
                        ),
                      ),
                  ],
                ),
        ),
        if (_sendProblem case final problem?)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: RungicTokens.gutter),
            child: RNote(problem, tone: RTone.negative),
          ),
        if (sims.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(RungicTokens.gutter, RungicTokens.spaceS, RungicTokens.gutter, 0),
            child: SimChoice(
              accounts: sims,
              sims: s.link.device?.sims ?? const [],
              value: _replySim(messages),
              sms: true,
              onChanged: (id) => setState(() {
                _account = id;
                _accountChosen = true;
              }),
            ),
          ),
        Padding(
          padding: const EdgeInsets.all(RungicTokens.spaceL),
          child: RField(
            controller: _text,
            label: '短信内容',
            placeholder: '短信',
            bar: true,
            maxLines: 5,
            enabled: !_sending,
            textInputAction: TextInputAction.send,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _send(),
            trailing: _sending
                ? const Padding(padding: EdgeInsets.all(RungicTokens.spaceM), child: RBusyRing())
                : RCircleButton(
                    icon: 'send',
                    label: '发送',
                    onPressed: _text.text.trim().isEmpty || (_composing && _to.text.trim().isEmpty) ? null : _send,
                  ),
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

/// A conversation in the list: NavItem's states (current while open), the number, the last
/// message under it, the time and the unread count at the end.
class _ThreadRow extends StatelessWidget {
  const _ThreadRow({required this.thread, required this.when, required this.current, required this.onTap});

  final SmsThread thread;
  final String when;
  final bool current;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final radius = BorderRadius.circular(RungicTokens.radiusItem);
    return RPressable(
      onTap: onTap,
      radius: radius,
      selected: current,
      semanticLabel: '${thread.address}，${thread.last.text}${thread.unread > 0 ? '，${thread.unread} 条未读' : ''}',
      builder: (context, visual) => AnimatedContainer(
        duration: RungicTokens.quick,
        padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceM, vertical: RungicTokens.spaceS),
        decoration: BoxDecoration(
          borderRadius: radius,
          color: switch (visual) {
            RVisual.pressed => c.fill2,
            _ when current => c.fill2,
            RVisual.hover => c.hover(c.background, c.fill2),
            _ => rungicClear(c.fill2),
          },
        ),
        child: ExcludeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(thread.address, maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: t.text(RungicTokens.body, weight: thread.unread > 0 ? RungicTokens.weightStrong : null)),
                  ),
                  const SizedBox(width: RungicTokens.spaceS),
                  Text(when, style: t.text(RungicTokens.label, color: c.dim, tabular: true)),
                ],
              ),
              Row(
                children: [
                  Expanded(
                    child: Text(thread.last.text, maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: t.text(RungicTokens.label, color: c.dim)),
                  ),
                  if (thread.unread > 0) ...[
                    const SizedBox(width: RungicTokens.spaceS),
                    Container(
                      width: RungicTokens.dot,
                      height: RungicTokens.dot,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: c.strong),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
