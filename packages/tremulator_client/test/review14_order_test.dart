// Fourteenth fresh review of F01 step 3 (2026-12-28, against d82200c7).
// Each test failed at d82200c7 (a finding) and passes with its fix.
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show CrashingHistory, Device;

/// CrashingHistory plus: [finishFails] store refusals of finishSend, and
/// [statusFails] store refusals of the status mark numbered [statusAt]
/// (counted from 1 over every status mark written).
class StepHistory extends CrashingHistory {
  StepHistory(History inner) : super(inner, 'none');
  int finishFails = 0;
  int statusFails = 0;
  int statusAt = 1;
  int statusSeen = 0;

  @override
  Future<void> finishSend(int row, Uint8List id) async {
    if (finishFails > 0) {
      finishFails--;
      throw const KeysError('the store refused');
    }
    return inner.finishSend(row, id);
  }

  @override
  Future<void> mark(MarkKind kind, Uint8List id, DateTime until) async {
    if (kind == MarkKind.status) {
      statusSeen++;
      if (statusFails > 0 && statusSeen >= statusAt) {
        statusFails--;
        throw const KeysError('the store refused');
      }
    }
    return inner.mark(kind, id, until);
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review14');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // D9: the sender sees the message seen; _recordTicks: "Only once saved: a
  // failed save leaves the report for the next collect, which must hand the
  // status on". The early tick is saved before the status mark, so a mark
  // that fails leaves it in _earlyTicks; a filing before the retry puts it
  // in the row, and the retry, finding the row already holding it, never
  // hands it on.
  test('E1 a seen tick whose status mark failed while the message was '
      'unfiled is handed on after the filing', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final h = StepHistory(await a.history());
    final alice = await a.start(history: h);
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    final got = <int>[];
    alice.ticks.listen((t) => got.add(t.status));
    // Every recipient has it; its filing fails: it stays in the outbox.
    h.finishFails = 1000;
    final mid = await alice.send(c, 'hello');
    expect(alice.history.outbox(), hasLength(1));
    await bob.collect();
    await bob.flushTicks();
    await alice.collect();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(got, [1], reason: 'delivered handed on: ${a.log}');
    await bob.markSeen(bob.keys.conversation(c.id), [mid]);
    // The seen report's first status mark fails as the store would.
    h.statusFails = 1;
    h.statusAt = h.statusSeen + 1;
    await alice.collect();
    expect(
      [for (final e in a.log) e['event']],
      contains('collect-interrupted'),
    );
    // Filed before the retry collect.
    h.finishFails = 0;
    await alice.resendOutbox();
    expect(alice.history.outbox(), isEmpty, reason: '${a.log}');
    await alice.collect();
    // Past collectRetry (2 s), so the retry timer's collect has run too.
    await Future<void>.delayed(const Duration(seconds: 3));
    final shown = alice.messages(c.id).single;
    expect(shown.ticks, {'bob-phone': 2}, reason: 'the row holds it');
    expect(got, [
      1,
      2,
    ], reason: 'events: ${[for (final e in a.log) e['event']]}');
    await alice.close();
    await bob.close();
  });

  // Client._register's doc: "called before anything that names this Device
  // to the server (a start without the server left it undone ...)".
  // refreshKeys catches up before its _offer registers, and the catch-up
  // reads what waits (_drain -> collectPage, recipient Device/<device>).
  test('R1 refreshKeys after an offline start, with a commit waiting, '
      'registers before it catches up', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    var alice = await a.start();
    final bob = await b.start();
    final c0 = await alice.open('bob-phone');
    await bob.collect();
    await alice.close();
    a.restart();
    a.wire.failAll = true;
    alice = await a.start();
    expect(alice.registered, isFalse);
    a.wire.failAll = false;
    // Another member's change waits on the server.
    await bob.refreshKeys(bob.keys.conversation(c0.id));
    final c = alice.keys.conversation(c0.id);
    final before = await c.epoch();
    Object? err;
    try {
      await alice.refreshKeys(c);
    } on Object catch (e) {
      err = e;
    }
    expect(err, isNull, reason: 'refreshKeys threw: $err');
    expect(await alice.keys.conversation(c.id).epoch(), before + BigInt.two);
    await alice.close();
    await bob.close();
  });
}
