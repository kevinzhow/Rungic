import 'package:charcoal_icons/charcoal_icons.dart';
import 'package:charcoal_ui/charcoal_ui.dart';
import 'package:flutter/material.dart';

import '../protocol/connection.dart';
import '../protocol/store.dart';
import 'app.dart';
import 'mic_test_page.dart';

/// 设置与已配对设备: the paired phone, its addresses (add a SwiftWire name here), what it allowed,
/// this computer's id, and removing the phone.
class SettingsPage extends StatefulWidget {
  const SettingsPage({required this.services, super.key});

  final Services services;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _address = TextEditingController();

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final host = _address.text.trim();
    if (host.isEmpty) return;
    await widget.services.link.addAddress(PhoneAddress(host, host.endsWith('.wire.net') ? LinkRoute.mesh : LinkRoute.manual));
    _address.clear();
  }

  Future<void> _forget() async {
    final sure = await showCharcoalConfirm(
      context,
      title: '移除这台手机',
      message: '这台电脑不再连接它；手机在线时也会忘掉这台电脑。以后要用需重新配对。',
      confirmLabel: '移除',
      cancelLabel: '取消',
      danger: true,
    );
    if (!sure) return;
    await widget.services.link.forget();
    if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
  }

  static const _grantNames = {'sms': '短信', 'calls': '电话', 'desktop': '远程桌面'};

  @override
  Widget build(BuildContext context) => CharcoalScaffold(
    navigationBar: CharcoalNavigationBar(
      leading: CharcoalIconButton(
        icon: const CharcoalIconView(CharcoalIcons.chevronLeft),
        semanticLabel: '返回',
        onPressed: Navigator.of(context).maybePop,
      ),
      title: const Text('设置与已配对设备'),
    ),
    body: ListenableBuilder(
      listenable: widget.services.link,
      builder: (context, _) {
        final link = widget.services.link;
        final phone = link.phone;
        return SingleChildScrollView(
          child: CharcoalPadding(
            padding: const CharcoalInset.all(CharcoalSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (phone != null) ...[
                  CharcoalSectionHeader(phone.name, caption: '手机 · ${phone.idPrefix}'),
                  CharcoalList(children: [
                    CharcoalListRow(
                      title: '允许',
                      showChevron: false,
                      subtitle: link.grants.isEmpty ? '无' : [for (final g in link.grants) _grantNames[g] ?? g].join('、'),
                    ),
                    CharcoalListRow(title: '端口', showChevron: false, subtitle: '${phone.portOrDefault}'),
                    for (final address in phone.addresses)
                      CharcoalListRow(title: address.host, showChevron: false, subtitle: routeLabel(address.route)),
                  ]),
                  const CharcoalGap(CharcoalSpace.md),
                  CharcoalTextField(
                    controller: _address,
                    label: '添加地址',
                    showLabel: true,
                    placeholder: 'SwiftWire 组网名或 IP，例如 g100.wire.net',
                    onSubmitted: (_) => _add(),
                  ),
                  const CharcoalGap(CharcoalSpace.sm),
                  CharcoalButton(onPressed: _add, child: const Text('添加')),
                  const CharcoalGap(CharcoalSpace.xl),
                ],
                CharcoalSectionHeader('这台电脑', caption: widget.services.identity.id.substring(0, 16)),
                const CharcoalText('手机上“已连接的电脑”里显示的就是这串 id 的开头。', role: CharcoalTextRole.caption,
                                   tone: CharcoalTextTone.tertiary),
                const CharcoalGap(CharcoalSpace.xl),
                const CharcoalSectionHeader('调试'),
                CharcoalList(children: [
                  CharcoalListRow(
                    title: '麦克风测试',
                    subtitle: '权限、输入设备、电平、录音回放、测试语音',
                    onPressed: () => Navigator.of(context).push(CharcoalPageRoute<void>(builder: (_) => MicTestPage(services: widget.services))),
                  ),
                ]),
                if (phone != null) ...[
                  const CharcoalGap(CharcoalSpace.xl),
                  CharcoalButton(variant: CharcoalButtonVariant.danger, onPressed: _forget, child: const Text('移除这台手机')),
                ],
              ],
            ),
          ),
        );
      },
    ),
  );
}
