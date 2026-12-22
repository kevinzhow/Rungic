/// Link: small pieces that sit inside a line of label text without changing its height (a
/// conversation row's second line): a tag and a text action. Rungic's QML has neither; both are
/// built from its parts (label and foot type, dim, line, link, radiusXs).
library;

import 'package:flutter/widgets.dart';

import '../rungic_theme.dart';
import 'icon.dart';
import 'pressable.dart';

/// A tag after a line of text (which SIM a conversation is on): foot text in dim, a hairline in
/// `line`, radiusXs, as high as a label line.
class RTag extends StatelessWidget {
  const RTag(this.label, {this.onStrong = false, super.key});

  final String label;

  /// On the strong fill (a selected row): strongDim for the text and the line.
  final bool onStrong;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final ink = onStrong ? c.strongDim : c.dim;
    return Container(
      height: RungicTokens.labelLine,
      padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(RungicTokens.radiusXs),
        border: Border.all(color: onStrong ? ink : c.line, width: RungicTokens.hairline),
      ),
      child: Text(label, maxLines: 1, style: t.text(RungicTokens.foot, color: ink)),
    );
  }
}

/// An action in a line of label text (复制 175343): medium label text in `link` (strongInk on the
/// strong fill), an optional icon before it, as high as the line. States: normal, hover
/// (underlined), pressed (dim), disabled (ink at 0.4).
class RInlineButton extends StatelessWidget {
  const RInlineButton({
    required this.label,
    required this.onPressed,
    this.icon,
    this.color,
    this.onStrong = false,
    this.forced,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;
  final String? icon;

  /// Another ink than link (positive while it says it is done).
  final Color? color;
  final bool onStrong;
  final RVisual? forced;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final base = onStrong ? c.strongInk : color ?? c.link;
    return RPressable(
      onTap: onPressed,
      forced: forced,
      keepPressed: false,
      radius: BorderRadius.circular(RungicTokens.radiusXs),
      semanticLabel: label,
      builder: (context, visual) {
        final ink = switch (visual) {
          RVisual.disabled => RungicTokens.alpha(base, RungicTokens.disabledOpacity),
          RVisual.pressed => onStrong ? c.strongDim : c.dim,
          _ => base,
        };
        return SizedBox(
          height: RungicTokens.labelLine,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon case final icon?) ...[
                RIcon(icon, color: ink, size: RungicTokens.iconXs),
                const SizedBox(width: RungicTokens.spaceXxs),
              ],
              Text(
                label,
                maxLines: 1,
                style: t.text(RungicTokens.label, color: ink, weight: RungicTokens.weightMedium, tabular: true).copyWith(
                  decoration: visual == RVisual.hover ? TextDecoration.underline : TextDecoration.none,
                  decorationColor: ink,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
