import 'package:flutter/material.dart' show MaterialPageRoute;
import 'package:flutter/widgets.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'model.dart';
import 'native.dart';
import 'step.dart';
import 'words.dart';

/// A Rungic Link computer's pairing, always open (Kevin 2026-12-23): 配对新设备 says how to start
/// one, the confirm page shows a request's six digits with 一致 / 不一致 and what it may use (pushed
/// in the app when one comes, all of ConfirmActivity otherwise), and the 配对连接 rows. They read
/// [PairingStatus] alone, whoever runs the gateway.

Future<void> openPairPage(BuildContext context, HelperModel model) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PairPage(model: model)));

/// The confirm page over this one, unless it is open already.
Future<void> openConfirmPage(BuildContext context, HelperModel model) async {
  if (model.confirmOpen) return;
  model.confirmOpen = true;
  try {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PairConfirmPage(model: model)));
  } finally {
    model.confirmOpen = false;
  }
}

/// Whose gateway, in a sentence.
String pairHost(PairingStatus p) => p.host ?? '网关';

/// A computer's name in a sentence: 「我的 MacBook」, or 这台电脑 without one.
String quotedName(String name) => name.isEmpty ? '这台电脑' : '「$name」';

/// "Mac · ", "Windows · ", or nothing.
String platformWord(String? platform) => switch (platform) {
  'macos' => 'Mac · ',
  'windows' => 'Windows · ',
  'linux' => 'Linux · ',
  'android' => 'Android · ',
  'ios' => 'iPhone · ',
  _ => '',
};

/// A grant as the confirm page and the 配对连接 rows name it.
String grantWord(String grant) => switch (grant) {
  'sms' => '短信',
  'calls' => '电话',
  'android' => 'Android 画面',
  'desktop' => '远程桌面',
  _ => grant,
};

/// What a pairing grant's toggle is called, and whether it is on by default (Link's OPT_IN: android).
String grantToggleWord(String grant) => grant == 'calls' ? '电话和通话声音' : grantWord(grant);
bool grantOnByDefault(String grant) => grant != 'android';

/// The pause in a row's subtitle: "暂停到 11:15：连着 3 次没配上".
String pausedLine(PairingStatus p, DateTime now) =>
    '${p.until == null ? '暂停了' : '暂停到 ${clock(p.until!, now)}'}：连着 3 次没配上';

/// A request waiting here, as a row (home, 配对新设备): opens the confirm page.
RListRow pairRequestRow(BuildContext context, HelperModel model, PairRequest r) => RListRow(
  title: '${quotedName(r.name)}想连这台手机',
  subtitle: r.accepted ? '已点「一致」，等它也点' : '点开核对 6 位数字',
  titleMaxLines: 2,
  dot: RDot.positive,
  accessory: RAccessory.chevron,
  onTap: () => openConfirmPage(context, model),
);

// ---------------------------------------------------------------- 配对新设备

/// 「配对新设备」: nothing to start here any more; how to pair from Rungic Link, and whether pairing
/// is open now (paused: 恢复配对).
class PairPage extends StatelessWidget {
  const PairPage({required this.model, super.key});

  final HelperModel model;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<HelperStatus?>(
    valueListenable: model,
    builder: (context, s, _) {
      final p = s?.pairing ?? const PairingStatus();
      final gw = pairHost(p);
      final now = model.now();
      final state = switch (p) {
        _ when !p.available => RListRow(
          title: '现在配不了',
          subtitle: '这台手机连不上 $gw：连上以后才能配对',
          subtitleMaxLines: 2,
          dot: RDot.negative,
        ),
        _ when p.paused => RListRow(
          title: p.until == null ? '暂停配对' : '暂停配对到 ${clock(p.until!, now)}',
          subtitle: '连着 3 次不一致或没点：$gw 暂时不接受新的配对',
          subtitleMaxLines: 2,
          trailing: (_) => RPillButton(label: '恢复配对', compact: true, onPressed: model.native.pairResume),
        ),
        _ => const RListRow(
          title: '随时能配对',
          subtitle: '不用开着这一页；每台新设备都要在这台手机上点「一致」',
          subtitleMaxLines: 2,
          dot: RDot.positive,
        ),
      };
      return helperFrame(context, '配对新设备', [
        helperHero(context, '在 Rungic Link 里添加这台手机'),
        const SizedBox(height: RungicTokens.spaceM),
        if (p.request case final r?) ...[
          RListGroup(children: [pairRequestRow(context, model, r)]),
          const SizedBox(height: RungicTokens.spaceS),
        ],
        const HelperStep(1, '在电脑或另一台手机上打开 Rungic Link，点「添加手机」'),
        HelperStep(2, '地址填 ${p.address ?? gw}', detail: '电脑和 $gw 在同一个组网（VPN）里时，也可以填 $gw 的组网名'),
        const HelperStep(3, '这台手机马上弹出 6 位数字，和 Rungic Link 上的一样就点「一致」',
            detail: '60 秒内没点就作废；锁着屏时，点「一致」要先解锁'),
        const SizedBox(height: RungicTokens.spaceS),
        RListGroup(children: [state]),
        const SizedBox(height: RungicTokens.spaceS),
        helperNote('连着 3 次不一致或没点，$gw 暂停接受新的配对 10 分钟，到时自己恢复，也可以在这里恢复。'),
        const SizedBox(height: RungicTokens.spaceS),
        helperNote('Rungic Link 连的是 $gw 上的网关；网关再经这台手机拨过去的网关连接找到它。'),
      ]);
    },
  );
}

// ---------------------------------------------------------------- the confirm page

/// A Link computer's request: its six digits, 一致 / 不一致, what it may use (短信 and 电话和通话声音 on,
/// Android 画面 off by default); then how it ended, and 好. [onClose] leaves the page
/// (ConfirmActivity finishes); without it the route pops.
class PairConfirmPage extends StatefulWidget {
  const PairConfirmPage({required this.model, this.onClose, super.key});

  final HelperModel model;
  final VoidCallback? onClose;

  @override
  State<PairConfirmPage> createState() => _PairConfirmPageState();
}

class _PairConfirmPageState extends State<PairConfirmPage> {
  /// The toggles for the request on screen (by grant), reset for each new request.
  final Map<String, bool> _grants = {};
  int? _request;

  HelperNative get native => widget.model.native;

  void _close() {
    if (widget.onClose case final close?) {
      close();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  void _done() {
    native.pairDone();
    _close();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<HelperStatus?>(
    valueListenable: widget.model,
    builder: (context, s, _) {
      final p = s?.pairing ?? const PairingStatus();
      final r = p.request;
      return r == null ? _ended(context, p) : _asking(context, p, r);
    },
  );

  Widget _asking(BuildContext context, PairingStatus p, PairRequest r) {
    final t = RungicTheme.of(context);
    final gw = pairHost(p);
    if (_request != r.id) {
      _request = r.id;
      _grants
        ..clear()
        ..addEntries([for (final grant in r.grants) MapEntry(grant, grantOnByDefault(grant))]);
    }
    final name = r.name.isEmpty ? '一台电脑' : r.name;
    final shown = [for (final grant in const ['sms', 'calls', 'android', 'desktop']) if (r.grants.contains(grant)) grant];
    // Landscape (the X70 at 2780 × 1264, 2026-12-23): the digits beside what it may use, so all of
    // it fits above the answer; the answer itself never scrolls away (helperFrame's footer).
    final wide = MediaQuery.orientationOf(context) == Orientation.landscape;
    final gap = wide ? RungicTokens.spaceXl : RungicTokens.space3xl;
    final who = <Widget>[
      SizedBox(height: wide ? RungicTokens.spaceL : RungicTokens.spaceXl),
      Text('$name 想连这台手机', textAlign: TextAlign.center, style: t.text(RungicTokens.title)),
      Text('${platformWord(r.platform)}经 $gw', textAlign: TextAlign.center, style: t.text(RungicTokens.label, color: t.colors.dim)),
      SizedBox(height: gap),
      helperDigits(context, r.code),
      SizedBox(height: gap),
      Text('和 $name 上显示的数字一致吗？一致的话两边都点「一致」。', textAlign: TextAlign.center, style: t.text(RungicTokens.callout)),
    ];
    final grants = <Widget>[
      const RSectionLabel('允许它用', inset: RungicTokens.spaceXs),
      RListGroup(children: [
        for (final grant in shown)
          RToggleRow(
            title: grantToggleWord(grant),
            subtitle: grant == 'android' ? '看着手机屏幕点按、剪贴板、取放文件' : null,
            value: _grants[grant] ?? false,
            onChanged: r.accepted ? null : (v) => setState(() => _grants[grant] = v),
          ),
      ]),
    ];
    final note = helperNote('60 秒内没点就作废。锁着屏时，点「一致」要先解锁；点「不一致」不用。');
    final yes = RPrimaryButton(
      label: '一致',
      expand: true,
      onPressed: () => native.pairConfirm(r.id, accept: true, grants: [for (final g in shown) if (_grants[g] ?? false) g]),
    );
    final no = RSecondaryButton(label: '不一致', expand: true, onPressed: () => native.pairConfirm(r.id, accept: false));
    final Widget answer = switch (r) {
      _ when r.accepted => RListGroup(children: [RListRow(title: '等 $name 也点「一致」', trailing: (_) => const RBusyRing())]),
      _ when wide => Row(children: [
        Expanded(child: yes),
        const SizedBox(width: RungicTokens.spaceS),
        Expanded(child: no),
      ]),
      _ => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        yes,
        const SizedBox(height: RungicTokens.spaceS),
        no,
      ]),
    };
    final body = wide
        ? [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                ...who,
                const SizedBox(height: RungicTokens.spaceM),
                note,
              ])),
              const SizedBox(width: RungicTokens.spaceXl),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: grants)),
            ]),
          ]
        : [...who, ...grants, const SizedBox(height: RungicTokens.spaceM), note];
    return helperFrame(context, '配对新设备', onBack: _close, footer: answer, body);
  }

  Widget _ended(BuildContext context, PairingStatus p) {
    final gw = pairHost(p);
    final o = p.outcome;
    final who = quotedName(o?.name ?? '');
    final (String text, RTone tone) = switch (o?.end) {
      'paired' => ('配对好了：$who能经 $gw 用这台手机了。', RTone.positive),
      'declined' => ('没配对$who：数字不一样。', RTone.attention),
      'timeout' => ('没配对$who：60 秒内没点「一致」。', RTone.attention),
      'dropped' => ('没配对$who：和 $gw 的网关连接断了。', RTone.negative),
      null => ('这次配对已经结束。', RTone.plain),
      _ => ('没配对$who：可以在 Rungic Link 里再试一次。', RTone.attention),
    };
    return helperFrame(context, '配对新设备', onBack: _done,
        footer: RPrimaryButton(label: '好', expand: true, onPressed: _done), [
      const SizedBox(height: RungicTokens.spaceXl),
      RNotice(text, tone: tone),
    ]);
  }
}
