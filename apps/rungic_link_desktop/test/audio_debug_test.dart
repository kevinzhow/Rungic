import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/audio_debug.dart';
import 'package:rungic_link_desktop/src/platform/native.dart';

/// [count] samples of s16le from [sample].
Uint8List pcm(int count, int Function(int i) sample) {
  final data = ByteData(count * 2);
  for (var i = 0; i < count; i++) {
    data.setInt16(i * 2, sample(i), Endian.little);
  }
  return data.buffer.asUint8List();
}

Uint8List constant(int value) => pcm(uplinkChunkBytes ~/ 2, (_) => value);

void main() {
  // covers: desktop.rungic-link-mac/E6
  test('dBFS is relative to 16-bit full scale and silence is -∞', () {
    expect(dbfs(32768), 0);
    expect(dbfs(16384), closeTo(-6.02, 0.01));
    expect(dbfs(0), isNull);
    expect(formatDbfs(null), '-∞ dBFS');
    expect(formatDbfs(-12.345), '-12.3 dBFS');
  });

  // covers: desktop.rungic-link-mac/E6
  test('the meter reads peak and RMS once per 100 ms of audio and counts all-zero chunks', () {
    final meter = LevelMeter();
    // A full-cycle sine at 1/10 of full scale: peak -20 dBFS, RMS 3 dB lower.
    final sine = pcm(2400, (i) => (3276.8 * math.sin(2 * math.pi * i / 48)).round());
    final readings = [
      for (var offset = 0; offset < sine.length; offset += uplinkChunkBytes)
        meter.add(Uint8List.sublistView(sine, offset, offset + uplinkChunkBytes)),
    ];
    expect(readings, [false, false, false, false, true]);
    expect(meter.peakDbfs, closeTo(-20, 0.01));
    expect(meter.rmsDbfs, closeTo(-23.01, 0.02));
    expect(meter.zeroChunks, 0);

    for (var i = 0; i < 5; i++) {
      meter.add(constant(0));
    }
    expect(meter.peakDbfs, isNull);
    expect(meter.rmsDbfs, isNull);
    expect(meter.chunks, 10);
    expect(meter.zeroChunks, 5);

    meter.add(constant(-32768));
    expect(meter.zeroChunks, 5);
    meter.reset();
    expect((meter.chunks, meter.zeroChunks, meter.peakDbfs), (0, 0, null));
  });

  // covers: desktop.rungic-link-mac/E6
  test('the test phrase replaces microphone chunks one for one, once, then hands back the microphone', () {
    final phrase = pcm(1000, (i) => i + 1);           // 2000 bytes: two full chunks and a part
    final speech = TestSpeech(phrase);
    final mic = constant(7);
    expect(identical(speech.replace(mic), mic), isTrue);

    speech.playOnce();
    final first = speech.replace(mic);
    final second = speech.replace(mic);
    final third = speech.replace(mic);
    expect(first, phrase.sublist(0, 960));
    expect(second, phrase.sublist(960, 1920));
    expect(third.length, uplinkChunkBytes);
    expect(third.sublist(0, 80), phrase.sublist(1920));
    expect(third.sublist(80).every((b) => b == 0), isTrue);
    expect(speech.playing, isFalse);
    expect(identical(speech.replace(mic), mic), isTrue);
    expect(TestSpeech(pcm(24000, (_) => 0)).duration, const Duration(seconds: 1));
  });

  // covers: desktop.rungic-link-mac/E6
  test('looped, the phrase repeats after a silent gap until switched off', () {
    final phrase = pcm(480, (_) => 5);                 // exactly one chunk
    final speech = TestSpeech(phrase, gapBytes: uplinkChunkBytes)..loop = true;
    final mic = constant(7);
    final out = [for (var i = 0; i < 5; i++) speech.replace(mic)];
    expect(out[0], phrase);
    expect([for (final chunk in out) chunk[0]], [5, 0, 5, 0, 5]);
    expect(out[1].every((b) => b == 0), isTrue);
    speech.stop();
    expect(identical(speech.replace(mic), mic), isTrue);
  });

  // covers: desktop.rungic-link-mac/E6
  test('every uplink chunk goes through the phrase switch and the meter; the phrase is loaded once', () async {
    var loads = 0;
    final debug = UplinkDebug(loadSpeech: () async {
      loads++;
      return pcm(480, (_) => 1000);
    });
    var notified = 0;
    debug.addListener(() => notified++);
    debug.restart();
    final mic = constant(0);
    expect(identical(debug.process(mic), mic), isTrue);

    await debug.setLoop(true);
    expect(debug.loop, isTrue);
    expect(debug.process(mic)[0], 1000 & 0xff);
    await debug.setLoop(false);
    await debug.playOnce();
    expect(loads, 1);
    expect(debug.speaking, isTrue);
    final before = notified;
    debug.process(mic);                                // the phrase's last chunk: no longer speaking
    expect(debug.speaking, isFalse);
    expect(notified, greaterThan(before));
    for (var i = 0; i < 2; i++) {
      debug.process(mic);
    }
    expect(debug.meter.chunks, 5);
    expect(debug.meter.zeroChunks, 3);
    expect(debug.meter.peakDbfs, closeTo(dbfs(1000)!, 0.001));
  });

  // covers: desktop.rungic-link-mac/E6
  test('the microphone report reads what the native side sends, missing parts included', () {
    final info = MicrophoneInfo.fromMap({
      'authorization': 'denied',
      'captureDefault': null,
      'defaultInput': {'name': 'UU远程虚拟音频设备', 'sampleRate': 48000.0, 'channels': 2, 'transport': 'virtual'},
      'inputs': [
        {'name': 'UU远程虚拟音频设备', 'sampleRate': 48000.0, 'channels': 2, 'transport': 'virtual'},
        {'name': 'USB Mic', 'sampleRate': 44100, 'channels': 1, 'transport': 'usb'},
      ],
    });
    expect(info.authorizationLabel, '已拒绝（denied）');
    expect(info.captureDefault, isNull);
    expect(info.defaultInput!.summary, '48 kHz · 2 声道 · virtual');
    expect(info.inputs[1].summary, '44.1 kHz · 1 声道 · usb');
    expect(MicrophoneInfo.fromMap(const {}).inputs, isEmpty);
  });

  // covers: desktop.rungic-link-mac/E6
  test('the bundled test phrase is 24 kHz mono s16le speech of a few seconds', () {
    final bytes = File(testSpeechAsset).readAsBytesSync();
    expect(bytes.length.isEven, isTrue);
    final speech = TestSpeech(bytes);
    expect(speech.duration.inMilliseconds, inInclusiveRange(2000, 6000));
    final meter = LevelMeter(windowSamples: bytes.length ~/ 2)..add(bytes);
    expect(meter.peakDbfs, greaterThan(-12));
  });

  group('NativeCallAudio', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const native = MethodChannel('rungic_link/native');
    const microphone = EventChannel('rungic_link/microphone');
    late List<String> calls;
    late MockStreamHandlerEventSink? sink;
    late String transport;                              // of the default input micInfo reports
    late bool switchFails;

    setUp(() {
      calls = [];
      sink = null;
      transport = 'builtIn';
      switchFails = false;
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(native, (call) async {
        calls.add('${call.method} ${call.arguments ?? ''}'.trim());
        return switch (call.method) {
          'micInfo' => {
            'authorization': 'authorized',
            'defaultInput': {'name': 'input', 'sampleRate': 48000.0, 'channels': 2, 'transport': transport},
          },
          'audioStart' => {'microphone': true, 'voiceProcessing': (call.arguments as Map)['voiceProcessing'], 'device': 'Mac mini Speakers'},
          'audioSetVoiceProcessing' when switchFails => throw PlatformException(code: 'audio', message: 'VPIO failed'),
          'audioSetVoiceProcessing' => {
            'microphone': true,
            'voiceProcessing': (call.arguments as Map)['on'],
            'device': (call.arguments as Map)['on'] == true ? 'Mac mini Speakers' : 'CADefaultDeviceAggregate',
          },
          _ => null,
        };
      });
      messenger.setMockStreamHandler(microphone, MockStreamHandler.inline(
        onListen: (_, events) {
          calls.add('listen');
          sink = events;
        },
        onCancel: (_) => calls.add('cancel'),
      ));
    });

    // covers: desktop.rungic-link-mac/E6
    test('麦克风测试 asks for the capture without voice processing and meters what it hands on', () async {
      final audio = NativeCallAudio();
      final got = <Uint8List>[];
      final subscription = audio.capture(voiceProcessing: VoiceProcessing.off).listen(got.add);
      await pumpEventQueue();
      expect(calls, ['audioStart {voiceProcessing: false}', 'listen']);
      expect(audio.started['voiceProcessing'], isFalse);
      sink!.success(constant(0));
      await pumpEventQueue();
      expect(got, hasLength(1));
      expect(audio.debug.meter.zeroChunks, 1);
      await subscription.cancel();
      await audio.stop();
      expect(calls.sublist(2), ['cancel', 'audioStop']);
    });

    // covers: desktop.rungic-link-mac/E6
    test('a call taking over from 麦克风测试 ends the test stream and keeps its own microphone', () async {
      final audio = NativeCallAudio();
      var testDone = false;
      final test = audio.capture(voiceProcessing: VoiceProcessing.off).listen((_) {}, onDone: () => testDone = true);
      await pumpEventQueue();
      final got = <Uint8List>[];
      audio.start().listen(got.add);
      await pumpEventQueue();
      expect(testDone, isTrue);
      expect(calls, ['audioStart {voiceProcessing: false}', 'listen', 'cancel', 'micInfo', 'audioStart {voiceProcessing: true}', 'listen']);
      await test.cancel();                               // the test page letting go afterwards
      await pumpEventQueue();
      expect(calls.last, 'listen');
      sink!.success(constant(3));
      await pumpEventQueue();
      expect(got, hasLength(1));
    });

    // covers: desktop.rungic-link-mac/E5
    test('a call on a virtual input captures without voice processing and has no safety net to trip', () async {
      transport = 'virtual';
      final audio = NativeCallAudio();
      audio.start().listen((_) {});
      await pumpEventQueue();
      expect(calls, ['micInfo', 'audioStart {voiceProcessing: false}', 'listen']);
      expect(audio.started['auto'], isTrue);
      for (var i = 0; i < 100; i++) {
        sink!.success(constant(0));
      }
      await pumpEventQueue();
      expect(calls, isNot(contains('audioSetVoiceProcessing {on: false}')));
    });

    // covers: desktop.rungic-link-mac/E5
    test('voice processing that gives only zeros for 1.5 s is dropped once, and the call is told', () async {
      final audio = NativeCallAudio();
      var told = 0;
      audio.addListener(() => told++);
      final got = <Uint8List>[];
      audio.start().listen(got.add);
      await pumpEventQueue();
      expect(calls, ['micInfo', 'audioStart {voiceProcessing: true}', 'listen']);
      final before = told;
      for (var i = 0; i < 74; i++) {
        sink!.success(constant(0));
      }
      await pumpEventQueue();
      expect(calls, isNot(contains('audioSetVoiceProcessing {on: false}')));
      sink!.success(constant(0));
      await pumpEventQueue();
      expect(calls.where((c) => c == 'audioSetVoiceProcessing {on: false}'), hasLength(1));
      expect(audio.started, containsPair('fallback', true));
      expect(audio.started, containsPair('voiceProcessing', false));
      expect(audio.started, containsPair('device', 'CADefaultDeviceAggregate'));
      expect(told, greaterThan(before));
      for (var i = 0; i < 200; i++) {
        sink!.success(constant(0));                      // still silent: no flapping
      }
      await pumpEventQueue();
      expect(calls.where((c) => c == 'audioSetVoiceProcessing {on: false}'), hasLength(1));
      expect(got, hasLength(275));                       // no chunk lost on the way
    });

    // covers: desktop.rungic-link-mac/E5
    test('the call card switch flips voice processing mid-call; the safety net still fires at most once', () async {
      transport = 'virtual';
      final audio = NativeCallAudio();
      final got = <Uint8List>[];
      var done = false;
      audio.start().listen(got.add, onDone: () => done = true);
      await pumpEventQueue();
      expect(audio.started['voiceProcessing'], isFalse);
      expect(echoCancellationHint(audio.started), '输入是虚拟或聚合设备，默认不开');

      await audio.setVoiceProcessing(true);
      expect(calls.last, 'audioSetVoiceProcessing {on: true}');
      expect(audio.started, containsPair('voiceProcessing', true));
      expect(echoCancellationHint(audio.started), isNull);
      for (var i = 0; i < 75; i++) {
        sink!.success(constant(0));
      }
      await pumpEventQueue();
      expect(calls.last, 'audioSetVoiceProcessing {on: false}');
      expect(echoCancellationHint(audio.started), '回声消除输出静音，已关闭');

      await audio.setVoiceProcessing(true);             // the user insists: no flapping back
      for (var i = 0; i < 200; i++) {
        sink!.success(constant(0));
      }
      await pumpEventQueue();
      expect(calls.last, 'audioSetVoiceProcessing {on: true}');
      expect(audio.started['voiceProcessing'], isTrue);
      expect((got.length, done), (275, false));         // the call's stream went on throughout
      expect(calls.where((c) => c == 'audioStop'), isEmpty);
    });

    // covers: desktop.rungic-link-mac/E5
    test('a switch the engine cannot make keeps the old setting and the call', () async {
      final audio = NativeCallAudio();
      Object? error;
      audio.start().listen((_) {}, onError: (Object e) => error = e);
      await pumpEventQueue();
      switchFails = true;
      await audio.setVoiceProcessing(false);
      expect(error, isNull);
      expect(audio.started['voiceProcessing'], isTrue);
      expect(echoCancellationHint(audio.started), '切换失败，保持原样：VPIO failed');
    });

    // covers: desktop.rungic-link-mac/E6
    test('the pinned-input experiment is asked for by 麦克风测试 only, never by a call', () async {
      final audio = NativeCallAudio();
      audio.capture(voiceProcessing: VoiceProcessing.on, pinInput: 'after').listen((_) {});
      await pumpEventQueue();
      audio.start().listen((_) {});
      await pumpEventQueue();
      expect(calls.where((c) => c.startsWith('audioStart')),
             ['audioStart {voiceProcessing: true, pinInput: after}', 'audioStart {voiceProcessing: true}']);
    });

    // covers: desktop.rungic-link-mac/E6
    test('麦克风测试 forcing voice processing on keeps it on, to compare', () async {
      transport = 'virtual';
      final audio = NativeCallAudio();
      audio.capture(voiceProcessing: VoiceProcessing.on).listen((_) {});
      await pumpEventQueue();
      expect(calls, ['audioStart {voiceProcessing: true}', 'listen']);
      for (var i = 0; i < 100; i++) {
        sink!.success(constant(0));
      }
      await pumpEventQueue();
      expect(calls, isNot(contains('audioSetVoiceProcessing {on: false}')));
      expect(audio.started['auto'], isFalse);
    });
  });

  // covers: desktop.rungic-link-mac/E5
  test('voice processing is for inputs the speakers can reach, not virtual or aggregate ones', () {
    AudioInput input(String transport) => AudioInput(name: 'x', sampleRate: 48000, channels: 2, transport: transport);
    expect(voiceProcessingFor(input('virtual')), isFalse);
    expect(voiceProcessingFor(input('aggregate')), isFalse);
    for (final physical in ['builtIn', 'usb', 'bluetooth', 'continuity', 'display', 'thunderbolt', '']) {
      expect(voiceProcessingFor(input(physical)), isTrue, reason: physical);
    }
    expect(voiceProcessingFor(null), isTrue);
  });

  // covers: desktop.rungic-link-mac/E5
  test('the silence watch fires once, after 75 exactly-zero chunks in a row', () {
    final watch = SilenceWatch();
    final quiet = constant(1);                           // the quietest real sound is not zero
    expect(allZero(constant(0)), isTrue);
    expect(allZero(quiet), isFalse);
    expect([for (var i = 0; i < 74; i++) watch.add(constant(0))].any((f) => f), isFalse);
    expect(watch.add(quiet), isFalse);                   // the count starts over
    expect([for (var i = 0; i < 74; i++) watch.add(constant(0))].any((f) => f), isFalse);
    expect(watch.add(constant(0)), isTrue);
    expect([for (var i = 0; i < 200; i++) watch.add(constant(0))].any((f) => f), isFalse);
    expect(watch.fired, isTrue);
  });
}
