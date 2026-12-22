import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rungic_link_desktop/src/app/recent_calls.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';

void main() {
  // covers: desktop.rungic-link-mac/E8
  test('a call is recorded when it ends: direction, start, how long it was connected', () {
    var now = DateTime(2026, 12, 22, 14);
    final dir = Directory.systemTemp.createTempSync('recent-calls');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/recent-calls.json');
    final recents = RecentCalls(file, clock: () => now);

    recents.update([Call(id: 'a', number: '10086', state: CallState.dialing, direction: CallDirection.outgoing, since: now)]);
    expect(recents.calls, isEmpty);
    now = now.add(const Duration(seconds: 5));
    recents.update([Call(id: 'a', number: '10086', state: CallState.active, direction: CallDirection.outgoing, since: now)]);
    now = now.add(const Duration(minutes: 2));
    recents.update([Call(id: 'a', number: '10086', state: CallState.ended, direction: CallDirection.outgoing, since: now)]);
    expect(recents.calls.single.number, '10086');
    expect(recents.calls.single.direction, CallDirection.outgoing);
    expect(recents.calls.single.talked, const Duration(minutes: 2));
    expect(recents.calls.single.missed, isFalse);

    // Rang and went away unanswered: missed, newest first.
    recents.update([Call(id: 'b', number: '13800000000', state: CallState.ringing, direction: CallDirection.incoming, since: now)]);
    recents.update(const []);
    expect(recents.calls.first.missed, isTrue);
    expect(recents.calls.first.talked, isNull);

    // Kept across starts.
    final again = RecentCalls(file);
    expect([for (final c in again.calls) c.number], ['13800000000', '10086']);
    again.clear();
    expect(RecentCalls(file).calls, isEmpty);
  });

  // covers: desktop.rungic-link-mac/E8
  test('at most limit calls; a damaged file starts afresh', () {
    final dir = Directory.systemTemp.createTempSync('recent-calls');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/recent-calls.json')..writeAsStringSync('{not json');
    final recents = RecentCalls(file, limit: 2);
    expect(recents.calls, isEmpty);
    for (final id in ['1', '2', '3']) {
      recents.update([Call(id: id, number: id, state: CallState.ringing, direction: CallDirection.incoming)]);
      recents.update(const []);
    }
    expect([for (final c in recents.calls) c.number], ['3', '2']);
  });
}
