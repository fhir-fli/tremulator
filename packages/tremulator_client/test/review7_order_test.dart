// Written by the seventh fresh review of F01 step 3 (2026-12-27) against
// 01bd1065. Each asserts what F01-STEP3-PLAN.md says.
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show CrashingHistory, Device;

/// [CrashingHistory] whose update number [failAt] (1-based) is refused by
/// the store once.
class NthUpdateFails extends CrashingHistory {
  NthUpdateFails(History inner) : super(inner, 'none');
  int? failAt;
  int updates = 0;

  @override
  Future<void> update(Kept kept, Uint8List record) {
    updates++;
    if (failAt != null && updates == failAt) {
      failAt = null;
      throw const KeysError('the store refused');
    }
    return inner.update(kept, record);
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review7');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // _recordTicks records each entry of a report before the next; a store
  // failure on the second entry throws away the list holding the first,
  // and the retry finds the first already in its row and skips it. The
  // plan: a store failure "leaves the blob on the server for the next
  // collect"; the retry must finish the job (sixth review's own rule).
  for (final fail in [false, true]) {
    test('X1 a two-status report whose second row write fails once still '
        'hands on both statuses (fail=$fail)', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final hist = NthUpdateFails(await a.history());
      final alice = await a.start(history: hist);
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      await alice.send(c, 'one');
      await alice.send(c, 'two');
      // Both delivered ticks in one report.
      await bob.collect();
      await bob.flushTicks();
      expect(b.log.where((e) => e['event'] == 'ticks-sent'), hasLength(1));
      final ticks = <Tick>[];
      alice.ticks.listen(ticks.add);
      hist
        ..updates = 0
        ..failAt = fail ? 2 : null;
      await alice.collect();
      await alice.collect();
      printOnFailure('${[for (final e in a.log) e]}');
      expect(await alice.mailbox.pending(), 0);
      expect(
        [for (final m in alice.messages(c.id)) m.ticks],
        [
          {'bob-phone': 1},
          {'bob-phone': 1},
        ],
      );
      expect(ticks, hasLength(2), reason: 'a recorded status never handed on');
      await alice.close();
      await bob.close();
    });
  }

  // _move keeps the row in its hour file, then deletes it from the outbox
  // file: two files, no transaction spans them (plan, "A crash loses no
  // message", revised 2026-12-27). An app killed between the two leaves
  // the row in both. messages() now merges outbox rows sent to everyone
  // with history and does not drop one already filed.
  test('X2 a message filed into history but still in the outbox (killed '
      'mid-move) is shown once', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    var alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.send(c, 'once');
    final kept = alice.history.messages(c.id).single;
    // The state a kill between _move's keep and its outbox delete leaves.
    final row = await alice.history.queue(
      conversation: kept.conversation,
      id: kept.id,
      record: kept.record,
    );
    await alice.history.sentQueued(row, kept.id, kept.time, kept.due);
    await alice.close();
    alice = await a.start();
    final atStart = [for (final m in alice.messages(c.id)) m.text];
    await alice.resendOutbox();
    final afterFiling = [for (final m in alice.messages(c.id)) m.text];
    expect(afterFiling, ['once'], reason: 'after the resend files it');
    expect(atStart, ['once'], reason: 'shown twice');
    await alice.close();
    await bob.close();
  });
}
