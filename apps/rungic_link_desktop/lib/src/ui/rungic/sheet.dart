/// ChoiceSheet.qml (docs/102): a choice from a short list in a sheet up from the bottom: a handle,
/// the title, one ChoiceRow per choice. The tapped choice is marked at once and the sheet closes
/// normal + quick later, so the change is seen; the scrim and Esc close it without choosing.
///
/// Link: the sheet is as wide as the reading width (680) at most, centred at the bottom of the
/// window; on the phone it spans the screen. Link's one addition: an [RSheetAction] row in a group
/// of its own under the choices (the phone menu's 添加手机), which closes the sheet and acts.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../rungic_theme.dart';
import 'icon.dart';
import 'list.dart';

/// One choice: [value], its [title] and an optional [subtitle].
class RChoice<T> {
  const RChoice(this.value, this.title, {this.subtitle});

  final T value;
  final String title;
  final String? subtitle;
}

/// A row under the choices that does something rather than choose: [title] with [icon] and a
/// chevron; the sheet closes and [onTap] runs.
class RSheetAction {
  const RSheetAction(this.title, {required this.icon, required this.onTap});

  final String title;
  final String icon;
  final VoidCallback onTap;
}

/// Opens the sheet over the window; [onChosen] gets the choice tapped (not called when the sheet
/// is closed without one).
Future<void> showRChoiceSheet<T>(
  BuildContext context, {
  required String title,
  required List<RChoice<T>> choices,
  required T current,
  required ValueChanged<T> onChosen,
  RSheetAction? action,
}) {
  final c = RungicTheme.of(context).colors;
  return Navigator.of(context).push(PageRouteBuilder<void>(
    opaque: false,
    barrierDismissible: true,
    barrierLabel: '关闭',
    barrierColor: c.scrim,
    transitionDuration: RungicTokens.slide,          // ChoiceSheet: enter slide, exit normal
    reverseTransitionDuration: RungicTokens.normal,
    transitionsBuilder: (context, animation, _, child) => SlideTransition(
      position: Tween(begin: const Offset(0, 1), end: Offset.zero)
          .animate(CurvedAnimation(parent: animation, curve: RungicTokens.easing)),
      child: child,
    ),
    pageBuilder: (context, _, _) => RChoiceSheet<T>(title: title, choices: choices, current: current, onChosen: onChosen, action: action),
  ));
}

class RChoiceSheet<T> extends StatefulWidget {
  const RChoiceSheet({required this.title, required this.choices, required this.current, required this.onChosen, this.action,
                      super.key});

  final String title;
  final List<RChoice<T>> choices;
  final T current;
  final ValueChanged<T> onChosen;
  final RSheetAction? action;

  @override
  State<RChoiceSheet<T>> createState() => _RChoiceSheetState<T>();
}

class _RChoiceSheetState<T> extends State<RChoiceSheet<T>> {
  bool _picked = false;
  late T _shown = widget.current;
  Timer? _closing;

  @override
  void dispose() {
    _closing?.cancel();
    super.dispose();
  }

  void _pick(T value) {
    if (_picked) return;
    setState(() {
      _picked = true;
      _shown = value;
    });
    widget.onChosen(value);
    _closing = Timer(RungicTokens.normal + RungicTokens.quick, () {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    const top = Radius.circular(RungicTokens.radiusSheet);
    return Align(
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: RungicTokens.readingWidth,
          maxHeight: MediaQuery.sizeOf(context).height * RungicTokens.sheetMaxHeight,
        ),
        child: Semantics(
          scopesRoute: true,
          namesRoute: true,
          label: widget.title,
          explicitChildNodes: true,
          child: DecoratedBox(
            decoration: BoxDecoration(color: c.background, borderRadius: const BorderRadius.vertical(top: top)),
            // Edge to edge: the sheet's ground goes under the navigation bar, its choices stay
            // above it and clear of a cut-out (docs/123 “边到边”).
            child: SafeArea(
              top: false,
              child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: RungicTokens.sheetHandleTop),
                  Center(
                    child: Container(
                      width: RungicTokens.sheetHandleWidth,
                      height: RungicTokens.sheetHandleHeight,
                      decoration: BoxDecoration(color: c.fill2, borderRadius: BorderRadius.circular(RungicTokens.radiusXs)),
                    ),
                  ),
                  if (widget.title.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(RungicTokens.gutter, RungicTokens.spaceM, RungicTokens.gutter, RungicTokens.spaceS),
                      child: Semantics(
                        header: true,
                        child: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.text(RungicTokens.title)),
                      ),
                    ),
                  Padding(
                    padding: EdgeInsets.fromLTRB(RungicTokens.groupMargin, 0, RungicTokens.groupMargin,
                                                 widget.action == null ? RungicTokens.spaceXxl : 0),
                    child: RListGroup(children: [
                      for (final choice in widget.choices)
                        RChoiceRow(
                          title: choice.title,
                          subtitle: choice.subtitle,
                          checked: choice.value == _shown,
                          onTap: () => _pick(choice.value),
                        ),
                    ]),
                  ),
                  if (widget.action case final action?)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(RungicTokens.groupMargin, RungicTokens.spaceM, RungicTokens.groupMargin,
                                                         RungicTokens.spaceXxl),
                      child: RListGroup(children: [
                        RListRow(
                          title: action.title,
                          leading: RIcon(action.icon, size: RungicTokens.iconL),
                          accessory: RAccessory.chevron,
                          onTap: () {
                            if (_picked) return;
                            _picked = true;
                            Navigator.of(context).maybePop();
                            action.onTap();
                          },
                        ),
                      ]),
                    ),
                ],
              ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
