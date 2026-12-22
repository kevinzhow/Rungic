// The computer's words when pairing does not happen (docs/123 §4): the phone may be any phone with
// Rungic Link, so a phone whose pairing page is not open is told as that, not by one phone's page
// name; and the pair page's own hint says the same.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/protocol/phone_link.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';
import 'package:rungic_link_desktop/src/ui/pair_page.dart';
import 'package:rungic_link_desktop/src/ui/app.dart';

import 'support/fake_services.dart';

void main() {
  // covers: desktop.rungic-link-mac/E1
  test('a phone not in pairing mode is asked to open its pairing page, named no further', () {
    final said = pairingProblem(const LinkError('not_pairing', "the phone's pairing page is not open"));
    expect(said, '手机没有打开配对页面，请在手机上打开后再试。');
    expect(said, isNot(contains('连接电脑')));
    expect(pairingProblem(const LinkError('busy', 'another computer is pairing')), '手机正在和另一台设备配对，等它结束再试。');
    expect(pairingProblem(const LinkError('busy', 'too many failed pairings; try again in 10 min')), contains('10 分钟后再试'));
    expect(pairingProblem(const SocketException('Connection refused')), '连不上手机：Connection refused');
  });

  // covers: desktop.rungic-link-mac/E1
  testWidgets('the pair page tells the person to open the pairing page on the phone', (tester) async {
    final services = fakeServices(status: LinkStatus.unpaired);
    await tester.pumpWidget(RungicLinkApp(services: services, home: PairPage(services: services)));
    await tester.pump();
    expect(find.textContaining('先在手机上打开配对页面'), findsOneWidget);
    expect(find.textContaining('连接电脑'), findsNothing);
  });
}
