import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../app/sms_text.dart';
import '../protocol/models.dart';
import 'app.dart';
import 'rungic/rungic.dart';
import 'shell.dart';
import 'sim_choice.dart';

/// 短信: conversations on the left, the open one on the right with the composer under it. In a
/// compact window one at a time: the list, then the open conversation over it (返回 or the system's
/// back closes it); widening the window shows both again, the same conversation open.
class SmsPage extends StatefulWidget {
  const SmsPage({required this.services, this.initialAddress, this.clock = DateTime.now, super.key});

  final Services services;

  /// Renders and tests: the conversation open at first.
  final String? initialAddress;

  /// Now, for the list's times (tests pin it).
  final DateTime Function() clock;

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
    widget.services.sms.addListener(_takeOpening);
    // refresh() notifies at once; the sidebar listening to it may be building in this same frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.services.sms.takeOpening() case final address?) setState(() => _address = address);
      unawaited(widget.services.sms.refresh());
      if (_address case final address?) unawaited(widget.services.sms.open(address));
    });
  }

  /// A tap on a text's notification shows its conversation (SmsCenter.opening).
  void _takeOpening() {
    if (!mounted) return;
    if (widget.services.sms.takeOpening() case final address?) _select(address);
  }

  @override
  void dispose() {
    widget.services.sms.removeListener(_takeOpening);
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

  /// Compact: back from the conversation (or the new message) to the list.
  void _back() => setState(() {
    _address = null;
    _composing = false;
    _sendProblem = null;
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
    final width = RungicWidth.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([widget.services.sms, widget.services.calls, widget.services.link]),
      builder: (context, _) {
        final sms = widget.services.sms;
        final list = Column(
          key: const ValueKey('sms-list'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RPageHeader(
              title: '短信',
              actions: [RIconButton(icon: 'compose', label: '新短信', onPressed: _newMessage)],
            ),
            Expanded(child: _threads(sms.threads, sms.loading)),
          ],
        );
        if (width == RungicWidth.compact) {
          final open = _address != null || _composing;
          final section = LinkNav.maybeOf(context)?.section;
          return PopScope(
            // The system's back closes the conversation first, while 短信 is the page on view.
            canPop: !open || (section != null && section != Section.sms),
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && open) _back();
            },
            child: AnimatedSwitcher(
              duration: RungicTokens.slide,
              child: open
                  ? KeyedSubtree(key: const ValueKey('sms-conversation'), child: _conversation(sms.conversations[_address], compact: true))
                  : list,
            ),
          );
        }
        return LayoutBuilder(
          builder: (context, constraints) => Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: RungicWidth.listWidth(constraints.maxWidth, width), child: list),
              Container(width: RungicTokens.hairline, color: c.line),
              Expanded(
                child: KeyedSubtree(key: const ValueKey('sms-conversation'), child: _conversation(sms.conversations[_address])),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _threads(List<SmsThread> threads, bool loading) {
    if (threads.isEmpty) {
      return loading ? const REmptyState(busy: true, message: '正在读取短信…') : const REmptyState(icon: 'message', message: '手机里最近没有短信');
    }
    final now = widget.clock();
    final sims = _sims;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(RungicTokens.spaceS, 0, RungicTokens.spaceS, RungicTokens.spaceL),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final thread in threads) ...[
            _ThreadRow(
              sender: _sender(thread.address),
              when: smsWhen(thread.last.date, now),
              sim: switch (simName(thread.last.subscription, sims)) { final name? => simTag(name), null => null },
              unread: thread.unread,
              code: thread.last.incoming ? verificationCode(thread.last.text) : null,
              current: thread.address == _address && !_composing,
              onTap: () => _select(thread.address),
              onCopy: _copy,
            ),
            const SizedBox(height: RungicTokens.spaceXxs),
          ],
        ],
      ),
    );
  }

  SmsSender _sender(String address) => widget.services.sms.sender(address);

  Future<void> _copy(String code) => widget.services.native.pasteboard.writeText(code);

  Widget _conversation(List<SmsMessage>? messages, {bool compact = false}) {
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
    final back = compact ? RIconButton(icon: 'back', label: '返回短信列表', onPressed: _back) : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_composing && back != null) RPageHeader(title: '新短信', leading: back),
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
        else if (_sender(address!) case final sender)
          // 华为, and under it the number it came from.
          RPageHeader(title: sender.title, subtitle: sender.named ? sender.number : null, leading: back),
        if (_composing ? null : s.sms.readProblems[address] case final problem?)
          Padding(
            padding: const EdgeInsets.fromLTRB(RungicTokens.gutter, 0, RungicTokens.gutter, RungicTokens.spaceS),
            child: RNote(switch (problem.code) {
              'unavailable' => '手机上的 Rungic 要更新后，才能把这里的短信标为已读',
              _ => '没能在手机上标为已读：${problem.message.isEmpty ? problem : problem.message}',
            }),
          ),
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
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            RBubble(
                              text: message.text,
                              mine: !message.incoming,
                              // Which SIM it came in on, when the phone has more than one: 「中国移动 · 00:40」.
                              time: [if (message.incoming) ?simName(message.subscription, sims), _when(message.date)].join(' · '),
                            ),
                            if (message.incoming ? verificationCode(message.text) : null case final code?)
                              Padding(
                                // Under the time, in line with it.
                                padding: const EdgeInsets.fromLTRB(RungicTokens.spaceS, RungicTokens.spaceXs, 0, 0),
                                child: Align(alignment: Alignment.centerLeft, child: CopyCodeButton(code: code, onCopy: _copy)),
                              ),
                          ],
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

  String _when(DateTime date) {
    final now = widget.clock();
    String two(int v) => v.toString().padLeft(2, '0');
    final time = '${two(date.hour)}:${two(date.minute)}';
    if (date.year == now.year && date.month == now.month && date.day == now.day) return time;
    return '${date.month}月${date.day}日 $time';
  }
}

/// A conversation in the list: who sent it (bold with a dot before it while unread) and the compact
/// time; under it the latest message, the SIM's tag (only with more than one SIM) and, for a
/// verification code, 复制. The open conversation has the strong fill, so it never looks like the
/// row under the pointer, whose fill is light.
class _ThreadRow extends StatelessWidget {
  const _ThreadRow({
    required this.sender,
    required this.when,
    required this.unread,
    required this.current,
    required this.onTap,
    required this.onCopy,
    this.sim,
    this.code,
  });

  final SmsSender sender;
  final String when;
  final String? sim;
  final int unread;
  final String? code;
  final bool current;
  final VoidCallback onTap;
  final Future<void> Function(String code) onCopy;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final radius = BorderRadius.circular(RungicTokens.radiusItem);
    final hover = c.hover(c.background, c.fill2);
    final ink = current ? c.strongInk : c.text;
    final inkDim = current ? c.strongDim : c.dim;
    return RPressable(
      onTap: onTap,
      radius: radius,
      selected: current,
      semanticLabel: [
        sender.title,
        if (sender.named) sender.number,
        sender.preview,
        when,
        if (unread > 0) '$unread 条未读',
      ].join('，'),
      builder: (context, visual) => AnimatedContainer(
        duration: RungicTokens.quick,
        padding: const EdgeInsets.fromLTRB(RungicTokens.spaceXs, RungicTokens.spaceS, RungicTokens.spaceM, RungicTokens.spaceS),
        decoration: BoxDecoration(
          borderRadius: radius,
          // Clear is the hover colour at alpha 0: the fade in and out is in that colour (a1b2ddd).
          color: switch (visual) {
            _ when current => c.strong,
            RVisual.pressed => c.fill2,
            RVisual.hover => hover,
            _ => rungicClear(hover),
          },
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: RungicTokens.spaceL,
              height: RungicTokens.bodyLine,
              child: unread > 0
                  ? Center(
                      child: Container(
                        width: RungicTokens.dot,
                        height: RungicTokens.dot,
                        decoration: BoxDecoration(shape: BoxShape.circle, color: ink),
                      ),
                    )
                  : null,
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ExcludeSemantics(
                    child: Row(
                      children: [
                        // The title takes what the time leaves: the time is never longer than 2025/12/20.
                        Expanded(
                          child: Text(sender.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                                      style: t.text(RungicTokens.body, color: ink,
                                                    weight: unread > 0 ? RungicTokens.weightStrong : RungicTokens.weightRegular)),
                        ),
                        const SizedBox(width: RungicTokens.spaceS),
                        Text(when, style: t.text(RungicTokens.label, color: inkDim, tabular: true)),
                      ],
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: ExcludeSemantics(
                          child: Text(sender.preview, maxLines: 1, overflow: TextOverflow.ellipsis,
                                      style: t.text(RungicTokens.label, color: inkDim)),
                        ),
                      ),
                      if (sim case final sim?) ...[
                        const SizedBox(width: RungicTokens.spaceS),
                        ExcludeSemantics(child: RTag(sim, onStrong: current)),
                      ],
                      if (code case final code?) ...[
                        const SizedBox(width: RungicTokens.spaceS),
                        CopyCodeButton(code: code, onCopy: onCopy, onStrong: current),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「复制 175343」: puts a verification code on the clipboard and says 已复制 (positive, with a tick)
/// for a moment. In a row it takes the click itself: the conversation does not open. As high as a
/// label line, so a row with a code is as high as any other.
class CopyCodeButton extends StatefulWidget {
  const CopyCodeButton({required this.code, required this.onCopy, this.onStrong = false, super.key});

  final String code;
  final Future<void> Function(String code) onCopy;

  /// In the selected row.
  final bool onStrong;

  /// How long 已复制 stays.
  static const shown = Duration(milliseconds: 1500);

  @override
  State<CopyCodeButton> createState() => _CopyCodeButtonState();
}

class _CopyCodeButtonState extends State<CopyCodeButton> {
  Timer? _copied;

  @override
  void dispose() {
    _copied?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await widget.onCopy(widget.code);
    if (!mounted) return;
    _copied?.cancel();
    setState(() => _copied = Timer(CopyCodeButton.shown, () {
      if (mounted) setState(() {});
    }));
  }

  @override
  Widget build(BuildContext context) {
    final copied = _copied?.isActive ?? false;
    return RInlineButton(
      label: copied ? '已复制' : '复制 ${widget.code}',
      icon: copied ? 'check' : null,
      color: copied ? RungicTheme.of(context).colors.positive : null,
      onStrong: widget.onStrong,
      onPressed: _copy,
    );
  }
}
