/// The call with the phone's caller, in CallPanel.qml's and CallBar.qml's look (they show the call
/// with the Agent; Link's call is a phone call): who, the time, a wave or a ring, the state in
/// words, then round controls with their names under them. No mute: the gateway's `call.mute`
/// answers `unavailable` (docs/123).
library;

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../rungic_theme.dart';
import 'feedback.dart';
import 'icon.dart';
import 'pressable.dart';

/// What the call shows (CallBar's states, for a phone call): connecting (a ring: dialling, the
/// sound being fetched), ringing (attention: waiting for the user), active (the wave), holding.
enum RCallMode { connecting, ringing, active, holding }

/// A round control of the call with its name under it (CallPanel.qml's CallControl: 56 px).
class RCallControl {
  const RCallControl({required this.icon, required this.label, required this.onTap, this.danger = false, this.on = false});

  final String icon;
  final String label;
  final VoidCallback? onTap;

  /// Hang up: the negative fill.
  final bool danger;

  /// Switched on (the keypad open): the strong fill.
  final bool on;
}

class RCallPanel extends StatelessWidget {
  const RCallPanel({
    required this.mode,
    required this.title,
    required this.label,
    required this.controls,
    this.detail,
    super.key,
  });

  final RCallMode mode;

  /// Who: the number.
  final String title;

  /// The time and how the call came (“04:12 · 来电”), tabular figures.
  final String? detail;

  /// The state in words.
  final String label;
  final List<RCallControl> controls;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis,
             style: t.text(RungicTokens.title)),
        if (detail case final detail? when detail.isNotEmpty) ...[
          const SizedBox(height: RungicTokens.spaceXs),
          Text(detail, textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis,
               style: t.text(RungicTokens.meta, color: c.dim, tabular: true)),
        ],
        const SizedBox(height: RungicTokens.spaceXs),
        SizedBox(
          height: RungicTokens.callWaveHeight,
          child: Center(
            child: switch (mode) {
              RCallMode.connecting => const RBusyRing(size: RungicTokens.iconHero),
              RCallMode.ringing => RWave(color: c.attention, bars: 24, barHeight: 56, level: 0.5),
              RCallMode.active => RWave(color: c.positive, bars: 24, barHeight: 56, level: 0.5),
              RCallMode.holding => RWave(color: c.dim, bars: 24, barHeight: 56, active: false),
            },
          ),
        ),
        const SizedBox(height: RungicTokens.spaceXs),
        Semantics(
          liveRegion: true,
          child: Text(label, textAlign: TextAlign.center,
                      style: t.text(RungicTokens.hero, color: mode == RCallMode.ringing ? c.attention : c.text)),
        ),
        const SizedBox(height: RungicTokens.spaceL),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < controls.length; i++) ...[
              if (i > 0) const SizedBox(width: RungicTokens.space3xl),
              _CallControlButton(controls[i]),
            ],
          ],
        ),
      ],
    );
  }
}

class _CallControlButton extends StatelessWidget {
  const _CallControlButton(this.control);

  final RCallControl control;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    return RPressable(
      onTap: control.onTap,
      keepPressed: false,
      radius: BorderRadius.circular(RungicTokens.callControl / 2),
      semanticLabel: control.label,
      toggled: control.danger ? null : (control.on ? true : null),
      builder: (context, visual) {
        final hover = visual == RVisual.hover;
        final fill = control.danger
            ? (hover ? c.negativeHover : c.negative)
            : control.on
            ? (hover ? c.strongHover : c.strong)
            : (hover ? c.hover(c.fill, c.fill2) : c.fill);
        final ink = control.danger ? c.negativeInk : control.on ? c.strongInk : c.text;
        return Opacity(
          opacity: visual == RVisual.disabled ? RungicTokens.disabledOpacity : 1,
          child: SizedBox(
            width: RungicTokens.callControlWidth,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedScale(
                  scale: visual == RVisual.pressed ? RungicTokens.pressScale : 1,
                  duration: RungicTokens.quick,
                  child: Container(
                    width: RungicTokens.callControl,
                    height: RungicTokens.callControl,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: fill),
                    child: RIcon(control.icon, color: ink),
                  ),
                ),
                const SizedBox(height: RungicTokens.spaceXs),
                Text(control.label, maxLines: 1, overflow: TextOverflow.ellipsis,
                     style: t.text(RungicTokens.label, color: c.dim)),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The call while it goes on, one line (CallBar.qml, 52 px): a marker, the words (a tap opens the
/// call), hang up at the end. Ringing takes the attention fill and line, and the dot breathes.
class RCallBar extends StatelessWidget {
  const RCallBar({
    required this.mode,
    required this.label,
    required this.onOpen,
    required this.onHangUp,
    this.detail,
    this.onAnswer,
    this.hangUpLabel = '挂断',
    this.answerLabel = '接听',
    super.key,
  });

  final RCallMode mode;
  final String label;
  final String? detail;
  final VoidCallback? onOpen;
  final VoidCallback? onHangUp;

  /// Ringing: answer here (Link; the Agent's call has no ringing).
  final VoidCallback? onAnswer;
  final String hangUpLabel;
  final String answerLabel;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final ringing = mode == RCallMode.ringing;
    final ink = switch (mode) {
      RCallMode.connecting => c.dim,
      RCallMode.ringing => c.attention,
      _ => c.text,
    };
    return AnimatedContainer(
      duration: RungicTokens.brisk,
      height: RungicTokens.controlL,
      padding: const EdgeInsets.only(left: RungicTokens.spaceM, right: RungicTokens.inset),
      decoration: BoxDecoration(
        color: ringing ? c.attentionFill : c.fill,
        borderRadius: BorderRadius.circular(RungicTokens.radiusM),
        border: Border.all(color: ringing ? c.attentionLine : rungicClear(c.attentionLine), width: RungicTokens.hairline),
      ),
      child: Row(
        children: [
          Expanded(
            child: RPressable(
              onTap: onOpen,
              keepPressed: false,
              radius: BorderRadius.circular(RungicTokens.radiusS),
              semanticLabel: [label, ?detail].join('，'),
              builder: (context, visual) => Row(
                children: [
                  SizedBox(
                    width: RungicTokens.iconXl,
                    height: RungicTokens.iconL,
                    child: Center(
                      child: switch (mode) {
                        RCallMode.connecting => RBusyRing(size: RungicTokens.iconM, ring: c.text),
                        RCallMode.active => RWave(color: c.positive, bars: 5, barHeight: RungicTokens.iconM, spacing: RungicTokens.spaceXxs),
                        RCallMode.ringing => _BreathingDot(color: c.attention),
                        RCallMode.holding => _Dot(color: c.dim),
                      },
                    ),
                  ),
                  const SizedBox(width: RungicTokens.spaceS),
                  Expanded(
                    child: ExcludeSemantics(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                               style: t.text(RungicTokens.meta, color: ink, weight: RungicTokens.weightStrong)),
                          if (detail case final detail? when detail.isNotEmpty)
                            Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis,
                                 style: t.text(RungicTokens.label, color: c.dim, tabular: true)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (onAnswer case final answer?) ...[
            _RoundAction(icon: 'phone', label: answerLabel, fill: c.strong, hover: c.strongHover, ink: c.strongInk, onTap: answer),
            const SizedBox(width: RungicTokens.spaceS),
          ],
          _RoundAction(icon: 'hang-up', label: hangUpLabel, fill: c.negative, hover: c.negativeHover, ink: c.negativeInk,
                       onTap: onHangUp),
        ],
      ),
    );
  }
}

/// CallBar's round hang-up (controlS, 36 px): the one red control, at the end.
class _RoundAction extends StatelessWidget {
  const _RoundAction({required this.icon, required this.label, required this.fill, required this.hover,
                      required this.ink, required this.onTap});

  final String icon;
  final String label;
  final Color fill;
  final Color hover;
  final Color ink;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => RPressable(
    onTap: onTap,
    keepPressed: false,
    radius: BorderRadius.circular(RungicTokens.controlS / 2),
    semanticLabel: label,
    builder: (context, visual) => AnimatedScale(
      scale: visual == RVisual.pressed ? RungicTokens.pressScale : 1,
      duration: RungicTokens.quick,
      child: Opacity(
        opacity: visual == RVisual.disabled ? RungicTokens.disabledOpacity : 1,
        child: Container(
          width: RungicTokens.controlS,
          height: RungicTokens.controlS,
          alignment: Alignment.center,
          decoration: BoxDecoration(shape: BoxShape.circle, color: visual == RVisual.hover ? hover : fill),
          child: RIcon(icon, color: ink),
        ),
      ),
    ),
  );
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: RungicTokens.callDot,
    height: RungicTokens.callDot,
    decoration: BoxDecoration(shape: BoxShape.circle, color: color),
  );
}

/// CallBar's waiting dot: breathes to be noticed (2.6 s, down to 0.25).
class _BreathingDot extends StatefulWidget {
  const _BreathingDot({required this.color});

  final Color color;

  @override
  State<_BreathingDot> createState() => _BreathingDotState();
}

class _BreathingDotState extends State<_BreathingDot> with SingleTickerProviderStateMixin {
  late final _breath = AnimationController(vsync: this, duration: const Duration(milliseconds: 2600));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _breath.stop();
    } else if (!_breath.isAnimating) {
      _breath.repeat();
    }
  }

  @override
  void dispose() {
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _breath,
    builder: (context, _) => Opacity(
      opacity: 1 - 0.75 * (0.5 - 0.5 * math.cos(_breath.value * 2 * math.pi)),
      child: _Dot(color: widget.color),
    ),
  );
}
