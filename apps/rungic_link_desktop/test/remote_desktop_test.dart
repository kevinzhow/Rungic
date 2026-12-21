import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_surface_kit/remote_surface_kit.dart';
import 'package:rungic_link_desktop/src/app/remote_desktop.dart';
import 'package:rungic_link_desktop/src/protocol/models.dart';
import 'package:rungic_link_desktop/src/protocol/wire.dart';

/// Records what the client asks the RDP engine for. RemoteSurfaceKit defaults `desktopScale` to 100
/// in connect() and resize(), and the phone Host applies that percent to the phone's own screen, so
/// these tests pin that the client always passes the phone's size and scale itself.
class _RecordingController implements RdpSessionController {
  final calls = <Invocation>[];

  @override
  Object? noSuchMethod(Invocation invocation) {
    calls.add(invocation);
    return Future<void>.value();
  }
}

void main() {
  const pin = 'ab';

  // covers: desktop.rungic-link-mac
  test('asks for the size and scale desktop.session reports', () async {
    final controller = _RecordingController();
    await connectDesktop(
      controller,
      port: 50123,
      session: DesktopSession.fromJson({
        'username': 'rungic', 'password': 'pw', 'certSha256': pin * 32,
        'width': 1440, 'height': 3120, 'scalePercent': 350,
      }),
    );

    final connect = controller.calls.single;
    expect(connect.memberName, #connect);
    expect(
      (connect.namedArguments[#host], connect.namedArguments[#port], connect.namedArguments[#username]),
      ('127.0.0.1', 50123, 'rungic'),
    );
    expect(
      (connect.namedArguments[#width], connect.namedArguments[#height], connect.namedArguments[#desktopScale]),
      (1440, 3120, 350),
    );
    expect(connect.namedArguments[#certificatePin], canonicalFingerprint(pin * 32));
  });

  // covers: desktop.rungic-link-mac
  test('does not connect with a guessed size when the gateway sends none', () async {
    final controller = _RecordingController();
    for (final missing in ['width', 'height', 'scalePercent']) {
      final reply = <String, Object?>{
        'username': 'rungic', 'password': 'pw', 'certSha256': pin * 32,
        'width': 1080, 'height': 2400, 'scalePercent': 300,
      }..remove(missing);
      await expectLater(
        connectDesktop(controller, port: 50123, session: DesktopSession.fromJson(reply)),
        throwsA(isA<LinkError>().having((e) => e.code, 'code', 'unavailable')),
      );
    }
    // Nothing reached the engine: no connect, and never a resize.
    expect(controller.calls, isEmpty);
  });

  // covers: desktop.rungic-link-mac
  test('a PIN typed on the keyboard goes to the lock screen key by key, in order, and is not kept', () async {
    final sent = <Map<String, Object?>>[];
    final answers = <Completer<Map<String, Object?>>>[];
    final typing = LockScreenTyping((op, params) {
      expect(op, 'desktop.unlock');
      sent.add(params);
      final answer = Completer<Map<String, Object?>>();
      answers.add(answer);
      return answer.future;
    });
    final results = [for (final key in ['2', '4', '9', 'backspace', '6', '8']) typing.type(key)];
    expect(typing.digits, 4);
    await Future<void>.delayed(Duration.zero);
    expect(sent.length, 1, reason: 'the next key waits for the phone to take this one');
    for (var i = 0; i < 6; i++) {
      answers[i].complete({'locked': true});
      await Future<void>.delayed(Duration.zero);
    }
    expect(await Future.wait(results), everyElement(isFalse));
    final unlocked = typing.type('enter');
    await Future<void>.delayed(Duration.zero);
    answers.last.complete({'locked': false});
    expect(await unlocked, isTrue);
    expect(sent.map((p) => p['key']), ['2', '4', '9', 'backspace', '6', '8', 'enter']);
    expect(typing.digits, 0);
  });

  // covers: desktop.rungic-link-mac
  test('only digits, backspace and enter are lock-screen keys', () {
    KeyEvent down(LogicalKeyboardKey key, [String? character]) =>
        KeyDownEvent(physicalKey: PhysicalKeyboardKey.keyA, logicalKey: key, character: character, timeStamp: Duration.zero);
    expect(LockScreenTyping.keyFor(down(LogicalKeyboardKey.digit7, '7')), '7');
    expect(LockScreenTyping.keyFor(down(LogicalKeyboardKey.numpad3)), '3');
    expect(LockScreenTyping.keyFor(down(LogicalKeyboardKey.backspace)), 'backspace');
    expect(LockScreenTyping.keyFor(down(LogicalKeyboardKey.enter)), 'enter');
    expect(LockScreenTyping.keyFor(down(LogicalKeyboardKey.keyA, 'a')), isNull);
    expect(
      LockScreenTyping.keyFor(KeyUpEvent(physicalKey: PhysicalKeyboardKey.digit7, logicalKey: LogicalKeyboardKey.digit7,
          timeStamp: Duration.zero)),
      isNull,
    );
  });

  // covers: desktop.rungic-link-mac
  test('a locked phone is told apart by the error reason', () {
    final error = LinkError.fromJson({'code': 'unavailable', 'message': '手机已锁屏，直接在键盘上输 PIN', 'reason': 'locked'});
    expect((error.code, error.reason), ('unavailable', 'locked'));
    expect(LinkError.fromJson({'code': 'unavailable', 'message': 'x'}).reason, isNull);
  });
}

