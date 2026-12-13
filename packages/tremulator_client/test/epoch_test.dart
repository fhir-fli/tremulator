import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';

/// D9, found 2026-12-13: a message encrypted in an epoch the others have
/// left is unreadable to them (openmls keeps no past epochs by default,
/// max_past_epochs 0). The sender checks for a newer commit before each
/// delivery and, if the epoch moved, encrypts the same MIMI content again
/// under the same message id.
void main() {
  late TestServer server;
  late Client alice;
  late Client bob;
  late List<Map<String, Object?>> aliceLog;
  late List<Map<String, Object?>> bobLog;

  setUp(() async {
    server = await TestServer.start();
    aliceLog = [];
    bobLog = [];
    alice = await phone('alice-phone', server.base, log: aliceLog);
    bob = await phone('bob-phone', server.base, log: bobLog);
  });

  tearDown(() async {
    await alice.close();
    await bob.close();
    await server.stop();
  });

  Iterable<Map<String, Object?>> events(
    List<Map<String, Object?>> log,
    String name,
  ) => log.where((e) => e['event'] == name);

  test('a message written before the writer saw a refresh reaches the '
      'other, once, under its id', () async {
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.refreshKeys(c);
    // Bob writes before collecting, so before he has seen the refresh.
    final id = await bob.send(
      bob.keys.conversation(c.id),
      'written in the old epoch',
    );
    final got = <Incoming>[];
    alice.incoming.listen(got.add);
    await alice.collect();
    expect([for (final m in got) m.text], ['written in the old epoch']);
    expect(got.single.messageId, id);
    expect(events(aliceLog, 'undecryptable'), isEmpty);
    expect(events(bobLog, 'resealed'), hasLength(1));
  });

  test('a message prepared before a refresh and delivered after it (a '
      'retry) goes in the new epoch with the same id', () async {
    final c = await alice.open('bob-phone');
    await bob.collect();
    final bobsView = bob.keys.conversation(c.id);
    final o = await bob.prepare(bobsView, 'prepared, then held');
    final before = o.epoch;
    await alice.refreshKeys(c);
    await bob.deliver(o);
    expect(o.epoch, before + BigInt.one);
    expect(o.resealed, 1);
    final got = <Incoming>[];
    alice.incoming.listen(got.add);
    await alice.collect();
    expect([for (final m in got) m.text], ['prepared, then held']);
    expect(got.single.messageId, o.messageId);
  });

  test("the writer's own refresh between prepare and deliver is followed "
      'too', () async {
    final c = await alice.open('bob-phone');
    await bob.collect();
    final o = await alice.prepare(c, 'mine, before my refresh');
    await alice.refreshKeys(c);
    await alice.deliver(o);
    expect(o.resealed, 1);
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    await bob.collect();
    expect([for (final m in got) m.text], ['mine, before my refresh']);
  });

  test('a delivery in the same epoch sends the same blob, and a second '
      'delivery after the epoch moved is dropped by its id', () async {
    final c = await alice.open('bob-phone');
    await bob.collect();
    final o = await alice.prepare(c, 'twice');
    final first = o.blob;
    await alice.deliver(o);
    expect(o.blob, same(first));
    // Bob reads the first copy, then Alice refreshes and resends (a lost
    // answer): the second copy is the same content, encrypted again.
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    await bob.collect();
    await alice.refreshKeys(c);
    await alice.deliver(o);
    expect(o.resealed, 1);
    await bob.collect();
    expect([for (final m in got) m.text], ['twice']);
    expect(events(bobLog, 'duplicate'), hasLength(1));
  });

  test('a seen tick written before the writer saw a refresh reaches the '
      'other', () async {
    final c = await alice.open('bob-phone');
    final sent = await alice.send(c, 'read me');
    await bob.collect();
    await settle(bob);
    final ticks = <Tick>[];
    alice.ticks.listen(ticks.add);
    await alice.collect();
    await alice.refreshKeys(c);
    expect(
      await bob.markSeen(bob.keys.conversation(c.id), [sent]),
      isTrue,
    );
    await alice.collect();
    expect([for (final t in ticks) t.status], [1, 2]);
    expect(events(aliceLog, 'undecryptable'), isEmpty);
  });

  test("a send's catch-up and a collect's, at once, apply each commit once "
      'and leave the phone in step', () async {
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.refreshKeys(c);
    await alice.refreshKeys(c);
    await alice.send(c, 'after two refreshes');
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    // Both walk Bob forward through Alice's two commits.
    await Future.wait([
      bob.collect(),
      bob.send(bob.keys.conversation(c.id), 'from bob'),
    ]);
    await bob.collect();
    expect(events(bobLog, 'out-of-step'), isEmpty);
    expect(events(bobLog, 'rejoined'), isEmpty);
    expect([for (final m in got) m.text], ['after two refreshes']);
    final aliceGot = <Incoming>[];
    alice.incoming.listen(aliceGot.add);
    await alice.collect();
    expect([for (final m in aliceGot) m.text], ['from bob']);
  });
}

/// Waits until [c] has no tick flush running.
Future<void> settle(Client c) async {
  while (c.flushInFlight != null) {
    await c.flushInFlight;
  }
}
