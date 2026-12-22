// MOCK, NOT WIRED (design round for Kevin, 2026-12-22): more than one phone on one computer.
// The sidebar's phone becomes a menu (the paired phones to switch between, 添加手机), and 添加手机
// runs the steps of lib/src/ui/pair_page.dart beside the sidebar without replacing the phone in
// use. Built only from Link's Rungic components (lib/src/ui/rungic/) and the real pages, with
// fixture data; nothing here pairs or switches anything. Rendered by pair_mock_shots_test.dart.
//
// What is mirrored rather than reused, and why: PairPage's steps are private to its State and it
// adopts the new phone in place of the old one; the production change would give PairPage a title,
// a 取消 and an "add" mode instead of copying it, and PhoneLink a list of phones (store.dart's
// phones.json is a list already; PhoneLink keeps only the first).
// Sidebar is copied only to put the menu on its PhoneHeader.

import 'package:flutter/widgets.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';
import 'package:rungic_link_desktop/src/ui/rungic/rungic.dart';
import 'package:rungic_link_desktop/src/ui/shell.dart';
import 'package:rungic_link_desktop/src/ui/sms_page.dart';

/// A paired phone as the menu lists it.
class MockPhone {
  const MockPhone(this.name, this.line);

  final String name;

  /// Its state in one line (statusLine's words).
  final String line;
}

/// The sidebar's top: the real PhoneHeader, made a button that opens the phone menu (a chevron
/// says so). NavItem's fills: hover and pressed on the side panel.
class MockPhoneButton extends StatelessWidget {
  const MockPhoneButton({required this.services, this.forced, super.key});

  final Services services;
  final RVisual? forced;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    final radius = BorderRadius.circular(RungicTokens.radiusItem);
    return RPressable(
      onTap: () {},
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

/// shell.dart's Sidebar with [MockPhoneButton] on top. [section] null: no page is current (添加手机
/// is on view beside it).
class MockSidebar extends StatelessWidget {
  const MockSidebar({required this.services, required this.section, this.forcedHeader, super.key});

  final Services services;
  final Section? section;
  final RVisual? forcedHeader;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    final link = services.link;
    final online = link.status == LinkStatus.online;
    bool usable(String grant) => online && link.grants.contains(grant);
    RNavItem item(Section s, String label, String icon, {String? grant, int? count}) => RNavItem(
      label: label,
      icon: icon,
      current: section == s,
      count: count,
      enabled: grant == null || link.grants.contains(grant),
      onTap: () {},
    );
    return ColoredBox(
      color: c.side,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: RungicTokens.spaceS, vertical: RungicTokens.spaceL),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: RungicTokens.spaceS),
              child: MockPhoneButton(services: services, forced: forcedHeader),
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
      ),
    );
  }
}

/// The main window: [MockSidebar], the hairline, and [pane] (default: the real 短信 page).
class MockMainWindow extends StatelessWidget {
  const MockMainWindow({required this.services, this.section, this.pane, this.forcedHeader, super.key});

  final Services services;
  final Section? section;
  final Widget? pane;
  final RVisual? forcedHeader;

  @override
  Widget build(BuildContext context) {
    final c = RungicTheme.of(context).colors;
    return LinkNav(
      open: (_) {},
      section: section,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: RungicTokens.sidebarWidth,
            child: MockSidebar(services: services, section: section, forcedHeader: forcedHeader),
          ),
          Container(width: RungicTokens.hairline, color: c.line),
          Expanded(child: pane ?? SmsPage(services: services)),
        ],
      ),
    );
  }
}

/// The phone menu: ChoiceSheet's look (sheet.dart: handle, title, a ChoiceRow per phone) with one
/// more group under the choices, 添加手机. Shown over the window on the scrim, as showRChoiceSheet
/// puts it. The one addition to ChoiceSheet: an action row after the choices.
class MockPhoneMenu extends StatelessWidget {
  const MockPhoneMenu({required this.phones, required this.current, super.key});

  final List<MockPhone> phones;
  final String current;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    const top = Radius.circular(RungicTokens.radiusSheet);
    return ColoredBox(
      color: c.scrim,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: RungicTokens.readingWidth),
          child: DecoratedBox(
            decoration: BoxDecoration(color: c.background, borderRadius: const BorderRadius.vertical(top: top)),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: RungicTokens.sheetHandleTop),
                Center(
                  child: Container(
                    width: RungicTokens.sheetHandleWidth,
                    height: RungicTokens.sheetHandleHeight,
                    decoration: BoxDecoration(color: c.fill2, borderRadius: BorderRadius.circular(RungicTokens.radiusXs)),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(RungicTokens.gutter, RungicTokens.spaceM, RungicTokens.gutter, RungicTokens.spaceS),
                  child: Text('手机', style: t.text(RungicTokens.title)),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: RungicTokens.groupMargin),
                  child: RListGroup(children: [
                    for (final phone in phones)
                      RChoiceRow(title: phone.name, subtitle: phone.line, checked: phone.name == current, onTap: () {}),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(RungicTokens.groupMargin, RungicTokens.spaceM, RungicTokens.groupMargin, RungicTokens.spaceXxl),
                  child: RListGroup(children: [
                    RListRow(
                      title: '添加手机',
                      leading: const RIcon('plus', size: RungicTokens.iconL),
                      accessory: RAccessory.chevron,
                      onTap: () {},
                    ),
                  ]),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A phone found on the LAN (LanDiscovery's PhoneAdvert, as the list shows it).
class MockFound {
  const MockFound(this.name, this.host, {this.added = false});

  final String name;
  final String host;

  /// Already paired with this computer: listed, not offered again.
  final bool added;
}

enum AddStep { choose, compare, waiting }

/// 添加手机 beside the sidebar: PairPage's steps (choose, compare, waiting) with its words, under
/// the title 添加手机 with 取消. The phone in use stays connected until the new one is paired.
class MockAddPhonePane extends StatelessWidget {
  const MockAddPhonePane({required this.step, this.found = const [], this.phone = 'G100 S', this.host = '192.168.31.120',
                          this.code = '482913', super.key});

  final AddStep step;
  final List<MockFound> found;
  final String phone;
  final String host;
  final String code;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      RPageHeader(
        title: '添加手机',
        actions: [if (step == AddStep.choose) RPillButton(label: '取消', compact: true, onPressed: () {})],
      ),
      Expanded(
        child: step == AddStep.waiting
            ? REmptyState(
                busy: true,
                message: '等手机上点“一致”…',
                action: RSecondaryButton(label: '取消', onPressed: () {}),
              )
            // RPageBody (the settings page's column) instead of PairPage's: the window is wide.
            : RPageBody(children: [step == AddStep.compare ? _compare(context) : _choose(context)]),
      ),
    ],
  );

  // pair_page.dart _choose, with the phones already added listed but not offered.
  Widget _choose(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Padding(
        padding: EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs),
        child: RNote('在手机上打开“设置 › 连接电脑”，然后在这里选它。两边会显示同一串数字。'),
      ),
      const SizedBox(height: RungicTokens.spaceL),
      const RSectionLabel('局域网里的手机', inset: RungicTokens.spaceXs),
      RListGroup(children: [
        for (final f in found)
          RListRow(
            title: f.name,
            subtitle: f.host,
            leading: const RIcon('phone', size: RungicTokens.iconL),
            value: f.added ? '已添加' : null,
            accessory: f.added ? RAccessory.none : RAccessory.chevron,
            enabled: !f.added,
            onTap: f.added ? null : () {},
          ),
      ]),
      const SizedBox(height: RungicTokens.spaceL),
      Align(
        alignment: Alignment.centerLeft,
        child: RPillButton(label: '用地址或组网名连接', onPressed: () {}),
      ),
    ],
  );

  // pair_page.dart _compare.
  Widget _compare(BuildContext context) {
    final t = RungicTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: RungicTokens.spaceL),
        Text(phone, textAlign: TextAlign.center, style: t.text(RungicTokens.title)),
        Text(host, textAlign: TextAlign.center, style: t.text(RungicTokens.label, color: t.colors.dim)),
        const SizedBox(height: RungicTokens.space3xl),
        Text('${code.substring(0, 3)} ${code.substring(3)}', textAlign: TextAlign.center,
             style: t.text(RungicTokens.heading, mono: true, tabular: true)),
        const SizedBox(height: RungicTokens.space3xl),
        Text('和手机上显示的数字一致吗？一致的话两边都点“一致”。', textAlign: TextAlign.center, style: t.text(RungicTokens.callout)),
        const SizedBox(height: RungicTokens.spaceXl),
        RPrimaryButton(label: '一致', expand: true, onPressed: () {}),
        const SizedBox(height: RungicTokens.spaceS),
        RSecondaryButton(label: '不一致', expand: true, onPressed: () {}),
      ],
    );
  }
}

/// Fixture: the device status of a phone that is online on Wi-Fi.
const mockOnline = DeviceStatus(battery: 82, charging: false, network: 'wifi', sims: [
  Sim(subscription: 1, label: '中国电信', defaultSms: true, defaultVoice: true),
]);
