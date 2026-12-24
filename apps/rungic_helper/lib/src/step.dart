import 'package:flutter/widgets.dart';
import 'package:rungic_ui/rungic_ui.dart';

/// A numbered step of a guide: the number in a ring, a tick on the positive fill when done. Not in
/// the design system; the design's prototype draws it the same way (_Step, note.md “设计系统里没有、
/// 在测试代码里画的”).
class HelperStep extends StatelessWidget {
  const HelperStep(this.n, this.text, {this.done = false, this.detail, super.key});

  final int n;
  final String text;
  final String? detail;
  final bool done;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: RungicTokens.spaceS),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 24,
          height: 24,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: done ? c.positive : null,
            border: done ? null : Border.all(color: c.line, width: RungicTokens.fieldBorder),
          ),
          child: done
              ? RIcon('check', size: RungicTokens.iconXs, color: c.background)
              : Text('$n', style: t.text(RungicTokens.label, weight: RungicTokens.weightMedium, tabular: true)),
        ),
        const SizedBox(width: RungicTokens.spaceM),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(text, style: t.text(RungicTokens.callout, color: done ? c.dim : c.text)),
          if (detail case final d?) Text(d, style: t.text(RungicTokens.label, color: c.dim)),
        ])),
      ]),
    );
  }
}

/// A note in the page's text column (the group's inset).
Widget helperNote(String text, {RTone tone = RTone.plain}) =>
    Padding(padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs), child: RNote(text, tone: tone));
