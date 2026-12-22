/// 麦克风测试 (docs/123 §6): what this computer sends up a call, measured on the chunks themselves
/// (24 kHz mono s16le, after the native side converted the microphone), and a bundled test phrase
/// that can take the microphone's place, to test computer → phone without a microphone.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// The uplink's format (§6): 24 kHz mono s16le, sent in 20 ms chunks of 960 bytes.
const uplinkSampleRate = 24000;
const uplinkChunkBytes = 960;

/// The test phrase (`say -v Tingting "测试，一，二，三，四，五。"`, 24 kHz mono s16le, 3.6 s): neutral,
/// no words a phone menu takes as a command (the earlier “转接人工…” could make a service line put the call through to a person).
const testSpeechAsset = 'assets/test_speech_24k_s16le.pcm';

/// dBFS of a 16-bit amplitude; null for silence (shown as -∞).
double? dbfs(double amplitude) => amplitude <= 0 ? null : 20 * math.log(amplitude / 32768) / math.ln10;

String formatDbfs(double? value) => value == null ? '-∞ dBFS' : '${value.toStringAsFixed(1)} dBFS';

/// Peak and RMS over windows of [windowSamples] (100 ms: ten readings a second of audio, whatever
/// the wall clock does), and counts of chunks and of chunks that are all zero.
class LevelMeter {
  LevelMeter({this.windowSamples = uplinkSampleRate ~/ 10});

  final int windowSamples;
  int chunks = 0;
  int zeroChunks = 0;

  /// Of the last full window.
  double? peakDbfs;
  double? rmsDbfs;

  int _samples = 0;
  int _peak = 0;
  double _squares = 0;

  /// Adds one chunk of s16le; true when it completed a window (new [peakDbfs] and [rmsDbfs]).
  bool add(Uint8List chunk) {
    final data = ByteData.sublistView(chunk);
    final count = chunk.length ~/ 2;
    var zero = true;
    for (var i = 0; i < count; i++) {
      final sample = data.getInt16(i * 2, Endian.little);
      if (sample == 0) continue;
      zero = false;
      if (sample.abs() > _peak) _peak = sample.abs();
      _squares += sample * sample;
    }
    chunks++;
    if (zero) zeroChunks++;
    _samples += count;
    if (_samples < windowSamples) return false;
    peakDbfs = dbfs(_peak.toDouble());
    rmsDbfs = dbfs(math.sqrt(_squares / _samples));
    _samples = 0;
    _peak = 0;
    _squares = 0;
    return true;
  }

  void reset() {
    chunks = zeroChunks = _samples = _peak = 0;
    _squares = 0;
    peakDbfs = rmsDbfs = null;
  }
}

/// [pcm] (s16le) handed out one chunk at a time in place of the microphone's chunks, so it goes
/// up at exactly the pace the microphone (or the native silence) sets. Once, or looped with
/// [gapBytes] of silence between passes.
class TestSpeech {
  TestSpeech(this.pcm, {this.gapBytes = uplinkSampleRate * 2});

  final Uint8List pcm;
  final int gapBytes;
  bool loop = false;
  int? _position;

  /// Whether the next chunk is the phrase (or the gap between loops) rather than the microphone.
  bool get playing => loop || _position != null;

  Duration get duration => Duration(microseconds: pcm.length ~/ 2 * 1000000 ~/ uplinkSampleRate);

  /// Plays the phrase once from the start (mostly useful with [loop] off).
  void playOnce() => _position = 0;

  void stop() {
    loop = false;
    _position = null;
  }

  /// The chunk to send instead of [microphone]: the same length, the phrase's next bytes (zero
  /// past its end), or [microphone] itself when nothing is playing.
  Uint8List replace(Uint8List microphone) {
    if (!playing) return microphone;
    final start = _position ?? 0;
    final out = Uint8List(microphone.length);
    if (start < pcm.length) out.setRange(0, math.min(microphone.length, pcm.length - start), pcm, start);
    final next = start + microphone.length;
    if (loop) {
      _position = next >= pcm.length + gapBytes ? 0 : next;
    } else {
      _position = next >= pcm.length ? null : next;
    }
    return out;
  }
}

/// What every uplink chunk passes through on this computer: the test phrase if it is switched
/// on, then the level meter. Shared by a call and 麦克风测试 (one audio engine, one at a time).
class UplinkDebug extends ChangeNotifier {
  UplinkDebug({required this.loadSpeech});

  /// The test phrase's bytes, read the first time it is switched on.
  final Future<Uint8List> Function() loadSpeech;
  final meter = LevelMeter();
  final _clock = Stopwatch();
  TestSpeech? _speech;

  /// 用测试语音代替麦克风 (looped).
  bool get loop => _speech?.loop ?? false;

  bool get speaking => _speech?.playing ?? false;

  /// Chunks per second since [restart]: 50 when the uplink keeps pace.
  double get chunkRate {
    final seconds = _clock.elapsedMicroseconds / 1e6;
    return seconds <= 0 ? 0 : meter.chunks / seconds;
  }

  Future<TestSpeech> _ready() async => _speech ??= TestSpeech(await loadSpeech());

  Future<void> setLoop(bool on) async {
    final speech = await _ready();
    if (on) {
      speech.loop = true;
    } else {
      speech.stop();
    }
    notifyListeners();
  }

  Future<void> playOnce() async {
    (await _ready()).playOnce();
    notifyListeners();
  }

  /// A new capture started: count from zero.
  void restart() {
    meter.reset();
    _clock
      ..reset()
      ..start();
    notifyListeners();
  }

  /// The chunk to send instead of [microphone].
  Uint8List process(Uint8List microphone) {
    final wasSpeaking = speaking;
    final out = _speech?.replace(microphone) ?? microphone;
    if (meter.add(out) || wasSpeaking != speaking) notifyListeners();
    return out;
  }
}

/// Apple's voice processing (the echo canceller) on a capture: [auto] is what a call uses.
enum VoiceProcessing { auto, on, off }

/// Inputs no sound from this Mac's speakers can reach: a virtual device (e.g. a remote-desktop
/// tool's 虚拟音频设备) or an aggregate of devices. Voice processing has no echo to cancel there,
/// and on such a virtual input it was measured to deliver nothing but zeros (2026-12-22, the Mac
/// mini's UU远程虚拟音频设备: 1689 of 1689 chunks all zero with it, real sound without).
const _noAcousticPath = {'virtual', 'aggregate'};

/// [VoiceProcessing.auto]: on for an input that can hear the speakers (built-in, USB, Bluetooth,
/// Continuity, a display's microphone, or one the system does not describe), off for a virtual or
/// aggregate one. [input] is the system's default input, which the call's engine reads.
bool voiceProcessingFor(AudioInput? input) => input == null || !_noAcousticPath.contains(input.transport);

/// The hint under the call card's 回声消除 switch, from what the capture reported
/// (NativeCallAudio.started): why it is off, or that switching failed.
String? echoCancellationHint(Map<String, Object?> started) => switch (started) {
  {'switchError': final Object error} => '切换失败，保持原样：$error',
  {'fallback': true} => '回声消除输出静音，已关闭',
  {'auto': true, 'voiceProcessing': false} => '输入是虚拟或聚合设备，默认不开',
  _ => null,
};

/// Whether [chunk] (s16le) is exactly zero throughout.
bool allZero(Uint8List chunk) => chunk.every((byte) => byte == 0);

/// The safety net under voice processing: [add] the microphone's own chunks (before the test
/// phrase replaces any) while it is on; true once, when [limit] chunks in a row (1.5 s) were
/// exactly zero. Real microphones, even quiet ones, are never exactly zero for that long.
/// [reset] after switching (the count starts over; a net that fired stays spent: no flapping).
class SilenceWatch {
  SilenceWatch({this.limit = 75});

  final int limit;
  int _zeros = 0;
  bool fired = false;

  void reset() => _zeros = 0;

  bool add(Uint8List chunk) {
    if (fired) return false;
    _zeros = allZero(chunk) ? _zeros + 1 : 0;
    if (_zeros < limit) return false;
    fired = true;
    return true;
  }
}

/// One audio input as CoreAudio lists it.
class AudioInput {
  const AudioInput({required this.name, required this.sampleRate, required this.channels, this.transport = ''});

  factory AudioInput.fromMap(Map<Object?, Object?> map) => AudioInput(
    name: map['name'] as String? ?? '',
    sampleRate: (map['sampleRate'] as num? ?? 0).toDouble(),
    channels: (map['channels'] as num? ?? 0).toInt(),
    transport: map['transport'] as String? ?? '',
  );

  final String name;
  final double sampleRate;
  final int channels;

  /// `builtIn`, `usb`, `bluetooth`, `virtual`, `aggregate`, … (CoreAudio's transport type).
  final String transport;

  String get summary => [
    '${(sampleRate / 1000).toStringAsFixed(sampleRate % 1000 == 0 ? 0 : 1)} kHz',
    '$channels 声道',
    if (transport.isNotEmpty) transport,
  ].join(' · ');
}

/// What this Mac says about its microphone (`micInfo`).
class MicrophoneInfo {
  const MicrophoneInfo({required this.authorization, this.captureDefault, this.defaultInput, this.inputs = const []});

  factory MicrophoneInfo.fromMap(Map<Object?, Object?> map) => MicrophoneInfo(
    authorization: map['authorization'] as String? ?? 'unknown',
    captureDefault: map['captureDefault'] as String?,
    defaultInput: switch (map['defaultInput']) {
      final Map<Object?, Object?> input => AudioInput.fromMap(input),
      _ => null,
    },
    inputs: [for (final input in map['inputs'] as List? ?? const []) AudioInput.fromMap(input as Map<Object?, Object?>)],
  );

  /// AVCaptureDevice's: `notDetermined`, `denied`, `restricted` or `authorized`.
  final String authorization;

  /// AVCaptureDevice.default(for: .audio): when null a call sends silence (no microphone).
  final String? captureDefault;

  /// CoreAudio's default input device.
  final AudioInput? defaultInput;
  final List<AudioInput> inputs;

  String get authorizationLabel => switch (authorization) {
    'notDetermined' => '还没问过（notDetermined）',
    'denied' => '已拒绝（denied）',
    'restricted' => '受限制（restricted）',
    'authorized' => '已允许（authorized）',
    _ => authorization,
  };
}
