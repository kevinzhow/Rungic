import 'package:remote_surface_kit/remote_surface_kit.dart';

import '../protocol/models.dart';
import '../protocol/wire.dart';

/// Opens the phone's desktop through the loopback [port] of an `RdpBridge` (docs/123 §5.4, §7).
///
/// The size and scale asked for are exactly the phone's, from `desktop.session`: the Host applies
/// what the viewer requests to the phone's own screen, and RemoteSurfaceKit's `connect()` and
/// `resize()` default the scale to 100, which would shrink the UI for the person holding the phone.
/// When the gateway could not read them it leaves them out, and any guess could change the phone's
/// screen, so nothing is opened. The client never calls `resize()`: the window only scales the picture.
///
/// The Host certificate is pinned to `certSha256`; the engine refuses a different one.
Future<void> connectDesktop(RdpSessionController controller, {required int port, required DesktopSession session}) async {
  final DesktopSession(:width, :height, :scalePercent) = session;
  if (width == null || height == null || scalePercent == null) {
    throw const LinkError('unavailable', '手机没有报告屏幕的尺寸和缩放，为了不改动手机屏幕，没有打开远程桌面');
  }
  await controller.connect(
    host: '127.0.0.1',
    port: port,
    username: session.username,
    password: session.password,
    width: width,
    height: height,
    desktopScale: scalePercent,
    certificatePin: canonicalFingerprint(session.certSha256),
  );
}
