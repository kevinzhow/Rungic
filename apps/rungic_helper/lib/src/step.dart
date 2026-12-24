import 'package:flutter/widgets.dart';
import 'package:rungic_ui/rungic_ui.dart';

/// A page of the helper below the home: the header with 返回 ([onBack], else the route's pop), the
/// page's body, and [footer] under it, out of the scrolling: what must stay in view whatever the
/// screen's height (the confirm page's 一致 / 不一致, a phone in landscape).
Widget helperFrame(BuildContext context, String title, List<Widget> body, {VoidCallback? onBack, Widget? footer}) => REdgeFrame(
  body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    RPageHeader(title: title, leading: RIconButton(icon: 'back', label: '返回', onPressed: onBack ?? () => Navigator.of(context).maybePop())),
    Expanded(child: RPageBody(children: body)),
    if (footer != null)
      Padding(
        // The body's gutter and width (RPageBody), so the two line up.
        padding: const EdgeInsets.fromLTRB(RungicTokens.gutter, RungicTokens.spaceS, RungicTokens.gutter, RungicTokens.spaceM),
        child: Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: RungicTokens.readingWidth), child: footer),
        ),
      ),
  ]),
);

/// The page's big first line.
Widget helperHero(BuildContext context, String text) => Padding(
  padding: const EdgeInsets.fromLTRB(RungicTokens.spaceXs, RungicTokens.spaceS, RungicTokens.spaceXs, 0),
  child: Text(text, style: RungicTheme.of(context).text(RungicTokens.hero)),
);

/// Six digits to compare (登记, a Link computer's pairing): "123 456" in the mono face.
Widget helperDigits(BuildContext context, String code) {
  final t = RungicTheme.of(context);
  return Text(spacedCode(code), textAlign: TextAlign.center, style: t.text(RungicTokens.heading, mono: true, tabular: true));
}

/// "123 456".
String spacedCode(String code) => code.length == 6 ? '${code.substring(0, 3)} ${code.substring(3)}' : code;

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
