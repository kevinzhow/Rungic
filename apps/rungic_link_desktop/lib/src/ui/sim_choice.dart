import 'package:flutter/widgets.dart';

import '../protocol/models.dart';
import 'rungic/rungic.dart';

/// The phone's default SIM by name when the phone says which it is (`device.status` `sims`,
/// docs/123 §5.1): 「默认（中国移动）」. The gateway does not send `sims` yet (docs/123 实现), so
/// until it does the choice says the phone's own setting decides.
String defaultSimLabel(List<Sim> sims, {required bool sms}) {
  final chosen = sims.where((s) => sms ? s.defaultSms : s.defaultVoice).firstOrNull;
  return chosen == null || chosen.label.isEmpty ? '手机的默认卡' : '默认（${chosen.label}）';
}

/// Which of the phone's SIMs to use, shown only when it has more than one: the default (null) or
/// one of [accounts] by its name. One row with the choice as its value; tapping it opens Rungic's
/// ChoiceSheet (the pattern of SettingsPage.qml's 主题 row), so the dialler keeps its height
/// however many SIMs there are.
class SimChoice extends StatelessWidget {
  const SimChoice({
    required this.accounts,
    required this.sims,
    required this.value,
    required this.onChanged,
    this.sms = false,
    super.key,
  });

  final List<VoiceAccount> accounts;
  final List<Sim> sims;
  final String? value;
  final ValueChanged<String?> onChanged;
  final bool sms;

  @override
  Widget build(BuildContext context) {
    if (accounts.length < 2) return const SizedBox.shrink();
    final known = sims.any((s) => sms ? s.defaultSms : s.defaultVoice);
    final choices = [
      RChoice<String?>(null, defaultSimLabel(sims, sms: sms), subtitle: known ? null : '按手机设置里选的卡'),
      for (final account in accounts) RChoice<String?>(account.id, account.label),
    ];
    final current = choices.where((c) => c.value == value).firstOrNull ?? choices.first;
    return RListGroup(children: [
      RListRow(
        title: '用哪张卡',
        value: current.title,
        accessory: RAccessory.chevron,
        onTap: () => showRChoiceSheet<String?>(
          context,
          title: sms ? '用哪张卡发' : '用哪张卡打',
          choices: choices,
          current: current.value,
          onChosen: onChanged,
        ),
      ),
    ]);
  }
}

/// The same choice in one line of pills (the SMS composer): the chosen one is checked.
class SimPills extends StatelessWidget {
  const SimPills({required this.accounts, required this.sims, required this.value, required this.onChanged, super.key});

  final List<VoiceAccount> accounts;
  final List<Sim> sims;
  final String? value;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    if (accounts.length < 2) return const SizedBox.shrink();
    return Wrap(
      spacing: RungicTokens.spaceS,
      runSpacing: RungicTokens.spaceS,
      children: [
        RPillButton(label: defaultSimLabel(sims, sms: true), compact: true, checked: value == null, onPressed: () => onChanged(null)),
        for (final account in accounts)
          RPillButton(label: account.label, compact: true, checked: value == account.id, onPressed: () => onChanged(account.id)),
      ],
    );
  }
}
