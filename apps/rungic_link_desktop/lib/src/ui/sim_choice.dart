import 'package:charcoal_ui/charcoal_ui.dart';
import 'package:flutter/widgets.dart';

import '../protocol/models.dart';

/// Which of the phone's SIMs to use, shown only when it has more than one: 默认 (the phone's own
/// default) or one of [accounts]. [value] is an account id, null for the default.
class SimChoice extends StatelessWidget {
  const SimChoice({required this.accounts, required this.value, required this.onChanged, super.key});

  final List<VoiceAccount> accounts;
  final String? value;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    if (accounts.length < 2) return const SizedBox.shrink();
    return CharcoalSegmentedControl<String>(
      semanticLabel: '用哪张卡',
      segments: [
        const CharcoalSegment(value: '', child: Text('默认卡')),
        for (final account in accounts) CharcoalSegment(value: account.id, child: Text(account.label)),
      ],
      value: value ?? '',
      onChanged: (id) => onChanged(id.isEmpty ? null : id),
    );
  }
}
