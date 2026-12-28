// From the ninth fresh review of F01 step 3 (2026-12-28, traced against
// 3019650a; written here and seen failing on 3019650a's client).
import 'dart:io';

import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show CrashingHistory, Device;

/// Fails outbox reads made while a server answer's clock reading is
/// handled, as a store failing reads would.
class ReadingOutboxFails extends CrashingHistory {
  ReadingOutboxFails(History inner) : super(inner, 'none');
  bool armed = false;
  int failed = 0;

  @override
  List<Queued> outbox() {
    if (armed && StackTrace.current.toString().contains('_onReading')) {
      failed++;
      throw const KeysError('the store refused');
    }
    return inner.outbox();
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review9');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // The reading handler read the outbox inside the server request: a
  // store failing reads made a send the server took look failed.
  test(
    'Y5 a send whose reading cannot read the outbox is still sent',
    () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final held = ReadingOutboxFails(await a.history());
      final alice = await a.start(history: held);
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      held.armed = true;
      await alice.send(c, 'm');
      await alice.purgesSettled;
      held.armed = false;
      expect(held.failed, greaterThan(0));
      expect(alice.unsent(c.id), isEmpty);
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['m']);
      await alice.close();
      await bob.close();
    },
  );
}
