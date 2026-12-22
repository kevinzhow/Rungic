import 'dart:async';
import 'dart:io';

import 'package:charcoal_icons/charcoal_icons.dart';
import 'package:charcoal_ui/charcoal_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:remote_surface_kit/remote_surface_kit.dart';

import '../app/android_device.dart';
import '../app/android_keyboard.dart';
import '../app/remote_desktop.dart';
import '../protocol/connection.dart';
import '../protocol/models.dart';
import '../protocol/streams.dart';
import '../protocol/wire.dart';
import 'android_screen.dart';
import 'app.dart';

/// The phone's remote desktop (docs/123 §5.4, §7): `desktop.session` gives the RDP login and the
/// Host certificate's fingerprint, a loopback port carries the RDP bytes over `rl-rdp/1`, and
/// RemoteSurfaceKit's session engine and view do the rest. The large window while open.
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
  const DesktopPage({required this.services, super.key});

  final Services services;

  @override
  State<DesktopPage> createState() => _DesktopPageState();
}

enum _Phase { starting, live, locked, asleep, failed }

class _DesktopPageState extends State<DesktopPage> {
  RdpSessionController? _controller;
  RdpBridge? _bridge;
  _Phase _phase = _Phase.starting;
  String _screen = 'desktop';
  List<String> _screens = const ['desktop'];
  String? _androidState;
  String _problem = '';
  StreamSubscription<Event>? _events;
  LockScreenTyping? _typing;
  final _lockFocus = FocusNode(debugLabel: 'lock screen PIN');

  // Android's screen while live (docs/124 §7).
  AndroidDevice? _device;
  AndroidKeyboard? _keyboard;
  ClipboardSync? _clipboard;
  Transfers? _transfers;
  StreamSubscription<List<String>>? _drops;
  bool _filesOpen = false;

  @override
  void initState() {
    super.initState();
    widget.services.native.setLargeWindow(true);
    _events = widget.services.link.events.listen(_event);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _open();
      unawaited(_listScreens());
    });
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
    widget.services.native.setLargeWindow(false);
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
    _drops = native.droppedFiles.listen((paths) => _transfers!.drop(paths));
    unawaited(native.setDropTarget(true));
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
    unawaited(native.setDropTarget(false));
    unawaited(native.setKeyCapture(false));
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
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      controller.removeListener(_sessionChanged);
      unawaited(controller.disconnect().whenComplete(controller.dispose));
    }
    unawaited(_bridge?.close());
    _bridge = null;
  }

  Widget _androidLive() {
    final native = widget.services.native;
    final transfers = _transfers;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_androidState == 'locked')
          CharcoalBanner(
            icon: CharcoalIcons.lock,
            message: 'Android 已锁定：在键盘上输入密码，或在手机上解锁',
            action: CharcoalButton(onPressed: _typePin, child: const Text('输入密码')),
          ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    AndroidInput(
                      keyboard: _keyboard!,
                      onText: _typeText,
                      onFocusChange: (focused) => unawaited(native.setKeyCapture(focused)),
                      child: SessionView(
                        key: ValueKey(_screen),
                        controller: _controller!,
                        pointerMode: PointerMode.touch,
                        autofocus: false,
                        canRequestFocus: false,
                      ),
                    ),
                    ValueListenableBuilder<bool>(
                      valueListenable: native.dragging,
                      builder: (context, dragging, _) => dragging ? const DropHint() : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
              AndroidToolbar(
                device: _device!,
                onRotate: () => _command(AndroidCommand.rotate),
                onFiles: () => setState(() => _filesOpen = !_filesOpen),
                filesOpen: _filesOpen,
              ),
              if (_filesOpen && transfers != null)
                SizedBox(
                  width: 340,
                  child: FilesPanel(
                    device: _device!,
                    transfers: transfers,
                    onClose: () => setState(() => _filesOpen = false),
                  ),
                ),
            ],
          ),
        ),
        if (transfers != null && transfers.items.isNotEmpty)
          TransferBar(transfers: transfers, onReveal: (file) => unawaited(native.revealFile(file.path))),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => CharcoalScaffold(
    navigationBar: CharcoalNavigationBar(
      leading: CharcoalIconButton(
        icon: const CharcoalIconView(CharcoalIcons.chevronLeft),
        semanticLabel: '断开并返回',
        onPressed: Navigator.of(context).maybePop,
      ),
      title: _screens.length < 2
          ? const Text('远程桌面 · 我的桌面')
          : CharcoalSegmentedControl<String>(
              semanticLabel: '选择屏幕',
              segments: [
                for (final id in _screens)
                  CharcoalSegment(value: id, child: Text(id == 'android' ? 'Android' : 'Linux 桌面')),
              ],
              value: _screen,
              onChanged: _switch,
            ),
    ),
    body: switch (_phase) {
      _Phase.live when _screen == 'android' && _keyboard != null => _androidLive(),
      _Phase.live => Column(
        children: [
          if (_screen == 'android' && _androidState == 'locked')
            CharcoalBanner(
              icon: CharcoalIcons.lock,
              message: 'Android 已锁定：在键盘上输入密码，或在手机上解锁',
              action: CharcoalButton(onPressed: _typePin, child: const Text('输入密码')),
            ),
          Expanded(
            child: SessionView(
              key: ValueKey(_screen),
              controller: _controller!,
              pointerMode: _screen == 'android' ? PointerMode.touch : PointerMode.trackpad,
            ),
          ),
        ],
      ),
      _Phase.asleep => CharcoalEmptyState(
        icon: CharcoalIcons.eyeClosed,
        message: 'Android 已休眠',
        actions: [CharcoalButton(variant: CharcoalButtonVariant.primary, onPressed: _wake, child: const Text('唤醒并查看'))],
      ),
      _Phase.starting => const CharcoalLoadingState(semanticLabel: '正在打开远程桌面'),
      _Phase.locked => Focus(
        focusNode: _lockFocus,
        autofocus: true,
        onKeyEvent: _lockKey,
        child: CharcoalEmptyState(
          icon: CharcoalIcons.lock,
          message: '手机已锁屏，直接在键盘上输 PIN\n${'●' * (_typing?.digits ?? 0)}\n回车解锁，退格删除',
          actions: [CharcoalButton(onPressed: _open, child: const Text('已在手机上解锁'))],
        ),
      ),
      _Phase.failed => CharcoalEmptyState(
        icon: CharcoalIcons.warnTriangle,
        message: '没有打开远程桌面：$_problem',
        actions: [CharcoalButton(variant: CharcoalButtonVariant.primary, onPressed: _open, child: const Text('再试一次'))],
      ),
    },
  );
}
