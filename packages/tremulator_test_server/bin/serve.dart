import 'dart:async';
import 'dart:io';

import 'package:tremulator_test_server/tremulator_test_server.dart';

/// Runs a test fhirant until stopped, for the device tests that drive the
/// app on phones (tremulator docs/features.json F00). Prints one line,
/// `listening <port>`, once it accepts connections. Usage:
/// `dart run tremulator_test_server:serve [port]`.
Future<void> main(List<String> args) async {
  final port = args.isEmpty ? 0 : int.parse(args.first);
  final s = await TestServer.start(port: port);
  stdout.writeln('listening ${s.base.port}');
  await stdout.flush();
  final done = Completer<void>();
  for (final sig in [ProcessSignal.sigint, ProcessSignal.sigterm]) {
    sig.watch().listen((_) {
      if (!done.isCompleted) done.complete();
    });
  }
  await done.future;
  await s.stop();
  exit(0);
}
