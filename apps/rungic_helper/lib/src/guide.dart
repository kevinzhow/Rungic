import 'package:flutter/material.dart' show MaterialPageRoute;
import 'package:flutter/widgets.dart';
import 'package:rungic_ui/rungic_ui.dart';

import 'model.dart';
import 'native.dart';
import 'step.dart';
import 'words.dart';

/// Opens 「开启无线授权」 (33–35) over the current page.
Future<void> openGuide(BuildContext context, HelperModel model) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => GuidePage(model: model)));

/// One step of the guide: when it is [done] (from the status), and its body under the progress
/// bar ([number] is its place, from 1).
class GuideStep {
  const GuideStep({required this.done, required this.body});

  final bool Function(HelperStatus s) done;
  final List<Widget> Function(BuildContext context, HelperStatus s, HelperNative native, int number) body;
}

/// The guide's steps, in order. Another one (应用自启 after pairing) is one more entry.
final List<GuideStep> guideSteps = [
  GuideStep(done: (s) => s.developerOptions, body: _developerOptions),
  GuideStep(done: (s) => s.wirelessDebugging, body: _wirelessDebugging),
  GuideStep(done: (s) => s.paired, body: _pairing),
];

/// The step to show: the first one neither done nor followed by a done one (the helper switches
/// 无线调试 off again after a start, which must not send a finished guide back to step 2); null
/// once the last is done.
int? currentGuideStep(HelperStatus s, [List<GuideStep>? steps]) {
  final all = steps ?? guideSteps;
  for (var i = 0; i < all.length; i++) {
    if (!all.skip(i).any((step) => step.done(s))) return i;
  }
  return null;
}

/// 「开启无线授权」: the step the status is at; it closes itself once the last step is done.
class GuidePage extends StatefulWidget {
  const GuidePage({required this.model, super.key});

  final HelperModel model;

  @override
  State<GuidePage> createState() => _GuidePageState();
}

class _GuidePageState extends State<GuidePage> {
  bool _closing = false;

  void _close() {
    if (_closing) return;
    _closing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<HelperStatus?>(
    valueListenable: widget.model,
    builder: (context, s, _) {
      final step = s == null ? 0 : currentGuideStep(s);
      if (s != null && step == null) _close();
      final shown = step ?? guideSteps.length - 1;
      return REdgeFrame(body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        RPageHeader(
          title: '开启无线授权',
          leading: RIconButton(icon: 'back', label: '返回', onPressed: () => Navigator.of(context).maybePop()),
        ),
        Expanded(child: RPageBody(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(RungicTokens.spaceXs, RungicTokens.spaceS, RungicTokens.spaceXs, RungicTokens.spaceM),
            child: Row(children: [
              for (var i = 0; i < guideSteps.length; i++) ...[
                Expanded(child: RProgress(value: i <= shown ? 1 : 0)),
                if (i < guideSteps.length - 1) const SizedBox(width: RungicTokens.spaceXs),
              ],
            ]),
          ),
          if (s != null) ...guideSteps[shown].body(context, s, widget.model.native, shown + 1),
        ])),
      ]));
    },
  );
}

Widget _title(BuildContext context, String text) => Text(text, style: RungicTheme.of(context).text(RungicTokens.hero));

/// 33: 开发者选项 are off.
List<Widget> _developerOptions(BuildContext context, HelperStatus s, HelperNative native, int n) => [
  _title(context, '第 $n 步：打开开发者选项'),
  const SizedBox(height: RungicTokens.spaceM),
  const RNotice('这台手机还没打开开发者选项。只要做一次。'),
  const SizedBox(height: RungicTokens.spaceS),
  const HelperStep(1, '点下面的按钮，打开「关于手机」'),
  const HelperStep(2, '连点「版本号」7 次', detail: '在页面最下面。手机提示“您已处于开发者模式”就好了；要输锁屏密码就输。'),
  const HelperStep(3, '回到 Rungic 助手，会自动进入下一步'),
  const SizedBox(height: RungicTokens.spaceL),
  RPrimaryButton(label: '打开「关于手机」', expand: true, onPressed: native.openAboutPhone),
  const SizedBox(height: RungicTokens.spaceM),
  helperNote('有的手机叫「软件版本号」「MIUI 版本」或「HyperOS 版本」，在「关于手机」或「我的设备」里。'),
];

/// 34: 无线调试 is off.
List<Widget> _wirelessDebugging(BuildContext context, HelperStatus s, HelperNative native, int n) => [
  _title(context, '第 $n 步：打开无线调试'),
  const SizedBox(height: RungicTokens.spaceM),
  s.onWifi
      ? const RNotice('手机要连着 Wi-Fi。现在连着。', tone: RTone.positive)
      : const RNotice('手机要连着 Wi-Fi。现在没连：先连上 Wi-Fi。', tone: RTone.attention),
  const SizedBox(height: RungicTokens.spaceS),
  const HelperStep(1, '开发者选项已打开', done: true),
  const HelperStep(2, '点下面的按钮，在「开发者选项」里找到「无线调试」，打开它'),
  const HelperStep(3, '手机问“要允许通过此网络进行无线调试吗？”时，点「允许」',
      detail: '勾上「始终允许通过此网络进行调试」，以后手机重启、在这个 Wi-Fi 里会自动恢复；不勾，每次都要你点一下。助手不会替你点。'),
  const SizedBox(height: RungicTokens.spaceL),
  RPrimaryButton(label: '打开「开发者选项」', expand: true, onPressed: native.openWirelessDebugging),
];

/// 35: pairing with the code typed into the helper's notification.
List<Widget> _pairing(BuildContext context, HelperStatus s, HelperNative native, int n) {
  final pairing = s.phase == LinkPhase.pairing;
  final failure = pairing && !s.pairingWorking ? s.message : null;
  return [
    _title(context, '第 $n 步：用配对码配对'),
    const SizedBox(height: RungicTokens.spaceM),
    if (!s.notifications) ...[
      RNotice('先允许助手发通知：配对码要填在助手的通知里。', tone: RTone.attention,
          action: RPillButton(label: '开启', compact: true, onPressed: native.requestNotifications)),
      const SizedBox(height: RungicTokens.spaceS),
    ],
    const HelperStep(1, '无线调试已打开', done: true),
    const HelperStep(2, '在「无线调试」里点「输入配对码配对设备」'),
    const HelperStep(3, '手机弹出 6 位配对码时，从屏幕顶部往下拉，在 Rungic 助手的通知里填进去',
        detail: '别离开那个弹框：弹框一关，配对码就失效了。'),
    const HelperStep(4, '输入法第一次在通知里打字时，如果先弹出一个同意框（比如搜狗输入法），先点同意',
        detail: '要是配对码弹框因此关了，再点一次「输入配对码配对设备」，用新的码。'),
    if (pairing) ...[
      const SizedBox(height: RungicTokens.spaceS),
      RListGroup(children: [
        s.pairingWorking
            ? RListRow(title: '正在配对…', trailing: (_) => const RBusyRing())
            : RListRow(title: '已在通知栏里放好输入框', subtitle: '正在等配对码…', trailing: (_) => const RBusyRing()),
      ]),
    ],
    if (failure != null) ...[
      const SizedBox(height: RungicTokens.spaceS),
      RNotice('配对没成功（$failure）。在「无线调试」里重新点「输入配对码配对设备」，再填一次。', tone: RTone.negative),
    ],
    const SizedBox(height: RungicTokens.spaceL),
    RPrimaryButton(label: '打开「无线调试」', expand: true, onPressed: native.startPairing),
    const SizedBox(height: RungicTokens.spaceM),
    helperNote('配好以后，「已配对的设备」里会多一个「$pairedName」：那就是这台手机自己。之后在这里随时可以停止。'),
  ];
}
