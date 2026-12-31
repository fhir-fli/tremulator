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
  ///
  /// The limit on requests a minute from one address is lifted out of the
  /// way: every phone of a test is at one address, and a sweep of a few
  /// hundred rounds passes the server's own 600 a minute once the disk does
  /// not slow it (five tests failed on "429 Too many requests", 2026-12-31,
  /// with their files in memory).
  static Future<TestServer> start({bool devMode = true, int port = 0}) async {
    final db = FhirAntDb(NativeDatabase.memory());
    await db.initialize();
    final server = FhirAntServer(
      db,
      jwtSecret: 'tremulator-test-secret-0123456789abcdef0123456789abcdef',
      devMode: devMode,
      maxRequests: 1 << 30,
    );
    // Port 0 is bound as it is and the port read back: found first with a
    // probe and then bound, another process took it in between ("Address
    // already in use", 2026-12-31, with ten suites running).
    await server.startHttp(port);
    return TestServer._(
      server,
      db,
      Uri.parse('http://127.0.0.1:${server.port}'),
    );
  }

  /// Stops the server and closes the store.
  Future<void> stop() async {
    await server.stop();
    await db.close();
  }
}
