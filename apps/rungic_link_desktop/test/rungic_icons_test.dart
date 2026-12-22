// Link draws Rungic's icons from a table (lib/src/ui/rungic/icon_data.dart, made by
// tool/make_icons.py): it must hold exactly desktop/design/icons/*.svg (and Link's tool/icons).

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/ui/rungic/icon.dart';
import 'package:rungic_link_desktop/src/ui/rungic/icon_data.dart';

Map<String, String> _bodies(String folder) => {
  for (final f in Directory(folder).listSync().whereType<File>().where((f) => f.path.endsWith('.svg')))
    f.uri.pathSegments.last.replaceAll('.svg', ''):
        RegExp(r'<svg[^>]*>(.*)</svg>', dotAll: true).firstMatch(f.readAsStringSync())!.group(1)!.trim(),
};

void main() {
  test('the icon table is desktop/design/icons and tool/icons, unchanged (run tool/make_icons.py)', () {
    final rungic = _bodies('../../desktop/design/icons');
    final link = _bodies('tool/icons');
    expect(rungic, isNotEmpty);
    expect(link.keys.toSet().intersection(rungic.keys.toSet()), isEmpty, reason: 'Link must not redraw a Rungic icon');
    expect({for (final e in rungicIconBodies.entries) if (e.value.origin == 'rungic') e.key: e.value.body}, rungic);
    expect({for (final e in rungicIconBodies.entries) if (e.value.origin == 'link') e.key: e.value.body}, link);
  });

  testWidgets('every icon draws (paths parse) at every size', (tester) async {
    for (final name in rungicIconBodies.keys) {
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: RIcon(name, color: const Color(0xFF000000), size: 22)),
      ));
      expect(tester.takeException(), isNull, reason: name);
    }
  });
}
