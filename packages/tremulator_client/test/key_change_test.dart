import 'dart:io';

import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/memory_history.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';

/// DECISIONS.md D22, Grey 2026-12-15: each phone changes its own key in a
/// conversation after 50 chat messages sent under it or 7 days, whichever
/// comes first.
void main() {
  late TestServer server;
  late DateTime clock;
  DateTime now() => clock;
  late Client alice;
  late Client bob;
  late List<Map<String, Object?>> aliceLog;
  late List<Map<String, Object?>> bobLog;

  Future<KeyStore> keysFor(String name) async => KeyStore.open(
    dbPath: ':memory:',
    storageKey: randomKey(),
    identity: await Identity.create(name),
    now: now,
  );

  setUp(() async {
    clock = DateTime.utc(2026, 12, 15, 9);
    server = await TestServer.start();
    aliceLog = [];
    bobLog = [];
    alice = await Client.start(
      history: memoryHistory(),
      keys: await keysFor('alice-phone'),
      mailbox: Mailbox(base: server.base),
      report: aliceLog.add,
    );
    bob = await Client.start(
      history: memoryHistory(),
      keys: await keysFor('bob-phone'),
      mailbox: Mailbox(base: server.base),
      report: bobLog.add,
    );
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

  Future<List<String>> collected(Client c) async {
    final got = <String>[];
    final sub = c.incoming.listen((m) => got.add(m.text));
    await c.collect();
    await c.keyChangesSettled;
    await sub.cancel();
    return got;
  }

  test('the 50th chat message starts a key change; the 49th does not, '
      'and the other reads every message', () async {
    final c = await alice.open('bob-phone');
    await bob.collect();
    final epoch = await c.epoch();
    for (var i = 1; i <= 49; i++) {
      await alice.send(c, 'm$i');
    }
    await alice.keyChangesSettled;
    expect(events(aliceLog, 'refreshed-keys'), isEmpty);
    expect(await c.epoch(), epoch);
    expect((await c.keyAge()).sent, 49);

    await alice.send(c, 'm50');
    await alice.keyChangesSettled;
    final changed = events(aliceLog, 'refreshed-keys').single;
    expect(changed['reason'], 'messages');
    expect(changed['commit-accepted'], isTrue);
    expect(await c.epoch(), epoch + BigInt.one);
    expect((await c.keyAge()).sent, 0);

    expect(await collected(bob), [for (var i = 1; i <= 50; i++) 'm$i']);
    expect(events(bobLog, 'undecryptable'), isEmpty);
    expect(await bob.keys.conversation(c.id).epoch(), epoch + BigInt.one);
  });

  test('after 7 days a collect starts a key change on a phone that sends '
      'nothing; not a second before', () async {
    final c = await alice.open('bob-phone');
    await bob.collect();
    final bobsView = bob.keys.conversation(c.id);
    // Bob's key counts from when his key package was made: at his start.
    final since = (await bobsView.keyAge()).since;
    expect(since, DateTime.utc(2026, 12, 15, 9));
    // Alice's key is changed a day in, so only Bob's falls due at seven.
    clock = since.add(const Duration(days: 1));
    await alice.refreshKeys(c);
    expect(await collected(bob), isEmpty);

    clock = since.add(const Duration(days: 7) - const Duration(seconds: 1));
    await alice.send(c, 'nearly a week');
    expect(await collected(bob), ['nearly a week']);
    expect(events(bobLog, 'refreshed-keys'), isEmpty);

    clock = since.add(const Duration(days: 7));
    await alice.send(c, 'a week');
    expect(await collected(bob), ['a week']);
    expect(events(bobLog, 'refreshed-keys').single['reason'], 'age');
    expect((await bobsView.keyAge()).since, clock);
    // Only the change made by hand: not due for Alice.
    expect(events(aliceLog, 'refreshed-keys').single['reason'], isNull);

    await bob.send(bobsView, 'after the change');
    expect(await collected(alice), ['after the change']);
    expect(events(aliceLog, 'undecryptable'), isEmpty);
    expect(await c.epoch(), await bobsView.epoch());
  });

  test('tick reports are not counted as messages', () async {
    final c = await alice.open('bob-phone');
    await bob.collect();
    for (var i = 0; i < 3; i++) {
      await alice.send(c, 'm$i');
    }
    await collected(bob);
    await settle(bob);
    expect(events(bobLog, 'ticks-sent'), isNotEmpty);
    expect((await bob.keys.conversation(c.id).keyAge()).sent, 0);
    expect((await c.keyAge()).sent, 3);
  });

  test('a message delivered twice is counted once', () async {
    final c = await alice.open('bob-phone');
    await bob.collect();
    final o = await alice.prepare(c, 'once');
    await alice.deliver(o);
    await alice.deliver(o);
    expect((await c.keyAge()).sent, 1);
  });

  test('the count survives a restart: 30 sent, restart, the 20th after it '
      'starts the change', () async {
    final dir = Directory('${Directory.current.path}/build/key_change_test')
      ..createSync(recursive: true);
    final path = '${dir.path}/carol.db';
    for (final f in [File(path), File('$path.ages')]) {
      if (f.existsSync()) {
        f.deleteSync();
      }
    }
    final key = randomKey();
    final id = await Identity.create('carol-phone');
    Future<KeyStore> carolKeys() => KeyStore.open(
      dbPath: path,
      storageKey: key,
      identity: Identity.restore(
        name: id.name,
        publicKey: id.publicKey,
        secret: id.secret,
      ),
      now: now,
    );
    final carolLog = <Map<String, Object?>>[];
    var carol = await Client.start(
      history: memoryHistory(),
      keys: await carolKeys(),
      mailbox: Mailbox(base: server.base),
      report: carolLog.add,
    );
    final c = await carol.open('bob-phone');
    final conversationId = c.id;
    await bob.collect();
    for (var i = 1; i <= 30; i++) {
      await carol.send(c, 'm$i');
    }
    await carol.close();

    carol = await Client.start(
      history: memoryHistory(),
      keys: await carolKeys(),
      mailbox: Mailbox(base: server.base),
      report: carolLog.add,
    );
    final view = carol.keys.conversation(conversationId);
    for (var i = 31; i <= 49; i++) {
      await carol.send(view, 'm$i');
    }
    await carol.keyChangesSettled;
    expect(events(carolLog, 'refreshed-keys'), isEmpty);
    await carol.send(view, 'm50');
    await carol.keyChangesSettled;
    expect(events(carolLog, 'refreshed-keys').single['reason'], 'messages');
    expect(await collected(bob), [for (var i = 1; i <= 50; i++) 'm$i']);
    expect(events(bobLog, 'undecryptable'), isEmpty);
    await carol.close();
  });

  group('a key change that falls due during an outage', () {
    late Client dana;
    late Wire wire;
    late List<Map<String, Object?>> danaLog;

    setUp(() async {
      danaLog = [];
      wire = Wire();
      dana = await Client.start(
        history: memoryHistory(),
        keys: await keysFor('dana-phone'),
        mailbox: Mailbox(base: server.base, client: wire),
        report: danaLog.add,
        collectRetry: const Duration(hours: 1),
        keyChangeAfterMessages: 3,
      );
    });

    tearDown(() async => dana.close());

    test('is held, offered when the link returns, and nothing either side '
        'sent meanwhile is lost', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      final bobsView = bob.keys.conversation(c.id);
      final epoch = await c.epoch();
      await dana.send(c, 'd1');
      await dana.send(c, 'd2');
      // The link takes messages but not the change.
      wire.failCommitPosts = true;
      await dana.send(c, 'd3');
      await dana.keyChangesSettled;
      expect(events(danaLog, 'key-change-failed'), hasLength(1));
      expect(await c.epoch(), epoch);

      await bob.send(bobsView, 'b1');
      expect(await collected(dana), ['b1']);
      await bob.send(bobsView, 'b2');

      wire.failCommitPosts = false;
      expect(await collected(dana), ['b2']);
      expect(
        events(danaLog, 'commit-reoffered').last['commit-accepted'],
        isTrue,
      );
      expect(await c.epoch(), epoch + BigInt.one);
      expect((await c.keyAge()).sent, 0);
      // The change offered again was the one made; no second was made.
      expect(
        events(danaLog, 'refreshed-keys').where(
          (e) => e['commit-accepted'] == true,
        ),
        isEmpty,
      );

      await dana.send(c, 'd4');
      expect(await collected(bob), ['d1', 'd2', 'd3', 'd4']);
      expect(events(bobLog, 'undecryptable'), isEmpty);
      expect(events(danaLog, 'undecryptable'), isEmpty);
      expect(await bobsView.epoch(), await c.epoch());
    });

    test('a change that falls due while a message is still going out waits '
        'until the server has taken it', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      final bobsView = bob.keys.conversation(c.id);
      final since = (await c.keyAge()).since;
      // Bob's key is changed a day in, so only Dana's falls due at seven.
      clock = since.add(const Duration(days: 1));
      await bob.refreshKeys(bobsView);
      expect(await collected(dana), isEmpty);
      final epoch = await c.epoch();

      // The message is sealed and on its way; the server has not taken it.
      final release = wire.holdNextOtherPost();
      final sending = dana.send(c, 'on its way');
      while (wire.otherPostsHeld == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      // Seven days on, a collect finds the change due. Bob reads whatever
      // the server holds meanwhile: a commit there would move him on to
      // an epoch the held message is not in.
      clock = since.add(const Duration(days: 7));
      await dana.collect();
      await Future.any([
        dana.keyChangesSettled,
        Future<void>.delayed(const Duration(seconds: 2)),
      ]);
      expect(await collected(bob), isEmpty);

      release();
      await sending;
      await dana.keyChangesSettled;
      expect(events(danaLog, 'refreshed-keys').single['reason'], 'age');
      expect(await c.epoch(), epoch + BigInt.one);

      expect(await collected(bob), ['on its way']);
      expect(events(bobLog, 'refreshed-keys'), hasLength(1));
      expect(events(bobLog, 'undecryptable'), isEmpty);
      expect(await bobsView.epoch(), await c.epoch());
    });

    test('a message that went is not reported as failed when it cannot be '
        'counted', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      final release = wire.holdNextOtherPost();
      final sending = dana.send(c, 'gone before counted');
      while (wire.otherPostsHeld == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      // The group is gone from this phone before the server answers, as
      // a rejoin leaves it for a moment.
      await c.destroy();
      release();
      await sending;
      expect(events(danaLog, 'count-failed'), hasLength(1));
      expect(await collected(bob), ['gone before counted']);
    });
  });
}
