import 'dart:io';

import 'package:drift/native.dart';
import 'package:fhirant_db/fhirant_db.dart';
import 'package:fhirant_server/fhirant_server.dart';

/// A fhirant started in this process on a free port.
class TestServer {
  TestServer._(this.server, this.db, this.base);

  /// The running server.
  final FhirAntServer server;

  /// Its store, in memory.
  final FhirAntDb db;

  /// Where to reach it.
  final Uri base;

  /// Starts one. [devMode] true turns authentication off. [port] 0 picks a
  /// free one.
  static Future<TestServer> start({bool devMode = true, int port = 0}) async {
    final db = FhirAntDb(NativeDatabase.memory());
    await db.initialize();
    final server = FhirAntServer(
      db,
      jwtSecret: 'tremulator-test-secret-0123456789abcdef0123456789abcdef',
      devMode: devMode,
    );
    var chosen = port;
    if (chosen == 0) {
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      chosen = probe.port;
      await probe.close();
    }
    await server.startHttp(chosen);
    return TestServer._(server, db, Uri.parse('http://127.0.0.1:$chosen'));
  }

  /// Stops the server and closes the store.
  Future<void> stop() async {
    await server.stop();
    await db.close();
  }
}
