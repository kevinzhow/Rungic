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
    required this.speakerChoice,
    required this.videoBelow,
    required this.here,
    required this.saveTo,
    required this.reveal,
    this.systemCallUi = false,
    this.pushes = false,
    this.backgroundCare = false,
  });

  /// macOS: the menu-bar app (macos/Runner).
  static const macos = LinkCapabilities(
    platform: 'macos',
    menuBar: true,
    fileDrop: true,
    keyCapture: true,
    revealFiles: true,
    touchFirst: false,
    speakerChoice: false,
    videoBelow: false,
    here: '这台电脑',
    saveTo: '存到 Mac',
    reveal: '在 Finder 中显示',
  );

  /// Android: an ordinary phone or tablet paired with the Rungic phone (android/). Calls go to
  /// Android's call system (Telecom, android/…/TelecomCalls.kt), which shows them with Link's own
  /// call notification; the link stays up in the background (LinkService) and the app asks once to
  /// be left out of battery optimisation.
  static const android = LinkCapabilities(
    platform: 'android',
    menuBar: false,
    fileDrop: false,
    keyCapture: false,
    revealFiles: true,
    touchFirst: true,
    speakerChoice: true,
    videoBelow: true,
    here: '这台设备',
    saveTo: '存到这台设备',
    reveal: '打开',
    systemCallUi: true,
    pushes: true,
    backgroundCare: true,
  );

  /// iOS: an iPhone or iPad (ios/Runner). Calls ring and are answered on the system's call screen
  /// (CallKit); there is no menu bar, no window to drop files on and no file manager. The Android
  /// screen and the remote desktop run on RemoteSurfaceKit's engine as on a Mac: its iOS frameworks
  /// are embedded by ios/embed-rdp-engine.sh, the picture is a texture inside Flutter's own
  /// ([videoBelow] false) and fingers drive it ([touchFirst]). An app built without the frameworks
  /// says the engine is not in it.
  static const ios = LinkCapabilities(
    platform: 'ios',
    menuBar: false,
    fileDrop: false,
    keyCapture: false,
    revealFiles: false,
    touchFirst: true,
    speakerChoice: true,
    videoBelow: false,
    here: '这台设备',
    saveTo: '存到这台设备',
    reveal: '打开',
    systemCallUi: true,
    pushes: true,
  );

  /// The one place the running platform is read.
  static LinkCapabilities current() => Platform.isIOS ? ios : Platform.isAndroid ? android : macos;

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

  /// A file brought from the phone can be shown ([reveal]: in Finder; on Android opened in an app
  /// that views it).
  final bool revealFiles;

  /// Fingers, not a pointer: the soft keyboard opens only when asked for (a tap on Android's
  /// picture is a tap on the phone, not a request for the keyboard).
  final bool touchFirst;

  /// A call's sound goes to the earpiece unless the loudspeaker is chosen (a phone; a Mac has
  /// only its output).
  final bool speakerChoice;

  /// The remote desktop's picture is a platform surface below Flutter's (remote_surface_kit's
  /// video hole on Android), so nothing under the desktop page may paint the window's ground
  /// (RungicFrame.seeThrough). On macOS it is a texture inside Flutter's picture.
  final bool videoBelow;

  /// What the person calls the device Link runs on, in sentences (“允许这台电脑使用”).
  final String here;

  /// The action that saves a phone's file here.
  final String saveTo;

  /// The action that shows a file brought from the phone.
  final String reveal;

  /// The system shows calls itself (iOS: CallKit; Android: Telecom, whose ringing call is Link's
  /// CallStyle notification posted by the native half): a ringing call is reported there instead
  /// of notified, and its buttons (answer, hang up, keys; on Android also `release` when a SIM call
  /// holds it, `takeOver` when it is resumed) come back like a notification's.
  final bool systemCallUi;

  /// Calls and texts reach the app while it is away through the gateway's pushes (iOS: APNs;
  /// Android: FCM, docs/125): the app registers for them on every connection.
  final bool pushes;

  /// The link stays up in the background as long as the system lets it (Android): 设置 › 后台运行
  /// says whether Link is left out of battery optimisation and where a maker's autostart switch is,
  /// and opens the system's pages (BackgroundCare).
  final bool backgroundCare;
}
