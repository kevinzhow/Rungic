import 'dart:async';

import 'package:flutter/widgets.dart';

import '../protocol/models.dart';
import '../protocol/phone_link.dart';
import 'app.dart';
import 'calls_page.dart';
import 'desktop_page.dart';
import 'pair_page.dart';
import 'rungic/rungic.dart';
import 'settings_page.dart';
import 'sms_page.dart';

/// The main window's pages, in the sidebar's order.
enum Section { sms, calls, desktop, settings }

/// Opens the main window at a page, or goes back to the menu-bar panel.
class LinkNav extends InheritedWidget {
  const LinkNav({required this.open, required this.section, required super.child, super.key});

  final void Function(Section section) open;

  /// The page on view in the main window; null while the panel shows.
  final Section? section;

  static LinkNav of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<LinkNav>()!;

  @override
  bool updateShouldNotify(LinkNav old) => old.section != section;
}

/// Two faces of the one window (docs/123): the panel under the menu-bar item (pairing, the
/// phone's state, a way into each part) and the main window (a sidebar with 短信, 电话, 远程桌面
/// and 设置, the page beside it). Closing the window hides it; the next click on the menu-bar item
/// shows the panel again.
class LinkShell extends StatefulWidget {
  const LinkShell({required this.services, this.initial, super.key});

  final Services services;

  /// Renders and tests: start in the main window at this page.
  final Section? initial;

  @override
  State<LinkShell> createState() => _LinkShellState();
}

class _LinkShellState extends State<LinkShell> {
  Services get s => widget.services;
  late Section? _section = widget.initial;
  StreamSubscription<void>? _hidden;

  @override
  void initState() {
    super.initState();
    s.link.addListener(_linkChanged);
    _hidden = s.native.windowHidden.listen((_) => _toPanel());
    _publishStatus();
  }

  @override
  void dispose() {
    s.link.removeListener(_linkChanged);
    unawaited(_hidden?.cancel());
    super.dispose();
  }

  void _linkChanged() {
    _publishStatus();
    if (s.link.status == LinkStatus.unpaired && _section != null) _toPanel();
  }

  void _open(Section section) {
    if (s.link.status == LinkStatus.unpaired) return;
    final wasPanel = _section == null;
    setState(() => _section = section);
    if (wasPanel) unawaited(s.native.setLargeWindow(true));
  }

  void _toPanel() {
    if (_section == null || !mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    setState(() => _section = null);
    unawaited(s.native.setLargeWindow(false));
  }

  /// The menu-bar item follows the link: the battery beside the icon while online.
  void _publishStatus() {
    final link = s.link;
    final online = link.status == LinkStatus.online;
    final battery = link.device?.battery;
    unawaited(s.native.setStatus(
      title: online && battery != null ? '$battery%' : '',
      tooltip: '${link.phone?.name ?? 'Rungic'} · ${statusLine(link)}',
      online: online,
    ));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: s.link,
    builder: (context, _) {
      final unpaired = s.link.status == LinkStatus.unpaired;
      final section = unpaired ? null : _section;
      return LinkNav(
        open: _open,
        section: section,
        child: unpaired
            ? PairPage(services: s)
            : section == null
            ? MenuPanel(services: s)
            : MainWindow(services: s, section: section),
      );
    },
  );
}

/// The phone's state in one line: how it is reached, the battery, the network.
String statusLine(PhoneLink link) {
  final device = link.device;
  return switch (link.status) {
    LinkStatus.online => [
      routeLabel(link.endpoint?.route),
      if (device?.battery case final b?) '电量 $b%${device?.charging == true ? '，正在充电' : ''}',
      if (device?.network case final n?) switch (n) { 'wifi' => 'Wi-Fi', 'cellular' => '移动网络', _ => '手机没有网络' },
    ].where((part) => part.isNotEmpty).join(' · '),
    LinkStatus.connecting => '正在连接…',
    LinkStatus.offline => '不在线',
    LinkStatus.unpaired => '未配对',
  };
}

/// The phone, its state and, while the link is down, why and 重试.
class PhoneHeader extends StatelessWidget {
  const PhoneHeader({required this.services, super.key});

  final Services services;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    final link = services.link;
    final online = link.status == LinkStatus.online;
    return Row(
      children: [
        Container(
          width: RungicTokens.touch,
          height: RungicTokens.touch,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: c.fill, shape: BoxShape.circle),
          child: const RIcon('phone', size: RungicTokens.iconL),
        ),
        const SizedBox(width: RungicTokens.spaceM),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(link.phone?.name ?? 'Rungic', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.text(RungicTokens.title)),
              Row(
                children: [
                  Container(
                    width: RungicTokens.dot,
                    height: RungicTokens.dot,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: online ? c.positive : c.faint),
                  ),
                  const SizedBox(width: RungicTokens.spaceS - RungicTokens.spaceXxs),
                  Expanded(
                    child: Text(statusLine(link), maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: t.text(RungicTokens.label, color: c.dim)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The phone is not reachable: say so, with 重试 (the link retries by itself too).
class OfflineNotice extends StatelessWidget {
  const OfflineNotice({required this.link, super.key});

  final PhoneLink link;

  @override
  Widget build(BuildContext context) {
    if (link.status != LinkStatus.offline) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: RungicTokens.spaceM),
      child: RNotice(
        link.lastError == null ? '手机不在线，稍后会自动重连。' : '手机不在线：${link.lastError!.message.isEmpty ? link.lastError : link.lastError!.message}',
        tone: RTone.attention,
        action: RPillButton(label: '重试', compact: true, onPressed: link.connectNow),
      ),
    );
  }
}

/// The call going on, as CallBar: opens 电话; answer while it rings; hang up.
class LiveCallBar extends StatelessWidget {
  const LiveCallBar({required this.services, required this.onOpen, super.key});

  final Services services;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final calls = services.calls;
    final call = calls.live.firstOrNull;
    if (call == null) return const SizedBox.shrink();
    final ringing = call.state == CallState.ringing;
    return RCallBar(
      mode: callMode(call, waiting: calls.waitingForAudio(call.id)),
      label: callNumber(call),
      detail: callStateLabel(call.state),
      onOpen: onOpen,
      onAnswer: ringing ? () => unawaited(calls.answer(call)) : null,
      onHangUp: () => unawaited(calls.hangUp(call)),
    );
  }
}

/// The menu-bar panel: the phone, a call going on, then 短信, 电话 and 远程桌面, each opening the
/// main window at its page.
class MenuPanel extends StatelessWidget {
  const MenuPanel({required this.services, super.key});

  final Services services;

  @override
  Widget build(BuildContext context) {
    final nav = LinkNav.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([services.link, services.sms, services.calls]),
      builder: (context, _) {
        final link = services.link;
        final online = link.status == LinkStatus.online;
        final grants = link.grants;
        final latest = services.sms.threads.firstOrNull;
        String? notAllowed(String grant) => grants.contains(grant) ? null : '手机没有允许这台电脑使用';
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(RungicTokens.groupMargin, RungicTokens.spaceL, RungicTokens.groupMargin, RungicTokens.spaceL),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: RungicTokens.spaceL),
                child: PhoneHeader(services: services),
              ),
              OfflineNotice(link: link),
              if (services.calls.live.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: RungicTokens.spaceM),
                  child: LiveCallBar(services: services, onOpen: () => nav.open(Section.calls)),
                ),
              RListGroup(children: [
                RListRow(
                  title: '短信',
                  leading: const RIcon('message', size: RungicTokens.iconL),
                  subtitle: notAllowed('sms') ?? (latest == null ? '没有短信' : '${latest.address}：${latest.last.text}'),
                  subtitleMaxLines: 1,
                  value: services.sms.unread > 0 ? '${services.sms.unread} 条未读' : null,
                  accessory: RAccessory.chevron,
                  enabled: online && notAllowed('sms') == null,
                  onTap: () => nav.open(Section.sms),
                ),
                RListRow(
                  title: '电话',
                  leading: const RIcon('phone', size: RungicTokens.iconL),
                  subtitle: notAllowed('calls') ?? '拨号和最近通话',
                  accessory: RAccessory.chevron,
                  enabled: online && notAllowed('calls') == null,
                  onTap: () => nav.open(Section.calls),
                ),
                RListRow(
                  title: '远程桌面',
                  leading: const RIcon('monitor', size: RungicTokens.iconL),
                  subtitle: notAllowed('desktop') ?? '在这台电脑上操作手机的桌面',
                  accessory: RAccessory.chevron,
                  enabled: online && notAllowed('desktop') == null,
                  onTap: () => nav.open(Section.desktop),
                ),
              ]),
              const SizedBox(height: RungicTokens.spaceXl),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  RPillButton(label: '设置', icon: 'settings', onPressed: () => nav.open(Section.settings)),
                  RPillButton(label: '打开主窗口', onPressed: () => nav.open(Section.sms)),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The main window: the sidebar (the phone, a call going on, the pages, 设置 at the bottom) and the
/// page beside it.
class MainWindow extends StatelessWidget {
  const MainWindow({required this.services, required this.section, super.key});

  final Services services;
  final Section section;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: RungicTokens.sidebarWidth, child: Sidebar(services: services, section: section)),
        Container(width: RungicTokens.hairline, color: c.line),
        Expanded(
          child: IndexedStack(
            index: section.index,
            children: [
              SmsPage(services: services),
              CallsPage(services: services),
              DesktopEntryPage(services: services),
              SettingsPage(services: services),
            ],
          ),
        ),
      ],
    );
  }
}

class Sidebar extends StatelessWidget {
  const Sidebar({required this.services, required this.section, super.key});

  final Services services;
  final Section section;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    final nav = LinkNav.of(context);
    return ColoredBox(
      color: c.side,
      child: ListenableBuilder(
        listenable: Listenable.merge([services.link, services.sms, services.calls]),
        builder: (context, _) {
          final link = services.link;
          final online = link.status == LinkStatus.online;
          bool usable(String grant) => online && link.grants.contains(grant);
          RNavItem item(Section s, String label, String icon, {String? grant, int? count}) => RNavItem(
            label: label,
            icon: icon,
            current: section == s,
            count: count,
            enabled: grant == null || link.grants.contains(grant),
            onTap: () => nav.open(s),
          );
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceS, vertical: RungicTokens.spaceL),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(RungicTokens.spaceS, 0, RungicTokens.spaceS, RungicTokens.spaceL),
                  child: PhoneHeader(services: services),
                ),
                if (services.calls.live.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: RungicTokens.spaceM),
                    child: LiveCallBar(services: services, onOpen: () => nav.open(Section.calls)),
                  ),
                item(Section.sms, '短信', 'message', grant: 'sms', count: usable('sms') ? services.sms.unread : null),
                const SizedBox(height: RungicTokens.spaceXxs),
                item(Section.calls, '电话', 'phone', grant: 'calls'),
                const SizedBox(height: RungicTokens.spaceXxs),
                item(Section.desktop, '远程桌面', 'monitor', grant: 'desktop'),
                const Spacer(),
                item(Section.settings, '设置', 'settings'),
              ],
            ),
          );
        },
      ),
    );
  }
}
