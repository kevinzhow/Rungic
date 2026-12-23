import 'dart:async';

import 'package:flutter/widgets.dart';

import '../protocol/connection.dart';
import '../protocol/phone_link.dart';
import '../protocol/store.dart';
import 'app.dart';
import 'mic_test_page.dart';
import 'rungic/rungic.dart';
import 'shell.dart';

/// 设置: the phone on view (a tap opens the phone menu: the other phones, 添加手机), how it is
/// reached (连接方式) and what it allows, removing it (only it: the other phones stay); 后台运行
/// (Android: battery optimisation and the maker's autostart switch, BackgroundCare); 高级
/// (folded: the port, changing the address, this computer's id); 调试 (folded: 麦克风测试 and the test
/// phrase).
class SettingsPage extends StatefulWidget {
  const SettingsPage({required this.services, this.advancedOpen = false, this.debugOpen = false, super.key});

  final Services services;

  /// Renders and tests: start with 高级 or 调试 unfolded.
  final bool advancedOpen;
  final bool debugOpen;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _address = TextEditingController();
  late bool _advanced = widget.advancedOpen;
  late bool _debug = widget.debugOpen;
  bool _micTest = false;
  bool _confirmRemove = false;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  /// The person chose another address (§2): from now on the phone is reached there and only there.
  Future<void> _change() async {
    final address = typedAddress(_address.text);
    if (address == null) return;
    await widget.services.link.setAddress(address);
    _address.clear();
    if (mounted) setState(() {});
  }

  Future<void> _forget() async {
    setState(() => _confirmRemove = false);
    final phones = widget.services.phones;
    await phones.forget(phones.active);
  }

  /// 连接方式: the route and the address, e.g. 局域网 · 192.168.8.207 (where the phone is now when
  /// reached over the LAN), SwiftWire 组网 · 10.77.0.26.
  static String _route(PhoneLink link) {
    final address = link.phone?.addresses.firstOrNull;
    if (address == null) return '未设置';
    final endpoint = link.endpoint;
    final shown = address.route == LinkRoute.lan && endpoint != null && endpoint.route == LinkRoute.lan
        ? endpoint.host
        : address.shown;
    return '${routeLabel(address.route)} · $shown';
  }

  static const _grantNames = {'sms': '短信', 'calls': '电话', 'desktop': '远程桌面', 'android': 'Android 屏幕'};

  @override
  Widget build(BuildContext context) {
    if (_micTest) return MicTestPage(services: widget.services, onBack: () => setState(() => _micTest = false));
    final s = widget.services;
    return ListenableBuilder(
      listenable: Listenable.merge([s.link, s.native.callAudio.debug, ?s.background]),
      builder: (context, _) {
        final link = s.link;
        final phone = link.phone;
        final debug = s.native.callAudio.debug;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const RPageHeader(title: '设置'),
            Expanded(
              child: RPageBody(
                children: [
                  if (phone != null) ...[
                    const RSectionLabel('手机', inset: RungicTokens.spaceXs),
                    RListGroup(children: [
                      RListRow(
                        title: phoneName(phone.name),
                        subtitle: statusLine(link),
                        dot: link.status == LinkStatus.online ? RDot.positive : RDot.none,
                        value: s.phones.sessions.length > 1 ? '${s.phones.sessions.length} 台手机' : null,
                        accessory: RAccessory.chevron,
                        onTap: () => unawaited(showPhoneMenu(context, s)),
                      ),
                      RListRow(title: '连接方式', subtitle: _route(link)),
                      RListRow(
                        title: '允许${s.capabilities.here}使用',
                        subtitle: link.grants.isEmpty ? '无' : [for (final g in link.grants) _grantNames[g] ?? g].join('、'),
                      ),
                    ]),
                    const SizedBox(height: RungicTokens.spaceS),
                    if (_confirmRemove)
                      RNotice(
                        '${s.capabilities.here}不再连接这台手机；手机在线时也会忘掉${s.capabilities.here}。以后要用得重新配对。',
                        tone: RTone.attention,
                        action: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            RPillButton(label: '取消', compact: true, onPressed: () => setState(() => _confirmRemove = false)),
                            const SizedBox(width: RungicTokens.spaceS),
                            RPillButton(label: '移除', compact: true, negative: true, onPressed: () => unawaited(_forget())),
                          ],
                        ),
                      )
                    else
                      Align(
                        alignment: Alignment.centerLeft,
                        child: RSecondaryButton(label: '移除这台手机…', negative: true, onPressed: () => setState(() => _confirmRemove = true)),
                      ),
                  ],
                  ..._backgroundSection(),
                  const SizedBox(height: RungicTokens.spaceS),
                  _fold('高级', '连接方式和${s.capabilities.here}的编号', _advanced, () => setState(() => _advanced = !_advanced)),
                  if (_advanced) ..._advancedSection(),
                  const SizedBox(height: RungicTokens.spaceM),
                  _fold('调试', '麦克风测试和测试语音', _debug, () => setState(() => _debug = !_debug)),
                  if (_debug) ...[
                    const SizedBox(height: RungicTokens.spaceS),
                    RListGroup(children: [
                      RListRow(
                        title: '麦克风测试',
                        subtitle: '权限、输入设备、电平、录音回放',
                        accessory: RAccessory.chevron,
                        onTap: () => setState(() => _micTest = true),
                      ),
                      RToggleRow(
                        title: '用测试语音代替麦克风',
                        subtitle: '循环发“测试，一，二，三，四，五。”，通话里也生效；用完记得关掉',
                        value: debug.loop,
                        onChanged: (on) => unawaited(debug.setLoop(on)),
                      ),
                      RListRow(
                        title: debug.speaking ? '正在发测试语音…' : '发一次测试语音',
                        subtitle: '通话里，或麦克风测试开着时，对方会听到它一次',
                        onTap: debug.speaking ? null : () => unawaited(debug.playOnce()),
                        enabled: !debug.speaking,
                      ),
                    ]),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// 后台运行 (Android): whether Link may keep the link up with the screen off, and where the maker's
  /// own autostart switch is.
  List<Widget> _backgroundSection() {
    final care = widget.services.background;
    final info = care?.info;
    if (care == null || info == null) return const [];
    return [
      const SizedBox(height: RungicTokens.spaceS),
      const RSectionLabel('后台运行', inset: RungicTokens.spaceXs),
      RListGroup(children: [
        RListRow(
          title: '不受电池优化限制',
          subtitle: info.batteryExempt
              ? 'Rungic Link 不在屏幕上时也连着手机，来电和短信马上到'
              : '没有允许时，屏幕关上一阵后系统可能断开连接，来电和短信改由推送送到',
          value: info.batteryExempt ? '已允许' : '去设置',
          dot: info.batteryExempt ? RDot.positive : RDot.none,
          accessory: info.batteryExempt ? RAccessory.none : RAccessory.external,
          subtitleMaxLines: 3,
          onTap: info.batteryExempt ? null : () => unawaited(care.openBatterySettings()),
        ),
        if (info.autostart case final autostart?)
          RListRow(
            title: '自启动',
            subtitle: autostart,
            subtitleMaxLines: 4,
            accessory: RAccessory.external,
            onTap: () => unawaited(care.openAppSettings()),
          ),
      ]),
    ];
  }

  /// A folded section: its name and what is in it, a chevron that turns down when open.
  Widget _fold(String title, String subtitle, bool open, VoidCallback toggle) {
    final c = RungicTheme.of(context).colors;
    return RListGroup(children: [
      RListRow(
        title: title,
        subtitle: subtitle,
        onTap: toggle,
        toggled: open,
        trailing: (_) => RIcon(open ? 'chevron-down' : 'chevron', size: RungicTokens.iconM, color: c.dim),
      ),
    ]);
  }

  List<Widget> _advancedSection() {
    final s = widget.services;
    final phone = s.link.phone;
    return [
      if (phone != null) ...[
        const RSectionLabel('连接', inset: RungicTokens.spaceXs),
        RListGroup(children: [
          RListRow(
            title: '连接端口',
            subtitle: '手机连上时会告诉${s.capabilities.here}；一般不用管',
            value: '${phone.portOrDefault}',
            valueMono: true,
          ),
        ]),
        const RSectionLabel('这台手机', inset: RungicTokens.spaceXs),
        RListGroup(children: [
          RListRow(
            title: '编号',
            subtitle: phone.name.trim().isEmpty || phoneName(phone.name) == phone.name.trim() ? null : '手机报的名字：${phone.name.trim()}',
            value: phone.id.substring(0, 16),
            valueMono: true,
          ),
        ]),
        const RSectionLabel('换一个连接方式', inset: RungicTokens.spaceXs),
        RField(
          controller: _address,
          label: '换一个地址',
          placeholder: '例如 10.77.0.26、g100.wire.net 或 192.168.1.20',
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => unawaited(_change()),
        ),
        const SizedBox(height: RungicTokens.spaceS),
        Wrap(
          spacing: RungicTokens.spaceS,
          runSpacing: RungicTokens.spaceS,
          children: [
            RPillButton(label: '改用这个地址', onPressed: typedAddress(_address.text) == null ? null : () => unawaited(_change())),
            if (phone.addresses.firstOrNull?.route != LinkRoute.lan)
              for (final advert in s.link.seenOnLan.take(1))
                RPillButton(
                  label: '改用局域网（${advert.hosts.first}）',
                  onPressed: () => unawaited(s.link.setAddress(PhoneAddress(advert.hosts.first, LinkRoute.lan))),
                ),
          ],
        ),
        const SizedBox(height: RungicTokens.spaceS),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: RungicTokens.spaceXs),
          child: RNote('只用这里的方式连手机：连不上就显示不在线，不会自己换成别的网络。填 SwiftWire 组网里的名字或地址，或手机的 IP 地址。'),
        ),
      ],
      RSectionLabel(s.capabilities.here, inset: RungicTokens.spaceXs),
      RListGroup(children: [
        RListRow(
          title: '编号',
          subtitle: '手机“已连接的电脑”里显示的就是它的开头',
          value: s.identity.id.substring(0, 16),
          valueMono: true,
        ),
      ]),
    ];
  }
}
