/// Rungic's design tokens for Rungic Link: every value of desktop/design/qml/Theme.qml (docs/87
/// “设计系统的层级与基础画板”), both looks, in one place. Link cannot import the QML module, so it
/// mirrors it: change Theme.qml and this file together (test/rungic_theme_test.dart compares them).
///
/// This is the only file in lib/src/ui with colour literals (test/ui_literals_test.dart).
///
/// Link's own additions, all marked “Link:” below, are for a pointer and a keyboard, which the
/// phone's QML does not have: a hover fill and the focus ring's geometry as a painted ring.
library;

import 'package:charcoal_ui/charcoal_ui.dart';
import 'package:flutter/widgets.dart';

/// The colours of one look (Theme.qml “Colour”). Every text colour is 4.5:1 or better on
/// background, side, fill and fill2; faint 3:1 or better (marks, never text).
@immutable
class RungicColors {
  const RungicColors({
    required this.background,
    required this.side,
    required this.fill,
    required this.fill2,
    required this.line,
    required this.text,
    required this.dim,
    required this.faint,
    required this.strong,
    required this.strongInk,
    required this.link,
    required this.negative,
    required this.negativeInk,
    required this.positive,
    required this.attention,
    required this.attentionFill,
    required this.attentionLine,
    required this.scrim,
  });

  /// Pages, sheets.
  final Color background;

  /// Side panels (the sidebar).
  final Color side;

  /// Fields, list groups.
  final Color fill;

  /// Pressed fills, tracks, the current nav item.
  final Color fill2;

  /// Hairlines, outlined buttons.
  final Color line;
  final Color text;

  /// Secondary text, placeholders.
  final Color dim;

  /// Marks that are not words (a switch knob's edge). Never text.
  final Color faint;

  /// The strong fill (primary buttons, a switch on, the chosen radio) and what sits on it.
  final Color strong;
  final Color strongInk;

  /// Links and the focus ring.
  final Color link;
  final Color negative;
  final Color negativeInk;
  final Color positive;

  /// Waiting for the user.
  final Color attention;
  final Color attentionFill;
  final Color attentionLine;
  final Color scrim;

  /// Link: the fill under the pointer on a control resting on [ground] whose pressed fill is
  /// [pressed]: halfway between, so hover, pressed and current stay apart.
  Color hover(Color ground, Color pressed) => Color.lerp(ground, pressed, RungicTokens.hoverMix)!;

  /// Link: a strong fill under the pointer moves a little towards [dim].
  Color get strongHover => Color.lerp(strong, dim, RungicTokens.strongHoverMix)!;

  /// Link: the negative fill under the pointer (hang up), the same rule.
  Color get negativeHover => Color.lerp(negative, dim, RungicTokens.strongHoverMix)!;

  /// Link: secondary text on the strong fill (the selected conversation's preview and time), as
  /// dim is on the ground: strongInk a little towards strong.
  Color get strongDim => Color.lerp(strongInk, strong, RungicTokens.strongDimMix)!;
}

/// Theme.qml's light look.
const rungicLight = RungicColors(
  background: Color(0xFFFFFFFF),
  side: Color(0xFFF7F7F7),
  fill: Color(0xFFF2F3F4),
  fill2: Color(0xFFE8E9EA),
  line: Color(0xFFE3E4E5),
  text: Color(0xFF232629),
  dim: Color(0xFF5E6975),
  faint: Color(0xFF7A838B),
  strong: Color(0xFF232629),
  strongInk: Color(0xFFFFFFFF),
  link: Color(0xFF206DA3),
  negative: Color(0xFFBF3445),
  negativeInk: Color(0xFFFFFFFF),
  positive: Color(0xFF1B7743),
  attention: Color(0xFF9A5B00),
  attentionFill: Color(0x14995C00),    // Qt.rgba(0.60, 0.36, 0, 0.08)
  attentionLine: Color(0x59995C00),    // Qt.rgba(0.60, 0.36, 0, 0.35)
  scrim: Color(0x52000000),            // Qt.rgba(0, 0, 0, 0.32)
);

/// Theme.qml's dark look.
const rungicDark = RungicColors(
  background: Color(0xFF141618),
  side: Color(0xFF1B1D20),
  fill: Color(0xFF232629),
  fill2: Color(0xFF2E3134),
  line: Color(0xFF2C2F32),
  text: Color(0xFFFCFCFC),
  dim: Color(0xFFA1A9B1),
  faint: Color(0xFF7B848C),
  strong: Color(0xFFFCFCFC),
  strongInk: Color(0xFF141618),
  link: Color(0xFF3DAEE9),
  negative: Color(0xFFEC7480),
  negativeInk: Color(0xFF141618),
  positive: Color(0xFF3EC57A),
  attention: Color(0xFFF0B84A),
  attentionFill: Color(0x1AF0B84A),    // Qt.rgba(0.94, 0.72, 0.29, 0.10)
  attentionLine: Color(0x59F0B84A),    // Qt.rgba(0.94, 0.72, 0.29, 0.35)
  scrim: Color(0x8C000000),            // Qt.rgba(0, 0, 0, 0.55)
);

/// Clear: no fill (or line) of its own, in the colour [of] at alpha 0. A fill fades to and from this,
/// never to transparent black: Color.lerp mixes the colour channels with the alpha, so a fade to
/// black passes through grey. A nav item hovered on the light side went 247 → 184 → 240 in its
/// 100 ms and back the same way on leaving: the sidebar flashed under a moving pointer (Kevin,
/// 2026-12-22). [of] is the colour the control shows when it does show one.
Color rungicClear(Color of) => of.withAlpha(0);

/// One step of the type scale: size and fixed line height (px), weight.
@immutable
class RungicType {
  const RungicType(this.size, this.line, [this.weight = RungicTokens.weightRegular]);

  final double size;
  final double line;
  final FontWeight weight;

  TextStyle style(Color color, {FontWeight? weight, bool mono = false, bool tabular = false}) => TextStyle(
    inherit: false,
    color: color,
    fontSize: size,
    height: line / size,
    leadingDistribution: TextLeadingDistribution.even,
    fontWeight: weight ?? this.weight,
    fontFamily: mono ? RungicTokens.monoFamily : RungicTokens.fontFamily,
    fontFamilyFallback: mono ? null : RungicTokens.fontFallback,
    fontFeatures: tabular ? const [FontFeature.tabularFigures()] : null,
    textBaseline: TextBaseline.alphabetic,
    decoration: TextDecoration.none,
  );
}

/// Theme.qml's sizes, spaces, radii, icon sizes, states and motion (the same in both looks), and
/// the look in use ([colors]).
@immutable
class RungicTokens {
  const RungicTokens(this.colors, {required this.dark});

  final RungicColors colors;
  final bool dark;

  // ---- Type (px) ----
  // One family (the system's: on the Mac SF and PingFang, on the phone Noto Sans and Noto Sans SC)
  // plus a mono for keys and logs. Seven sizes, each with its line height; 400, 500 and 600 only.

  /// Null: the platform's own UI font. Renders on Linux set [fontFamilyOverride].
  static String? get fontFamily => fontFamilyOverride;
  static List<String>? get fontFallback => fontFallbackOverride;

  /// Link: for offscreen renders, which have no system font (test/screens_test.dart).
  static String? fontFamilyOverride;
  static List<String>? fontFallbackOverride;
  static String monoFamily = 'Menlo';

  static const weightRegular = FontWeight.w400;
  static const weightMedium = FontWeight.w500;     // the current item
  static const weightStrong = FontWeight.w600;     // headings, titles, primary buttons

  static const headingSize = 24.0, headingLine = 32.0;
  static const heroSize = 20.0, heroLine = 30.0;
  static const liveSize = heroSize, liveLine = heroLine;
  static const titleSize = 16.0, titleLine = 26.0;
  static const bodySize = 16.0, bodyLine = 26.0;
  static const calloutSize = 15.0, calloutLine = 22.0;
  static const metaSize = 14.0, metaLine = 20.0;
  static const labelSize = 13.0, labelLine = 18.0;
  static const footSize = 12.0, footLine = 16.0;
  static const codeLine = 18.0;

  static const heading = RungicType(headingSize, headingLine, weightStrong);
  static const hero = RungicType(heroSize, heroLine, weightStrong);
  static const live = RungicType(liveSize, liveLine, weightMedium);
  static const title = RungicType(titleSize, titleLine, weightStrong);
  static const body = RungicType(bodySize, bodyLine);
  static const callout = RungicType(calloutSize, calloutLine);
  static const meta = RungicType(metaSize, metaLine);
  static const label = RungicType(labelSize, labelLine);
  static const foot = RungicType(footSize, footLine);
  static const code = RungicType(footSize, codeLine);

  // ---- Space (px) ----
  static const spaceXxs = 2.0;
  static const spaceXs = 4.0;
  static const spaceS = 8.0;
  static const spaceM = 12.0;
  static const spaceL = 16.0;
  static const spaceXl = 20.0;
  static const spaceXxl = 24.0;
  static const space3xl = 32.0;
  static const space4xl = 48.0;
  static const inset = (field - touch) / 2;
  static const gutter = spaceXl;                    // page side margin
  static const groupMargin = spaceL;                // a list group's side margin

  // ---- Sizes (px) ----
  static const touch = 44.0;
  static const controlS = 36.0;
  static const controlCompact = 32.0;
  static const controlM = 48.0;
  static const controlL = 52.0;
  static const topBar = controlL;
  static const row = controlL;
  static const field = 56.0;
  static const fieldHot = 64.0;
  static const tile = 84.0;
  static const drawerWidth = 320.0;
  static const readingWidth = 680.0;

  /// Link: the main window's sidebar (the phone's SideDrawer is drawerWidth; a Mac sidebar that
  /// stays open is narrower). A page's own side column (the dialler, the conversation list) is
  /// drawerWidth.
  static const sidebarWidth = 260.0;

  // ---- Link: the window's width classes (logical px; RungicWidth) ----
  /// Below this the window is compact: a phone held upright, or the Mac's window made narrow. One
  /// pane at a time (a list, then its detail over it), the sections in a bar at the bottom.
  static const compactBelow = 600.0;

  /// From this the window is expanded: the Mac's main window as it opens (sidebar, list, detail).
  /// In between it is medium (a tablet, a narrower window): list and detail side by side, the
  /// sections in a rail.
  static const expandedFrom = 960.0;

  /// Link: a form's column (pairing) in a window wider than a phone: centred, no wider than this.
  static const formWidth = 440.0;

  /// Link: the medium window's section rail (an icon over its name).
  static const railWidth = 80.0;

  /// Link: the compact window's section bar (an icon over its name), above the system's gesture area.
  static const tabBar = 56.0;

  /// Link: a list beside its detail in a medium window takes this share of the page, between
  /// [listMin] and [drawerWidth].
  static const listShare = 0.42;

  /// Link: a page's side column (the dial pad) in a medium window takes this share, between
  /// [listMin] and [drawerWidth].
  static const sideShare = 0.5;
  static const listMin = 240.0;

  // ---- Radii (px) ----
  static const radiusXs = 2.0;
  static const radiusS = 8.0;
  static const radiusM = 12.0;
  static const radiusL = 16.0;
  static const radiusXl = 20.0;
  static const radiusItem = radiusM;
  static const radiusInput = radiusM;
  static const radiusGroup = radiusL;
  static const radiusSheet = radiusXl;
  static const radiusPill = touch / 2;
  static const radiusField = field / 2;

  // ---- Icons (px) ----
  static const iconXs = 14.0;
  static const iconS = 16.0;
  static const iconM = 18.0;
  static const iconL = 20.0;
  static const icon = 22.0;
  static const iconXl = 26.0;
  static const iconHero = 32.0;

  // ---- States ----
  static const disabledOpacity = 0.4;
  static const pressScale = 0.94;
  static const pressScaleWide = 0.98;
  static const pressShade = 0.18;
  static const focusWidth = 2.0;
  static const focusGap = 2.0;
  static const tapShown = Duration(milliseconds: 150);

  /// Link: how far the hover fill goes from a control's ground towards its pressed fill.
  static const hoverMix = 0.5;

  /// Link: how far a strong or negative fill goes towards dim under the pointer.
  static const strongHoverMix = 0.2;

  /// Link: how far strongDim goes from strongInk towards strong.
  static const strongDimMix = 0.3;

  // ---- Motion (ms) ----
  static const quick = Duration(milliseconds: 100);
  static const brisk = Duration(milliseconds: 150);
  static const normal = Duration(milliseconds: 200);
  static const slide = Duration(milliseconds: 250);
  static const easing = Cubic(0.33, 1, 0.68, 1);

  // ---- Component geometry that Theme.qml leaves in the QML files (read from them) ----
  static const toggleWidth = 48.0;              // Toggle.qml
  static const toggleHeight = 28.0;
  static const toggleKnob = 22.0;
  static const toggleKnobPressed = 26.0;
  static const toggleKnobInset = 3.0;
  static const radioSize = 22.0;                // RadioMark.qml
  static const radioRingOff = 2.0;
  static const radioRingOn = 7.0;
  static const dot = 8.0;                       // ListRow's status dot, CallPanel's task dot
  static const callDot = 10.0;                  // CallBar's dot
  static const callControl = 56.0;              // CallPanel's round controls
  static const callControlWidth = 72.0;
  static const callWaveHeight = 72.0;
  static const busyRing = 20.0;                 // BusyRing.qml
  static const busyStroke = 2.0;
  static const progressHeight = 4.0;            // Progress.qml
  static const fieldBorder = 1.5;               // SecretField.qml
  static const hairline = 1.0;
  static const rowSubtitleGap = 1.0;            // ListRow.qml's spacing under the title
  static const bubblePadding = 9.0;             // UserBubble.qml: (height − text) / 2
  static const bubbleWidth = 420.0;             // Link: a message's widest (UserBubble's maxWidth is the phone's 300)
  static const sheetHandleWidth = 36.0;         // ChoiceSheet.qml's handle
  static const sheetHandleHeight = 4.0;
  static const sheetHandleTop = 10.0;
  static const sheetMaxHeight = 0.8;            // of the window (ChoiceSheet: parent.height * 0.8)

  /// A colour at an opacity (Theme.alpha).
  static Color alpha(Color c, double a) => c.withValues(alpha: a);

  TextStyle text(RungicType type, {Color? color, FontWeight? weight, bool mono = false, bool tabular = false}) =>
      type.style(color ?? colors.text, weight: weight, mono: mono, tabular: tabular);

  static const lightTokens = RungicTokens(rungicLight, dark: false);
  static const darkTokens = RungicTokens(rungicDark, dark: true);
}

/// The tokens for the look in use, below [RungicLinkApp] (the system's light or dark).
class RungicTheme extends InheritedWidget {
  const RungicTheme({required this.tokens, required super.child, super.key});

  final RungicTokens tokens;

  static RungicTokens of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RungicTheme>()?.tokens ??
      (MediaQuery.maybePlatformBrightnessOf(context) == Brightness.dark ? RungicTokens.darkTokens : RungicTokens.lightTokens);

  @override
  bool updateShouldNotify(RungicTheme old) => old.tokens != tokens;
}

/// Charcoal's pack with Rungic's tokens, for the Charcoal widgets Link still uses (the app shell,
/// text editing, tooltips, the remote desktop's toolbar). What the pack cannot hold is listed in
/// docs/123 “界面：Rungic 设计系统”; Link's own components (lib/src/ui/rungic/) read
/// [RungicTokens] directly.
CharcoalThemePack rungicCharcoalPack(RungicTokens t) {
  final base = t.dark ? charcoalDarkPack : charcoalLightPack;
  final c = t.colors;
  final hover = c.hover(c.background, c.fill);
  return base.copyWith(
    name: 'rungic-${t.dark ? 'dark' : 'light'}',
    colors: base.colors.copyWith(
      background: c.background,
      backgroundSecondary: c.side,
      backgroundTertiary: c.fill,
      scrim: c.scrim,
      barrier: c.scrim,
      pageBackdrop: c.background,
      surface: c.background,
      surfaceHover: hover,
      surfacePress: c.fill,
      surfaceSecondary: c.fill,
      surfaceSecondaryHover: c.hover(c.fill, c.fill2),
      surfaceSecondaryPress: c.fill2,
      surfaceTertiary: c.fill2,
      surfaceTertiaryPress: c.fill2,
      surfaceDisabled: c.fill,
      fillSecondary: c.fill,
      fillSecondaryHover: c.hover(c.fill, c.fill2),
      fillSecondaryPress: c.fill2,
      border: c.line,
      borderSubtle: c.line,
      borderDisabled: c.line,
      borderNegative: c.negative,
      borderSelected: c.strong,
      borderFocus: c.strong,
      focusRing: c.link,
      primary: c.strong,
      primaryHover: c.strongHover,
      primaryPress: c.strong,
      negative: c.negative,
      negativeHover: c.negativeHover,
      negativePress: c.negative,
      positive: c.positive,
      notice: c.attention,
      positiveSurface: c.fill,
      negativeSurface: c.fill,
      infoSurface: c.fill,
      noticeSurface: c.attentionFill,
      text: c.text,
      textHover: c.text,
      textPress: c.text,
      textSecondary: c.dim,
      textSecondaryHover: c.text,
      textSecondaryPress: c.text,
      textTertiary: c.dim,
      textTertiaryHover: c.text,
      textTertiaryPress: c.text,
      textPlaceholder: c.dim,
      textDisabled: RungicTokens.alpha(c.text, RungicTokens.disabledOpacity),
      textOnPrimary: c.strongInk,
      textOnNegative: c.negativeInk,
      textPositive: c.positive,
      textNegative: c.negative,
      textNotice: c.attention,
      textInfo: c.link,
      icon: c.text,
      iconHover: c.text,
      iconPress: c.text,
      iconSecondary: c.dim,
      iconTertiary: c.dim,
      iconTertiaryHover: c.text,
      iconTertiaryPress: c.text,
      iconDisabled: RungicTokens.alpha(c.text, RungicTokens.disabledOpacity),
      iconPositive: c.positive,
      iconNegative: c.negative,
      iconNotice: c.attention,
      iconOnPrimary: c.strongInk,
      textOnNotice: c.text,
      iconOnNotice: c.attention,
      iconHint: c.dim,
    ),
    space: const CharcoalSpaceScale(
      xxs: RungicTokens.spaceXs,
      xs: RungicTokens.spaceS,
      sm: RungicTokens.spaceM,
      md: RungicTokens.spaceL,
      lg: RungicTokens.spaceXl,
      xl: RungicTokens.spaceXxl,
      xxl: RungicTokens.space3xl,
      xxxl: RungicTokens.space4xl,
    ),
    radius: const CharcoalRadiusScale(
      xs: RungicTokens.radiusXs,
      sm: RungicTokens.radiusS,
      md: RungicTokens.radiusM,
      lg: RungicTokens.radiusL,
      xl: RungicTokens.radiusXl,
      xxl: RungicTokens.radiusXl,
      pill: RungicTokens.radiusPill,
    ),
  );
}

/// Link: how wide the window is, as the layout sees it (never which platform it runs on).
enum RungicWidth {
  compact,
  medium,
  expanded;

  static RungicWidth forWidth(double width) => width < RungicTokens.compactBelow
      ? compact
      : width < RungicTokens.expandedFrom
      ? medium
      : expanded;

  /// The window's class: the width of the view [context] is in.
  static RungicWidth of(BuildContext context) => forWidth(MediaQuery.sizeOf(context).width);

  /// The width a page's side column (the dial pad) gets in a page [pageWidth] wide.
  static double sideWidth(double pageWidth, RungicWidth width) => width == expanded
      ? RungicTokens.drawerWidth
      : (pageWidth * RungicTokens.sideShare).clamp(RungicTokens.listMin, RungicTokens.drawerWidth);

  /// The width a list beside its detail gets in a page [pageWidth] wide.
  static double listWidth(double pageWidth, RungicWidth width) => width == expanded
      ? RungicTokens.drawerWidth
      : (pageWidth * RungicTokens.listShare).clamp(RungicTokens.listMin, RungicTokens.drawerWidth);
}
