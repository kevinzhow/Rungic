import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../app/audio_debug.dart';
import '../platform/native.dart';
import 'app.dart';
import 'rungic/rungic.dart';

/// 设置 › 调试 › 麦克风测试: why the other party may not hear this computer. The permission and the
/// inputs the system reports, then a capture through the call's own path (the same native
/// engine, tap and conversion, the same chunks), measured, recorded and played back; and the test
/// phrase that can replace the microphone during a call.
class MicTestPage extends StatefulWidget {
  const MicTestPage({required this.services, required this.onBack, super.key});

  final Services services;
  final VoidCallback onBack;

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
    unawaited(_refresh());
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
    unawaited(_audio.play(pcm));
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RPageHeader(
          title: '麦克风测试',
          leading: RIconButton(icon: 'back', label: '返回设置', onPressed: widget.onBack),
          actions: [RIconButton(icon: 'refresh', label: '刷新', onPressed: () => unawaited(_refresh()))],
        ),
        Expanded(
          child: RPageBody(
            children: [
              if (_error case final error?) RNotice('$error', tone: RTone.negative),
              const RSectionLabel('麦克风权限与设备', inset: RungicTokens.spaceXs),
              if (info != null) ...[
                RListGroup(children: [
                  RListRow(title: '权限', value: info.authorizationLabel),
                  RListRow(title: '通话用的麦克风', subtitle: info.captureDefault ?? '无：通话会发静音'),
                  RListRow(
                    title: '默认输入',
                    subtitle: info.defaultInput == null ? '无' : '${info.defaultInput!.name} · ${info.defaultInput!.summary}',
                  ),
                ]),
                const SizedBox(height: RungicTokens.spaceS),
                Wrap(
                  spacing: RungicTokens.spaceS,
                  runSpacing: RungicTokens.spaceS,
                  children: [
                    if (info.authorization != 'authorized')
                      RPillButton(label: '请求麦克风权限', onPressed: () => unawaited(_request())),
                    RPillButton(
                      label: '打开系统设置 › 麦克风',
                      icon: 'external',
                      onPressed: () => unawaited(widget.services.native.openMicrophoneSettings()),
                    ),
                  ],
                ),
                const RSectionLabel('输入设备', inset: RungicTokens.spaceXs),
                RListGroup(children: [
                  if (info.inputs.isEmpty) const RListRow(title: '没有输入设备'),
                  for (final input in info.inputs)
                    RListRow(
                      title: input.name == info.defaultInput?.name ? '${input.name}（默认）' : input.name,
                      subtitle: input.summary,
                    ),
                ]),
              ] else
                const Padding(padding: EdgeInsets.all(RungicTokens.spaceL), child: Center(child: RBusyRing())),
              const RSectionLabel('采集测试：和通话走同一条路', inset: RungicTokens.spaceXs),
              if (inCall) ...[
                const RNotice('通话的声音正在这台电脑上。先把声音转回手机，再测试。', tone: RTone.attention),
                const SizedBox(height: RungicTokens.spaceS),
              ],
              RListGroup(children: [
                for (final (mode, label) in const [
                  (VoiceProcessing.auto, '回声消除：自动（和通话一样）'),
                  (VoiceProcessing.on, '回声消除：开'),
                  (VoiceProcessing.off, '回声消除：关'),
                ])
                  RChoiceRow(
                    title: label,
                    checked: _voiceProcessing == mode,
                    enabled: !inCall,
                    onTap: inCall ? null : () => unawaited(_setVoiceProcessing(mode)),
                  ),
              ]),
              const SizedBox(height: RungicTokens.spaceS),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs),
                child: RNote('自动：虚拟或聚合输入不开（扬声器的声音传不到它），其余输入开；开了却只出静音 1.5 秒就关掉。强制开、关用来对比，不会自动关。'),
              ),
              const RSectionLabel('实验：回声消除 + 指定输入设备', inset: RungicTokens.spaceXs),
              RListGroup(children: [
                for (final (pin, label) in const [(null, '不指定'), ('before', '开回声消除之前指定'), ('after', '开回声消除之后指定')])
                  RChoiceRow(
                    title: label,
                    checked: _pinInput == pin,
                    enabled: !inCall,
                    onTap: inCall ? null : () => unawaited(_setPinInput(pin)),
                  ),
              ]),
              const SizedBox(height: RungicTokens.spaceS),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs),
                child: RNote('把采集明确绑到系统默认输入，看全零块会不会消失。只在这一页，不影响通话。'),
              ),
              const SizedBox(height: RungicTokens.spaceL),
              Wrap(
                spacing: RungicTokens.spaceM,
                runSpacing: RungicTokens.spaceM,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  RPrimaryButton(
                    label: _capturing ? '停止' : '开始',
                    icon: _capturing ? 'stop' : 'mic',
                    onPressed: inCall ? null : (_capturing ? () => unawaited(_stop()) : _start),
                  ),
                  RPillButton(
                    label: switch (_recording) {
                      _Recording.idle => '录 5 秒并回放',
                      _Recording.recording => '正在录音…',
                      _Recording.playing => '正在回放…',
                    },
                    onPressed: inCall || _recording != _Recording.idle ? null : _record,
                  ),
                ],
              ),
              if (_capturing)
                ListenableBuilder(
                  listenable: _audio,
                  builder: (context, _) => _audio.started.isEmpty
                      ? const SizedBox.shrink()
                      : Padding(
                          padding: const EdgeInsets.only(top: RungicTokens.spaceL),
                          child: RListGroup(children: [
                            RListRow(title: '麦克风', value: switch (_audio.started['reason']) {
                              'noDevice' => '没有：系统没有默认麦克风，发的是静音',
                              'denied' => '没有：未获麦克风权限，发的是静音',
                              _ => _audio.microphone ? '有' : '没有',
                            }),
                            RListRow(title: '采集设备', subtitle: '${_audio.started['device'] ?? '—'}'),
                            RListRow(title: '采集格式', subtitle: '${_audio.started['format'] ?? '—'}'),
                            RListRow(title: '回声消除', value: voiceProcessingLabel(_audio.started)),
                            for (final row in _audio.started['diagnostics'] as List? ?? const [])
                              if (row case [final Object label, final Object value]) RListRow(title: '$label', subtitle: '$value'),
                          ]),
                        ),
                ),
              const RSectionLabel('发出去的声音', inset: RungicTokens.spaceXs),
              UplinkLevel(debug: _audio.debug),
            ],
          ),
        ),
      ],
    );
  }
}

/// How a capture's voice processing came out, from [NativeCallAudio.started].
String voiceProcessingLabel(Map<String, Object?> started) {
  final auto = started['auto'] == true ? '（自动）' : '';
  if (started['fallback'] == true) return '只出静音，已关闭';
  return started['voiceProcessing'] == true ? '开$auto' : '关$auto';
}

/// The level of what goes up (after the test phrase replaced the microphone, if it did), and the
/// chunk counts.
class UplinkLevel extends StatelessWidget {
  const UplinkLevel({required this.debug, super.key});

  final UplinkDebug debug;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    return ListenableBuilder(
      listenable: debug,
      builder: (context, _) {
        final meter = debug.meter;
        return RListGroup(children: [
          Padding(
            padding: const EdgeInsets.all(RungicTokens.spaceL),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: Text('电平（峰值 · 均方根）', style: t.text(RungicTokens.body))),
                    Text('${formatDbfs(meter.peakDbfs)} · ${formatDbfs(meter.rmsDbfs)}',
                         style: t.text(RungicTokens.callout, color: t.colors.dim, tabular: true)),
                  ],
                ),
                const SizedBox(height: RungicTokens.spaceS),
                RProgress(value: ((meter.peakDbfs ?? -60) + 60) / 60),
              ],
            ),
          ),
          RListRow(title: '数据块', value: '${meter.chunks}（每秒 ${debug.chunkRate.toStringAsFixed(1)}，应为 50）'),
          RListRow(title: '全零块', value: '${meter.zeroChunks}'),
        ]);
      },
    );
  }
}
