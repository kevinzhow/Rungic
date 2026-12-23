/// NavItem.qml (a row of the side panel) and Link's page frame: the top bar's title and a page's
/// content column.
library;

import 'package:flutter/widgets.dart';

import '../rungic_theme.dart';
import 'icon.dart';
import 'pressable.dart';

/// A row of the side panel (NavItem.qml, 44 px): icon 20, body text. States: normal, pressed
/// (fill2), current (fill2, medium weight), disabled (dim). The pressed fill stays after a tap.
class RNavItem extends StatelessWidget {
  const RNavItem({
    required this.label,
    required this.onTap,
    this.icon,
    this.current = false,
    this.count,
    this.enabled = true,
    this.forced,
    this.forcedFocus = false,
    super.key,
  });

  final String label;
  final String? icon;
  final bool current;
  final VoidCallback? onTap;
  final bool enabled;

  /// Link: how many are waiting (unread SMS), dim at the end.
  final int? count;
  final RVisual? forced;
  final bool forcedFocus;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final radius = BorderRadius.circular(RungicTokens.radiusItem);
    return RPressable(
      onTap: onTap,
      enabled: enabled,
      forced: forced ?? (!enabled ? RVisual.disabled : null),
      forcedFocus: forcedFocus,
      radius: radius,
      selected: current,
      semanticLabel: count == null || count == 0 ? label : '$label，$count 条未读',
      builder: (context, visual) {
        final disabled = visual == RVisual.disabled;
        final ink = disabled ? c.dim : c.text;
        final fill = switch (visual) {
          RVisual.pressed => c.fill2,
          _ when current => c.fill2,
          RVisual.hover => c.hover(c.side, c.fill2),
          _ => rungicClear(c.fill2),
        };
        return AnimatedContainer(
          duration: RungicTokens.quick,
          height: RungicTokens.touch,
          padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceM),
          decoration: BoxDecoration(color: fill, borderRadius: radius),
          child: ExcludeSemantics(
            child: Row(
              children: [
                if (icon case final icon?) ...[
                  RIcon(icon, color: ink, size: RungicTokens.iconL),
                  const SizedBox(width: RungicTokens.spaceM),
                ],
                Expanded(
                  child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: t.text(RungicTokens.body, color: ink,
                                            weight: current && !disabled ? RungicTokens.weightMedium : RungicTokens.weightRegular)),
                ),
                if (count case final count? when count > 0)
                  Text('$count', style: t.text(RungicTokens.meta, color: c.dim, tabular: true)),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Link: a section in the medium window's rail or the compact window's bar at the bottom: the icon
/// over its name (footSize), the icon on a fill2 pill while current. Built from NavItem.qml's
/// states (pressed and current fill2, disabled dim); [count] is a dot with the number beside the
/// icon (unread SMS).
class RSectionTab extends StatelessWidget {
  const RSectionTab({
    required this.label,
    required this.icon,
    required this.onTap,
    this.current = false,
    this.count,
    this.enabled = true,
    super.key,
  });

  final String label;
  final String icon;
  final bool current;
  final VoidCallback? onTap;
  final bool enabled;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final pill = BorderRadius.circular(RungicTokens.radiusPill);
    return RPressable(
      onTap: onTap,
      enabled: enabled,
      forced: !enabled ? RVisual.disabled : null,
      radius: BorderRadius.circular(RungicTokens.radiusItem),
      selected: current,
      semanticLabel: count == null || count == 0 ? label : '$label，$count 条未读',
      builder: (context, visual) {
        final disabled = visual == RVisual.disabled;
        final ink = disabled ? c.dim : current ? c.text : c.dim;
        final fill = switch (visual) {
          RVisual.pressed => c.fill2,
          _ when current => c.fill2,
          RVisual.hover => c.hover(c.side, c.fill2),
          _ => rungicClear(c.fill2),
        };
        return ExcludeSemantics(
          child: SizedBox(
            height: RungicTokens.tabBar,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    AnimatedContainer(
                      duration: RungicTokens.quick,
                      width: RungicTokens.controlL + RungicTokens.spaceS,
                      height: RungicTokens.controlCompact,
                      decoration: BoxDecoration(color: fill, borderRadius: pill),
                      alignment: Alignment.center,
                      child: RIcon(icon, color: ink, size: RungicTokens.iconL),
                    ),
                    if (count case final count? when count > 0)
                      Positioned(
                        right: RungicTokens.spaceXs,
                        top: 0,
                        child: Container(
                          constraints: const BoxConstraints(minWidth: RungicTokens.iconS),
                          height: RungicTokens.iconS,
                          padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs),
                          decoration: BoxDecoration(color: c.strong, borderRadius: pill),
                          alignment: Alignment.center,
                          child: Text(count > 99 ? '99+' : '$count',
                                      style: t.text(RungicTokens.foot, color: c.strongInk, tabular: true)),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: RungicTokens.spaceXxs),
                Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                     style: t.text(RungicTokens.foot, color: ink,
                                   weight: current && !disabled ? RungicTokens.weightMedium : RungicTokens.weightRegular)),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Link: a page's top bar (Theme.topBar, 52 px): the title in titleSize semibold at the gutter,
/// actions at the end.
class RPageHeader extends StatelessWidget {
  const RPageHeader({required this.title, this.leading, this.actions = const [], this.subtitle, super.key});

  final String title;
  final String? subtitle;
  final Widget? leading;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: RungicTokens.topBar),
      padding: EdgeInsets.only(
        left: leading == null ? RungicTokens.gutter : RungicTokens.inset,
        right: actions.isEmpty ? RungicTokens.gutter : RungicTokens.inset,
      ),
      child: Row(
        children: [
          if (leading case final leading?) ...[leading, const SizedBox(width: RungicTokens.spaceXs)],
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.text(RungicTokens.title)),
                ),
                if (subtitle case final subtitle?)
                  Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                       style: t.text(RungicTokens.label, color: t.colors.dim)),
              ],
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

/// Link: a page's scrolling content, at most [maxWidth] wide, in the gutter.
class RPageBody extends StatelessWidget {
  const RPageBody({required this.children, this.maxWidth = RungicTokens.readingWidth, this.controller, super.key});

  final List<Widget> children;
  final double maxWidth;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    controller: controller,
    padding: const EdgeInsets.fromLTRB(RungicTokens.gutter, 0, RungicTokens.gutter, RungicTokens.space3xl),
    child: Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
      ),
    ),
  );
}

/// Link: a whole screen, edge to edge, and the one place its rule lives (docs/123 “边到边”).
/// Android 15 and later draw every app under the status bar, the navigation bar and a cut-out
/// (RungicFrame.drawUnderSystemBars asks the same of older Android); iOS always has. A bar with a
/// ground of its own paints it out to the screen's edges, under the system's bars; what is read or
/// touched stays in the safe area (MediaQuery.padding: the bars and cut-outs, less what a keyboard
/// covers); everything lies above the soft keyboard. The same on every platform; all of it is zero
/// on a Mac.
///
/// [body] on the page ground (background); [side], a rail or sidebar at the left, and [bottom], the
/// sections' bar, on the side panel's ground with a hairline towards the body. Each takes the
/// safe-area edges it touches and removes them from what it passes down, so a page inside never
/// pads them twice (as Scaffold does for its bars, without Material's look).
class REdgeFrame extends StatelessWidget {
  const REdgeFrame({required this.body, this.side, this.bottom, super.key});

  final Widget body;
  final Widget? side;
  final Widget? bottom;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    final side = this.side;
    final bottom = this.bottom;
    // Each part first drops the edges another part takes, then keeps clear of the rest (SafeArea
    // also takes them out of the MediaQuery below it).
    Widget part(Widget child, {bool left = false, bool top = false, bool right = false, bool bottom = false}) =>
        MediaQuery.removePadding(
          context: context,
          removeLeft: left,
          removeTop: top,
          removeRight: right,
          removeBottom: bottom,
          child: SafeArea(child: child),
        );
    Widget content = part(body, left: side != null, bottom: bottom != null);
    if (side != null) {
      content = Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ColoredBox(color: c.side, child: part(side, right: true, bottom: bottom != null)),
          Container(width: RungicTokens.hairline, color: c.line),
          Expanded(child: content),
        ],
      );
    }
    return ColoredBox(
      color: c.background,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: content),
            if (bottom != null) ...[
              Container(height: RungicTokens.hairline, color: c.line),
              ColoredBox(color: c.side, child: part(bottom, top: true)),
            ],
          ],
        ),
      ),
    );
  }
}
