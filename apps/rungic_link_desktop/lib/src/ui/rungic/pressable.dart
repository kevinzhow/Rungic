/// What every Rungic control shares (docs/87 “控件按状态实现”, docs/102): one visual state at a
/// time, a forced state for the gallery, the pressed fill kept [RungicTokens.tapShown] after a
/// quick tap, keyboard activation, and the focus ring (Theme.qml focusWidth/focusGap, `link`,
/// outside the shape). Hover is Link's: the phone has no pointer.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../rungic_theme.dart';

/// A control's state, the first that applies: disabled, pressed, hover, normal.
enum RVisual { normal, hover, pressed, disabled }

/// Builds a control in its [RVisual] and whether its keyboard focus shows.
typedef RVisualBuilder = Widget Function(BuildContext context, RVisual visual);

class RPressable extends StatefulWidget {
  const RPressable({
    required this.builder,
    this.onTap,
    this.enabled = true,
    this.forced,
    this.forcedFocus = false,
    this.radius = BorderRadius.zero,
    this.keepPressed = true,
    this.semanticLabel,
    this.checked,
    this.toggled,
    this.selected,
    this.mutuallyExclusive = false,
    this.focusNode,
    this.autofocus = false,
    this.canRequestFocus = true,
    super.key,
  });

  final RVisualBuilder builder;
  final VoidCallback? onTap;
  final bool enabled;

  /// The state shown whatever the pointer does (the gallery, docs/87 forcedState).
  final RVisual? forced;
  final bool forcedFocus;

  /// The shape the focus ring follows (outside it by focusGap).
  final BorderRadius radius;

  /// Keep the pressed fill [RungicTokens.tapShown] after a tap (rows and nav items, docs/102).
  final bool keepPressed;
  final String? semanticLabel;
  final bool? checked;
  final bool? toggled;
  final bool? selected;
  final bool mutuallyExclusive;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool canRequestFocus;

  @override
  State<RPressable> createState() => _RPressableState();
}

class _RPressableState extends State<RPressable> {
  bool _hover = false;
  bool _down = false;
  bool _focus = false;
  Timer? _shown;

  bool get _enabled => widget.enabled && widget.onTap != null;

  RVisual get _visual =>
      widget.forced ??
      (!_enabled
          ? RVisual.disabled
          : _down || (_shown?.isActive ?? false)
          ? RVisual.pressed
          : _hover
          ? RVisual.hover
          : RVisual.normal);

  @override
  void dispose() {
    _shown?.cancel();
    super.dispose();
  }

  void _tap() {
    if (!_enabled) return;
    if (widget.keepPressed) {
      _shown?.cancel();
      _shown = Timer(RungicTokens.tapShown, () {
        if (mounted) setState(() {});
      });
    }
    setState(() => _down = false);
    widget.onTap!();
  }

  void _setDown(bool down) {
    if (_enabled && _down != down) setState(() => _down = down);
  }

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final focused = widget.forcedFocus || (_focus && _enabled);
    return Semantics(
      container: true,
      button: true,
      enabled: _enabled,
      focusable: _enabled && widget.canRequestFocus,
      label: widget.semanticLabel,
      checked: widget.checked,
      toggled: widget.toggled,
      selected: widget.selected,
      inMutuallyExclusiveGroup: widget.mutuallyExclusive ? true : null,
      onTap: _enabled ? _tap : null,
      child: FocusableActionDetector(
        enabled: _enabled && widget.canRequestFocus,
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        mouseCursor: SystemMouseCursors.basic,
        onShowHoverHighlight: (on) => setState(() => _hover = on),
        onShowFocusHighlight: (on) => setState(() => _focus = on),
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: {ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => _tap())},
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => _setDown(true),
          onTapUp: (_) => _setDown(false),
          onTapCancel: () => _setDown(false),
          onTap: _enabled ? _tap : null,
          child: CustomPaint(
            foregroundPainter: focused ? FocusRingPainter(color: t.colors.link, radius: widget.radius) : null,
            child: widget.builder(context, _visual),
          ),
        ),
      ),
    );
  }
}

/// Theme.qml's focus ring: `link`, focusWidth wide, focusGap outside the control's shape.
class FocusRingPainter extends CustomPainter {
  const FocusRingPainter({required this.color, required this.radius});

  final Color color;
  final BorderRadius radius;

  @override
  void paint(Canvas canvas, Size size) {
    const out = RungicTokens.focusGap + RungicTokens.focusWidth / 2;
    final rect = (Offset.zero & size).inflate(out);
    Radius grow(Radius r) => Radius.elliptical(r.x + out, r.y + out);
    final rrect = RRect.fromRectAndCorners(
      rect,
      topLeft: grow(radius.topLeft),
      topRight: grow(radius.topRight),
      bottomLeft: grow(radius.bottomLeft),
      bottomRight: grow(radius.bottomRight),
    );
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = RungicTokens.focusWidth
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(FocusRingPainter old) => old.color != color || old.radius != radius;
}
