/// ListGroup, ListRow, ChoiceRow, ToggleRow, Toggle, RadioMark and SectionLabel of
/// desktop/design/qml, with the same sizes and states (normal, pressed, disabled; the switch's and
/// the mark's off and on), plus Link's hover and focus ring.
library;

import 'package:flutter/widgets.dart';

import '../rungic_theme.dart';
import 'icon.dart';
import 'pressable.dart';

/// Rows on one rounded fill with hairlines between them (ListGroup.qml). The first and last
/// rows' pressed fill follows the group's corners.
class RListGroup extends StatelessWidget {
  const RListGroup({required this.children, super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(RungicTokens.radiusGroup),
      child: ColoredBox(
        color: t.colors.fill,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < children.length; i++)
              _RowPlace(first: i == 0, last: i == children.length - 1, child: children[i]),
          ],
        ),
      ),
    );
  }
}

class _RowPlace extends InheritedWidget {
  const _RowPlace({required this.first, required this.last, required super.child});

  final bool first;
  final bool last;

  @override
  bool updateShouldNotify(_RowPlace old) => old.first != first || old.last != last;
}

enum RDot { none, positive, negative }

enum RAccessory { none, chevron, external }

/// A settings row (ListRow.qml): title and subtitle, a value with a status dot, then a chevron,
/// an outward arrow or a control of its own ([trailing]). Pressed only when it can be tapped
/// ([onTap]); the pressed fill stays [RungicTokens.tapShown] after a quick tap.
class RListRow extends StatelessWidget {
  const RListRow({
    required this.title,
    this.subtitle,
    this.value,
    this.valueMono = false,
    this.dot = RDot.none,
    this.accessory = RAccessory.none,
    this.leading,
    this.trailing,
    this.onTap,
    this.enabled = true,
    this.forced,
    this.forcedFocus = false,
    this.checked,
    this.toggled,
    this.mutuallyExclusive = false,
    this.titleMaxLines = 1,
    this.subtitleMaxLines,
    this.selected = false,
    super.key,
  });

  final String title;
  final String? subtitle;
  final String? value;
  final bool valueMono;
  final RDot dot;
  final RAccessory accessory;
  final Widget? leading;

  /// Built in the row's state (a ToggleRow's switch follows the row's press).
  final Widget Function(RVisual visual)? trailing;
  final VoidCallback? onTap;
  final bool enabled;
  final RVisual? forced;
  final bool forcedFocus;
  final bool? checked;
  final bool? toggled;
  final bool mutuallyExclusive;
  final int titleMaxLines;
  final int? subtitleMaxLines;

  /// Link: the row stands for what the page beside it shows (a conversation): the pressed fill
  /// stays, as NavItem's `current` does.
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final place = context.dependOnInheritedWidgetOfExactType<_RowPlace>();
    final first = place?.first ?? true;
    final last = place?.last ?? true;
    final interactive = onTap != null;
    const r = Radius.circular(RungicTokens.radiusGroup);
    final radius = BorderRadius.vertical(top: first ? r : Radius.zero, bottom: last ? r : Radius.zero);
    return RPressable(
      onTap: onTap,
      enabled: enabled,
      forced: forced ?? (!enabled ? RVisual.disabled : null),
      forcedFocus: forcedFocus,
      radius: radius,
      checked: checked,
      toggled: toggled,
      selected: selected ? true : null,
      mutuallyExclusive: mutuallyExclusive,
      semanticLabel: [title, ?subtitle, ?value].join('，'),
      builder: (context, visual) {
        // A row with nothing to tap (a value, a file) reads as plain text, not disabled; only
        // `enabled: false` (or the gallery's forced state) dims it, as ListRow.qml's `enabled`.
        final disabled = !enabled || forced == RVisual.disabled;
        final ink = disabled ? c.dim : c.text;
        final inkDim = disabled ? RungicTokens.alpha(c.dim, 0.6) : c.dim;
        final fill = switch (visual) {
          RVisual.pressed when interactive => c.fill2,
          _ when selected => c.fill2,
          RVisual.hover when interactive => c.hover(c.fill, c.fill2),
          _ => rungicClear(c.fill2),
        };
        return AnimatedContainer(
          duration: RungicTokens.quick,
          constraints: const BoxConstraints(minHeight: RungicTokens.row),
          decoration: BoxDecoration(color: fill, borderRadius: radius),
          foregroundDecoration: first
              ? null
              : UnderlineTabIndicatorLine(color: c.line),
          padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceL, vertical: RungicTokens.spaceS),
          child: ExcludeSemantics(
            child: LayoutBuilder(builder: (context, box) => Row(
              children: [
                if (leading case final leading?) ...[leading, const SizedBox(width: RungicTokens.spaceM)],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(title, maxLines: titleMaxLines, overflow: TextOverflow.ellipsis,
                           style: t.text(RungicTokens.body, color: ink)),
                      if (subtitle case final subtitle? when subtitle.isNotEmpty) ...[
                        const SizedBox(height: RungicTokens.rowSubtitleGap),
                        Text(subtitle, maxLines: subtitleMaxLines,
                             overflow: subtitleMaxLines == null ? null : TextOverflow.ellipsis,
                             style: t.text(RungicTokens.label, color: inkDim)),
                      ],
                    ],
                  ),
                ),
                if (dot != RDot.none) ...[
                  const SizedBox(width: RungicTokens.spaceM),
                  Opacity(
                    opacity: disabled ? RungicTokens.disabledOpacity : 1,
                    child: Container(
                      width: RungicTokens.dot,
                      height: RungicTokens.dot,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: dot == RDot.negative ? c.negative : c.positive),
                    ),
                  ),
                ],
                if (value case final value? when value.isNotEmpty) ...[
                  const SizedBox(width: RungicTokens.spaceM),
                  // Link: a long value (a device name) takes at most half the row, elided.
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: box.maxWidth / 2),
                    child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: t.text(RungicTokens.callout, color: inkDim, mono: valueMono)),
                  ),
                ],
                if (trailing case final trailing?) ...[
                  const SizedBox(width: RungicTokens.spaceM),
                  trailing(visual),
                ],
                if (accessory != RAccessory.none) ...[
                  const SizedBox(width: RungicTokens.spaceM),
                  RIcon(
                    accessory == RAccessory.external ? 'external' : 'chevron',
                    color: inkDim,
                    size: accessory == RAccessory.external ? RungicTokens.iconS : RungicTokens.iconM,
                  ),
                ],
              ],
            )),
          ),
        );
      },
    );
  }
}

/// ListGroup's hairline above every row but the first, inset by the row's padding.
class UnderlineTabIndicatorLine extends Decoration {
  const UnderlineTabIndicatorLine({required this.color});

  final Color color;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) => _LinePainter(color);
}

class _LinePainter extends BoxPainter {
  _LinePainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size == null) return;
    canvas.drawRect(
      Rect.fromLTWH(offset.dx + RungicTokens.spaceL, offset.dy, size.width - RungicTokens.spaceL, RungicTokens.hairline),
      Paint()..color = color,
    );
  }
}

/// One choice among several (ChoiceRow.qml): a row with a radio mark. A tap asks for the choice;
/// whoever holds it sets [checked].
class RChoiceRow extends StatelessWidget {
  const RChoiceRow({
    required this.title,
    required this.checked,
    required this.onTap,
    this.subtitle,
    this.value,
    this.enabled = true,
    this.forced,
    super.key,
  });

  final String title;
  final String? subtitle;
  final String? value;
  final bool checked;
  final VoidCallback? onTap;
  final bool enabled;
  final RVisual? forced;

  @override
  Widget build(BuildContext context) => RListRow(
    title: title,
    subtitle: subtitle,
    value: value,
    onTap: onTap,
    enabled: enabled,
    forced: forced,
    checked: checked,
    mutuallyExclusive: true,
    leading: RRadioMark(on: checked, enabled: enabled),
  );
}

/// A setting that is on or off (ToggleRow.qml): the whole row switches it and darkens while
/// pressed; the switch's knob widens with it.
class RToggleRow extends StatelessWidget {
  const RToggleRow({
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.enabled = true,
    this.forced,
    super.key,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool enabled;
  final RVisual? forced;

  @override
  Widget build(BuildContext context) => RListRow(
    title: title,
    subtitle: subtitle,
    onTap: onChanged == null ? null : () => onChanged!(!value),
    enabled: enabled && onChanged != null,
    forced: forced,
    toggled: value,
    subtitleMaxLines: null,
    trailing: (visual) => RToggle(
      value: value,
      enabled: enabled && onChanged != null,
      pressed: visual == RVisual.pressed,
    ),
  );
}

/// An on/off switch (Toggle.qml, 48 × 28): strong when on; the knob widens while pressed. Drawn
/// only: the row it sits in owns the tap ([RToggleRow]).
class RToggle extends StatelessWidget {
  const RToggle({required this.value, this.enabled = true, this.pressed = false, super.key});

  final bool value;
  final bool enabled;
  final bool pressed;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    const inset = RungicTokens.toggleKnobInset;
    final knobW = pressed && enabled ? RungicTokens.toggleKnobPressed : RungicTokens.toggleKnob;
    final knobX = value ? RungicTokens.toggleWidth - inset - knobW : inset;
    final track = !enabled
        ? (value ? RungicTokens.alpha(c.strong, 0.35) : RungicTokens.alpha(c.fill2, 0.5))
        : (value ? c.strong : c.fill2);
    final knob = enabled ? c.background : RungicTokens.alpha(c.background, 0.7);
    final edge = value ? rungicClear(c.faint) : (enabled ? c.faint : RungicTokens.alpha(c.faint, RungicTokens.disabledOpacity));
    return ExcludeSemantics(
      child: AnimatedContainer(
        duration: RungicTokens.brisk,
        width: RungicTokens.toggleWidth,
        height: RungicTokens.toggleHeight,
        decoration: BoxDecoration(color: track, borderRadius: BorderRadius.circular(RungicTokens.toggleHeight / 2)),
        child: Stack(
          children: [
            AnimatedPositioned(
              duration: RungicTokens.brisk,
              curve: RungicTokens.easing,
              left: knobX,
              top: inset,
              width: knobW,
              height: RungicTokens.toggleKnob,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: knob,
                  borderRadius: BorderRadius.circular(RungicTokens.toggleKnob / 2),
                  border: Border.all(color: edge, width: RungicTokens.hairline),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The mark of a single choice (RadioMark.qml, 22 px): a dim ring off, a strong thick ring on.
class RRadioMark extends StatelessWidget {
  const RRadioMark({required this.on, this.enabled = true, super.key});

  final bool on;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    final base = on ? c.strong : c.dim;
    return AnimatedContainer(
      duration: RungicTokens.quick,
      width: RungicTokens.radioSize,
      height: RungicTokens.radioSize,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: enabled ? base : RungicTokens.alpha(base, RungicTokens.disabledOpacity),
          width: on ? RungicTokens.radioRingOn : RungicTokens.radioRingOff,
        ),
      ),
    );
  }
}

/// The small label above a list group (SectionLabel.qml): label size, dim, 20 above, 8 below.
class RSectionLabel extends StatelessWidget {
  const RSectionLabel(this.text, {this.inset = RungicTokens.gutter, this.trailing, super.key});

  final String text;

  /// Left and right; the page's gutter by default.
  final double inset;

  /// Link: a quiet action at the end of the label (刷新).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, RungicTokens.spaceXl, inset, RungicTokens.spaceS),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.text(RungicTokens.label, color: t.colors.dim)),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}
