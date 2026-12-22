/// The platform half (docs/123 “电脑端”): on macOS the menu-bar item, notifications, the keychain and
/// call audio of macos/Runner/RungicLinkNative.swift. Windows and Linux will answer the same
/// channel with their own tray, notifications, secret store and echo canceller.
library;

import 'dart:async';

import 'package:flutter/services.dart';

import '../app/audio_debug.dart';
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
  }

  static const _channel = MethodChannel('rungic_link/native');
  static const _microphone = EventChannel('rungic_link/microphone');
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

  late final NativeCallAudio callAudio = NativeCallAudio();

  /// 麦克风测试: the microphone permission, AVCaptureDevice's default and CoreAudio's inputs.
  Future<MicrophoneInfo> microphoneInfo() async =>
      MicrophoneInfo.fromMap(await _channel.invokeMapMethod<Object?, Object?>('micInfo') ?? const {});

  /// Asks for the microphone (the system asks only while it is `notDetermined`); true if allowed.
  Future<bool> requestMicrophone() async => await _channel.invokeMethod<bool>('micRequestAccess') ?? false;

  /// System Settings › Privacy & Security › Microphone.
  Future<void> openMicrophoneSettings() => _channel.invokeMethod('micOpenSettings');
}

class _Keychain implements SecretStore {
  static const _channel = NativeBridge._channel;

  @override
  Future<String?> read(String key) => _channel.invokeMethod<String>('keychainRead', {'key': key});

  @override
  Future<void> write(String key, String value) => _channel.invokeMethod('keychainWrite', {'key': key, 'value': value});
}

/// AVAudioEngine with voice processing (macos/Runner/CallAudioEngine.swift). Every uplink chunk
/// passes through [debug] (the test phrase, the level meter), for a call and 麦克风测试 alike.
class NativeCallAudio implements CallAudioDevice {
  static const _channel = NativeBridge._channel;
  StreamSubscription<Object?>? _microphone;
  StreamController<Uint8List>? _chunks;

  final debug = UplinkDebug(loadSpeech: () async {
    final data = await rootBundle.load(testSpeechAsset);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  });

  @override
  bool microphone = true;

  /// What the last start reported: `reason` (`noDevice`, `denied`) when there is no microphone,
  /// the `device` and `format` the engine captures from, `voiceProcessing`.
  Map<String, Object?> started = const {};

  @override
  Stream<Uint8List> start() => capture();

  /// [start], the call's own capture path; 麦克风测试 can turn [voiceProcessing] (Apple's echo
  /// canceller) off to compare.
  ///
  /// One capture at a time (one engine, one event channel): a new one ends the previous one's
  /// stream first, so a call taking over from 麦克风测试 keeps its microphone.
  Stream<Uint8List> capture({bool voiceProcessing = true}) {
    final chunks = StreamController<Uint8List>();
    chunks.onListen = () async {
      final previous = _chunks;
      _chunks = chunks;
      await _microphone?.cancel();
      _microphone = null;
      if (previous != null && !previous.isClosed) unawaited(previous.close());
      started = const {};
      try {
        started = await _channel.invokeMapMethod<String, Object?>('audioStart', {'voiceProcessing': voiceProcessing}) ?? const {};
        microphone = started['microphone'] != false;
        debug.restart();
        _microphone = NativeBridge._microphone.receiveBroadcastStream().listen(
          (chunk) => chunks.add(debug.process(chunk as Uint8List)),
          onError: chunks.addError,
        );
      } on PlatformException catch (e) {
        chunks.addError(e);
        await chunks.close();
      }
    };
    chunks.onCancel = () async {
      if (!identical(_chunks, chunks)) return;       // already replaced by a newer capture
      _chunks = null;
      await _microphone?.cancel();
      _microphone = null;
    };
    return chunks.stream;
  }

  @override
  void play(Uint8List pcm) => _channel.invokeMethod('audioPlay', {'pcm': pcm});

  @override
  Future<void> stop() async {
    _chunks = null;
    await _microphone?.cancel();
    _microphone = null;
    await _channel.invokeMethod('audioStop');
  }
}
