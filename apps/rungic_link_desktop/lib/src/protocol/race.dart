import 'dart:async';

import 'connection.dart';
import 'wire.dart';

/// §2: every known address of a phone at once, LAN addresses [headStart] before the others; the
/// first [connect] to succeed (TLS done, the phone's id checked) wins and later ones are
/// [discard]ed. Fails with the last error when every address failed.
Future<T> race<T>(
  List<Endpoint> endpoints,
  Future<T> Function(Endpoint) connect, {
  Duration headStart = const Duration(milliseconds: 300),
  void Function(T late)? discard,
}) {
  if (endpoints.isEmpty) return Future.error(const LinkError('unavailable', 'no address for this phone'));
  final winner = Completer<T>();
  final anyLan = endpoints.any((e) => e.route == LinkRoute.lan);
  var failed = 0;
  for (final endpoint in endpoints) {
    final wait = anyLan && endpoint.route != LinkRoute.lan ? headStart : Duration.zero;
    Future<T?>.delayed(wait, () => winner.isCompleted ? null : connect(endpoint)).then(
      (connection) {
        if (connection == null) return;
        if (winner.isCompleted) {
          discard?.call(connection);
        } else {
          winner.complete(connection);
        }
      },
      onError: (Object error) {
        if (++failed == endpoints.length && !winner.isCompleted) winner.completeError(error);
      },
    );
  }
  return winner.future;
}
