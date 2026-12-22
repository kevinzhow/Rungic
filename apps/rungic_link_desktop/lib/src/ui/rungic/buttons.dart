/// PrimaryButton, SecondaryButton, PillButton, IconButton and CircleButton of desktop/design/qml:
/// the same sizes, fills and inks per state, plus Link's hover and focus ring.
library;

import 'package:flutter/widgets.dart';

import '../rungic_theme.dart';
import 'feedback.dart';
import 'icon.dart';
import 'pressable.dart';

/// The one main action of a page (PrimaryButton.qml, 52 px, strong fill). States: normal,
/// pressed (0.98), disabled (fill2 with dim ink: 4.5:1), busy (a ring before the label).
class RPrimaryButton extends StatelessWidget {
  const RPrimaryButton({
    required this.label,
    required this.onPressed,
    this.icon,
    this.busy = false,
    this.expand = false,
    this.forced,
    this.forcedFocus = false,
    this.negative = false,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;
  final String? icon;
  final bool busy;

  /// As wide as its parent; else at least the design's 200 px.
  final bool expand;
  final RVisual? forced;
  final bool forcedFocus;

  /// Link: the negative fill with negativeInk (挂断 on the call card), as CallPanel's hang up.
  final bool negative;

  static const _minWidth = 200.0;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final radius = BorderRadius.circular(RungicTokens.controlL / 2);
    return RPressable(
      onTap: busy ? null : onPressed,
      enabled: !busy,
      forced: forced ?? (busy ? RVisual.normal : null),
      forcedFocus: forcedFocus,
      keepPressed: false,
      radius: radius,
      semanticLabel: label,
      builder: (context, visual) {
        final disabled = visual == RVisual.disabled;
        final fill = disabled
            ? c.fill2
            : negative
            ? (visual == RVisual.hover ? c.negativeHover : c.negative)
            : (visual == RVisual.hover ? c.strongHover : c.strong);
        final ink = disabled ? c.dim : negative ? c.negativeInk : c.strongInk;
        return AnimatedScale(
          scale: visual == RVisual.pressed ? RungicTokens.pressScaleWide : 1,
          duration: RungicTokens.quick,
          child: AnimatedContainer(
            duration: RungicTokens.quick,
            height: RungicTokens.controlL,
            constraints: BoxConstraints(minWidth: expand ? double.infinity : _minWidth),
            padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceXxl),
            decoration: BoxDecoration(color: fill, borderRadius: radius),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (busy) ...[
                  RBusyRing(track: RungicTokens.alpha(ink, 0.25), ring: ink),
                  const SizedBox(width: RungicTokens.spaceS),
                ] else if (icon case final icon?) ...[
                  RIcon(icon, color: ink, size: RungicTokens.iconL),
                  const SizedBox(width: RungicTokens.spaceS),
                ],
                Flexible(
                  child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: t.text(RungicTokens.body, color: ink, weight: RungicTokens.weightStrong)),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// A quiet text button (SecondaryButton.qml, 48 px): Not now, Cancel, Remove. States: normal,
/// pressed (fill), disabled (ink at 0.4).
class RSecondaryButton extends StatelessWidget {
  const RSecondaryButton({
    required this.label,
    required this.onPressed,
    this.negative = false,
    this.expand = false,
    this.forced,
    this.forcedFocus = false,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool negative;
  final bool expand;
  final RVisual? forced;
  final bool forcedFocus;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final labelInk = negative ? c.negative : c.text;
    final radius = BorderRadius.circular(RungicTokens.controlM / 2);
    return RPressable(
      onTap: onPressed,
      forced: forced,
      forcedFocus: forcedFocus,
      keepPressed: false,
      radius: radius,
      semanticLabel: label,
      builder: (context, visual) => AnimatedContainer(
        duration: RungicTokens.quick,
        height: RungicTokens.controlM,
        constraints: BoxConstraints(minWidth: expand ? double.infinity : 0),
        padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceXl),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: radius,
          color: switch (visual) {
            RVisual.pressed => c.fill,
            RVisual.hover => c.hover(c.background, c.fill),
            _ => rungicClear(c.fill),
          },
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: t.text(
            RungicTokens.body,
            color: visual == RVisual.disabled ? RungicTokens.alpha(labelInk, RungicTokens.disabledOpacity) : labelInk,
          ),
        ),
      ),
    );
  }
}

/// An outlined button (PillButton.qml, 44 px): line border on the page's ground, meta-size label.
/// States: normal, pressed (fill), checked (fill2: one of a few, as a segmented choice), disabled.
class RPillButton extends StatelessWidget {
  const RPillButton({
    required this.label,
    required this.onPressed,
    this.icon,
    this.negative = false,
    this.checked = false,
    this.compact = false,
    this.forced,
    this.forcedFocus = false,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;
  final String? icon;
  final bool negative;
  final bool checked;

  /// Link: controlCompact (32) instead of touch (44) high, for a pointer (a bar's small actions).
  final bool compact;
  final RVisual? forced;
  final bool forcedFocus;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final labelInk = negative ? c.negative : c.text;
    final height = compact ? RungicTokens.controlCompact : RungicTokens.touch;
    final radius = BorderRadius.circular(height / 2);
    return RPressable(
      onTap: onPressed,
      forced: forced,
      forcedFocus: forcedFocus,
      keepPressed: true,
      radius: radius,
      semanticLabel: label,
      selected: checked ? true : null,
      builder: (context, visual) {
        final ink = visual == RVisual.disabled ? RungicTokens.alpha(labelInk, RungicTokens.disabledOpacity) : labelInk;
        return AnimatedContainer(
          duration: RungicTokens.quick,
          constraints: BoxConstraints(minHeight: height),
          padding: EdgeInsets.symmetric(horizontal: compact ? RungicTokens.spaceM : RungicTokens.spaceL),
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(color: c.line, width: RungicTokens.hairline),
            color: switch (visual) {
              RVisual.pressed => c.fill,
              _ when checked => c.fill2,
              RVisual.hover => c.hover(c.background, c.fill),
              _ => c.background,
            },
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon case final icon?) ...[
                RIcon(icon, color: ink, size: RungicTokens.iconS),
                const SizedBox(width: RungicTokens.spaceXs + RungicTokens.spaceXxs),
              ],
              Flexible(
                child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: t.text(RungicTokens.meta, color: ink, weight: checked ? RungicTokens.weightMedium : null)),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// A round icon-only button (IconButton.qml): 44 px, or 36 and dim when [small]. States:
/// normal, pressed (fill), checked (fill), disabled (ink at 0.4). [label] is for screen readers
/// and the tooltip.
class RIconButton extends StatelessWidget {
  const RIconButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.small = false,
    this.checked = false,
    this.forced,
    this.forcedFocus = false,
    this.canRequestFocus = true,
    super.key,
  });

  final String icon;
  final String label;
  final VoidCallback? onPressed;
  final bool small;
  final bool checked;
  final RVisual? forced;
  final bool forcedFocus;
  final bool canRequestFocus;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    final size = small ? RungicTokens.controlS : RungicTokens.touch;
    final tint = small ? c.dim : c.text;
    return RPressable(
      onTap: onPressed,
      forced: forced,
      forcedFocus: forcedFocus,
      keepPressed: false,
      canRequestFocus: canRequestFocus,
      radius: BorderRadius.circular(size / 2),
      semanticLabel: label,
      selected: checked ? true : null,
      builder: (context, visual) => AnimatedContainer(
        duration: RungicTokens.quick,
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: switch (visual) {
            RVisual.pressed => c.fill,
            _ when checked => c.fill,
            RVisual.hover => c.hover(c.background, c.fill),
            _ => rungicClear(c.fill),
          },
        ),
        child: RIcon(
          icon,
          size: small ? RungicTokens.iconM : RungicTokens.icon,
          color: switch (visual) {
            RVisual.disabled => RungicTokens.alpha(tint, RungicTokens.disabledOpacity),
            RVisual.pressed => c.text,
            _ when checked => c.text,
            _ => tint,
          },
        ),
      ),
    );
  }
}

/// The strong round button at the end of a bar (CircleButton.qml, 44 px): send, call. States:
/// normal, pressed (0.94), disabled (fill2, dim).
class RCircleButton extends StatelessWidget {
  const RCircleButton({required this.icon, required this.label, required this.onPressed, this.forced, super.key});

  final String icon;
  final String label;
  final VoidCallback? onPressed;
  final RVisual? forced;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    return RPressable(
      onTap: onPressed,
      forced: forced,
      keepPressed: false,
      radius: BorderRadius.circular(RungicTokens.touch / 2),
      semanticLabel: label,
      builder: (context, visual) => AnimatedScale(
        scale: visual == RVisual.pressed ? RungicTokens.pressScale : 1,
        duration: RungicTokens.quick,
        child: Container(
          width: RungicTokens.touch,
          height: RungicTokens.touch,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: switch (visual) {
              RVisual.disabled => c.fill2,
              RVisual.hover => c.strongHover,
              _ => c.strong,
            },
          ),
          child: RIcon(icon, size: RungicTokens.iconM, color: visual == RVisual.disabled ? c.dim : c.strongInk),
        ),
      ),
    );
  }
}
