/// This computer's keyboard on Android's screen (docs/124 §7.1, §7.2): the Android Emulator's
/// macOS shortcuts, ⌘ as Ctrl, characters through the Mac's input method, everything else as
/// RDP scancodes.
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:remote_surface_kit/remote_surface_kit.dart';

import 'android_device.dart';

/// A ⌘ shortcut's action other than a key.
enum AndroidCommand { rotate, paste }

/// The Android Emulator's default macOS bindings this screen takes (AOSP `external/qemu`,
/// `tool-window.cpp` `default_shortcuts`, where Qt's Ctrl is ⌘ on macOS). ⌘Z, ⌘↑/↓ (zoom) and
/// ⌘S (screenshot) stay with Android as Ctrl+Z, Ctrl+↑/↓ and Ctrl+S.
Object? emulatorShortcut(PhysicalKeyboardKey key, {required bool shift}) => switch (key) {
  PhysicalKeyboardKey.backspace => AndroidKey.back,
  PhysicalKeyboardKey.keyH when shift => AndroidKey.home,
  PhysicalKeyboardKey.keyO => AndroidKey.recents,
  PhysicalKeyboardKey.keyM => AndroidKey.menu,
  PhysicalKeyboardKey.keyP => AndroidKey.power,
  PhysicalKeyboardKey.equal || PhysicalKeyboardKey.numpadAdd => AndroidKey.volumeUp,
  PhysicalKeyboardKey.minus || PhysicalKeyboardKey.numpadSubtract => AndroidKey.volumeDown,
  PhysicalKeyboardKey.arrowLeft || PhysicalKeyboardKey.arrowRight => AndroidCommand.rotate,
  PhysicalKeyboardKey.keyV => AndroidCommand.paste,
  _ => null,
};

/// The shortcut for people, as the toolbar's tooltips show it.
const shortcutLabels = <Object, String>{
  AndroidKey.back: '⌘⌫',
  AndroidKey.home: '⌘⇧H',
  AndroidKey.recents: '⌘O',
  AndroidKey.menu: '⌘M',
  AndroidKey.power: '⌘P',
  AndroidKey.volumeUp: '⌘=',
  AndroidKey.volumeDown: '⌘-',
  AndroidCommand.rotate: '⌘← ⌘→',
};

final _metaKeys = <PhysicalKeyboardKey>{PhysicalKeyboardKey.metaLeft, PhysicalKeyboardKey.metaRight};
final _modifierKeys = <PhysicalKeyboardKey>{
  PhysicalKeyboardKey.shiftLeft, PhysicalKeyboardKey.shiftRight,
  PhysicalKeyboardKey.altLeft, PhysicalKeyboardKey.altRight,
  PhysicalKeyboardKey.controlLeft, PhysicalKeyboardKey.controlRight,
};
final _controlKeys = <PhysicalKeyboardKey>{PhysicalKeyboardKey.controlLeft, PhysicalKeyboardKey.controlRight};
final _shiftKeys = <PhysicalKeyboardKey>{PhysicalKeyboardKey.shiftLeft, PhysicalKeyboardKey.shiftRight};

/// Keys that make characters: letters, digits, punctuation, space, the keypad's digits and signs
/// (USB HID usage page 7). Without ⌘ or Ctrl they go to the input method.
bool makesCharacter(PhysicalKeyboardKey key) {
  if (key.usbHidUsage >> 16 != 0x7) return false;
  final usage = key.usbHidUsage & 0xFFFF;
  return (usage >= 0x04 && usage <= 0x27) ||          // letters, digits
      (usage >= 0x2C && usage <= 0x38) ||             // space, punctuation
      (usage >= 0x54 && usage <= 0x57) ||             // keypad / * - +
      (usage >= 0x59 && usage <= 0x63) ||             // keypad digits and point
      usage == 0x64 || usage == 0x67 || usage == 0x85 || usage == 0x87 || usage == 0x89;
}

/// Keys an on-screen keyboard sends as keys rather than text, by their meaning.
final _byMeaning = <LogicalKeyboardKey, PhysicalKeyboardKey>{
  LogicalKeyboardKey.backspace: PhysicalKeyboardKey.backspace,
  LogicalKeyboardKey.delete: PhysicalKeyboardKey.delete,
  LogicalKeyboardKey.enter: PhysicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter: PhysicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.tab: PhysicalKeyboardKey.tab,
  LogicalKeyboardKey.escape: PhysicalKeyboardKey.escape,
  LogicalKeyboardKey.arrowUp: PhysicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown: PhysicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.arrowLeft: PhysicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight: PhysicalKeyboardKey.arrowRight,
  LogicalKeyboardKey.home: PhysicalKeyboardKey.home,
  LogicalKeyboardKey.end: PhysicalKeyboardKey.end,
  LogicalKeyboardKey.pageUp: PhysicalKeyboardKey.pageUp,
  LogicalKeyboardKey.pageDown: PhysicalKeyboardKey.pageDown,
};

/// The key on a USB keyboard. Flutter on Android names a key without a scan code (an input
/// method's Backspace or Enter, `adb shell input keyevent`) in its Android plane, which has no
/// scancode; such keys are taken by what they mean.
PhysicalKeyboardKey usbKey(KeyEvent event) {
  final key = event.physicalKey;
  if (key.usbHidUsage >> 16 == 0x7) return key;
  return _byMeaning[event.logicalKey] ?? key;
}

/// A key whose release must not reach the phone (a shortcut handled on press).
const _swallowed = Object();

/// Turns key events on Android's screen into what the phone gets. Pure: the widget feeds it
/// events and whether the input method is composing; it calls back [scancode], [androidKey] and
/// [command]. Modifiers are pressed on the phone only when a key that needs them goes out
/// (“lazy”), so Shift alone, ⌘ alone or an input-method switch sends nothing.
class AndroidKeyboard {
  AndroidKeyboard({required this.scancode, required this.androidKey, required this.command});

  final void Function(int code, bool down) scancode;
  final void Function(AndroidKey key, bool down) androidKey;
  final void Function(AndroidCommand command) command;

  final _held = <PhysicalKeyboardKey, Object>{};
  final _meta = <PhysicalKeyboardKey>{};
  final _modifiers = <PhysicalKeyboardKey>{};
  final _modifiersSent = <PhysicalKeyboardKey>{};
  final _viaMeta = <PhysicalKeyboardKey>{};
  bool _controlForMeta = false;

  /// [composing]: the input method has marked text, so every key is its own. [textInput]: an
  /// input method is attached, so character keys go to it and come back as committed text.
  KeyEventResult handle(KeyEvent event, {bool composing = false, bool textInput = true}) {
    final key = usbKey(event);
    if (event is KeyUpEvent) return _release(key);
    if (_metaKeys.contains(key)) {
      _meta.add(key);
      return KeyEventResult.handled;
    }
    if (composing) return KeyEventResult.ignored;
    if (_modifierKeys.contains(key)) {
      _modifiers.add(key);
      return KeyEventResult.handled;
    }
    if (key == PhysicalKeyboardKey.capsLock && textInput) return KeyEventResult.ignored;
    final repeat = event is KeyRepeatEvent;
    if (_meta.isNotEmpty || _held[key] is AndroidKey || identical(_held[key], _swallowed)) {
      final shortcut = _held[key] ?? emulatorShortcut(key, shift: _modifiers.any(_shiftKeys.contains));
      switch (shortcut) {
        case final AndroidKey androidKey:
          _held[key] = androidKey;
          this.androidKey(androidKey, true);
          return KeyEventResult.handled;
        case final AndroidCommand command:
          _held[key] = _swallowed;
          if (!repeat) this.command(command);
          return KeyEventResult.handled;
        case _swallowed:
          return KeyEventResult.handled;
      }
      if (_meta.isNotEmpty) return _send(key, viaMeta: true);
    }
    if (textInput && makesCharacter(key) && !_modifiers.any(_controlKeys.contains)) {
      return KeyEventResult.ignored;
    }
    return _send(key);
  }

  KeyEventResult _send(PhysicalKeyboardKey key, {bool viaMeta = false}) {
    final code = scancodeFor(key);
    if (code == null) return KeyEventResult.ignored;
    if (viaMeta && !_controlForMeta) {
      _controlForMeta = true;
      scancode(Scancodes.controlLeft, true);
    }
    for (final modifier in _modifiers.difference(_modifiersSent)) {
      final modifierCode = scancodeFor(modifier);
      if (modifierCode == null) continue;
      _modifiersSent.add(modifier);
      scancode(modifierCode, true);
    }
    _held[key] = code;
    if (viaMeta) _viaMeta.add(key);
    scancode(code, true);
    return KeyEventResult.handled;
  }

  KeyEventResult _release(PhysicalKeyboardKey key) {
    if (_meta.remove(key)) {
      if (_meta.isEmpty) _releaseMeta();
      return KeyEventResult.handled;
    }
    if (_modifiers.remove(key)) {
      if (_modifiersSent.remove(key)) scancode(scancodeFor(key)!, false);
      return KeyEventResult.handled;
    }
    switch (_held.remove(key)) {
      case final int code:
        _viaMeta.remove(key);
        scancode(code, false);
      case final AndroidKey androidKey:
        this.androidKey(androidKey, false);
      case null:
        return KeyEventResult.ignored;           // it went to the input method
    }
    return KeyEventResult.handled;
  }

  /// ⌘ is up: the keys pressed with it are let go too. macOS may never deliver the key-up of a
  /// key pressed with ⌘, and a lost release would leave Power or Ctrl+C held on the phone.
  void _releaseMeta() {
    for (final entry in [..._held.entries]) {
      final held = entry.value;
      if (held is AndroidKey) {
        _held.remove(entry.key);
        androidKey(held, false);
      } else if (held is int && _viaMeta.contains(entry.key)) {
        _held.remove(entry.key);
        scancode(held, false);
      }
    }
    _viaMeta.clear();
    if (_controlForMeta) {
      _controlForMeta = false;
      scancode(Scancodes.controlLeft, false);
    }
  }

  /// Focus left the picture: every key still down on the phone is let go.
  void releaseAll() {
    for (final held in _held.values) {
      switch (held) {
        case final int code:
          scancode(code, false);
        case final AndroidKey androidKey:
          this.androidKey(androidKey, false);
      }
    }
    for (final modifier in _modifiersSent) {
      scancode(scancodeFor(modifier)!, false);
    }
    if (_controlForMeta) scancode(Scancodes.controlLeft, false);
    _held.clear();
    _meta.clear();
    _modifiers.clear();
    _modifiersSent.clear();
    _viaMeta.clear();
    _controlForMeta = false;
  }
}
