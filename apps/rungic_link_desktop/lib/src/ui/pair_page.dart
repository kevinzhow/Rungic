import 'dart:async';
import 'dart:io';

import 'package:charcoal_icons/charcoal_icons.dart';
import 'package:charcoal_ui/charcoal_ui.dart';
import 'package:flutter/material.dart';

import '../protocol/connection.dart';
import '../protocol/pairing.dart';
import '../protocol/phone_link.dart';
import '../protocol/wire.dart';
import 'app.dart';

/// Pairing (docs/123 §4): pick the phone (found on the LAN, or by address), compare six digits,
/// wait for the phone's “一致”. One primary action per step.
class PairPage extends StatefulWidget {
  const PairPage({required this.services, super.key});

  final Services services;

  @override
  State<PairPage> createState() => _PairPageState();
}

enum _Step { choose, connecting, compare, waiting }

class _PairPageState extends State<PairPage> {
  final _address = TextEditingController();
  _Step _step = _Step.choose;
  PendingPairing? _pending;
  String? _problem;
  bool _typing = false;

  @override
  void dispose() {
    _pending?.cancel();
    _address.dispose();
    super.dispose();
  }

  /// `host`, `host:port` or `[v6]:port`; a name with a dot that is not an IP is taken for a mesh
  /// name (§2: SwiftWire names like g100.wire.net).
  Endpoint? _typed() {
    final text = _address.text.trim();
    if (text.isEmpty) return null;
    final uri = Uri.tryParse('tcp://$text');
    if (uri == null || uri.host.isEmpty) return null;
    final ip = InternetAddress.tryParse(uri.host) != null;
    final route = !ip && uri.host.endsWith('.wire.net') ? LinkRoute.mesh : LinkRoute.manual;
    return Endpoint(uri.host, uri.hasPort ? uri.port : defaultPort, route: route);
  }

  Future<void> _start(Endpoint endpoint) async {
    setState(() {
      _step = _Step.connecting;
      _problem = null;
    });
    try {
      final pending = await PendingPairing.start(endpoint, widget.services.identity, name: _computerName());
      _pending = pending;
      unawaited(pending.ended.then((error) {
        if (mounted && identical(_pending, pending) && _step != _Step.choose && error != null) {
          setState(() {
            _step = _Step.choose;
            _problem = _explain(error);
          });
        }
      }));
      setState(() => _step = _Step.compare);
    } on Object catch (error) {
      setState(() {
        _step = _Step.choose;
        _problem = _explain(error);
      });
    }
  }

  Future<void> _confirm() async {
    final pending = _pending;
    if (pending == null) return;
    setState(() => _step = _Step.waiting);
    try {
      final paired = await pending.confirm();
      await widget.services.link.adopt(paired);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _step = _Step.choose;
        _problem = _explain(error);
      });
    }
  }

  void _cancel() {
    _pending?.cancel();
    _pending = null;
    setState(() => _step = _Step.choose);
  }

  static String _computerName() {
    final host = Platform.localHostname.replaceAll(RegExp(r'\.local$'), '');
    return host.isEmpty ? '这台 Mac' : host;
  }

  static String _explain(Object error) => switch (error) {
    LinkError(code: 'not_pairing') => '手机没有在“连接电脑”界面。请先在手机上打开它，再试一次。',
    LinkError(code: 'busy') => '手机暂停了配对（失败次数太多），10 分钟后再试。',
    LinkError(code: 'rejected') => '手机上选了“不一致”或超时，没有配对。',
    LinkError(code: 'bad_commit') => '配对数据对不上，没有配对。',
    LinkError(code: 'wrong_phone') => '连上的不是同一台手机，没有配对。',
    final LinkError e => '没有配对：$e',
    SocketException(:final message) => '连不上手机：$message',
    HandshakeException() => '连不上手机：TLS 握手失败',
    _ => '没有配对：$error',
  };

  @override
  Widget build(BuildContext context) => CharcoalScaffold(
    navigationBar: const CharcoalNavigationBar(title: Text('连接手机')),
    body: SingleChildScrollView(
      child: CharcoalPadding(
        padding: const CharcoalInset.all(CharcoalSpace.lg),
        child: switch (_step) {
          _Step.choose => _choose(context),
          _Step.connecting => const CharcoalLoadingState(semanticLabel: '正在连接手机'),
          _Step.compare => _compare(context),
          _Step.waiting => _waiting(context),
        },
      ),
    ),
  );

  Widget _choose(BuildContext context) => ValueListenableBuilder<List<PhoneAdvert>>(
    valueListenable: widget.services.discovery.adverts,
    builder: (context, adverts, _) {
      final typing = _typing || adverts.isEmpty;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const CharcoalText('在手机上打开“连接电脑”，然后在这里选它。两边会显示同一串数字。', tone: CharcoalTextTone.secondary),
          const CharcoalGap(CharcoalSpace.md),
          if (_problem case final problem?) ...[
            CharcoalBanner(message: problem, tone: CharcoalTone.negative),
            const CharcoalGap(CharcoalSpace.md),
          ],
          if (adverts.isNotEmpty) ...[
            const CharcoalSectionHeader('局域网里的手机'),
            CharcoalList(children: [
              for (final advert in adverts)
                CharcoalListRow(
                  title: advert.name,
                  subtitle: '${advert.hosts.firstOrNull ?? ''} · ${advert.idPrefix.substring(0, 8)}',
                  leading: const CharcoalIconView(CharcoalIcons.device),
                  onPressed: advert.hosts.isEmpty
                      ? null
                      : () => _start(Endpoint(advert.hosts.first, advert.port, route: LinkRoute.lan)),
                ),
            ]),
            const CharcoalGap(CharcoalSpace.md),
          ],
          if (typing) ...[
            CharcoalTextField(
              controller: _address,
              label: '手机地址',
              showLabel: true,
              placeholder: 'IP、域名或组网名，例如 g100.wire.net',
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _typed() == null ? null : _start(_typed()!),
            ),
            const CharcoalGap(CharcoalSpace.md),
            CharcoalButton(
              variant: CharcoalButtonVariant.primary,
              fullWidth: true,
              onPressed: _typed() == null ? null : () => _start(_typed()!),
              child: const Text('连接'),
            ),
          ] else
            CharcoalLinkButton(onPressed: () => setState(() => _typing = true), child: const Text('用地址或组网名连接')),
          if (widget.services.discovery.failure.value != null) ...[
            const CharcoalGap(CharcoalSpace.md),
            const CharcoalText('没能在局域网里查找手机（本地网络权限？），可以直接填地址。', role: CharcoalTextRole.caption,
                               tone: CharcoalTextTone.tertiary),
          ],
        ],
      );
    },
  );

  Widget _compare(BuildContext context) {
    final pending = _pending!;
    final code = pending.code;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CharcoalText('手机：${pending.info.name}', role: CharcoalTextRole.sectionTitle),
        const CharcoalGap(CharcoalSpace.xs),
        CharcoalText('${pending.endpoint} · ${pending.info.phoneId.substring(0, 16)}', role: CharcoalTextRole.captionMono,
                     tone: CharcoalTextTone.tertiary),
        const CharcoalGap(CharcoalSpace.xl),
        Center(child: CharcoalText('${code.substring(0, 3)} ${code.substring(3)}', role: CharcoalTextRole.pageTitle, mono: true)),
        const CharcoalGap(CharcoalSpace.xl),
        const CharcoalText('与手机上显示的数字一致吗？一致的话两边都点“一致”。'),
        const CharcoalGap(CharcoalSpace.lg),
        CharcoalButton(variant: CharcoalButtonVariant.primary, fullWidth: true, onPressed: _confirm, child: const Text('一致')),
        const CharcoalGap(CharcoalSpace.sm),
        CharcoalButton(fullWidth: true, onPressed: _cancel, child: const Text('不一致')),
      ],
    );
  }

  Widget _waiting(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const CharcoalLoadingState(semanticLabel: '等手机确认'),
      const CharcoalGap(CharcoalSpace.md),
      const CharcoalText('等手机上点“一致”…', textAlign: TextAlign.center),
      const CharcoalGap(CharcoalSpace.lg),
      CharcoalButton(fullWidth: true, onPressed: _cancel, child: const Text('取消')),
    ],
  );
}
