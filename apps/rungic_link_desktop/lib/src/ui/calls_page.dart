import 'package:charcoal_icons/charcoal_icons.dart';
import 'package:charcoal_ui/charcoal_ui.dart';
import 'package:flutter/material.dart';

import '../app/audio_debug.dart';
import '../protocol/models.dart';
import 'app.dart';
import 'mic_test_page.dart';
import 'sim_choice.dart';

String callStateLabel(CallState state) => switch (state) {
  CallState.ringing => '来电响铃',
  CallState.dialing => '正在拨号',
  CallState.active => '通话中',
  CallState.holding => '保持',
  CallState.ended => '已结束',
};

/// Calls (the design's 通话条 and 拨号): the phone's calls with answer / hang up, where the sound
/// is, keys during a call; dialling when there is no call.
class CallsPage extends StatefulWidget {
  const CallsPage({required this.services, super.key});

  final Services services;

  @override
  State<CallsPage> createState() => _CallsPageState();
}

class _CallsPageState extends State<CallsPage> {
  final _number = TextEditingController();
  String? _account;
  bool _keypad = false;
  bool _debug = false;

  @override
  void initState() {
    super.initState();
    widget.services.calls.refresh();
  }

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CharcoalScaffold(
    navigationBar: CharcoalNavigationBar(
      leading: CharcoalIconButton(
        icon: const CharcoalIconView(CharcoalIcons.chevronLeft),
        semanticLabel: '返回',
        onPressed: Navigator.of(context).maybePop,
      ),
      title: const Text('电话'),
    ),
    body: ListenableBuilder(
      listenable: Listenable.merge([widget.services.calls, widget.services.native.callAudio, widget.services.native.callAudio.debug]),
      builder: (context, _) {
        final center = widget.services.calls;
        final live = center.live;
        return SingleChildScrollView(
          child: CharcoalPadding(
            padding: const CharcoalInset.all(CharcoalSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (center.error case final error?) ...[
                  CharcoalBanner(message: switch (error.code) {
                    'emergency' => '紧急号码请用手机拨打。',
                    'unavailable' => '手机的通话服务不可用：${error.message}',
                    _ => '$error',
                  }, tone: CharcoalTone.negative),
                  const CharcoalGap(CharcoalSpace.md),
                ],
                if (live.isEmpty) ..._dialler() else for (final call in live) ..._call(call),
              ],
            ),
          ),
        );
      },
    ),
  );

  List<Widget> _dialler() => [
    CharcoalTextField(
      controller: _number,
      label: '号码',
      showLabel: true,
      keyboardType: TextInputType.phone,
      placeholder: '输入号码',
      onChanged: (_) => setState(() {}),
      onSubmitted: (_) => _dial(),
    ),
    const CharcoalGap(CharcoalSpace.md),
    if (widget.services.calls.accounts.length > 1) ...[
      SimChoice(accounts: widget.services.calls.accounts, value: _account, onChanged: (id) => setState(() => _account = id)),
      const CharcoalGap(CharcoalSpace.md),
    ],
    CharcoalButton(
      variant: CharcoalButtonVariant.primary,
      fullWidth: true,
      onPressed: _number.text.trim().isEmpty ? null : _dial,
      child: const Text('拨打'),
    ),
    const CharcoalGap(CharcoalSpace.sm),
    const CharcoalText('用手机的号码拨出，声音在这台电脑上。', role: CharcoalTextRole.caption, tone: CharcoalTextTone.tertiary),
  ];

  void _dial() {
    final number = _number.text.trim();
    if (number.isNotEmpty) widget.services.calls.dial(number, account: _account);
  }

  List<Widget> _call(Call call) {
    final calls = widget.services.calls;
    final here = calls.audio?.callId == call.id;
    final audio = widget.services.native.callAudio;
    final waiting = calls.waitingForAudio(call.id);
    return [
      CharcoalCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CharcoalText(call.number.isEmpty ? '未知号码' : call.number, role: CharcoalTextRole.sectionTitle),
            CharcoalText(
              '${callStateLabel(call.state)}${call.direction == CallDirection.incoming ? ' · 来电' : ''}',
              tone: CharcoalTextTone.secondary,
            ),
            const CharcoalGap(CharcoalSpace.md),
            if (call.state == CallState.ringing) ...[
              CharcoalButton(variant: CharcoalButtonVariant.primary, fullWidth: true, onPressed: () => calls.answer(call),
                             child: const Text('在电脑上接听')),
              const CharcoalGap(CharcoalSpace.sm),
              CharcoalButton(variant: CharcoalButtonVariant.danger, fullWidth: true, onPressed: () => calls.hangUp(call),
                             child: const Text('挂断')),
            ] else ...[
              CharcoalButton(variant: CharcoalButtonVariant.danger, fullWidth: true, onPressed: () => calls.hangUp(call),
                             child: const Text('挂断')),
              const CharcoalGap(CharcoalSpace.sm),
              CharcoalSwitchField(
                label: '声音在这台电脑上',
                hint: waiting
                    ? '接通后声音转到这台电脑上'
                    : !here
                    ? '声音在手机上'
                    : audio.debug.loop
                    ? '正在用测试语音代替麦克风（调试）'
                    : audio.microphone
                        ? null
                        : switch (audio.started['reason']) {
                            'denied' => '没有麦克风权限：你听得到对方，对方听不到你（设置 › 麦克风测试）',
                            _ => '这台电脑没有可用的麦克风：你听得到对方，对方听不到你',
                          },
                value: here || waiting,
                onChanged: (on) => on ? calls.takeOver(call.id) : calls.release(),
              ),
              if (here && audio.microphone) ...[
                const CharcoalGap(CharcoalSpace.sm),
                CharcoalSwitchField(
                  label: '回声消除',
                  hint: echoCancellationHint(audio.started),
                  value: audio.started['voiceProcessing'] == true,
                  onChanged: audio.setVoiceProcessing,
                ),
              ],
              const CharcoalGap(CharcoalSpace.sm),
              CharcoalLinkButton(onPressed: () => setState(() => _keypad = !_keypad), child: Text(_keypad ? '收起按键' : '按键')),
              if (_keypad)
                CharcoalWrap(
                  spacing: CharcoalSpace.xs,
                  runSpacing: CharcoalSpace.xs,
                  children: [
                    for (final digit in const ['1', '2', '3', '4', '5', '6', '7', '8', '9', '*', '0', '#'])
                      CharcoalButton(size: CharcoalButtonSize.small, onPressed: () => calls.key(call, digit), child: Text(digit)),
                  ],
                ),
              if (here) ...[
                CharcoalLinkButton(onPressed: () => setState(() => _debug = !_debug), child: Text(_debug ? '收起调试' : '调试：电平与测试语音')),
                if (_debug) ...[
                  UplinkLevel(debug: audio.debug),
                  const CharcoalGap(CharcoalSpace.sm),
                  TestSpeechControls(debug: audio.debug),
                ],
              ],
            ],
          ],
        ),
      ),
      const CharcoalGap(CharcoalSpace.md),
    ];
  }
}
