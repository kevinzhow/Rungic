import 'dart:async';

import 'package:flutter/widgets.dart';

import '../app/phones.dart';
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
  const LinkNav({required this.open, required this.section, this.addPhone, required super.child, super.key});

  final void Function(Section section) open;

  /// 添加手机 (the phone menu): the pair page beside the phone in use. Null where nothing adds.
  final VoidCallback? addPhone;

  /// The page on view in the main window; null while the panel shows.
  final Section? section;

  static LinkNav of(BuildContext context) => maybeOf(context)!;

  /// Null for a page shown on its own (renders, tests).
  static LinkNav? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<LinkNav>();

  @override
  bool updateShouldNotify(LinkNav old) => old.section != section;
}

/// Two faces of the one window (docs/123): the panel under the menu-bar item (pairing, the
/// phone's state, a way into each part) and the main window (短信, 电话, 远程桌面 and 设置). Closing
/// the window hides it; the next click on the menu-bar item shows the panel again. Without a menu
/// bar (LinkCapabilities.menuBar: Android) there is no panel: the app opens at 短信.
///
/// The main window follows its width (RungicWidth), never the platform: expanded, the sidebar
/// beside the page; medium, a rail of the sections; compact, one pane and the sections in a bar at
/// the bottom. A Mac window made narrow looks as a phone does.
///
/// With several phones (docs/123 “几台手机”) the pages show the one on view ([Phones.active]) and
/// are built afresh when another is shown; the phone menu (the phone at the top of the sidebar and
/// the panel, 设置's phone row) switches and adds. 添加手机 puts the pair page where the pages are.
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
  bool get _panel => s.capabilities.menuBar;
  late Section? _section = widget.initial ?? (_panel ? null : Section.sms);
  StreamSubscription<void>? _hidden;

  /// The pair page is out for 添加手机.
  bool _adding = false;

  /// The link [_linkChanged] listens to: the phone on view's.
  late PhoneLink _watched = s.link;

  @override
  void initState() {
    super.initState();
    _watched.addListener(_linkChanged);
    // Phones hears a text's notification tap before any page does (it listens from the start), so
    // this runs first: the SMS page, built for that text's phone, then takes the conversation.
    s.phones.addListener(_phonesChanged);
    _hidden = s.native.windowHidden.listen((_) => _toPanel());
    s.background?.addListener(_backgroundChanged);
    _publishStatus();
  }

  @override
  void dispose() {
    _watched.removeListener(_linkChanged);
    s.phones.removeListener(_phonesChanged);
    s.background?.removeListener(_backgroundChanged);
    unawaited(_hidden?.cancel());
    super.dispose();
  }

  /// A phone shown, added or removed, a pairing started or ended, a text's notification tapped.
  void _phonesChanged() {
    if (!mounted) return;
    if (!identical(_watched, s.link)) {
      _watched.removeListener(_linkChanged);
      _watched = s.link..addListener(_linkChanged);
      Navigator.of(context).popUntil((route) => route.isFirst);   // a page of the other phone's
    }
    setState(() {});
    _publishStatus();
    _smsOpening();
  }

  void _addPhone() {
    if (!mounted) return;
    final wasPanel = _section == null;
    setState(() {
      _adding = true;
      _section ??= Section.sms;
    });
    if (wasPanel && _panel) unawaited(s.native.setLargeWindow(true));
  }

  void _addDone() {
    if (mounted && _adding) setState(() => _adding = false);
  }

  /// Android, once: may Link stay connected in the background (BackgroundCare)? Plain words, the
  /// system's own dialog behind 允许, and where the maker's autostart switch is when it has one.
  void _backgroundChanged() {
    final care = s.background;
    if (care == null || !mounted || !care.takePrompt()) return;
    final autostart = care.info?.autostart;
    unawaited(showRChoiceSheet<String>(
      context,
      title: '让 Rungic Link 在后台连着手机',
      current: '',
      choices: [
        const RChoice('allow', '允许在后台运行',
            subtitle: '系统接着会问一次，选“允许”。这样 Rungic Link 不在屏幕上、屏幕关着时，手机的来电和短信也能马上到这台设备。'),
        if (autostart != null) RChoice('autostart', '打开应用信息', subtitle: autostart),
        const RChoice('later', '以后再说', subtitle: '随时可以在 设置 › 后台运行 里打开'),
      ],
      onChosen: (choice) {
        switch (choice) {
          case 'allow':
            unawaited(care.allow());
          case 'autostart':
            unawaited(care.openAppSettings());
        }
      },
    ));
  }

  void _linkChanged() {
    _publishStatus();
    if (s.link.status == LinkStatus.unpaired && _section != null) _toPanel();
    if (mounted) setState(() {});
  }

  /// A tap on a text's notification: to the SMS page, over whatever was open (a remote desktop too).
  void _smsOpening() {
    if (s.sms.opening == null || !mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    if (_section != Section.sms) _open(Section.sms);
  }

  void _open(Section section) {
    if (s.link.status == LinkStatus.unpaired) return;
    final wasPanel = _section == null;
    setState(() {
      _section = section;
      _adding = false;
    });
    if (wasPanel && _panel) unawaited(s.native.setLargeWindow(true));
  }

  void _toPanel() {
    if (!_panel || _section == null || !mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    setState(() {
      _section = null;
      _adding = false;
    });
    unawaited(s.native.setLargeWindow(false));
  }

  /// The menu-bar item (Android: the ongoing notification) follows the phone on view: the battery
  /// beside the icon while online. Any phone paired, or a pairing under way, counts as paired, so
  /// Android's foreground service keeps the app on the network for every phone, and while the
  /// person reads the digits elsewhere (Phones.pairing).
  void _publishStatus() {
    final link = s.link;
    final online = link.status == LinkStatus.online;
    final battery = link.device?.battery;
    final pairing = s.phones.sessions.isEmpty && s.phones.pairing;
    unawaited(s.native.setStatus(
      title: online && battery != null ? '$battery%' : '',
      tooltip: pairing ? '正在配对…' : '${phoneName(link.phone?.name)} · ${statusLine(link)}',
      online: online,
      paired: s.phones.sessions.isNotEmpty || s.phones.pairing,
    ));
  }

  @override
  Widget build(BuildContext context) => Builder(
    builder: (context) {
      final unpaired = s.link.status == LinkStatus.unpaired;
      final section = unpaired ? null : _section ?? (_panel ? null : Section.sms);
      // Each face lies in REdgeFrame (edge to edge: the system's bars, cut-outs and the soft
      // keyboard; all zero on a Mac), which paints its own ground: under a page with a remote
      // desktop RungicFrame paints none (RungicFrame.seeThrough), and this page still shows while
      // that one slides in.
      return LinkNav(
        open: _open,
        section: _adding ? null : section,
        addPhone: _addPhone,
        // Built afresh for each phone shown: every page listens to that phone's link and centres.
        child: KeyedSubtree(
          key: ObjectKey(s.phones.active),
          child: unpaired
              ? REdgeFrame(body: PairPage(services: s))
              : section == null
              ? REdgeFrame(body: MenuPanel(services: s))
              : MainWindow(services: s, section: section, adding: _adding ? PairPage(services: s, adding: true, onDone: _addDone) : null),
        ),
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
              Text(phoneName(link.phone?.name), maxLines: 1, overflow: TextOverflow.ellipsis, style: t.text(RungicTokens.title)),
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

/// The phone menu (docs/123 “几台手机”): the paired phones to show (ChoiceSheet, each with its
/// state), and 添加手机 under them. Choosing one only changes which phone is on view; all stay
/// connected.
Future<void> showPhoneMenu(BuildContext context, Services services) {
  final phones = services.phones;
  final names = [for (final s in phones.sessions) phoneName(s.link.phone?.name)];
  String title(int i) {
    final name = names[i];
    if (names.where((n) => n == name).length < 2) return name;
    // Two phones by one name: where each is reached tells them apart.
    final address = phones.sessions[i].link.phone?.addresses.firstOrNull;
    return address == null ? name : '$name（${address.host}）';
  }
  final add = LinkNav.maybeOf(context)?.addPhone;
  return showRChoiceSheet<PhoneSession>(
    context,
    title: '手机',
    current: phones.active,
    choices: [
      for (final (i, session) in phones.sessions.indexed) RChoice(session, title(i), subtitle: statusLine(session.link)),
    ],
    onChosen: (session) => unawaited(phones.show(session)),
    action: add == null ? null : RSheetAction('添加手机', icon: 'plus', onTap: add),
  );
}

/// [PhoneHeader] as the button that opens the phone menu (a chevron says so). NavItem's fills:
/// hover and pressed on the side panel.
class PhoneMenuButton extends StatelessWidget {
  const PhoneMenuButton({required this.services, this.forced, super.key});

  final Services services;

  /// Renders: the look of a state (hover, pressed).
  final RVisual? forced;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    final radius = BorderRadius.circular(RungicTokens.radiusItem);
    return RPressable(
      onTap: () => unawaited(showPhoneMenu(context, services)),
      forced: forced,
      radius: radius,
      semanticLabel: '切换手机或添加手机',
      builder: (context, visual) => AnimatedContainer(
        duration: RungicTokens.quick,
        padding: const EdgeInsets.all(RungicTokens.spaceS),
        decoration: BoxDecoration(
          color: switch (visual) {
            RVisual.pressed => c.fill2,
            RVisual.hover => c.hover(c.side, c.fill2),
            _ => rungicClear(c.fill2),
          },
          borderRadius: radius,
        ),
        child: Row(children: [
          Expanded(child: PhoneHeader(services: services)),
          const SizedBox(width: RungicTokens.spaceXs),
          RIcon('chevron-down', color: c.dim, size: RungicTokens.iconM),
        ]),
      ),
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

/// The call going on, as CallBar: opens 电话; answer while it rings; hang up. The phone on view's
/// call, else another phone's (Phones.callSession), named by its phone; opening that one shows its
/// phone first.
class LiveCallBar extends StatelessWidget {
  const LiveCallBar({required this.services, required this.onOpen, super.key});

  final Services services;
  final VoidCallback onOpen;

  /// Whether any phone has a call going on.
  static bool shows(Services services) => services.phones.callSession != null;

  @override
  Widget build(BuildContext context) {
    final session = services.phones.callSession;
    final calls = session?.calls;
    final call = calls?.live.firstOrNull;
    if (session == null || calls == null || call == null) return const SizedBox.shrink();
    final ringing = call.state == CallState.ringing;
    final elsewhere = !identical(session, services.phones.active);
    return RCallBar(
      mode: callMode(call, waiting: calls.waitingForAudio(call.id)),
      label: callNumber(call),
      detail: elsewhere ? '${callStateLabel(call.state)} · ${phoneName(session.link.phone?.name)}' : callStateLabel(call.state),
      onOpen: elsewhere
          ? () {
              unawaited(services.phones.show(session));
              onOpen();
            }
          : onOpen,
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
      listenable: Listenable.merge([services.link, services.sms, services.calls, services.phones.activity]),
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
                padding: const EdgeInsets.only(bottom: RungicTokens.spaceM),
                child: PhoneMenuButton(services: services),
              ),
              OfflineNotice(link: link),
              if (LiveCallBar.shows(services))
                Padding(
                  padding: const EdgeInsets.only(bottom: RungicTokens.spaceM),
                  child: LiveCallBar(services: services, onOpen: () => nav.open(Section.calls)),
                ),
              RListGroup(children: [
                RListRow(
                  title: '短信',
                  leading: const RIcon('message', size: RungicTokens.iconL),
                  subtitle: notAllowed('sms') ?? (latest == null ? '没有短信' : services.sms.sender(latest.address).line),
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

/// The main window at its width (RungicWidth): expanded, the sidebar (the phone, a call going on,
/// the pages, 设置 at the bottom) and the page beside it; medium, a rail of the sections; compact,
/// the page alone with the sections in a bar at the bottom (hidden while the keyboard is up). The
/// pages are the same widgets at every width and keep their state when the window is resized.
class MainWindow extends StatefulWidget {
  const MainWindow({required this.services, required this.section, this.adding, super.key});

  final Services services;
  final Section section;

  /// 添加手机: the pair page in the pages' place, no section current.
  final Widget? adding;

  @override
  State<MainWindow> createState() => _MainWindowState();
}

class _MainWindowState extends State<MainWindow> {
  final _pages = GlobalKey(debugLabel: 'pages');

  @override
  Widget build(BuildContext context) {
    final services = widget.services;
    final section = widget.adding == null ? widget.section : null;
    final width = RungicWidth.of(context);
    final pages = widget.adding ?? IndexedStack(
      key: _pages,
      index: widget.section.index,
      children: [
        SmsPage(services: services),
        CallsPage(services: services),
        DesktopEntryPage(services: services),
        SettingsPage(services: services),
      ],
    );
    if (width == RungicWidth.expanded) {
      return REdgeFrame(
        side: SizedBox(width: RungicTokens.sidebarWidth, child: Sidebar(services: services, section: section)),
        body: pages,
      );
    }
    final nav = LinkNav.of(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    // The page, with what the sidebar would say above and below it: the phone offline, the call.
    final body = ListenableBuilder(
      listenable: Listenable.merge([services.link, services.calls, services.phones.activity]),
      builder: (context, child) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (services.link.status == LinkStatus.offline)
            Padding(
              padding: const EdgeInsets.fromLTRB(RungicTokens.groupMargin, RungicTokens.spaceS, RungicTokens.groupMargin, 0),
              child: OfflineNotice(link: services.link),
            ),
          Expanded(child: child!),
          if (LiveCallBar.shows(services) && section != Section.calls && !keyboard)
            Padding(
              padding: const EdgeInsets.fromLTRB(RungicTokens.groupMargin, RungicTokens.spaceS, RungicTokens.groupMargin, RungicTokens.spaceS),
              child: LiveCallBar(services: services, onOpen: () => nav.open(Section.calls)),
            ),
        ],
      ),
      child: pages,
    );
    // The rail or the bar at the bottom on the side panel's ground, out to the screen's edges.
    if (width == RungicWidth.medium) {
      return REdgeFrame(
        side: SizedBox(
          width: RungicTokens.railWidth,
          child: SectionTabs(services: services, section: section, axis: Axis.vertical),
        ),
        body: body,
      );
    }
    return REdgeFrame(
      body: body,
      bottom: keyboard ? null : SectionTabs(services: services, section: section, axis: Axis.horizontal),
    );
  }
}

/// The sections as RSectionTabs: a rail (medium) or the bar at the bottom (compact). Gated by the
/// phone's grants as the sidebar is; 短信 counts the unread.
class SectionTabs extends StatelessWidget {
  const SectionTabs({required this.services, required this.section, required this.axis, super.key});

  final Services services;

  /// Null while 添加手机 is out.
  final Section? section;
  final Axis axis;

  @override
  Widget build(BuildContext context) {
    final nav = LinkNav.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([services.link, services.sms]),
      builder: (context, _) {
        final link = services.link;
        final online = link.status == LinkStatus.online;
        Widget tab(Section s, String label, String icon, {String? grant, int? count}) => RSectionTab(
          key: ValueKey('tab-${s.name}'),
          label: label,
          icon: icon,
          current: section == s,
          count: count,
          enabled: grant == null || link.grants.contains(grant),
          onTap: () => nav.open(s),
        );
        final tabs = [
          tab(Section.sms, '短信', 'message', grant: 'sms',
              count: online && link.grants.contains('sms') ? services.sms.unread : null),
          tab(Section.calls, '电话', 'phone', grant: 'calls'),
          tab(Section.desktop, '远程桌面', 'monitor', grant: 'desktop'),
          tab(Section.settings, '设置', 'settings'),
        ];
        if (axis == Axis.horizontal) {
          return Row(children: [for (final t in tabs) Expanded(child: t)]);
        }
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs, vertical: RungicTokens.spaceL),
          child: Column(
            children: [
              for (final t in tabs.take(3)) ...[t, const SizedBox(height: RungicTokens.spaceS)],
              const Spacer(),
              tabs.last,
            ],
          ),
        );
      },
    );
  }
}

class Sidebar extends StatelessWidget {
  const Sidebar({required this.services, required this.section, super.key});

  final Services services;

  /// Null while 添加手机 is out.
  final Section? section;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    final nav = LinkNav.of(context);
    return ColoredBox(
      color: c.side,
      child: ListenableBuilder(
        listenable: Listenable.merge([services.link, services.sms, services.calls, services.phones.activity]),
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
                  padding: const EdgeInsets.only(bottom: RungicTokens.spaceS),
                  child: PhoneMenuButton(services: services),
                ),
                if (LiveCallBar.shows(services))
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
