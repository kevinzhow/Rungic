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
}
