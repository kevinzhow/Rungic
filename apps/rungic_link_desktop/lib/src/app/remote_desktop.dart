import 'dart:async';

import 'package:flutter/services.dart';
import 'package:remote_surface_kit/remote_surface_kit.dart';

import '../protocol/models.dart';
import '../protocol/wire.dart';

/// Opens the phone's desktop through the loopback [port] of an `RdpBridge` (docs/123 §5.4, §7).
///
/// The size and scale asked for are exactly the phone's, from `desktop.session`: the Host applies
/// what the viewer requests to the phone's own screen, and RemoteSurfaceKit's `connect()` and
/// `resize()` default the scale to 100, which would shrink the UI for the person holding the phone.
/// When the gateway could not read them it leaves them out, and any guess could change the phone's
/// screen, so nothing is opened. The client never calls `resize()`: the window only scales the picture.
///
/// The Host certificate is pinned to `certSha256`; the engine refuses a different one.
Future<void> connectDesktop(RdpSessionController controller, {required int port, required DesktopSession session}) async {
  final DesktopSession(:width, :height, :scalePercent) = session;
  if (width == null || height == null || scalePercent == null) {
    throw const LinkError('unavailable', '手机没有报告屏幕的尺寸和缩放，为了不改动手机屏幕，没有打开远程桌面');
  }
  await controller.connect(
    host: '127.0.0.1',
    port: port,
    username: session.username,
    password: session.password,
    width: width,
    height: height,
    desktopScale: scalePercent,
    certificatePin: canonicalFingerprint(session.certSha256),
  );
}

/// The phone's lock-screen PIN typed on this computer's keyboard (docs/123 §5.4 `desktop.unlock`):
/// each key goes to the phone as it is typed, one after another in order, and is not kept here,
/// only how many digits the entry holds (for the dots). Nothing here logs.
class LockScreenTyping {
  LockScreenTyping(this._send);

  final Future<Map<String, Object?>> Function(String op, Map<String, Object?> params) _send;
  Future<bool> _last = Future.value(false);

  /// Digits in the phone's entry, as far as this side knows.
  int digits = 0;

  /// The `desktop.unlock` key for a key press, or null for any other key.
  static String? keyFor(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return null;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.backspace || key == LogicalKeyboardKey.delete) return 'backspace';
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) return 'enter';
    final character = event.character;
    if (character != null && character.length == 1 && '0123456789'.contains(character)) return character;
    const numpad = [
      LogicalKeyboardKey.numpad0, LogicalKeyboardKey.numpad1, LogicalKeyboardKey.numpad2, LogicalKeyboardKey.numpad3,
      LogicalKeyboardKey.numpad4, LogicalKeyboardKey.numpad5, LogicalKeyboardKey.numpad6, LogicalKeyboardKey.numpad7,
      LogicalKeyboardKey.numpad8, LogicalKeyboardKey.numpad9,
    ];
    final digit = numpad.indexOf(key);
    return digit < 0 ? null : '$digit';
  }

  /// Sends [key] after every key before it has been answered; true once the phone is unlocked.
  Future<bool> type(String key) {
    if (key == 'enter') {
      digits = 0;
    } else if (key == 'backspace') {
      digits = digits > 0 ? digits - 1 : 0;
    } else {
      digits++;
    }
    final next = _last.then((_) => _send('desktop.unlock', {'key': key})).then((reply) => reply['locked'] == false);
    _last = next.catchError((Object _) => false);
    return next;
  }
}
