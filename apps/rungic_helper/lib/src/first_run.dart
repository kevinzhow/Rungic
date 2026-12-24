import 'package:flutter/widgets.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'native.dart';
import 'step.dart';

/// 31: the first run, while nothing is set up. This app's one 基本权限 is 通知 (the pairing code
/// is typed into a notification; the ongoing one shows the 本机服务); then the 授权方式.
class FirstRunPage extends StatelessWidget {
  const FirstRunPage({required this.status, required this.native, required this.onStart, required this.onLater, super.key});

  final HelperStatus status;
  final HelperNative native;
  final VoidCallback onStart;
  final VoidCallback onLater;

  @override
  Widget build(BuildContext context) {
    final t = RungicTheme.of(context);
    final c = t.colors;
    RListRow can(String text, {String? sub}) => RListRow(
      title: text,
      subtitle: sub,
      titleMaxLines: 2,
      leading: RIcon('check', size: RungicTokens.iconM, color: c.positive),
    );
    return REdgeFrame(body: RPageBody(children: [
      const SizedBox(height: RungicTokens.space4xl),
      Center(child: RIcon('laptop', size: 48, color: c.text)),
      const SizedBox(height: RungicTokens.spaceL),
      Text('Rungic 助手', textAlign: TextAlign.center, style: t.text(RungicTokens.heading)),
      const SizedBox(height: RungicTokens.spaceS),
      Text('让你配对的电脑和设备用上这台手机的通知、短信、电话和屏幕', textAlign: TextAlign.center,
           style: t.text(RungicTokens.callout, color: c.dim)),
      const RSectionLabel('第一步：基本权限（在手机设置里点允许）', inset: RungicTokens.spaceXs),
      RListGroup(children: [
        RListRow(
          title: '通知',
          subtitle: '配对码要填在助手的通知里；本机服务在不在运行，通知栏里也一直写着',
          subtitleMaxLines: 3,
          dot: status.notifications ? RDot.positive : RDot.none,
          trailing: status.notifications ? null : (_) => RPillButton(label: '开启', compact: true, onPressed: native.requestNotifications),
        ),
      ]),
      const RSectionLabel('第二步：授权方式（两种选一种）', inset: RungicTokens.spaceXs),
      RListGroup(children: [
        can('远程画面、解锁、剪贴板、取放文件', sub: '看着手机屏幕点按'),
        can('读短信、通话声音、通话中按键', sub: '电脑当耳机，双方都听得见'),
      ]),
      const SizedBox(height: RungicTokens.spaceS),
      helperNote('无线授权：在这台手机上开无线调试，要连 Wi-Fi，不用电脑。有线授权：手机长期插在一台 Linux 主机上，'
          '由那台主机启动本机服务，不用 Wi-Fi。两种都有时先用有线授权。'),
      const SizedBox(height: RungicTokens.spaceL),
      helperNote('每一项都随时可以撤销：本机服务在助手首页「停止」，「停止并撤销」还会收回助手借授权给自己开的那一项。'),
      const SizedBox(height: RungicTokens.spaceXxl),
      RPrimaryButton(label: '开始', expand: true, onPressed: onStart),
      const SizedBox(height: RungicTokens.spaceS),
      RSecondaryButton(label: '以后再说', expand: true, onPressed: onLater),
    ]));
  }
}
