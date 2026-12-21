import 'package:charcoal_icons/charcoal_icons.dart';
import 'package:charcoal_ui/charcoal_ui.dart';
import 'package:flutter/material.dart';

import '../protocol/phone_link.dart';
import 'app.dart';
import 'calls_page.dart';
import 'desktop_page.dart';
import 'settings_page.dart';
import 'sms_page.dart';

/// The menu-bar panel (the design's 菜单栏面板): the phone and how it is reached, then one row per
/// capability. Rows the phone did not grant say so instead of opening.
class HomePage extends StatefulWidget {
  const HomePage({required this.services, super.key});

  final Services services;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  Services get s => widget.services;

  @override
  void initState() {
    super.initState();
    s.link.addListener(_publishStatus);
    _publishStatus();
  }

  @override
  void dispose() {
    s.link.removeListener(_publishStatus);
    super.dispose();
  }

  /// The menu-bar item follows the link: the battery beside the icon while online.
  void _publishStatus() {
    final link = s.link;
    final online = link.status == LinkStatus.online;
    final battery = link.device?.battery;
    s.native.setStatus(
      title: online && battery != null ? '$battery%' : '',
      tooltip: '${link.phone?.name ?? 'Rungic'} · ${_statusLine(link)}',
      online: online,
    );
  }

  static String _statusLine(PhoneLink link) {
    final device = link.device;
    return switch (link.status) {
      LinkStatus.online => [
        routeLabel(link.endpoint?.route),
        if (link.endpoint case final e?) e.host,
        if (device?.battery case final b?) '电量 $b%${device?.charging == true ? '（接着电源）' : ''}',
        if (device?.network case final n?) switch (n) { 'wifi' => 'Wi-Fi', 'cellular' => '蜂窝网络', _ => '无网络' },
      ].join(' · '),
      LinkStatus.connecting => '正在连接…',
      LinkStatus.offline => '不在线',
      LinkStatus.unpaired => '未配对',
    };
  }

  void _open(Widget page) => Navigator.of(context).push(CharcoalPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([s.link, s.sms, s.calls]),
    builder: (context, _) {
      final link = s.link;
      final online = link.status == LinkStatus.online;
      final grants = link.grants;
      final latest = s.sms.threads.firstOrNull;
      final call = s.calls.live.firstOrNull;
      String? notGranted(String grant) => grants.contains(grant) ? null : '手机没有允许';
      return CharcoalScaffold(
        navigationBar: CharcoalNavigationBar(
          title: Text(link.phone?.name ?? 'Rungic Link'),
          trailing: CharcoalIconButton(
            icon: const CharcoalIconView(CharcoalIcons.setting),
            semanticLabel: '设置与已配对设备',
            onPressed: () => _open(SettingsPage(services: s)),
          ),
        ),
        body: SingleChildScrollView(
          child: CharcoalPadding(
            padding: const CharcoalInset.all(CharcoalSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                CharcoalCard(
                  child: Row(
                    children: [
                      CharcoalStatusDot(online ? CharcoalTone.positive : CharcoalTone.neutral),
                      const CharcoalGap.horizontal(CharcoalSpace.sm),
                      Expanded(child: CharcoalText(_statusLine(link), tone: CharcoalTextTone.secondary)),
                    ],
                  ),
                ),
                if (!online && link.status != LinkStatus.connecting) ...[
                  const CharcoalGap(CharcoalSpace.md),
                  CharcoalBanner(
                    tone: CharcoalTone.notice,
                    message: link.lastError == null ? '手机不在线，稍后自动重连。' : '手机不在线：${link.lastError}',
                    action: CharcoalButton(size: CharcoalButtonSize.small, onPressed: link.connectNow, child: const Text('重试')),
                  ),
                ],
                const CharcoalGap(CharcoalSpace.md),
                CharcoalList(children: [
                  CharcoalListRow(
                    title: '短信',
                    leading: const CharcoalIconView(CharcoalIcons.message),
                    subtitle: notGranted('sms') ?? (latest == null ? '没有短信' : '${latest.address}：${latest.last.text}'),
                    subtitleMaxLines: 1,
                    trailing: [if (s.sms.unread > 0) CharcoalBadge('${s.sms.unread}')],
                    onPressed: online && notGranted('sms') == null ? () => _open(SmsPage(services: s)) : null,
                  ),
                  CharcoalListRow(
                    title: '电话',
                    leading: const CharcoalIconView(CharcoalIcons.dial),
                    subtitle: notGranted('calls') ??
                        (call == null ? '拨号' : '${call.number} · ${callStateLabel(call.state)}'),
                    trailing: [if (call != null) const CharcoalStatusDot(CharcoalTone.positive)],
                    onPressed: online && notGranted('calls') == null ? () => _open(CallsPage(services: s)) : null,
                  ),
                  const CharcoalListRow(
                    title: '相册',
                    leading: CharcoalIconView(CharcoalIcons.images, tone: CharcoalIconTone.disabled),
                    subtitle: '第二期（协议里还没有 rl-media/1）',
                  ),
                  CharcoalListRow(
                    title: '远程桌面',
                    leading: const CharcoalIconView(CharcoalIcons.viewFull),
                    subtitle: notGranted('desktop') ?? '我的桌面',
                    onPressed: online && notGranted('desktop') == null ? () => _open(DesktopPage(services: s)) : null,
                  ),
                ]),
              ],
            ),
          ),
        ),
      );
    },
  );
}
