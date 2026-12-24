import 'package:flutter/widgets.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'guide.dart';
import 'model.dart';
import 'native.dart';
import 'step.dart';
import 'words.dart';

/// The home (32, 37, 37c, 37d, 37e; 37f and 39 over it): one page whose rows follow the status.
/// Only what this app has: no 配对连接 (the gateway is not in it), no 读短信 / 接听和管理通话.
class HomePage extends StatefulWidget {
  const HomePage({required this.status, required this.model, super.key});

  final HelperStatus status;
  final HelperModel model;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  /// 停止 was pressed: the stop panel (39) shows until a choice or the services stop running.
  bool _stopAsked = false;
  final _stopPanel = GlobalKey();

  HelperNative get native => widget.model.native;

  @override
  void didUpdateWidget(HomePage old) {
    super.didUpdateWidget(old);
    if (!widget.status.running) _stopAsked = false;
  }

  void _askStop() {
    setState(() => _stopAsked = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final panel = _stopPanel.currentContext;
      if (panel != null && panel.mounted) Scrollable.ensureVisible(panel, duration: RungicTokens.normal, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
    });
  }

  void _choose(VoidCallback action) {
    setState(() => _stopAsked = false);
    action();
  }

  void _pickStartMode() => showRChoiceSheet<StartMode>(
    context,
    title: '启动方式',
    current: widget.status.startMode,
    onChosen: native.setStartMode,
    choices: startModeChoices(widget.status),
  );

  @override
  Widget build(BuildContext context) {
    final s = widget.status;
    final t = RungicTheme.of(context);
    return REdgeFrame(body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const RPageHeader(title: 'Rungic 助手'),
      Expanded(child: RPageBody(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(RungicTokens.spaceXs, RungicTokens.spaceS, RungicTokens.spaceXs, 0),
          child: Text(homeTitle(s), style: t.text(RungicTokens.hero)),
        ),
        if (!s.servicesBundled) ...[
          const SizedBox(height: RungicTokens.spaceM),
          const RNotice('这个版本的助手没带本机服务，不能启动它们。', tone: RTone.negative),
        ],
        const RSectionLabel('授权方式', inset: RungicTokens.spaceXs),
        RListGroup(children: [
          RListRow(title: '启动方式', value: startModeLabel(s.startMode), accessory: RAccessory.chevron, onTap: _pickStartMode),
          _wiredRow(s),
          ..._hostRows(s),
          _wirelessRow(context, s),
          _servicesRow(s),
        ]),
        if (homeNotice(s) case final notice?) ...[
          const SizedBox(height: RungicTokens.spaceS),
          RNotice(notice, tone: RTone.attention),
        ],
        const SizedBox(height: RungicTokens.spaceS),
        helperNote(fallbackText(s)),
        if (s.secureSettings) ...[
          const RSectionLabel('助手借授权给自己开的', inset: RungicTokens.spaceXs),
          RListGroup(children: [
            RListRow(
              title: '重启后自己打开无线调试',
              subtitle: s.startMode == StartMode.wired ? '只用有线授权时不用这一项' : '没插线时，手机重启后连上 Wi-Fi 自动恢复',
              subtitleMaxLines: 2,
              dot: RDot.positive,
            ),
          ]),
          const SizedBox(height: RungicTokens.spaceS),
          helperNote('这一项手机设置里没有开关；「停止」时可以选择一起撤销。'),
        ],
        if (_stopAsked && s.running) ...[
          const SizedBox(height: RungicTokens.spaceS),
          RNotice(
            stopPanelText(s),
            key: _stopPanel,
            tone: RTone.attention,
            action: Column(mainAxisSize: MainAxisSize.min, children: [
              if (s.paired) ...[
                RPillButton(label: '停止并撤销', compact: true, negative: true, onPressed: () => _choose(native.stopAndRevoke)),
                const SizedBox(height: RungicTokens.spaceS),
              ],
              RPillButton(label: '只停止', compact: true, onPressed: () => _choose(native.stop)),
              const SizedBox(height: RungicTokens.spaceS),
              RPillButton(label: '取消', compact: true, onPressed: () => setState(() => _stopAsked = false)),
            ]),
          ),
        ],
        const RSectionLabel('基本权限', inset: RungicTokens.spaceXs),
        RListGroup(children: [
          RListRow(
            title: '通知',
            subtitle: s.notifications
                ? '配对码填在助手的通知里；本机服务的状态也在通知栏里\n要关掉：系统设置 › 应用 › Rungic 助手 › 通知'
                : '配对码要填在助手的通知里；本机服务的状态也在通知栏里',
            subtitleMaxLines: 3,
            dot: s.notifications ? RDot.positive : RDot.none,
            trailing: s.notifications ? null : (_) => RPillButton(label: '开启', compact: true, onPressed: native.requestNotifications),
          ),
          RListRow(
            title: '应用自启',
            subtitle: '开机后助手自己运行，手机重启后才能自己启动本机服务\n'
                '助手看不到它开没开：moto 在 设置 › 应用 › 应用运行 › 应用自启；OPPO、小米、vivo 等叫「自启动」',
            trailing: (_) => RPillButton(label: '去系统设置', compact: true, onPressed: native.openAutostart),
          ),
        ]),
        const SizedBox(height: RungicTokens.spaceS),
        helperNote('「去系统设置」打开助手的应用信息页；应用自启的开关在厂商自己的设置里。'),
      ])),
    ]));
  }

  RListRow _wiredRow(HelperStatus s) {
    final inUse = runningWired(s) && s.pluggedIntoHost;
    var sub = switch (s) {
      _ when s.wiredSilent => wiredSilentText(s, widget.model.now()),
      _ when inUse => switch (s.startedByHost) {
        final host? => '插在 $host（Linux 主机）上 · 正在用',
        null => '插在主机上（USB 调试开着）· 正在用',
      },
      _ when s.pluggedIntoHost => '插在主机上（USB 调试开着）',
      _ => '没插在主机上',
    };
    if (s.startMode == StartMode.wireless) sub += ' · 启动方式是「只用无线授权」，不用它';
    return RListRow(title: '有线授权', subtitle: sub, subtitleMaxLines: 3, dot: inUse && !s.wiredSilent ? RDot.positive : RDot.none);
  }

  /// One row per host that called the helper: 取消 tells it no from now on, 允许 undoes that.
  List<Widget> _hostRows(HelperStatus s) {
    final refused = s.refusedHosts.toSet();
    return [
      for (final host in s.hosts)
        if (!refused.contains(host))
          RListRow(
            title: '$host 登记了这台手机',
            subtitle: '它能经有线授权启动本机服务',
            titleMaxLines: 2,
            trailing: (_) => RPillButton(label: '取消', compact: true, negative: true, onPressed: () => native.refuseHost(host)),
          ),
      for (final host in s.refusedHosts)
        RListRow(
          title: '已取消 $host',
          subtitle: '它来启动本机服务时，助手不让',
          titleMaxLines: 2,
          trailing: (_) => RPillButton(label: '允许', compact: true, onPressed: () => native.allowHost(host)),
        ),
    ];
  }

  RListRow _wirelessRow(BuildContext context, HelperStatus s) {
    if (!s.paired) {
      return RListRow(
        title: '无线授权',
        subtitle: s.startMode == StartMode.wired ? '没配对 · 启动方式是「只用有线授权」，不用它' : '没配对',
        subtitleMaxLines: 2,
        trailing: s.phase == LinkPhase.pairing
            ? (_) => const RBusyRing()
            : (_) => RPillButton(label: '开启', compact: true, onPressed: () => openGuide(context, widget.model)),
      );
    }
    final inUse = runningWireless(s);
    final role = switch (s) {
      _ when s.startMode == StartMode.wired => '启动方式是「只用有线授权」，不用它',
      _ when inUse => '正在用',
      _ when s.phase == LinkPhase.paused => '现在的 Wi-Fi 还没允许过无线调试',
      _ when !s.onWifi => '备用 · 手机现在没连 Wi-Fi',
      _ => '备用',
    };
    final debugging = switch (s) {
      _ when s.wirelessDebugging => null,
      _ when s.startMode == StartMode.wired => '「无线调试」关着：只用有线授权时助手不打开它',
      _ when s.secureSettings => '「无线调试」现在关着：助手只在启动、停止本机服务或补取它们的令牌时打开它',
      _ => '「无线调试」现在关着：要启动本机服务，先在「开发者选项」里打开它',
    };
    return RListRow(
      title: '无线授权',
      subtitle: ['已配对「$pairedName」· $role', ?debugging].join('\n'),
      subtitleMaxLines: 4,
      dot: inUse ? RDot.positive : RDot.none,
    );
  }

  RListRow _servicesRow(HelperStatus s) {
    Widget start(_) => RPillButton(label: '启动', compact: true, onPressed: native.start);
    // Paused: the system's "allow on this network" dialog may be gone; starting again re-asks it.
    Widget promptAgain(_) => RPillButton(label: '启动', compact: true, onPressed: native.promptAgain);
    final canStart = startCanHelp(s);
    final (String sub, RDot dot, Widget Function(RVisual)? trailing) = switch (s.phase) {
      LinkPhase.running => (
        // message: why a 停止 did not stop them (they still run, 停止 can be tried again).
        [servicesRunningText(s, widget.model.now()), ?s.message].join('\n'),
        RDot.positive,
        (_) => RPillButton(label: '停止', compact: true, negative: true, onPressed: _stopAsked ? null : _askStop),
      ),
      LinkPhase.starting => ('正在启动…', RDot.none, (_) => const RBusyRing()),
      LinkPhase.closing => ('正在停止…', RDot.none, (_) => const RBusyRing()),
      LinkPhase.failed => ('没成功：${s.message ?? '原因不明'}', RDot.negative, canStart ? start : null),
      _ when stoppedHere(s) => ('已停止：在这里重新开以前，主机和助手都不会启动它们', RDot.none, start),
      LinkPhase.pairing => ('没在运行 · 正在配对无线授权', RDot.none, null),
      LinkPhase.paused => ('没在运行 · 现在的 Wi-Fi 还没允许过无线调试', RDot.none, canStart ? promptAgain : null),
      LinkPhase.waitingWifi => ('没在运行 · 等手机连上允许过无线调试的 Wi-Fi', RDot.none, null),
      LinkPhase.waitingWired => (
        s.pluggedIntoHost ? '没在运行 · 等主机经有线授权启动它们' : '没在运行 · 等插回${hostWord(s).trimRight()}',
        RDot.none,
        canStart ? start : null,
      ),
      _ => ('没在运行', RDot.none, canStart ? start : null),
    };
    return RListRow(title: '本机服务', subtitle: sub, subtitleMaxLines: 3, dot: dot, trailing: trailing);
  }
}

/// 有线授权 while plugged in but the registered host sent no heartbeat for over two minutes
/// (provisional wording from the helper job, 2026-12-23, until the design has it).
String wiredSilentText(HelperStatus s, DateTime now) {
  final host = s.heartbeatHost ?? (s.hosts.isEmpty ? '主机' : s.hosts.first);
  final minutes = switch (s.heartbeatAt) {
    final at? => ' ${now.difference(at).inMinutes} 分钟',
    null => '',
  };
  return '插着线，但 $host 已经$minutes没回应：$host 那边的 adb 可能断了';
}

/// The page's title: what the user most needs to know.
String homeTitle(HelperStatus s) => switch (s.phase) {
  LinkPhase.running => '都开好了',
  LinkPhase.starting => '正在启动本机服务',
  LinkPhase.closing => '正在停止本机服务',
  LinkPhase.failed => '本机服务没起来',
  _ when stoppedHere(s) => '本机服务已停止',
  LinkPhase.pairing => '正在配对无线授权',
  LinkPhase.paused || LinkPhase.waitingWifi => '本机服务停着',
  LinkPhase.waitingWired => '等主机启动本机服务',
  _ when !s.paired && s.hosts.isEmpty => s.notifications ? '基本权限开好了' : '还没开通知',
  _ => '本机服务停着',
};

/// "运行中 · 10:41 经有线授权（host-a）启动": when and by which 授权方式; just 运行中 when the helper
/// does not know who started them.
String servicesRunningText(HelperStatus s, DateTime now) {
  final at = s.startedAt;
  final when = at == null ? '' : '${clock(at, now)} ';
  final by = switch (s.startedBy) {
    'wired' => switch (s.startedByHost) {
      final host? => '经有线授权（$host）启动',
      null => '经有线授权启动',
    },
    'wireless' => '经无线授权启动',
    _ => null,
  };
  if (by == null) return '运行中';
  final unplugged = s.startedBy == 'wired' && !s.pluggedIntoHost ? '；拔线不影响' : '';
  return '运行中 · $when$by$unplugged';
}

/// 37e's orange notice: neither 授权方式 can start the 本机服务 now, and what brings them back.
/// 只用有线授权 while not plugged in: plug back in.
String? homeNotice(HelperStatus s) {
  final host = knownHost(s);
  final wired = s.startMode != StartMode.wireless && host != null;
  if (s.phase == LinkPhase.waitingWired && !s.pluggedIntoHost && !stoppedHere(s)) {
    return '远程画面、剪贴板、取放文件、通话声音停着。启动方式是「只用有线授权」：插回${hostWord(s).trimRight()}，由它启动本机服务。';
  }
  if (!neitherAvailable(s)) return null;
  final plug = wired ? '插回 $host，或者' : '';
  return switch (s.phase) {
    LinkPhase.paused => '远程画面、剪贴板、取放文件、通话声音停着。$plug在系统弹框里允许现在的 Wi-Fi；弹框没了就点「启动」，助手再让它弹一次。',
    _ => '远程画面、剪贴板、取放文件、通话声音停着。$plug连上允许过无线调试的 Wi-Fi，就会自己恢复。',
  };
}

/// The fallback rule under the group (37, note.md “fallback 规则”), as the 启动方式 sets it.
String fallbackText(HelperStatus s) => switch (s.startMode) {
  StartMode.auto => '本机服务一旦启动，拔线、断 Wi-Fi 都照常运行。要（重新）启动时：先用有线授权，没有就用无线授权，都没有就发通知告诉你缺什么。'
      '不想让${hostWord(s)}再启动它们：在「开发者选项」里点「撤消 USB 调试授权」，或把启动方式改成「只用无线授权」'
      '${s.hosts.isEmpty ? '' : '，或在它那一行点「取消」'}。',
  StartMode.wired => '本机服务一旦启动，拔线、断 Wi-Fi 都照常运行。启动方式是「只用有线授权」：要（重新）启动时只由插着的主机启动，'
      '没插线就发通知告诉你；手机的无线调试一直关着。',
  StartMode.wireless => '本机服务一旦启动，拔线、断 Wi-Fi 都照常运行。启动方式是「只用无线授权」：要（重新）启动时由助手经无线调试自己启动，'
      '插在主机上也不用有线授权；不行就发通知告诉你缺什么。',
};

/// 39's text.
String stopPanelText(HelperStatus s) {
  final revoke = s.paired
      ? '「停止并撤销」还会收回「重启后自己打开无线调试」、关掉手机的无线调试，助手也删掉配对用的钥匙，再用无线授权要重新配对。'
      : '';
  return '停止本机服务：远程画面、剪贴板、取放文件、通话声音马上停，${hostWord(s).trimLeft()}和无线调试都不会再自己启动它们，'
      '直到你在这里重新开。$revoke';
}

/// 37f's three choices (note.md “启动方式三项”), with the host's name when the helper knows one.
List<RChoice<StartMode>> startModeChoices(HelperStatus s) {
  final host = knownHost(s);
  return [
    RChoice(StartMode.auto, startModeLabel(StartMode.auto),
        subtitle: host == null ? '插在主机上就用有线授权，没插就用无线授权' : '插在 $host 上就用有线授权，没插就用无线授权'),
    RChoice(StartMode.wired, startModeLabel(StartMode.wired),
        subtitle: '手机长期插在 Linux 主机${host == null ? '' : '（比如 $host）'}上；关掉这台手机的无线调试，不用 Wi-Fi'),
    RChoice(StartMode.wireless, startModeLabel(StartMode.wireless), subtitle: '要连 Wi-Fi；插在主机上也不用有线授权'),
  ];
}
