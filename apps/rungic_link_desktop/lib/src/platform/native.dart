/// The platform half (docs/123 “电脑端”): on macOS the menu-bar item, notifications, the keychain and
/// call audio of macos/Runner/RungicLinkNative.swift. Windows and Linux will answer the same
/// channel with their own tray, notifications, secret store and echo canceller.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../app/android_device.dart';
import '../protocol/identity.dart';
import '../protocol/streams.dart';

/// A press on a notification: [action] is `reply` (with [text]), `answer`, `hangup`, or the
/// system's default action (the notification itself was clicked).
class NotificationAction {
  const NotificationAction({required this.id, required this.action, this.text, this.info = const {}});

  final String id;
  final String action;
  final String? text;
  final Map<String, String> info;
}

class NativeBridge {
  NativeBridge() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'notificationAction' && call.arguments is Map) {
        final args = (call.arguments as Map).cast<String, Object?>();
        _actions.add(NotificationAction(
          id: args['id'] as String? ?? '',
          action: args['action'] as String? ?? '',
          text: args['text'] as String?,
          info: {for (final MapEntry(:key, :value) in (args['info'] as Map? ?? const {}).entries) '$key': '$value'},
        ));
      }
    });
    _android.setMethodCallHandler((call) async {
      if (call.method == 'drop' && call.arguments is Map) _drop(call.arguments as Map);
    });
  }

  static const _channel = MethodChannel('rungic_link/native');
  static const _microphone = EventChannel('rungic_link/microphone');

  /// Android's screen (macos/Runner/AndroidScreenNative.swift), apart from the rest.
  static const _android = MethodChannel('rungic_link/android');
  final _actions = StreamController<NotificationAction>.broadcast();

  Stream<NotificationAction> get notificationActions => _actions.stream;

  /// The menu-bar item: [title] beside the icon (e.g. the battery), [tooltip] on hover.
  Future<void> setStatus({required String title, required String tooltip, required bool online}) =>
      _channel.invokeMethod('status', {'title': title, 'tooltip': tooltip, 'online': online});

  Future<void> showWindow() => _channel.invokeMethod('showWindow');

  Future<void> hideWindow() => _channel.invokeMethod('hideWindow');

  /// The panel under the menu-bar item, or a large window for SMS and the remote desktop.
  Future<void> setLargeWindow(bool large) => _channel.invokeMethod('windowMode', {'large': large});

  /// [kind] `sms` (the notification offers 回复) or `call` (接听, 挂断).
  Future<void> notify({
    required String id,
    required String kind,
    required String title,
    required String body,
    Map<String, String> info = const {},
  }) => _channel.invokeMethod('notify', {'id': id, 'kind': kind, 'title': title, 'body': body, 'info': info});

  Future<void> withdraw(String id) => _channel.invokeMethod('unnotify', {'id': id});

  late final SecretStore keychain = _Keychain();

  late final CallAudioDevice callAudio = _CallAudio();

  // ---- Android's screen (docs/124 §7) ----

  final _drops = StreamController<List<String>>.broadcast();

  /// Files dropped on the window while [setDropTarget] is on: their paths.
  Stream<List<String>> get droppedFiles => _drops.stream;

  /// True while files are dragged over the window (and it accepts them).
  final dragging = ValueNotifier<bool>(false);

  void _drop(Map<Object?, Object?> args) {
    switch (args['phase']) {
      case 'enter':
        dragging.value = true;
      case 'exit':
        dragging.value = false;
      case 'files':
        dragging.value = false;
        _drops.add([...(args['paths'] as List? ?? const []).whereType<String>()]);
    }
  }

  /// Whether the window takes dragged files (only while Android's screen is on view).
  Future<void> setDropTarget(bool on) => _android.invokeMethod('dropTarget', {'on': on});

  /// While Android's picture holds the keyboard, ⌘ keys go to it before the menu bar's (docs/124 §7.2).
  Future<void> setKeyCapture(bool on) => _android.invokeMethod('keyCapture', {'on': on});

  Future<void> revealFile(String path) => _android.invokeMethod('revealFile', {'path': path});

  late final Pasteboard pasteboard = _Pasteboard();
}

/// The general pasteboard: its change count from AppKit, its text through Flutter's clipboard.
class _Pasteboard implements Pasteboard {
  @override
  Future<int> changeCount() async => await NativeBridge._android.invokeMethod<int>('pasteboardChangeCount') ?? 0;

  @override
  Future<String?> readText() async => (await Clipboard.getData(Clipboard.kTextPlain))?.text;

  @override
  Future<void> writeText(String text) => Clipboard.setData(ClipboardData(text: text));
}

class _Keychain implements SecretStore {
  static const _channel = NativeBridge._channel;

  @override
  Future<String?> read(String key) => _channel.invokeMethod<String>('keychainRead', {'key': key});

  @override
  Future<void> write(String key, String value) => _channel.invokeMethod('keychainWrite', {'key': key, 'value': value});
}

/// AVAudioEngine with voice processing (macos/Runner/CallAudioEngine.swift).
class _CallAudio implements CallAudioDevice {
  static const _channel = NativeBridge._channel;
  StreamSubscription<Object?>? _microphone;

  @override
  bool microphone = true;

  @override
  Stream<Uint8List> start() {
    final chunks = StreamController<Uint8List>();
    chunks.onListen = () async {
      try {
        final started = await _channel.invokeMapMethod<String, Object?>('audioStart');
        microphone = started?['microphone'] != false;
        _microphone = NativeBridge._microphone.receiveBroadcastStream().listen(
          (chunk) => chunks.add(chunk as Uint8List),
          onError: chunks.addError,
        );
      } on PlatformException catch (e) {
        chunks.addError(e);
        await chunks.close();
      }
    };
    chunks.onCancel = () => _microphone?.cancel();
    return chunks.stream;
  }

  @override
  void play(Uint8List pcm) => _channel.invokeMethod('audioPlay', {'pcm': pcm});

  @override
  Future<void> stop() async {
    await _microphone?.cancel();
    _microphone = null;
    await _channel.invokeMethod('audioStop');
  }
}
