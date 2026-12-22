import 'dart:async';
import 'dart:typed_data';

import 'package:charcoal_icons/charcoal_icons.dart';
import 'package:charcoal_ui/admin.dart';
import 'package:charcoal_ui/charcoal_ui.dart';
import 'package:flutter/material.dart';

import '../app/audio_debug.dart';
import '../platform/native.dart';
import 'app.dart';

/// 调试 · 麦克风测试: why the other party may not hear this computer. The permission and the
/// inputs the system reports, then a capture through the call's own path (the same native
/// engine, tap and conversion, the same chunks), measured, recorded and played back; and the test
/// phrase that can replace the microphone during a call.
class MicTestPage extends StatefulWidget {
  const MicTestPage({required this.services, super.key});

  final Services services;

  @override
  State<MicTestPage> createState() => _MicTestPageState();
}

enum _Recording { idle, recording, playing }

class _MicTestPageState extends State<MicTestPage> {
  static const _recordBytes = 5 * uplinkSampleRate * 2;

  NativeCallAudio get _audio => widget.services.native.callAudio;
  MicrophoneInfo? _info;
  Object? _error;
  VoiceProcessing _voiceProcessing = VoiceProcessing.auto;

  /// The experiment 回声消除 + 指定输入设备: null, `before` or `after` enabling voice processing.
  String? _pinInput;
  StreamSubscription<Uint8List>? _capture;
  _Recording _recording = _Recording.idle;
  BytesBuilder? _recorded;
  Timer? _playback;

  bool get _capturing => _capture != null;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _playback?.cancel();
    if (_capturing) unawaited(_stop(update: false));
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final info = await widget.services.native.microphoneInfo();
      if (mounted) setState(() => _info = info);
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _request() async {
    await widget.services.native.requestMicrophone();
    await _refresh();
  }

  void _start() {
    setState(() {
      _error = null;
      late final StreamSubscription<Uint8List> capture;
      capture = _capture = _audio.capture(voiceProcessing: _voiceProcessing, pinInput: _pinInput).listen(
        _chunk,
        onError: (Object e) {
          if (mounted) setState(() => _error = e);
          unawaited(_stop());
        },
        // A call took the engine over: it is the call's now, leave it running.
        onDone: () {
          if (!identical(_capture, capture)) return;
          _capture = null;
          _playback?.cancel();
          _recording = _Recording.idle;
          _recorded = null;
          if (mounted) setState(() {});
        },
      );
    });
  }

  Future<void> _stop({bool update = true}) async {
    final capture = _capture;
    _capture = null;
    _playback?.cancel();
    _recording = _Recording.idle;
    _recorded = null;
    if (update && mounted) setState(() {});
    await capture?.cancel();
    await _audio.stop();
  }

  Future<void> _setVoiceProcessing(VoiceProcessing mode) async {
    final restart = _capturing;
    if (restart) await _stop();
    setState(() => _voiceProcessing = mode);
    if (restart) _start();
  }

  Future<void> _setPinInput(String? pin) async {
    final restart = _capturing;
    if (restart) await _stop();
    setState(() => _pinInput = pin);
    if (restart) _start();
  }

  void _record() {
    if (!_capturing) _start();
    setState(() {
      _recorded = BytesBuilder(copy: false);
      _recording = _Recording.recording;
    });
  }

  void _chunk(Uint8List chunk) {
    final recorded = _recorded;
    if (recorded == null || _recording != _Recording.recording) return;
    recorded.add(chunk);
    if (recorded.length < _recordBytes) return;
    final pcm = recorded.takeBytes();
    _recorded = null;
    _audio.play(pcm);
    setState(() => _recording = _Recording.playing);
    _playback = Timer(Duration(milliseconds: pcm.length ~/ 2 * 1000 ~/ uplinkSampleRate), () {
      if (mounted) setState(() => _recording = _Recording.idle);
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: widget.services.calls, builder: (context, _) => _page());

  Widget _page() {
    final inCall = widget.services.calls.audio != null;
    final info = _info;
    return CharcoalScaffold(
      navigationBar: CharcoalNavigationBar(
        leading: CharcoalIconButton(
          icon: const CharcoalIconView(CharcoalIcons.chevronLeft),
          semanticLabel: '返回',
          onPressed: Navigator.of(context).maybePop,
        ),
        title: const Text('麦克风测试'),
      ),
      body: SingleChildScrollView(
        child: CharcoalPadding(
          padding: const CharcoalInset.all(CharcoalSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error case final error?) ...[
                CharcoalBanner(message: '$error', tone: CharcoalTone.negative),
                const CharcoalGap(CharcoalSpace.md),
              ],
              CharcoalSectionHeader('麦克风权限与设备', action: CharcoalLinkButton(onPressed: _refresh, child: const Text('刷新'))),
              if (info != null) ...[
                CharcoalInfoRows([
                  ('权限', info.authorizationLabel),
                  ('通话用的麦克风', info.captureDefault ?? '无：通话会发静音'),
                  ('默认输入', info.defaultInput == null ? '无' : '${info.defaultInput!.name}\n${info.defaultInput!.summary}'),
                ], labelWidth: CharcoalInfoLabelWidth.wide),
                const CharcoalGap(CharcoalSpace.sm),
                CharcoalWrap(
                  spacing: CharcoalSpace.sm,
                  runSpacing: CharcoalSpace.sm,
                  children: [
                    if (info.authorization != 'authorized')
                      CharcoalButton(size: CharcoalButtonSize.small, onPressed: _request, child: const Text('请求麦克风权限')),
                    CharcoalButton(
                      size: CharcoalButtonSize.small,
                      onPressed: widget.services.native.openMicrophoneSettings,
                      child: const Text('打开系统设置 › 麦克风'),
                    ),
                  ],
                ),
                const CharcoalGap(CharcoalSpace.md),
                CharcoalList(children: [
                  if (info.inputs.isEmpty) const CharcoalListRow(title: '没有输入设备', showChevron: false),
                  for (final input in info.inputs)
                    CharcoalListRow(
                      title: input.name == info.defaultInput?.name ? '${input.name}（默认）' : input.name,
                      subtitle: input.summary,
                      showChevron: false,
                    ),
                ]),
              ],
              const CharcoalGap(CharcoalSpace.xl),
              const CharcoalSectionHeader('采集测试', caption: '和通话同一条路径：同一个音频引擎，转成 24 kHz 单声道 16 位后的数据块'),
              if (inCall) ...[
                const CharcoalBanner(message: '通话的声音正在这台电脑上。先把声音转回手机，再测试。', tone: CharcoalTone.notice),
                const CharcoalGap(CharcoalSpace.sm),
              ],
              const CharcoalText('语音处理（回声消除）'),
              const CharcoalGap(CharcoalSpace.xs),
              CharcoalSegmentedControl<VoiceProcessing>(
                semanticLabel: '语音处理（回声消除）',
                segments: const [
                  CharcoalSegment(value: VoiceProcessing.auto, child: Text('自动（同通话）')),
                  CharcoalSegment(value: VoiceProcessing.on, child: Text('开')),
                  CharcoalSegment(value: VoiceProcessing.off, child: Text('关')),
                ],
                value: _voiceProcessing,
                onChanged: inCall ? null : _setVoiceProcessing,
              ),
              const CharcoalGap(CharcoalSpace.xs),
              const CharcoalText(
                '自动：虚拟或聚合输入不开（没有扬声器到它的回声），其余输入开；开了却只出静音 1.5 秒就关掉。强制开、关用来对比，不会自动关。',
                role: CharcoalTextRole.caption,
                tone: CharcoalTextTone.tertiary,
              ),
              const CharcoalGap(CharcoalSpace.md),
              const CharcoalText('实验：回声消除 + 指定输入设备'),
              const CharcoalGap(CharcoalSpace.xs),
              CharcoalSegmentedControl<String?>(
                semanticLabel: '实验：回声消除 + 指定输入设备',
                segments: const [
                  CharcoalSegment(value: null, child: Text('不指定')),
                  CharcoalSegment(value: 'before', child: Text('开之前指定')),
                  CharcoalSegment(value: 'after', child: Text('开之后指定')),
                ],
                value: _pinInput,
                onChanged: inCall ? null : _setPinInput,
              ),
              const CharcoalGap(CharcoalSpace.xs),
              const CharcoalText(
                '把引擎的输入明确绑到系统默认输入（auAudioUnit.setDeviceID 和 CurrentDevice），看全零块会不会消失。只在这一页，不影响通话。',
                role: CharcoalTextRole.caption,
                tone: CharcoalTextTone.tertiary,
              ),
              const CharcoalGap(CharcoalSpace.sm),
              CharcoalWrap(
                spacing: CharcoalSpace.sm,
                runSpacing: CharcoalSpace.sm,
                children: [
                  CharcoalButton(
                    variant: _capturing ? CharcoalButtonVariant.danger : CharcoalButtonVariant.primary,
                    onPressed: inCall ? null : (_capturing ? _stop : _start),
                    child: Text(_capturing ? '停止' : '开始'),
                  ),
                  CharcoalButton(
                    onPressed: inCall || _recording != _Recording.idle ? null : _record,
                    child: Text(switch (_recording) {
                      _Recording.idle => '录 5 秒并回放',
                      _Recording.recording => '正在录音…',
                      _Recording.playing => '正在回放…',
                    }),
                  ),
                ],
              ),
              if (_capturing)
                ListenableBuilder(
                  listenable: _audio,
                  builder: (context, _) => _audio.started.isEmpty ? const SizedBox.shrink() : CharcoalPadding(
                    padding: const CharcoalInset.only(top: CharcoalSpace.md),
                    child: CharcoalInfoRows([
                  ('麦克风', switch (_audio.started['reason']) {
                    'noDevice' => '没有：系统没有默认麦克风，发的是静音',
                    'denied' => '没有：未获麦克风权限，发的是静音',
                    _ => _audio.microphone ? '有' : '没有',
                  }),
                  ('采集设备', '${_audio.started['device'] ?? '—'}'),
                  ('采集格式', '${_audio.started['format'] ?? '—'}'),
                  ('语音处理', voiceProcessingLabel(_audio.started)),
                  for (final row in _audio.started['diagnostics'] as List? ?? const [])
                    if (row case [final Object label, final Object value]) ('$label', '$value'),
                    ], labelWidth: CharcoalInfoLabelWidth.wide),
                  ),
                ),
              const CharcoalGap(CharcoalSpace.md),
              UplinkLevel(debug: _audio.debug),
              const CharcoalGap(CharcoalSpace.xl),
              const CharcoalSectionHeader('测试语音'),
              TestSpeechControls(debug: _audio.debug),
            ],
          ),
        ),
      ),
    );
  }
}

/// How a capture's voice processing came out, from [NativeCallAudio.started].
String voiceProcessingLabel(Map<String, Object?> started) {
  final auto = started['auto'] == true ? '（自动）' : '';
  if (started['fallback'] == true) return '回声消除输出静音，已关闭';
  return started['voiceProcessing'] == true ? '开$auto' : '关$auto';
}

/// The level of what goes up (after the test phrase replaced the microphone, if it did), and
/// the chunk counts.
class UplinkLevel extends StatelessWidget {
  const UplinkLevel({required this.debug, super.key});

  final UplinkDebug debug;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: debug,
    builder: (context, _) {
      final meter = debug.meter;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CharcoalMeter(
            label: '发出去的电平（峰值 · 均方根）',
            value: '${formatDbfs(meter.peakDbfs)} · ${formatDbfs(meter.rmsDbfs)}',
            fraction: ((meter.peakDbfs ?? -60) + 60) / 60,
          ),
          const CharcoalGap(CharcoalSpace.sm),
          CharcoalInfoRows([
            ('数据块', '${meter.chunks}（每秒 ${debug.chunkRate.toStringAsFixed(1)}，应为 50）'),
            ('全零块', '${meter.zeroChunks}'),
          ], labelWidth: CharcoalInfoLabelWidth.wide),
        ],
      );
    },
  );
}

/// 用测试语音代替麦克风: the bundled phrase, 20 ms at a time in place of the microphone's chunks.
class TestSpeechControls extends StatelessWidget {
  const TestSpeechControls({required this.debug, super.key});

  final UplinkDebug debug;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: debug,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CharcoalSwitchField(
          label: '用测试语音代替麦克风',
          hint: '循环发“转接人工。测试，一，二，三。”，通话里和上面的测试里都生效；不用时记得关掉',
          value: debug.loop,
          onChanged: debug.setLoop,
        ),
        const CharcoalGap(CharcoalSpace.sm),
        CharcoalButton(
          size: CharcoalButtonSize.small,
          onPressed: debug.speaking ? null : debug.playOnce,
          child: Text(debug.speaking ? '正在发测试语音…' : '发一次测试语音'),
        ),
      ],
    ),
  );
}
