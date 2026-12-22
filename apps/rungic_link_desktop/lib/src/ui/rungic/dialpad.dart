/// Link: the twelve keys of a phone, for dialling and for keys during a call (`call.dtmf`). Each
/// key is CallPanel's round control (56 px on the fill) with the digit in heroSize and the letters
/// under it in footSize; the same states (hover, pressed 0.94, focus ring).
library;

import 'package:flutter/widgets.dart';

import '../rungic_theme.dart';
import 'pressable.dart';

class RDialPad extends StatelessWidget {
  const RDialPad({required this.onKey, this.enabled = true, super.key});

  final ValueChanged<String> onKey;
  final bool enabled;

  static const keys = ['1', '2', '3', '4', '5', '6', '7', '8', '9', '*', '0', '#'];
  static const letters = {
    '2': 'ABC', '3': 'DEF', '4': 'GHI', '5': 'JKL', '6': 'MNO', '7': 'PQRS', '8': 'TUV', '9': 'WXYZ', '0': '+',
  };

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (var row = 0; row < 4; row++) ...[
        if (row > 0) const SizedBox(height: RungicTokens.spaceM),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var col = 0; col < 3; col++) ...[
              if (col > 0) const SizedBox(width: RungicTokens.spaceXl),
              _Key(keys[row * 3 + col], letters[keys[row * 3 + col]], enabled ? () => onKey(keys[row * 3 + col]) : null),
            ],
          ],
        ),
      ],
    ],
  );
}

class _Key extends StatelessWidget {
  const _Key(this.digit, this.letters, this.onTap);

  final String digit;
  final String? letters;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    return RPressable(
      onTap: onTap,
      keepPressed: true,
      canRequestFocus: false,
      radius: BorderRadius.circular(RungicTokens.callControl / 2),
      semanticLabel: digit,
      builder: (context, visual) => AnimatedScale(
        scale: visual == RVisual.pressed ? RungicTokens.pressScale : 1,
        duration: RungicTokens.quick,
        child: AnimatedContainer(
          duration: RungicTokens.quick,
          width: RungicTokens.callControl,
          height: RungicTokens.callControl,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: switch (visual) {
              RVisual.pressed => c.fill2,
              RVisual.hover => c.hover(c.fill, c.fill2),
              _ => c.fill,
            },
          ),
          child: Opacity(
            opacity: visual == RVisual.disabled ? RungicTokens.disabledOpacity : 1,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(digit, style: t.text(RungicTokens.hero, weight: RungicTokens.weightRegular, tabular: true)),
                if (letters case final letters?)
                  Text(letters, style: t.text(RungicTokens.foot, color: c.dim)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
