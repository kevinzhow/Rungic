/// The platform half (docs/123 “电脑端”): on macOS the menu-bar item, notifications, the keychain and
/// call audio of macos/Runner/RungicLinkNative.swift; on iOS ios/Runner/RungicLinkNative.swift with
/// CallKit. The keychain, notifications and call audio are Swift both share
/// (packages/rungic_link_native). Windows and Linux will answer the same channel with their own
/// tray, notifications, secret store and echo canceller.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../app/audio_debug.dart';
import '../app/android_device.dart';
import '../protocol/identity.dart';
import '../protocol/models.dart';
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

/// From the iOS push half (ios/Runner/LinkPush.swift, docs/125 §5).
class PushEvent {
  const PushEvent.changed() : wake = false, call = '', seq = 0;
  const PushEvent.wake({required this.call, required this.seq}) : wake = true;

  /// A VoIP push announced [call] (already on CallKit's screen); otherwise a token changed.
  final bool wake;
  final String call;

  /// The push's number, for [NativeBridge.reportCalls]' `seen`.
  final int seq;
}

/// What keeps the link up in the background (NativeBridge.backgroundInfo).
class BackgroundInfo {
  const BackgroundInfo({required this.batteryExempt, required this.prompted, this.autostart});

  factory BackgroundInfo.fromMap(Map<Object?, Object?> map) => BackgroundInfo(
    batteryExempt: map['batteryExempt'] == true,
    prompted: map['prompted'] == true,
    autostart: map['autostart'] as String?,
  );

  /// Left out of battery optimisation (Doze does not cut its network).
  final bool batteryExempt;

  /// The one-time question was asked.
  final bool prompted;

  /// Where this maker's own autostart switch is, in plain words; null when the maker has none known.
  final String? autostart;
}

class NativeBridge {
  NativeBridge() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'notificationAction' && call.arguments is Map) {
        final args = (call.arguments as Map).cast<String, Object?>();
        _actions.add(NotificationAction(
          id: args['id'] as String? ?? '',
          action: switch (args['action'] as String? ?? '') {
            // A click on the notification itself: macOS's name for it, Android's is `open`.
            'com.apple.UNNotificationDefaultActionIdentifier' => 'open',
            final action => action,
          },
          text: args['text'] as String?,
          info: {for (final MapEntry(:key, :value) in (args['info'] as Map? ?? const {}).entries) '$key': '$value'},
        ));
      } else if (call.method == 'windowHidden') {
        _hidden.add(null);
      } else if (call.method == 'pushChanged') {
        _push.add(const PushEvent.changed());
      } else if (call.method == 'pushWake' && call.arguments is Map) {
        final args = call.arguments as Map;
        _push.add(PushEvent.wake(call: args['call'] as String? ?? '', seq: args['seq'] as int? ?? 0));
      } else if (call.method == 'pushAway' && call.arguments is Map) {
        final away = (call.arguments as Map)['away'] == true;
        await Future.wait([for (final told in pushAway.toList()) told(away)]);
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

  final _hidden = StreamController<void>.broadcast();

  /// The window was closed (hidden: the app stays in the menu bar).
  Stream<void> get windowHidden => _hidden.stream;

  final _push = StreamController<PushEvent>.broadcast();

  /// iOS (docs/125 §5): a push token arrived or changed, or a VoIP push announced a call.
  Stream<PushEvent> get pushEvents => _push.stream;

  /// iOS: the app went to the background (true) or came back; the native half waits for the
  /// returned futures (iOS gives it a few seconds). One for each paired phone's [PushRegistration].
  final pushAway = <Future<void> Function(bool away)>{};

  /// iOS: the newest VoIP push so far, or null. A push that launched the app is sent before Flutter
  /// listens and its [pushEvents] wake is lost, so [PushRegistration] asks once at start.
  Future<PushEvent?> lastWake() async {
    try {
      final wake = await _channel.invokeMethod<Map<Object?, Object?>>('pushWoken');
      if (wake == null) return null;
      return PushEvent.wake(call: wake['call'] as String? ?? '', seq: wake['seq'] as int? ?? 0);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// iOS: what `push.register` carries for [device] (this app's identity id): the tokens, topic,
  /// environment, sealing key and whether the app is in the background; null before there is a
  /// token, and where there are no pushes.
  Future<Map<String, Object?>?> pushInfo(String device) async {
    try {
      final info = await _channel.invokeMethod<Map<Object?, Object?>>('pushInfo', {'device': device});
      return info?.cast<String, Object?>();
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// The menu-bar item: [title] beside the icon (e.g. the battery), [tooltip] on hover. On Android
  /// the ongoing notification, shown (and the link kept alive) while a phone is [paired].
  Future<void> setStatus({required String title, required String tooltip, required bool online, bool paired = true}) =>
      _channel.invokeMethod('status', {'title': title, 'tooltip': tooltip, 'online': online, 'paired': paired});

  /// The name people know this device by, as the platform keeps it (Android's device name); null
  /// where the native half has none to give (macOS: the host name is used).
  Future<String?> deviceName() async {
    try {
      return await _channel.invokeMethod<String>('deviceName');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<void> showWindow() => _channel.invokeMethod('showWindow');

  Future<void> hideWindow() => _channel.invokeMethod('hideWindow');

  /// The panel under the menu-bar item, or the main window (sidebar and pages, resizable).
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

  /// The phone's live calls for the system's call screen (iOS CallKit, LinkCapabilities.systemCallUi);
  /// [here]: the calls whose sound is on this device. Its buttons come back as [notificationActions]
  /// (`answer`, `hangup`, `dtmf` with the key in `text`). [online]: the link is up. [seen]: the
  /// newest [PushEvent.wake] the list was asked for after (a pushed call missing from an older list
  /// is not over). [phones]: with several phones paired, the name of the phone each call is on, by
  /// id (Android's call notification says it).
  Future<void> reportCalls(List<Call> calls, {required Set<String> here, bool online = true, int seen = 0,
                           Map<String, String> phones = const {}}) =>
      _channel.invokeMethod('calls', {
    'online': online,
    'seen': seen,
    'calls': [
      for (final call in calls.where((c) => c.live))
        {
          'id': call.id,
          'number': call.number,
          'state': call.state.name,
          'incoming': call.direction != CallDirection.outgoing,
          'here': here.contains(call.id),
          'phone': ?phones[call.id],
        },
    ],
  });

  // ---- Staying connected in the background (Android, LinkCapabilities.backgroundCare) ----

  /// Battery optimisation, whether the one-time question was asked, and where the maker's
  /// autostart switch is (android/…/BackgroundCare.kt); null where the native half has none.
  Future<BackgroundInfo?> backgroundInfo() async {
    try {
      final info = await _channel.invokeMethod<Map<Object?, Object?>>('backgroundInfo');
      return info == null ? null : BackgroundInfo.fromMap(info);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// The system's dialog that lets Link run without battery optimisation; false when nothing opened.
  Future<bool> askBatteryExemption() async => await _channel.invokeMethod<bool>('backgroundAsk') ?? false;

  /// The one-time question has been asked (answered or not): not asked again.
  Future<void> markBackgroundPrompted() => _channel.invokeMethod('backgroundPrompted');

  /// This app's page in the system settings (where makers keep their autostart switches).
  Future<void> openAppSettings() => _channel.invokeMethod('openAppSettings');

  /// The middle of the screen's left and right edges goes to the remote desktop's picture ([on]) or
  /// back to the system's back gesture (docs/123 “边到边”). DesktopPage asks the same on every
  /// platform; only Android's half answers (a system edge gesture over the app's touches), and where
  /// nothing answers nothing changes.
  Future<void> pictureTakesEdges(bool on) async {
    try {
      await _channel.invokeMethod<void>('edgeGestures', {'picture': on});
    } on MissingPluginException {
      // No system edge gesture to hold back here.
    }
  }

  late final SecretStore keychain = _Keychain();

  late final NativeCallAudio callAudio = NativeCallAudio();

  /// 麦克风测试: the microphone permission, AVCaptureDevice's default and CoreAudio's inputs.
  Future<MicrophoneInfo> microphoneInfo() => NativeCallAudio.microphoneInfo();

  /// Asks for the microphone (the system asks only while it is `notDetermined`); true if allowed.
  Future<bool> requestMicrophone() async => await _channel.invokeMethod<bool>('micRequestAccess') ?? false;

  /// System Settings › Privacy & Security › Microphone.
  Future<void> openMicrophoneSettings() => _channel.invokeMethod('micOpenSettings');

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

/// AVAudioEngine with voice processing (macos/Runner/CallAudioEngine.swift). Every uplink chunk
/// passes through [debug] (the test phrase, the level meter), for a call and 麦克风测试 alike.
/// Notifies when [started] changes (a capture started, or voice processing was dropped).
class NativeCallAudio extends ChangeNotifier implements CallAudioDevice {
  static const _channel = NativeBridge._channel;
  StreamSubscription<Object?>? _microphone;
  StreamController<Uint8List>? _chunks;

  /// The current capture's safety net (automatic captures only, see [capture]).
  SilenceWatch? _watch;

  final debug = UplinkDebug(loadSpeech: () async {
    final data = await rootBundle.load(testSpeechAsset);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  });

  static Future<MicrophoneInfo> microphoneInfo() async =>
      MicrophoneInfo.fromMap(await _channel.invokeMapMethod<Object?, Object?>('micInfo') ?? const {});

  @override
  bool microphone = true;

  /// What the current capture reported: `reason` (`noDevice`, `denied`) when there is no
  /// microphone; the `device` and `format` the engine captures from; whether `voiceProcessing` is
  /// on, whether that was chosen `auto`matically, and `fallback` once it was dropped because it
  /// delivered only silence.
  Map<String, Object?> started = const {};

  @override
  Stream<Uint8List> start() => capture();

  /// [start], the call's own capture path. [VoiceProcessing.auto] (a call) decides on the
  /// system's default input ([voiceProcessingFor]); the call card's switch changes it later
  /// ([setVoiceProcessing]). Whenever voice processing is on and delivers only zeros for 1.5 s it
  /// is switched off, at most once per capture. 麦克风测试 can force it on or off to compare (no
  /// safety net then).
  ///
  /// [pinInput] (麦克风测试's experiment, `before` or `after` enabling voice processing) binds the
  /// engine's input to the system's default input explicitly; `started['diagnostics']` then shows
  /// what the I/O units are bound to.
  ///
  /// One capture at a time (one engine, one event channel): a new one ends the previous one's
  /// stream first, so a call taking over from 麦克风测试 keeps its microphone.
  Stream<Uint8List> capture({VoiceProcessing voiceProcessing = VoiceProcessing.auto, String? pinInput}) {
    final chunks = StreamController<Uint8List>();
    chunks.onListen = () async {
      final previous = _chunks;
      _chunks = chunks;
      await _microphone?.cancel();
      _microphone = null;
      if (previous != null && !previous.isClosed) unawaited(previous.close());
      started = const {};
      speaker = false;
      try {
        final auto = voiceProcessing == VoiceProcessing.auto;
        final on = switch (voiceProcessing) {
          VoiceProcessing.on => true,
          VoiceProcessing.off => false,
          VoiceProcessing.auto => await _autoVoiceProcessing(),
        };
        final reply = await _channel.invokeMapMethod<String, Object?>('audioStart', {'voiceProcessing': on, 'pinInput': ?pinInput});
        started = {...?reply, 'auto': auto};
        microphone = started['microphone'] != false;
        debug.restart();
        notifyListeners();
        final watch = _watch = auto ? SilenceWatch() : null;
        _microphone = NativeBridge._microphone.receiveBroadcastStream().listen(
          (chunk) {
            final raw = chunk as Uint8List;
            if (watch != null && started['voiceProcessing'] == true && watch.add(raw)) {
              unawaited(setVoiceProcessing(false, fallback: true));
            }
            chunks.add(debug.process(raw));
          },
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

  Future<bool> _autoVoiceProcessing() async {
    try {
      return voiceProcessingFor((await microphoneInfo()).defaultInput);
    } on PlatformException {
      return true;
    }
  }

  /// The call card's 回声消除 switch: the engine restarts the microphone with voice processing
  /// [on] (or off), the call and its stream going on; [fallback] when the safety net did it.
  /// Without a microphone there is nothing to switch. If the engine cannot start with the new
  /// setting it keeps the old one and [started] carries the `switchError`; the call goes on.
  Future<void> setVoiceProcessing(bool on, {bool fallback = false}) async {
    final chunks = _chunks;
    if (chunks == null || !microphone) return;
    try {
      final reply = await _channel.invokeMapMethod<String, Object?>('audioSetVoiceProcessing', {'on': on});
      if (!identical(_chunks, chunks)) return;
      _watch?.reset();
      started = {...started, ...?reply, 'auto': false, 'fallback': fallback}..remove('switchError');
      notifyListeners();
    } on PlatformException catch (e) {
      if (!identical(_chunks, chunks)) return;
      started = {...started, 'switchError': e.message ?? e.code};
      notifyListeners();
    }
  }

  /// The call's sound on the loudspeaker rather than the earpiece (a phone or tablet:
  /// LinkCapabilities.speakerChoice). Starts off with every capture.
  bool speaker = false;

  Future<void> setSpeaker(bool on) async {
    speaker = await _channel.invokeMethod<bool>('audioSpeaker', {'on': on}) ?? on;
    notifyListeners();
  }

  @override
  Future<int?> play(Uint8List pcm) => _channel.invokeMethod<int>('audioPlay', {'pcm': pcm});

  @override
  Future<Map<String, Object?>> stats() async =>
      await _channel.invokeMapMethod<String, Object?>('audioStats') ?? const {};

  @override
  Future<void> stop() async {
    _chunks = null;
    _watch = null;
    await _microphone?.cancel();
    _microphone = null;
    await _channel.invokeMethod('audioStop');
  }
}
