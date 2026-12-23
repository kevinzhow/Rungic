import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart' show MaterialPageRoute;
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:remote_surface_kit/remote_surface_kit.dart';

import '../app/android_device.dart';
import '../app/android_keyboard.dart';
import '../app/remote_desktop.dart';
import '../protocol/connection.dart';
import '../protocol/models.dart';
import '../protocol/phone_link.dart';
import '../protocol/streams.dart';
import '../protocol/wire.dart';
import 'android_screen.dart';
import 'app.dart';
import 'rungic/rungic.dart';

/// The phone's remote desktop (docs/123 §5.4, §7): `desktop.session` gives the RDP login and the
/// Host certificate's fingerprint, a loopback port carries the RDP bytes over `rl-rdp/1`, and
/// RemoteSurfaceKit's session engine and view do the rest. It covers the main window (sidebar
/// included) while open; 返回 disconnects.
///
/// The switcher at the top picks the screen when the phone lists more than one (`desktop.screens`):
/// the Linux desktop, or Android's own screen for a computer allowed it (docs/124: a second Host on
/// the phone passes scrcpy's picture through). Switching closes the session and opens the other
/// screen's. Android asleep: a card, not an old picture, with 唤醒并查看; locked with a PIN: a bar
/// over the picture whose 输入密码 types it as for the Linux desktop (`desktop.unlock`).
///
/// Android's screen also gets the emulator's side bar and shortcuts, the Mac's input method,
/// two-way clipboard, file drop and the files panel while it is on view (docs/124 §7).
class DesktopPage extends StatefulWidget {
  const DesktopPage({required this.services, this.screen = 'desktop', super.key});

  final Services services;

  /// The screen to open first: `desktop` (the Linux desktop) or `android`.
  final String screen;

  @override
  State<DesktopPage> createState() => _DesktopPageState();
}

enum _Phase { starting, live, locked, asleep, failed }

class _DesktopPageState extends State<DesktopPage> {
  RdpSessionController? _controller;
  RdpBridge? _bridge;
  _Phase _phase = _Phase.starting;
  late String _screen = widget.screen;
  late List<String> _screens = [widget.screen];
  String? _androidState;
  String _problem = '';
  StreamSubscription<Event>? _events;
  LockScreenTyping? _typing;
  final _lockFocus = FocusNode(debugLabel: 'lock screen PIN');

  // Android's screen while live (docs/124 §7).
  AndroidDevice? _device;
  AndroidKeyboard? _keyboard;

  /// The on-screen keyboard's keys on the Linux desktop (touch devices), made with the session.
  AndroidKeyboard? _desktopKeyboard;
  ClipboardSync? _clipboard;
  Transfers? _transfers;
  StreamSubscription<List<String>>? _drops;
  bool _filesOpen = false;
  final _input = GlobalKey<AndroidInputState>();

  /// Touch-first: the keyboard for Android's picture is open (the toolbar's 键盘).
  bool _keyboardOpen = false;

  /// Asks the picture's edges back while the app is away, and for them again on its return.
  late final AppLifecycleListener _away;

  /// The route is being popped: the edges are the system's again for good.
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    _seeThrough(1);
    _edges(true);
    _away = AppLifecycleListener(onHide: () => _edges(false), onResume: () => _edges(true));
    _events = widget.services.link.events.listen(_event);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _open();
      unawaited(_listScreens());
    });
  }

  /// Counts this page in RungicFrame.seeThrough when its picture lies below Flutter's; after the
  /// frame, since the frame is an ancestor being built (or the tree is locked, in dispose).
  void _seeThrough(int by) {
    if (!widget.services.capabilities.videoBelow) return;
    scheduleMicrotask(() => RungicFrame.seeThrough.value += by);
  }

  /// The middle of the left and right edges goes to the picture only while this page is on screen
  /// (docs/123 “边到边”): not at the app's start, not on any other page, not after a pop or while
  /// the app is in the background. Everywhere else the system's edge swipe goes back, as on iOS.
  void _edges(bool picture) {
    if (picture && (_leaving || !mounted)) return;
    unawaited(widget.services.native.pictureTakesEdges(picture));
  }

  Future<void> _listScreens() async {
    try {
      final listed = await widget.services.link.request('desktop.screens', const {});
      final screens = [
        for (final s in (listed['screens'] as List? ?? const []).whereType<Map<Object?, Object?>>())
          if (s['id'] case final String id) id,
      ];
      if (!mounted || screens.isEmpty) return;
      setState(() => _screens = screens);
    } on Object {
      // The switcher stays hidden: only the Linux desktop.
    }
  }

  /// `screens.state` (docs/124): Android went to sleep, locked or woke while it may be on view.
  void _event(Event event) {
    if (event.name != 'screens.state' || !mounted) return;
    for (final s in (event.body['screens'] as List? ?? const []).whereType<Map<Object?, Object?>>()) {
      if (s['id'] != 'android' || s['state'] is! String) continue;
      final state = s['state'] as String;
      setState(() => _androidState = state);
      if (_screen == 'android' && state == 'asleep' && _phase == _Phase.live) {
        _close();
        setState(() => _phase = _Phase.asleep);
      }
    }
  }

  @override
  void dispose() {
    _seeThrough(-1);
    _away.dispose();
    _edges(false);
    unawaited(_events?.cancel());
    _close();
    _lockFocus.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    setState(() => _phase = _Phase.starting);
    try {
      final RdpSessionController controller;
      try {
        controller = _controller ??= RdpSessionController()..addListener(_sessionChanged);
      } on Object catch (e) {
        throw LinkError('unavailable', '远程桌面引擎没有打包进这个应用（$e）');
      }
      final screen = _screen;
      // Android's clipboard goes through scrcpy's own messages (§7.3), not the RDP mirror.
      controller.clipboardSync = screen != 'android';
      // Android's picture size and rate follow the path to the phone (docs/124 §7 profile).
      final profile = screen == 'android'
          ? (widget.services.link.endpoint?.route == LinkRoute.mesh ? 'mesh' : 'lan')
          : null;
      final session = DesktopSession.fromJson(await widget.services.link.request('desktop.session', {
        'screen': screen,
        'profile': ?profile,
      }));
      if (!mounted || screen != _screen) return;
      if (screen == 'android') setState(() => _androidState = session.state);
      final bridge = _bridge ??= await RdpBridge.start(widget.services.link.openStream, screen: screen, profile: profile);
      if (!mounted || screen != _screen) return;
      await connectDesktop(controller, port: bridge.port, session: session);
    } on Object catch (e) {
      if (!mounted) return;
      if (e is LinkError && e.reason == 'locked') {
        _typePin();
        return;
      }
      setState(() {
        _phase = _Phase.failed;
        _problem = e is LinkError && e.message.isNotEmpty ? e.message : '$e';
      });
    }
  }

  /// The phone shows its PIN entry: the PIN is typed here and goes to it key by key (§5.4).
  void _typePin() {
    _close();
    setState(() {
      _phase = _Phase.locked;
      _typing = LockScreenTyping(widget.services.link.request);
    });
    _lockFocus.requestFocus();
  }

  /// 唤醒并查看: opening Android's screen wakes it (the phone's scrcpy server turns the screen on).
  void _wake() {
    setState(() => _androidState = null);
    _open();
  }

  KeyEventResult _lockKey(FocusNode node, KeyEvent event) {
    final typing = _typing;
    final key = LockScreenTyping.keyFor(event);
    if (typing == null || key == null) return KeyEventResult.ignored;
    final unlocked = typing.type(key);
    setState(() {});
    unawaited(unlocked.then((open) {
      if (open && mounted && _typing == typing) {
        _typing = null;
        _open();
      } else if (mounted) {
        setState(() {});
      }
    }, onError: (Object e) {
      if (!mounted || _typing != typing) return;
      setState(() {
        _typing = null;
        _phase = _Phase.failed;
        _problem = e is LinkError && e.message.isNotEmpty ? e.message : '$e';
      });
    }));
    return KeyEventResult.handled;
  }

  void _sessionChanged() {
    final controller = _controller;
    if (controller == null || !mounted) return;
    setState(() {
      switch (controller.state) {
        case RdpState.connected:
          _phase = _Phase.live;
          if (_screen == 'android') _startAndroid(controller);
        case RdpState.error || RdpState.closed:
          _phase = _Phase.failed;
          _problem = controller.error.isEmpty ? '远程桌面已断开' : controller.error;
        case RdpState.idle || RdpState.connecting:
          break;
      }
    });
  }

  void _switch(String screen) {
    if (screen == _screen) return;
    _close();
    _typing = null;
    setState(() => _screen = screen);
    _open();
  }

  void _startAndroid(RdpSessionController controller) {
    if (_device != null) return;
    final link = widget.services.link;
    final native = widget.services.native;
    final device = _device = LinkAndroidDevice(
      surface: controller,
      request: link.request,
      events: link.events,
      open: link.openStream,
    );
    _keyboard = AndroidKeyboard(
      scancode: controller.sendScancode,
      androidKey: (key, down) => device.key(key, down: down),
      command: _command,
    );
    _clipboard = ClipboardSync(device, native.pasteboard);
    unawaited(_clipboard!.start());
    _transfers ??= Transfers(device, downloads: _downloads, onChange: () {
      if (mounted) setState(() {});
    });
    if (widget.services.capabilities.fileDrop) {
      _drops = native.droppedFiles.listen((paths) => _transfers!.drop(paths));
      unawaited(native.setDropTarget(true));
    }
  }

  void _stopAndroid() {
    if (_device == null) return;
    _device = null;
    _keyboard = null;
    unawaited(_clipboard?.stop());
    _clipboard = null;
    unawaited(_drops?.cancel());
    _drops = null;
    final native = widget.services.native;
    final can = widget.services.capabilities;
    if (can.fileDrop) unawaited(native.setDropTarget(false));
    if (can.keyCapture) unawaited(native.setKeyCapture(false));
    _keyboardOpen = false;
  }

  static Future<Directory> _downloads() async =>
      await getDownloadsDirectory() ?? Directory('${Platform.environment['HOME']}/Downloads');

  void _command(AndroidCommand command) {
    final device = _device;
    if (device == null) return;
    switch (command) {
      case AndroidCommand.rotate:
        unawaited(device.rotate().catchError((Object _) {}));   // not on view any more: nothing to turn
      case AndroidCommand.paste:
        unawaited(_paste());
    }
  }

  /// ⌘V: this Mac's clipboard is pasted on the phone; without text here, Ctrl+V pastes the phone's own.
  Future<void> _paste() async {
    final clipboard = _clipboard;
    final controller = _controller;
    var pasted = false;
    try {
      pasted = clipboard != null && await clipboard.paste();
    } on Object {
      pasted = false;
    }
    if (pasted || controller == null || controller != _controller) return;
    for (final (code, down) in const [
      (Scancodes.controlLeft, true), (Scancodes.keyV, true), (Scancodes.keyV, false), (Scancodes.controlLeft, false),
    ]) {
      controller.sendScancode(code, down);
    }
  }

  /// Text the Mac's input method committed: RDP Unicode events, UTF-16 units in order.
  void _typeText(String text) {
    final controller = _controller;
    if (controller == null) return;
    for (final unit in text.codeUnits) {
      controller
        ..sendUnicode(unit, true)
        ..sendUnicode(unit, false);
    }
  }

  void _close() {
    _stopAndroid();
    _desktopKeyboard?.releaseAll();
    _desktopKeyboard = null;
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      controller.removeListener(_sessionChanged);
      unawaited(controller.disconnect().whenComplete(controller.dispose));
    }
    unawaited(_bridge?.close());
    _bridge = null;
  }

  /// Android's screen with the toolbar beside it (at the bottom in a compact window, touch-sized),
  /// the files panel beside the picture (over it when compact) and the transfers under it.
  Widget _androidLive() {
    final native = widget.services.native;
    final can = widget.services.capabilities;
    final transfers = _transfers;
    final compact = RungicWidth.of(context) == RungicWidth.compact;
    final picture = Stack(
      fit: StackFit.expand,
      children: [
        AndroidInput(
          key: _input,
          keyboard: _keyboard!,
          onText: _typeText,
          autofocus: !can.touchFirst,
          focusOnTap: !can.touchFirst,
          onFocusChange: (focused) {
            if (can.keyCapture) unawaited(native.setKeyCapture(focused));
            if (mounted && focused != _keyboardOpen) setState(() => _keyboardOpen = focused);
          },
          child: SessionView(
            key: ValueKey(_screen),
            controller: _controller!,
            pointerMode: PointerMode.touch,
            autofocus: false,
            canRequestFocus: false,
          ),
        ),
        if (can.fileDrop)
          ValueListenableBuilder<bool>(
            valueListenable: native.dragging,
            builder: (context, dragging, _) => dragging ? const DropHint() : const SizedBox.shrink(),
          ),
      ],
    );
    final toolbar = AndroidToolbar(
      device: _device!,
      onRotate: () => _command(AndroidCommand.rotate),
      onFiles: () => setState(() => _filesOpen = !_filesOpen),
      filesOpen: _filesOpen,
      axis: compact ? Axis.horizontal : Axis.vertical,
      shortcuts: can.keyCapture,
      onKeyboard: can.touchFirst ? () => _input.currentState?.toggleKeyboard() : null,
      keyboardOpen: _keyboardOpen,
    );
    final files = _filesOpen && transfers != null
        ? FilesPanel(
            device: _device!,
            transfers: transfers,
            saveLabel: can.saveTo,
            onClose: () => setState(() => _filesOpen = false),
          )
        : null;
    final c = RungicTheme.of(context).colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_androidState == 'locked') _lockedNotice(),
        Expanded(
          child: compact
              ? Stack(
                  fit: StackFit.expand,
                  children: [
                    picture,
                    if (files != null) ColoredBox(color: c.background, child: files),
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: picture),
                    toolbar,
                    if (files != null) SizedBox(width: RungicTokens.drawerWidth, child: files),
                  ],
                ),
        ),
        if (compact) toolbar,
        if (transfers != null && transfers.items.isNotEmpty)
          TransferBar(
            transfers: transfers,
            onReveal: can.revealFiles ? (file) => unawaited(native.revealFile(file.path)) : null,
            revealLabel: can.reveal,
          ),
      ],
    );
  }

  /// The phone's desktop where fingers are the pointer (LinkCapabilities.touchFirst): the finger
  /// is the cursor, as on the phone itself (the desktop is a phone's, made for touch), and the
  /// keyboard is on the screen, opened from the bar under the picture; its text goes as RDP Unicode,
  /// Enter and the keys it sends as keys (scancodes).
  Widget _desktopTouch() {
    final controller = _controller!;
    final keyboard = _desktopKeyboard ??= AndroidKeyboard(
      scancode: controller.sendScancode,
      androidKey: (_, _) {},                        // no Android keys on the Linux desktop
      command: (_) {},
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: AndroidInput(
            key: _input,
            keyboard: keyboard,
            onText: _typeDesktop,
            autofocus: false,
            focusOnTap: false,
            onFocusChange: (focused) {
              if (mounted && focused != _keyboardOpen) setState(() => _keyboardOpen = focused);
            },
            child: SessionView(
              key: ValueKey(_screen),
              controller: controller,
              pointerMode: PointerMode.touch,
              autofocus: false,
              canRequestFocus: false,
            ),
          ),
        ),
        KeyboardBar(open: _keyboardOpen, onToggle: () => _input.currentState?.toggleKeyboard()),
      ],
    );
  }

  /// The on-screen keyboard's text on the desktop: a new line is the Enter key, the rest Unicode.
  void _typeDesktop(String text) {
    final controller = _controller;
    if (controller == null) return;
    final lines = text.split('\n');
    for (var i = 0; i < lines.length; i++) {
      if (i > 0) {
        controller
          ..sendScancode(Scancodes.enter, true)
          ..sendScancode(Scancodes.enter, false);
      }
      _typeText(lines[i]);
    }
  }

  Widget _lockedNotice() => Padding(
    padding: const EdgeInsets.fromLTRB(RungicTokens.spaceL, 0, RungicTokens.spaceL, RungicTokens.spaceS),
    child: RNotice(
      'Android 已锁定：在键盘上输入密码，或在手机上解锁',
      tone: RTone.attention,
      action: RPillButton(label: '输入密码', compact: true, onPressed: _typePin),
    ),
  );

  /// A route of its own, outside LinkShell, in its own REdgeFrame: the frame paints the ground
  /// under the system's bars (the picture's hole is cleared in it, RungicFrame.seeThrough); the
  /// header, the picture and its toolbar stay in the safe area, above the soft keyboard. Not
  /// immersive: the system's bars stay and 返回 / Home keep working; only the middle of the left
  /// and right edges goes to the picture while the page is on screen ([_edges]; docs/123 “边到边”).
  /// A pop gives those edges back at once, before the route's exit transition ends.
  @override
  Widget build(BuildContext context) => PopScope<void>(
    onPopInvokedWithResult: (popped, _) {
      if (!popped) return;
      _leaving = true;
      _edges(false);
    },
    child: REdgeFrame(body: _page()),
  );

  Widget _page() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      RPageHeader(
        title: _screens.length < 2 ? '远程桌面 · ${_screenName(_screen)}' : '远程桌面',
        leading: RIconButton(icon: 'back', label: '断开并返回', onPressed: () => Navigator.of(context).maybePop()),
        actions: [
          if (_screens.length > 1)
            for (final id in _screens) ...[
              RPillButton(label: _screenName(id), compact: true, checked: id == _screen, onPressed: () => _switch(id)),
              const SizedBox(width: RungicTokens.spaceS),
            ],
        ],
      ),
      Expanded(
        child: switch (_phase) {
          _Phase.live when _screen == 'android' && _keyboard != null => _androidLive(),
          _Phase.live when _screen != 'android' && widget.services.capabilities.touchFirst => _desktopTouch(),
          _Phase.live => Column(
            children: [
              if (_screen == 'android' && _androidState == 'locked') _lockedNotice(),
              Expanded(
                child: SessionView(
                  key: ValueKey(_screen),
                  controller: _controller!,
                  pointerMode: _screen == 'android' ? PointerMode.touch : PointerMode.trackpad,
                ),
              ),
            ],
          ),
          _Phase.asleep => REmptyState(
            icon: 'eye-off',
            message: 'Android 已休眠',
            action: RPrimaryButton(label: '唤醒并查看', onPressed: _wake),
          ),
          _Phase.starting => const REmptyState(busy: true, message: '正在打开远程桌面…'),
          _Phase.locked => Focus(
            focusNode: _lockFocus,
            autofocus: true,
            onKeyEvent: _lockKey,
            child: REmptyState(
              icon: 'key',
              message: '手机已锁屏，直接在键盘上输入密码',
              detail: '${'●' * (_typing?.digits ?? 0)}${(_typing?.digits ?? 0) > 0 ? '\n' : ''}回车解锁，退格删除',
              action: RSecondaryButton(label: '已在手机上解锁', onPressed: _open),
            ),
          ),
          _Phase.failed => REmptyState(
            icon: 'alert',
            message: '没有打开远程桌面',
            detail: _problem,
            action: RPrimaryButton(label: '再试一次', onPressed: _open),
          ),
        },
      ),
    ],
  );
}

String _screenName(String id) => switch (id) {
  'android' => 'Android',
  'desktop' => '手机的桌面',
  _ => id,
};

/// 远程桌面 in the main window: which of the phone's screens to open. The session then covers the
/// window (DesktopPage) until 返回.
class DesktopEntryPage extends StatefulWidget {
  const DesktopEntryPage({required this.services, super.key});

  final Services services;

  @override
  State<DesktopEntryPage> createState() => _DesktopEntryPageState();
}

class _DesktopEntryPageState extends State<DesktopEntryPage> {
  /// `desktop.screens` (docs/123 §5.4): id → Android's state, when the phone lists it.
  Map<String, String?> _screens = const {'desktop': null};

  @override
  void initState() {
    super.initState();
    widget.services.link.addListener(_listWhenOnline);
    _listWhenOnline();
  }

  @override
  void dispose() {
    widget.services.link.removeListener(_listWhenOnline);
    super.dispose();
  }

  bool _listed = false;

  void _listWhenOnline() {
    final link = widget.services.link;
    final online = link.status == LinkStatus.online && link.grants.contains('desktop');
    if (!online) {
      _listed = false;
      return;
    }
    if (_listed) return;
    _listed = true;
    unawaited(_list());
  }

  Future<void> _list() async {
    try {
      final listed = await widget.services.link.request('desktop.screens', const {});
      final screens = {
        for (final s in (listed['screens'] as List? ?? const []).whereType<Map<Object?, Object?>>())
          if (s['id'] case final String id) id: s['state'] as String?,
      };
      if (mounted && screens.isNotEmpty) setState(() => _screens = screens);
    } on Object {
      // only the Linux desktop
    }
  }

  void _openScreen(String id) => unawaited(Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => DesktopPage(services: widget.services, screen: id)),
  ));

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const RPageHeader(title: '远程桌面'),
      Expanded(
        child: RPageBody(
          children: [
            const RSectionLabel('打开哪个屏幕', inset: RungicTokens.spaceXs),
            RListGroup(children: [
              for (final MapEntry(key: id, value: state) in _screens.entries)
                RListRow(
                  title: _screenName(id),
                  subtitle: switch ((id, state)) {
                    ('desktop', _) => widget.services.capabilities.touchFirst
                        ? 'Rungic 的 Linux 桌面，用手指操作'
                        : 'Rungic 的 Linux 桌面，用这台电脑的鼠标和键盘操作',
                    ('android', 'asleep') => '已休眠，打开后可以唤醒',
                    ('android', 'locked') => '已锁定，打开后可以在键盘上输入密码',
                    ('android', _) => '手机上的 Android 画面，带返回、主屏幕等按键',
                    _ => null,
                  },
                  leading: RIcon(id == 'android' ? 'phone' : 'monitor', size: RungicTokens.iconL),
                  accessory: RAccessory.chevron,
                  onTap: () => _openScreen(id),
                ),
            ]),
            const SizedBox(height: RungicTokens.spaceS),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs),
              child: RNote('打开后画面占满这个窗口；左上角的返回按钮断开连接，回到这里。'),
            ),
          ],
        ),
      ),
    ],
  );
}
