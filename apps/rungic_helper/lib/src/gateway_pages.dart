import 'package:flutter/material.dart' show MaterialPageRoute, TextEditingController;
import 'package:flutter/widgets.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'gateway_words.dart';
import 'model.dart';
import 'native.dart';
import 'step.dart';
import 'words.dart';

/// 网关模式's pages (design §2.2, PNGs 2–3): 填网关的地址 → 登记到网关 → 登记好了 (also the 网关
/// page later). 配对新设备 and the confirm page: pair_pages.dart.

Future<void> openGatewaySetup(BuildContext context, HelperModel model, {bool again = false}) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => GatewaySetupPage(model: model, again: again)));

Future<void> openGatewayPage(BuildContext context, HelperModel model) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => GatewayPage(model: model)));

Widget _frame(BuildContext context, String title, List<Widget> body) => helperFrame(context, title, body);

Widget _hero(BuildContext context, String text) => helperHero(context, text);

RListRow _can(BuildContext context, String text, {String? sub}) => RListRow(
  title: text,
  subtitle: sub,
  titleMaxLines: 2,
  subtitleMaxLines: 2,
  leading: RIcon('check', size: RungicTokens.iconM, color: RungicTheme.of(context).colors.positive),
);

Widget _digits(BuildContext context, String code) => helperDigits(context, code);

// ---------------------------------------------------------------- 填地址, 登记

/// 填网关的地址, then 登记到网关 on the same page once the six digits are up, then 登记好了.
/// [again]: 重新登记 (身份对不上, 不认): the field starts with the registered address.
class GatewaySetupPage extends StatefulWidget {
  const GatewaySetupPage({required this.model, this.again = false, super.key});

  final HelperModel model;
  final bool again;

  @override
  State<GatewaySetupPage> createState() => _GatewaySetupPageState();
}

class _GatewaySetupPageState extends State<GatewaySetupPage> {
  late final TextEditingController _field;

  /// 连接 was pressed on this page: from then on the page follows 登记.
  bool _asked = false;

  HelperNative get native => widget.model.native;

  @override
  void initState() {
    super.initState();
    final g = widget.model.value?.gateway;
    _field = TextEditingController(text: widget.again ? (g?.address ?? g?.typed ?? '') : (g?.typed ?? ''));
    native.gatewayClearRegister();
  }

  @override
  void dispose() {
    final state = widget.model.value?.gateway.registration.state;
    if (_asked && (state == 'code' || state == 'connecting')) native.gatewayCancelRegister();
    _field.dispose();
    super.dispose();
  }

  void _connect() {
    setState(() => _asked = true);
    native.gatewayRegister(_field.text);
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<HelperStatus?>(
    valueListenable: widget.model,
    builder: (context, s, _) {
      final g = s?.gateway ?? const GatewayStatus();
      final r = _asked ? g.registration : const GatewayRegistration();
      return switch (r.state) {
        'code' || 'waiting' => _register(context, g, r),
        'done' => GatewayDetail(model: widget.model, justRegistered: true),
        _ => _fill(context, g, r),
      };
    },
  );

  Widget _fill(BuildContext context, GatewayStatus g, GatewayRegistration r) {
    final busy = r.state == 'connecting';
    final error = r.state == 'failed' && r.problem != null ? problemText(r.problem!, g, typedHost: hostOnly(r.address ?? r.typed ?? '')) : null;
    return _frame(context, '网关', [
      _hero(context, '填网关的地址'),
      const SizedBox(height: RungicTokens.spaceS),
      helperNote('网关是一直开着的 Linux 主机上的 Rungic 程序。电脑和手机上的 Rungic Link 都连它，'
          '它再经这台手机拨过去的连接用本机服务。这台手机不用进组网（VPN）。'),
      const RSectionLabel('网关地址', inset: RungicTokens.spaceXs),
      RField(
        controller: _field,
        placeholder: '比如 192.0.2.5',
        error: error != null,
        enabled: !busy,
        keyboardType: TextInputType.url,
        onSubmitted: (_) => _connect(),
      ),
      const SizedBox(height: RungicTokens.spaceS),
      if (error != null) helperNote(error, tone: RTone.negative) else helperNote('在那台 Linux 主机上装网关时，它会打出这里要填的地址。不写端口就是 47390。'),
      const SizedBox(height: RungicTokens.spaceL),
      RPrimaryButton(label: busy ? '正在连…' : '连接', busy: busy, expand: true, onPressed: busy ? null : _connect),
      const SizedBox(height: RungicTokens.spaceM),
      helperNote('插在网关主机上时自动走数据线，拔了走 Wi-Fi；Rungic Link 里填的地址不用变。'),
    ]);
  }

  Widget _register(BuildContext context, GatewayStatus g, GatewayRegistration r) {
    final t = RungicTheme.of(context);
    final gw = r.host ?? hostOnly(r.address ?? '网关');
    final waiting = r.state == 'waiting';
    return _frame(context, '登记到网关', [
      const SizedBox(height: RungicTokens.spaceXl),
      Text('$gw 要当这台手机的网关', textAlign: TextAlign.center, style: t.text(RungicTokens.title)),
      Text('${r.address ?? ''} · ${viaPhrase(r.via)}', textAlign: TextAlign.center, style: t.text(RungicTokens.label, color: t.colors.dim)),
      const SizedBox(height: RungicTokens.space3xl),
      _digits(context, r.code ?? ''),
      const SizedBox(height: RungicTokens.space3xl),
      Text('$gw 的命令行上也显示着 6 位数字。一样就点「一致」，再在 $gw 上输 y。', textAlign: TextAlign.center, style: t.text(RungicTokens.callout)),
      const RSectionLabel('登记以后', inset: RungicTokens.spaceXs),
      RListGroup(children: [
        _can(context, '$gw 经这条连接用本机服务', sub: '电话、通话声音、短信、取放文件、屏幕'),
        _can(context, '电脑和手机上的 Rungic Link 能和 $gw 配对', sub: '每次配对都要在这台手机上点「一致」'),
      ]),
      const SizedBox(height: RungicTokens.spaceXl),
      if (waiting)
        RListGroup(children: [RListRow(title: '等 $gw 上输 y', subtitle: '这边已经点了「一致」', trailing: (_) => const RBusyRing())])
      else ...[
        RPrimaryButton(label: '一致', expand: true, onPressed: native.gatewayConfirmRegister),
        const SizedBox(height: RungicTokens.spaceS),
        RSecondaryButton(label: '不一致', expand: true, onPressed: () => native.gatewayCancelRegister(differ: true)),
      ],
    ]);
  }
}

// ---------------------------------------------------------------- 登记好了 / 网关

/// The 网关 page: the registered gateway, how the 网关连接 goes, 换一个网关… and 停用网关模式….
class GatewayPage extends StatelessWidget {
  const GatewayPage({required this.model, super.key});

  final HelperModel model;

  @override
  Widget build(BuildContext context) => GatewayDetail(model: model);
}

class GatewayDetail extends StatefulWidget {
  const GatewayDetail({required this.model, this.justRegistered = false, super.key});

  final HelperModel model;

  /// Shown right after 登记 (the setup page turns into this one).
  final bool justRegistered;

  @override
  State<GatewayDetail> createState() => _GatewayDetailState();
}

enum _Ask { none, change, stop }

class _GatewayDetailState extends State<GatewayDetail> {
  _Ask _ask = _Ask.none;

  HelperNative get native => widget.model.native;

  void _change() {
    native.gatewayLeave();
    Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => GatewaySetupPage(model: widget.model)));
  }

  void _stop() {
    native.gatewayLeave(forgetIdentity: true);
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<HelperStatus?>(
    valueListenable: widget.model,
    builder: (context, s, _) {
      final g = s?.gateway ?? const GatewayStatus();
      final gw = gatewayHost(g);
      final now = widget.model.now();
      final up = g.connected;
      final stuck = g.phase == GatewayPhase.mismatch || g.phase == GatewayPhase.notRecognized;
      final linkRow = switch (g.phase) {
        GatewayPhase.connected => RListRow(
          title: '连着',
          subtitle: '${g.since == null ? '' : '${clock(g.since!, now)} 起 · '}每次连都核对 $gw 的身份（登记时比过数字）',
          subtitleMaxLines: 2,
          dot: RDot.positive,
        ),
        GatewayPhase.connecting || GatewayPhase.off => RListRow(title: '正在连', trailing: (_) => const RBusyRing()),
        _ => RListRow(
          title: stuck ? '没有再连' : '没连着',
          subtitle: [
            if (g.since != null && !stuck) '断开 ${lasted(g.since!, now)} · 正在重试',
            if (g.problem != null) problemShort(g.problem!, g),
          ].join('\n'),
          subtitleMaxLines: 3,
          dot: RDot.negative,
        ),
      };
      final token = switch (g.token) {
        'matches' => '令牌对得上',
        'sent' => '令牌刚交给了 $gw',
        'none' => '助手还没拿到本机服务的令牌',
        _ => '令牌还没核对',
      };
      return _frame(context, '网关', [
        _hero(context, gw),
        const SizedBox(height: RungicTokens.spaceM),
        if (widget.justRegistered || up)
          RNotice('登记好了：电脑和手机上的 Rungic Link 填 ${g.address ?? gw} 就能配对这台手机。', tone: RTone.positive)
        else if (g.problem != null && g.phase != GatewayPhase.connecting)
          RNotice(problemText(g.problem!, g), tone: stuck ? RTone.negative : RTone.attention,
              action: stuck ? RPillButton(label: '重新登记', compact: true, onPressed: () => openGatewaySetup(context, widget.model, again: true)) : null),
        const SizedBox(height: RungicTokens.spaceS),
        RListGroup(children: [
          RListRow(title: '地址', value: g.addressFull ?? g.address ?? ''),
          RListRow(title: '现在走', value: up ? viaWord(g.via) : '没连着', subtitle: '插在 $gw 上时自动走数据线'),
          linkRow,
          RListRow(
            title: '本机服务',
            subtitle: up ? '$gw 经这条连接用它们 · $token' : '$gw 现在用不了它们',
            subtitleMaxLines: 2,
            dot: up && (g.token == 'matches' || g.token == 'sent') ? RDot.positive : RDot.none,
          ),
        ]),
        const SizedBox(height: RungicTokens.spaceS),
        helperNote('$gw 拿着这台手机的配对身份和本机服务的令牌：谁管着 $gw，谁就能用这台手机的电话、短信和屏幕。'),
        const SizedBox(height: RungicTokens.spaceXl),
        if (_ask == _Ask.change)
          RNotice('换一个网关：先让 $gw 忘掉这台手机（连得上时），再填新网关的地址、重新登记。$gw 上配对过的电脑也就连不上这台手机了。',
              tone: RTone.attention,
              action: Column(mainAxisSize: MainAxisSize.min, children: [
                RPillButton(label: '换', compact: true, onPressed: g.leaving ? null : _change),
                const SizedBox(height: RungicTokens.spaceS),
                RPillButton(label: '取消', compact: true, onPressed: () => setState(() => _ask = _Ask.none)),
              ]))
        else if (_ask == _Ask.stop)
          RNotice('停用网关模式：$gw 删掉这台手机的登记和本机服务的令牌（连得上时），助手不再往外拨，经 $gw 配对的电脑都连不上这台手机了。',
              tone: RTone.attention,
              action: Column(mainAxisSize: MainAxisSize.min, children: [
                RPillButton(label: '停用', compact: true, negative: true, onPressed: g.leaving ? null : _stop),
                const SizedBox(height: RungicTokens.spaceS),
                RPillButton(label: '取消', compact: true, onPressed: () => setState(() => _ask = _Ask.none)),
              ]))
        else ...[
          Align(alignment: Alignment.centerLeft, child: RSecondaryButton(label: '换一个网关…', onPressed: () => setState(() => _ask = _Ask.change))),
          const SizedBox(height: RungicTokens.spaceS),
          Align(alignment: Alignment.centerLeft,
              child: RSecondaryButton(label: '停用网关模式…', negative: true, onPressed: () => setState(() => _ask = _Ask.stop))),
        ],
      ]);
    },
  );
}
