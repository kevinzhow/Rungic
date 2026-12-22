/// What this platform's native half offers (docs/123 “电脑端”). The shared pages ask this, never
/// `Platform`: the layout follows the window's width alone (lib/src/ui/shell.dart), and only what
/// a native half really has or lacks is decided here.
library;

import 'dart:io';

class LinkCapabilities {
  const LinkCapabilities({
    required this.platform,
    required this.menuBar,
    required this.fileDrop,
    required this.keyCapture,
    required this.revealFiles,
    required this.touchFirst,
    required this.here,
    required this.saveTo,
  });

  /// macOS: the menu-bar app (macos/Runner).
  static const macos = LinkCapabilities(
    platform: 'macos',
    menuBar: true,
    fileDrop: true,
    keyCapture: true,
    revealFiles: true,
    touchFirst: false,
    here: '这台电脑',
    saveTo: '存到 Mac',
  );

  /// Android: an ordinary phone or tablet paired with the Rungic phone (android/).
  static const android = LinkCapabilities(
    platform: 'android',
    menuBar: false,
    fileDrop: false,
    keyCapture: false,
    revealFiles: false,
    touchFirst: true,
    here: '这台设备',
    saveTo: '存到这台设备',
  );

  /// The one place the running platform is read.
  static LinkCapabilities current() => Platform.isAndroid ? android : macos;

  /// pair.begin's `platform` (docs/123 §4).
  final String platform;

  /// A menu-bar item with its panel, and a main window with two modes (the panel, the sidebar
  /// window). Without it the app opens straight at its pages and the status goes to wherever the
  /// native half shows it (Android: the ongoing notification).
  final bool menuBar;

  /// Files dragged onto the window go into the phone (docs/124 §7.4).
  final bool fileDrop;

  /// ⌘ keys reach Android's picture before the menu bar (docs/124 §7.2).
  final bool keyCapture;

  /// A file brought from the phone can be shown in the file manager (在 Finder 中显示).
  final bool revealFiles;

  /// Fingers, not a pointer: the soft keyboard opens only when asked for (a tap on Android's
  /// picture is a tap on the phone, not a request for the keyboard).
  final bool touchFirst;

  /// What the person calls the device Link runs on, in sentences (“允许这台电脑使用”).
  final String here;

  /// The action that saves a phone's file here.
  final String saveTo;
}
