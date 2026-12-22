/// BusyRing, Progress, Note and Wave of desktop/design/qml, and two Link compositions of them: a
/// notice (a Note on the attention or fill ground, with an action) and an empty state.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart' show SelectableText;
import 'package:flutter/widgets.dart';

import '../rungic_theme.dart';
import 'icon.dart';

/// BusyRing.qml: a 20 px ring, a quarter of it turning (900 ms a turn).
class RBusyRing extends StatefulWidget {
  const RBusyRing({this.track, this.ring, this.size = RungicTokens.busyRing, super.key});

  final Color? track;
  final Color? ring;
  final double size;

  @override
  State<RBusyRing> createState() => _RBusyRingState();
}

class _RBusyRingState extends State<RBusyRing> with SingleTickerProviderStateMixin {
  late final _turn = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Nothing moves when the system asks for less (Theme.qml “Motion”).
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _turn.stop();
    } else if (!_turn.isAnimating) {
      _turn.repeat();
    }
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: widget.size,
        child: AnimatedBuilder(
          animation: _turn,
          builder: (context, _) => CustomPaint(
            painter: _RingPainter(widget.track ?? c.fill2, widget.ring ?? c.text, _turn.value),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter(this.track, this.ring, this.turn);

  final Color track;
  final Color ring;
  final double turn;

  @override
  void paint(Canvas canvas, Size size) {
    const w = RungicTokens.busyStroke;
    final rect = (Offset.zero & size).deflate(w / 2);
    canvas.drawOval(rect, Paint()..style = PaintingStyle.stroke..strokeWidth = w..color = track);
    canvas.drawArc(
      rect,
      -math.pi / 2 + turn * 2 * math.pi,
      math.pi / 2,
      false,
      Paint()..style = PaintingStyle.stroke..strokeWidth = w..strokeCap = StrokeCap.round..color = ring,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.turn != turn || old.track != track || old.ring != ring;
}

/// Progress.qml: a 4 px track (fill2) and a strong bar for [value] 0–1.
class RProgress extends StatelessWidget {
  const RProgress({required this.value, this.color, super.key});

  final double value;

  /// Link: a level meter's bar may take another colour (negative when it clips).
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    final radius = BorderRadius.circular(RungicTokens.radiusXs);
    return ClipRRect(
      borderRadius: radius,
      child: Container(
        height: RungicTokens.progressHeight,
        color: c.fill2,
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: value.clamp(0, 1).toDouble(),
          heightFactor: 1,                     // the Align above loosens the height to zero
          child: DecoratedBox(decoration: BoxDecoration(color: color ?? c.strong, borderRadius: radius)),
        ),
      ),
    );
  }
}

enum RTone { plain, positive, negative, attention }

/// Note.qml: a short note, plain, positive (with a tick) or negative (with a mark). Link adds the
/// attention tone (Theme.qml's attention colour with Note's alert mark).
class RNote extends StatelessWidget {
  const RNote(this.text, {this.tone = RTone.plain, this.maxLines, super.key});

  final String text;
  final RTone tone;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final color = switch (tone) {
      RTone.plain => c.dim,
      RTone.positive => c.positive,
      RTone.negative => c.negative,
      RTone.attention => c.attention,
    };
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (tone != RTone.plain) ...[
          Padding(
            padding: const EdgeInsets.only(top: RungicTokens.hairline),
            child: RIcon(tone == RTone.positive ? 'check' : 'alert', color: color, size: RungicTokens.iconS),
          ),
          const SizedBox(width: RungicTokens.spaceS),
        ],
        Expanded(
          child: Text(text, maxLines: maxLines, overflow: maxLines == null ? null : TextOverflow.ellipsis,
                      style: t.text(RungicTokens.label, color: color)),
        ),
      ],
    );
  }
}

/// Link: a notice at the top of a page (not online, a problem, Android locked): a Note in body
/// text on the fill (or attention fill, with its line, as CallBar's `answer`), radiusM, and an
/// optional action at the end.
class RNotice extends StatelessWidget {
  const RNotice(this.text, {this.tone = RTone.plain, this.action, super.key});

  final String text;
  final RTone tone;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final attention = tone == RTone.attention;
    final ink = switch (tone) {
      RTone.negative => c.negative,
      RTone.attention => c.attention,
      _ => c.text,
    };
    return Container(
      constraints: const BoxConstraints(minHeight: RungicTokens.controlL),
      padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceL, vertical: RungicTokens.spaceS),
      decoration: BoxDecoration(
        color: attention ? c.attentionFill : c.fill,
        borderRadius: BorderRadius.circular(RungicTokens.radiusM),
        border: attention ? Border.all(color: c.attentionLine, width: RungicTokens.hairline) : null,
      ),
      child: Row(
        children: [
          RIcon(tone == RTone.positive ? 'check' : 'alert', color: ink, size: RungicTokens.iconM),
          const SizedBox(width: RungicTokens.spaceM),
          Expanded(child: Text(text, style: t.text(RungicTokens.callout, color: ink))),
          if (action case final action?) ...[const SizedBox(width: RungicTokens.spaceM), action],
        ],
      ),
    );
  }
}

/// Link: nothing to show yet: an icon, a sentence, an optional action, centred.
class REmptyState extends StatelessWidget {
  const REmptyState({required this.message, this.icon, this.busy = false, this.action, this.detail, super.key});

  final String message;
  final String? detail;
  final String? icon;
  final bool busy;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(RungicTokens.space3xl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: RungicTokens.readingWidth / 2 + RungicTokens.space4xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (busy)
                const RBusyRing(size: RungicTokens.iconHero)
              else if (icon case final icon?)
                RIcon(icon, color: t.colors.dim, size: RungicTokens.iconHero),
              const SizedBox(height: RungicTokens.spaceL),
              Text(message, textAlign: TextAlign.center, style: t.text(RungicTokens.body)),
              if (detail case final detail?) ...[
                const SizedBox(height: RungicTokens.spaceXs),
                Text(detail, textAlign: TextAlign.center, style: t.text(RungicTokens.label, color: t.colors.dim)),
              ],
              if (action case final action?) ...[const SizedBox(height: RungicTokens.spaceXl), action],
            ],
          ),
        ),
      ),
    );
  }
}

/// Wave.qml: bars of a travelling sine scaled by [level]; flat at 15 % (and 0.3 opacity) when not
/// [active]. Still when the system asks for less motion.
class RWave extends StatefulWidget {
  const RWave({
    required this.color,
    this.active = true,
    this.level = 0.5,
    this.bars = 30,
    this.barHeight = 28,
    this.spacing = 3,
    super.key,
  });

  final Color color;
  final bool active;
  final double level;
  final int bars;
  final double barHeight;
  final double spacing;

  /// Wave.qml's bar width.
  static const barWidth = 3.0;

  @override
  State<RWave> createState() => _RWaveState();
}

class _RWaveState extends State<RWave> with SingleTickerProviderStateMixin {
  late final _phase = AnimationController(vsync: this, duration: const Duration(seconds: 1));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _run();
  }

  @override
  void didUpdateWidget(RWave old) {
    super.didUpdateWidget(old);
    _run();
  }

  void _run() {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (widget.active && !still) {
      if (!_phase.isAnimating) _phase.repeat();
    } else {
      _phase.stop();
    }
  }

  @override
  void dispose() {
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      width: widget.bars * RWave.barWidth + (widget.bars - 1) * widget.spacing,
      height: widget.barHeight,
      child: AnimatedBuilder(
        animation: _phase,
        builder: (context, _) => CustomPaint(painter: _WavePainter(widget, _phase.value * 2 * math.pi)),
      ),
    ),
  );
}

class _WavePainter extends CustomPainter {
  const _WavePainter(this.wave, this.phase);

  final RWave wave;
  final double phase;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = wave.active ? wave.color : wave.color.withValues(alpha: wave.color.a * 0.3);
    for (var i = 0; i < wave.bars; i++) {
      final swing = 0.5 + 0.5 * math.sin(phase - i * 0.86);
      final h = wave.barHeight * (wave.active ? math.max(0.2, (0.25 + 0.75 * wave.level) * swing) : 0.15);
      final x = i * (RWave.barWidth + wave.spacing);
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, (size.height - h) / 2, RWave.barWidth, h), const Radius.circular(RWave.barWidth / 2)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) => old.phase != phase || old.wave != wave;
}

/// A message in a conversation. Mine: UserBubble.qml (fill, radius 20, 16 × 9 padding, body
/// text). The other side's: Link's, the same bubble outlined with `line` on the page (Rungic's
/// chat has no bubble for the other side).
class RBubble extends StatelessWidget {
  const RBubble({required this.text, required this.mine, this.time, this.maxWidth = RungicTokens.bubbleWidth, super.key});

  final String text;
  final bool mine;
  final String? time;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Column(
          crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceL, vertical: RungicTokens.bubblePadding),
              decoration: BoxDecoration(
                color: mine ? c.fill : c.background,
                borderRadius: BorderRadius.circular(RungicTokens.radiusXl),
                border: mine ? null : Border.all(color: c.line, width: RungicTokens.hairline),
              ),
              child: SelectableText(text, style: t.text(RungicTokens.body)),
            ),
            if (time case final time?)
              Padding(
                padding: const EdgeInsets.fromLTRB(RungicTokens.spaceS, RungicTokens.spaceXxs, RungicTokens.spaceS, 0),
                child: Text(time, style: t.text(RungicTokens.foot, color: c.dim)),
              ),
          ],
        ),
      ),
    );
  }
}
