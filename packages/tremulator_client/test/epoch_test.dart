import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_client/src/content.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/memory_history.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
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

  test('a message from an epoch the reader has not reached, with a newer '
      'commit after it, is read in its own epoch', () async {
    // Found 2026-12-15 (key changes every 50 messages): the first message
    // of epoch 2 made the reader catch up past epoch 2 to 3 before reading
    // it, and the drain on the way skipped it as already taken.
    final c = await alice.open('bob-phone');
    await bob.collect();
    final bobsView = bob.keys.conversation(c.id);
    await bob.send(bobsView, 'in 1');
    await bob.refreshKeys(bobsView);
    await bob.send(bobsView, 'first in 2');
    await bob.send(bobsView, 'second in 2');
    await bob.refreshKeys(bobsView);
    await bob.send(bobsView, 'in 3');
    final got = <Incoming>[];
    alice.incoming.listen(got.add);
    await alice.collect();
    expect(
      [for (final m in got) m.text],
      ['in 1', 'first in 2', 'second in 2', 'in 3'],
    );
    expect(events(aliceLog, 'undecryptable'), isEmpty);
    expect(await c.epoch(), await bobsView.epoch());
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

  test(
    "a message the other wrote before this phone's refresh, not yet "
    'collected, is read: the phone reads its old epoch before leaving it',
    () async {
      final c = await alice.open('bob-phone');
      await bob.collect();
      await bob.send(bob.keys.conversation(c.id), 'waiting for alice');
      final got = <Incoming>[];
      alice.incoming.listen(got.add);
      await alice.refreshKeys(c);
      await alice.collect();
      expect([for (final m in got) m.text], ['waiting for alice']);
      expect(events(aliceLog, 'undecryptable'), isEmpty);
    },
  );

  group('a phone whose own key change did not reach the server', () {
    late Client dana;
    late Wire wire;
    late List<Map<String, Object?>> danaLog;

    setUp(() async {
      danaLog = [];
      wire = Wire();
      dana = await Client.start(
        history: memoryHistory(),
        keys: await keyStore('dana-phone'),
        mailbox: Mailbox(base: server.base, client: wire),
        report: danaLog.add,
        collectRetry: const Duration(hours: 1),
      );
    });

    tearDown(() async => dana.close());

    test('offers it again before its next message, which the other '
        'reads', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      wire.failPosts = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      wire.failPosts = false;
      await dana.send(c, 'after the lost refresh');
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['after the lost refresh']);
      expect(events(bobLog, 'undecryptable'), isEmpty);
      expect(events(danaLog, 'commit-reoffered'), hasLength(1));
      expect(events(danaLog, 'rejoined'), isEmpty);
    });

    test('an offer whose answer was lost is offered again, found to be its '
        'own, and the phone stays as it is', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      wire.loseNextPostAnswer = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      await dana.send(c, 'after the lost answer');
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['after the lost answer']);
      expect(events(danaLog, 'commit-reoffered'), hasLength(1));
      expect(events(danaLog, 'out-of-step'), isEmpty);
      expect(events(danaLog, 'rejoined'), isEmpty);
    });

    test(
      "another member's change took the epoch meanwhile: the phone "
      'applies it and drops its own, and both read each other after',
      () async {
        final c = await dana.open('bob-phone');
        await bob.collect();
        wire.failPosts = true;
        await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
        wire.failPosts = false;
        final bobsView = bob.keys.conversation(c.id);
        await bob.refreshKeys(bobsView);
        await dana.send(c, 'from dana');
        expect(events(danaLog, 'out-of-step'), isEmpty);
        expect(events(danaLog, 'rejoined'), isEmpty);
        final bobGot = <Incoming>[];
        bob.incoming.listen(bobGot.add);
        await bob.collect();
        expect([for (final m in bobGot) m.text], ['from dana']);
        await bob.send(bobsView, 'from bob');
        final danaGot = <Incoming>[];
        dana.incoming.listen(danaGot.add);
        await dana.collect();
        expect([for (final m in danaGot) m.text], ['from bob']);
        expect(events(bobLog, 'undecryptable'), isEmpty);
      },
    );

    test('after a restart, with nothing in memory, the held change the '
        'server never took is dropped and the first send is read', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      wire.failPosts = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      wire.failPosts = false;
      // The same keys, a new client: what the first one held in memory is
      // gone, as after a restart.
      final againLog = <Map<String, Object?>>[];
      final again = await Client.start(
        history: memoryHistory(),
        keys: dana.keys,
        mailbox: Mailbox(base: server.base),
        report: againLog.add,
      );
      addTearDown(again.mailbox.close);
      final view = dana.keys.conversation(c.id);
      final before = await view.epoch();
      await again.send(view, 'after the restart');
      expect(await view.epoch(), before);
      expect(events(againLog, 'commit-missing'), isEmpty);
      expect(events(againLog, 'rejoined'), isEmpty);
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['after the restart']);
      expect(events(bobLog, 'undecryptable'), isEmpty);
      // Dropped, so the next change can be made.
      await again.refreshKeys(view);
      expect(await view.epoch(), before + BigInt.one);
    });

    test('after a restart, a held change the server did take (its answer '
        'lost) is applied, and the phone stays in step', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      wire.loseNextPostAnswer = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      final againLog = <Map<String, Object?>>[];
      // The same store as before the restart, as the app reopens it: the
      // commit offered is in its saved state, and only that commit is
      // merged as this phone's own (twenty-fifth fresh review 2026-12-28).
      // With the state lost, the phone rejoins from its own snapshot.
      final again = await Client.start(
        history: dana.history,
        keys: dana.keys,
        mailbox: Mailbox(base: server.base),
        report: againLog.add,
      );
      addTearDown(again.mailbox.close);
      final view = dana.keys.conversation(c.id);
      final before = await view.epoch();
      await again.send(view, 'after the restart');
      expect(await view.epoch(), before + BigInt.one);
      expect(events(againLog, 'out-of-step'), isEmpty);
      expect(events(againLog, 'commit-missing'), isEmpty);
      expect(events(againLog, 'rejoined'), isEmpty);
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['after the restart']);
      expect(events(bobLog, 'undecryptable'), isEmpty);
    });

    test('after a restart that lost the client state, a held change the '
        'server did take leaves the phone in step through a rejoin from '
        'its own snapshot', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      wire.loseNextPostAnswer = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      final againLog = <Map<String, Object?>>[];
      final again = await Client.start(
        history: memoryHistory(),
        keys: dana.keys,
        mailbox: Mailbox(base: server.base),
        report: againLog.add,
      );
      addTearDown(again.mailbox.close);
      final view = dana.keys.conversation(c.id);
      await again.send(view, 'after the restart');
      expect(events(againLog, 'rejoin-refused'), isEmpty);
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['after the restart']);
      expect(events(bobLog, 'undecryptable'), isEmpty);
    });

    test("the other's messages sent while the change is held are read when "
        'the link returns', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      final bobsView = bob.keys.conversation(c.id);
      wire.failPosts = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      await bob.send(bobsView, 'while held');
      wire.failPosts = false;
      final got = <Incoming>[];
      dana.incoming.listen(got.add);
      await dana.collect();
      expect([for (final m in got) m.text], ['while held']);
      expect(events(danaLog, 'undecryptable'), isEmpty);
      // The collect's catch-up offered the held change again, and the
      // server took it.
      expect(
        events(danaLog, 'commit-reoffered').single['commit-accepted'],
        isTrue,
      );
      await dana.send(c, 'and back');
      final bobGot = <Incoming>[];
      bob.incoming.listen(bobGot.add);
      await bob.collect();
      expect([for (final m in bobGot) m.text], ['and back']);
      expect(await bobsView.epoch(), await c.epoch());
    });

    for (final first in ['send', 'refresh']) {
      test(
        "the other's messages sent while the change is held are read when "
        "the link returns, though the phone's first act is a $first",
        () async {
          final c = await dana.open('bob-phone');
          await bob.collect();
          final bobsView = bob.keys.conversation(c.id);
          wire.failPosts = true;
          await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
          await bob.send(bobsView, 'while held');
          await bob.send(bobsView, 'also while held');
          wire.failPosts = false;
          final got = <Incoming>[];
          dana.incoming.listen(got.add);
          if (first == 'send') {
            await dana.send(c, 'first thing');
          } else {
            await dana.refreshKeys(c);
          }
          await dana.collect();
          expect(
            [for (final m in got) m.text],
            [
              'while held',
              'also while held',
            ],
          );
          expect(events(danaLog, 'undecryptable'), isEmpty);
          expect(await c.epoch(), greaterThan(BigInt.one));
        },
      );
    }

    test("the other's messages sent before their own change are read though "
        "this phone's first act is a send", () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      final bobsView = bob.keys.conversation(c.id);
      await bob.send(bobsView, 'before my change');
      await bob.refreshKeys(bobsView);
      final got = <Incoming>[];
      dana.incoming.listen(got.add);
      await dana.send(c, 'first thing');
      await dana.collect();
      expect([for (final m in got) m.text], ['before my change']);
      expect(events(danaLog, 'undecryptable'), isEmpty);
    });

    test('more than a page of messages waiting while the change is held, '
        "and another conversation's ahead of them, are all read though the "
        "phone's first act is a send", () async {
      // A phone whose drain reads 5 at a time, so a few messages make pages.
      final ellaLog = <Map<String, Object?>>[];
      final ellaWire = Wire();
      final ella = await Client.start(
        history: memoryHistory(),
        keys: await keyStore('ella-phone'),
        mailbox: Mailbox(base: server.base, client: ellaWire),
        report: ellaLog.add,
        collectRetry: const Duration(hours: 1),
        drainPage: 5,
      );
      addTearDown(ella.close);
      final c = await ella.open('bob-phone');
      await bob.collect();
      final bobsView = bob.keys.conversation(c.id);
      final other = await bob.open('ella-phone');
      await ella.collect();
      ellaWire.failPosts = true;
      await expectLater(ella.refreshKeys(c), throwsA(isA<MailboxError>()));
      for (var i = 0; i < 7; i++) {
        await bob.send(other, 'other $i');
      }
      for (var i = 0; i < 6; i++) {
        await bob.send(bobsView, 'held $i');
      }
      ellaWire.failPosts = false;
      final got = <Incoming>[];
      ella.incoming.listen(got.add);
      await ella.send(c, 'first thing');
      await ella.collect();
      expect(
        [
          for (final m in got)
            if (m.text.startsWith('held')) m.text,
        ],
        [for (var i = 0; i < 6; i++) 'held $i'],
      );
      expect(got, hasLength(13));
      expect(events(ellaLog, 'undecryptable'), isEmpty);
    });

    test('a change the server took, whose read of the old epoch then fails, '
        'is applied at the next catch-up and nothing is lost', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      final bobsView = bob.keys.conversation(c.id);
      await bob.send(bobsView, 'waiting');
      wire.failCollectReads = 1;
      await dana.refreshKeys(c);
      expect(events(danaLog, 'apply-deferred'), hasLength(1));
      expect(await c.epoch(), BigInt.one);
      final got = <Incoming>[];
      dana.incoming.listen(got.add);
      await dana.collect();
      expect(await c.epoch(), BigInt.two);
      expect([for (final m in got) m.text], ['waiting']);
      await bob.collect();
      await bob.send(bobsView, 'after');
      await dana.collect();
      expect([for (final m in got) m.text], ['waiting', 'after']);
      expect(events(danaLog, 'undecryptable'), isEmpty);
    });

    test('a start does not read the mailbox before applying its change: '
        'nobody has written in a conversation not yet started', () async {
      wire.failCollectReads = 1;
      final c = await dana.open('bob-phone');
      expect(wire.failCollectReads, 1, reason: 'no collect read was made');
      expect(events(danaLog, 'apply-deferred'), isEmpty);
      expect(await c.epoch(), BigInt.one);
      wire.failCollectReads = 0;
      await bob.collect();
      expect(events(bobLog, 'joined'), hasLength(1));
    });

    test('more than a page written in one millisecond are all read', () async {
      final log = <Map<String, Object?>>[];
      final ellaWire = Wire();
      final mb = SameInstantMailbox(base: server.base, client: ellaWire);
      final ella = await Client.start(
        history: memoryHistory(),
        keys: await keyStore('ella-phone'),
        mailbox: mb,
        report: log.add,
        collectRetry: const Duration(hours: 1),
        drainPage: 3,
      );
      addTearDown(ella.close);
      final c = await ella.open('bob-phone');
      await bob.collect();
      final bobsView = bob.keys.conversation(c.id);
      ellaWire.failPosts = true;
      await expectLater(ella.refreshKeys(c), throwsA(isA<MailboxError>()));
      for (var i = 0; i < 8; i++) {
        await bob.send(bobsView, 'held $i');
      }
      ellaWire.failPosts = false;
      final got = <Incoming>[];
      ella.incoming.listen(got.add);
      await ella.send(c, 'first thing');
      expect(
        [for (final m in got) m.text],
        [
          for (var i = 0; i < 8; i++) 'held $i',
        ],
      );
      expect(events(log, 'undecryptable'), isEmpty);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('more blobs in one millisecond than the server returns in a page '
        'are all read', () async {
      final log = <Map<String, Object?>>[];
      final ellaWire = Wire();
      final mb = SameInstantMailbox(
        base: server.base,
        client: ellaWire,
        cap: 4,
      );
      final ella = await Client.start(
        history: memoryHistory(),
        keys: await keyStore('ella-phone'),
        mailbox: mb,
        report: log.add,
        collectRetry: const Duration(hours: 1),
        drainPage: 3,
      );
      addTearDown(ella.close);
      final c = await ella.open('bob-phone');
      await bob.collect();
      final bobsView = bob.keys.conversation(c.id);
      ellaWire.failPosts = true;
      await expectLater(ella.refreshKeys(c), throwsA(isA<MailboxError>()));
      for (var i = 0; i < 11; i++) {
        await bob.send(bobsView, 'held $i');
      }
      ellaWire.failPosts = false;
      final got = <Incoming>[];
      ella.incoming.listen(got.add);
      await ella.send(c, 'first thing');
      expect(
        [for (final m in got) m.text],
        [
          for (var i = 0; i < 11; i++) 'held $i',
        ],
      );
      expect(events(log, 'undecryptable'), isEmpty);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('an acknowledgement while a crowded millisecond is read by position '
        'does not make the drain skip a message', () async {
      final log = <Map<String, Object?>>[];
      final ellaWire = Wire();
      final mb = SameInstantMailbox(
        base: server.base,
        client: ellaWire,
        cap: 4,
        // Other 0-2 first, so deleting two of them shifts held 1 past the
        // read by position.
        listInWriteOrder: true,
      );
      final ella = await Client.start(
        history: memoryHistory(),
        keys: await keyStore('ella-phone'),
        mailbox: mb,
        report: log.add,
        collectRetry: const Duration(hours: 1),
        drainPage: 3,
      );
      addTearDown(ella.close);
      final c = await ella.open('bob-phone');
      await bob.collect();
      final bobsView = bob.keys.conversation(c.id);
      final other = await bob.open('ella-phone');
      await ella.collect();
      ellaWire.failPosts = true;
      await expectLater(ella.refreshKeys(c), throwsA(isA<MailboxError>()));
      for (var i = 0; i < 3; i++) {
        await bob.send(other, 'other $i');
      }
      for (var i = 0; i < 8; i++) {
        await bob.send(bobsView, 'held $i');
      }
      ellaWire.failPosts = false;
      final got = <Incoming>[];
      ella.incoming.listen(got.add);
      // A collect beside the drain acknowledges the two oldest, already
      // read, just as the drain starts reading by position.
      mb.beforeOffsetRead = () async {
        for (final e in await mb.oldest(2)) {
          await mb.acknowledge(e.id);
        }
      };
      await ella.send(c, 'first thing');
      expect(mb.beforeOffsetRead, isNull, reason: 'a read by position ran');
      expect(
        [
          for (final m in got)
            if (m.text.startsWith('held')) m.text,
        ],
        [for (var i = 0; i < 8; i++) 'held $i'],
      );
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('a message written into a crowded millisecond while the drain reads '
        'on is read', () async {
      final ellaWire = Wire();
      final mb = SameInstantMailbox(
        base: server.base,
        client: ellaWire,
        cap: 4,
      );
      final ella = await Client.start(
        history: memoryHistory(),
        keys: await keyStore('ella-phone'),
        mailbox: mb,
        collectRetry: const Duration(hours: 1),
        drainPage: 3,
      );
      addTearDown(ella.close);
      final fayWire = Wire();
      final fay = await Client.start(
        history: memoryHistory(),
        keys: await keyStore('fay-phone'),
        mailbox: Mailbox(base: server.base, client: fayWire),
        collectRetry: const Duration(hours: 1),
      );
      addTearDown(fay.close);
      final c = await ella.open('fay-phone');
      await fay.collect();
      final faysView = fay.keys.conversation(c.id);
      ellaWire.failPosts = true;
      await expectLater(ella.refreshKeys(c), throwsA(isA<MailboxError>()));
      for (var i = 0; i < 6; i++) {
        await fay.send(faysView, 'held $i');
      }
      // Fay writes before Ella's change is taken; her message reaches the
      // server only while Ella's drain is reading on.
      final release = fayWire.hangPosts();
      final late = fay.send(faysView, 'late');
      while (fayWire.held == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      ellaWire.failPosts = false;
      mb.beforeNextMillisecondRead = () async {
        release();
        await late;
      };
      final got = <Incoming>[];
      ella.incoming.listen(got.add);
      await ella.send(c, 'first thing');
      expect(mb.beforeNextMillisecondRead, isNull);
      expect(
        [for (final m in got) m.text],
        [
          for (var i = 0; i < 6; i++) 'held $i',
          'late',
        ],
      );
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('messages written in one millisecond are collected in the order '
        'they were written, not the order the server lists them', () async {
      final ellaLog = <Map<String, Object?>>[];
      final mb = SameInstantMailbox(base: server.base);
      final ella = await Client.start(
        history: memoryHistory(),
        keys: await keyStore('ella-phone'),
        mailbox: mb,
        report: ellaLog.add,
        collectRetry: const Duration(hours: 1),
      );
      addTearDown(ella.close);
      final c = await ella.open('bob-phone');
      await bob.collect();
      final bobsView = bob.keys.conversation(c.id);
      // 16 so that the server's order, by random id, is all but certain to
      // put one more than 5 behind a later one.
      for (var i = 0; i < 16; i++) {
        await bob.send(bobsView, 'm $i');
      }
      final got = <Incoming>[];
      ella.incoming.listen(got.add);
      await ella.collect();
      expect(
        [for (final m in got) m.text],
        [for (var i = 0; i < 16; i++) 'm $i'],
      );
      expect(events(ellaLog, 'undecryptable'), isEmpty);
    });

    test('a collect of more than a page, all written in one millisecond, '
        'hands every message on in order', () async {
      final ellaLog = <Map<String, Object?>>[];
      final ella = await Client.start(
        history: memoryHistory(),
        keys: await keyStore('ella-phone'),
        mailbox: SameInstantMailbox(base: server.base),
        report: ellaLog.add,
        collectRetry: const Duration(hours: 1),
        drainPage: 50,
      );
      addTearDown(ella.close);
      final c = await ella.open('bob-phone');
      await bob.collect();
      final bobsView = bob.keys.conversation(c.id);
      for (var i = 0; i < 120; i++) {
        await bob.send(bobsView, 'm $i');
      }
      final got = <Incoming>[];
      ella.incoming.listen(got.add);
      await ella.collect();
      expect(
        [for (final m in got) m.text],
        [
          for (var i = 0; i < 120; i++) 'm $i',
        ],
      );
      expect(events(ellaLog, 'undecryptable'), isEmpty);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test("an acknowledgement between a drain's pages does not make it skip "
        'a message', () async {
      final log = <Map<String, Object?>>[];
      final ellaWire = Wire();
      final mb = GapMailbox(base: server.base, client: ellaWire);
      final ella = await Client.start(
        history: memoryHistory(),
        keys: await keyStore('ella-phone'),
        mailbox: mb,
        report: log.add,
        collectRetry: const Duration(hours: 1),
        drainPage: 5,
      );
      addTearDown(ella.close);
      final c = await ella.open('bob-phone');
      await bob.collect();
      final bobsView = bob.keys.conversation(c.id);
      final other = await bob.open('ella-phone');
      await ella.collect();
      ellaWire.failPosts = true;
      await expectLater(ella.refreshKeys(c), throwsA(isA<MailboxError>()));
      for (var i = 0; i < 3; i++) {
        await bob.send(other, 'other $i');
      }
      for (var i = 0; i < 6; i++) {
        await bob.send(bobsView, 'held $i');
      }
      ellaWire.failPosts = false;
      final got = <Incoming>[];
      ella.incoming.listen(got.add);
      // What a collect running beside the send does between the drain's
      // pages: it acknowledges the oldest two.
      mb.between = (first) async {
        for (final e in first.take(2)) {
          await mb.acknowledge(e.id);
        }
      };
      await ella.send(c, 'first thing');
      await ella.collect();
      expect(
        [
          for (final m in got)
            if (m.text.startsWith('held')) m.text,
        ],
        [for (var i = 0; i < 6; i++) 'held $i'],
      );
      expect(events(log, 'undecryptable'), isEmpty);
    });

    test(
      'a collect interrupted on a newer message hands it on next time',
      () async {
        final c = await bob.open('dana-phone');
        await dana.collect();
        final got = <Incoming>[];
        dana.incoming.listen(got.add);
        await bob.send(c, 'before');
        await bob.refreshKeys(c);
        await bob.send(c, 'after');
        wire.failCommitReads = true;
        await dana.collect();
        expect(events(danaLog, 'collect-interrupted'), hasLength(1));
        wire.failCommitReads = false;
        await dana.collect();
        expect([for (final m in got) m.text], ['before', 'after']);
      },
    );

    test('a message a send has already read before the phone moved on is '
        'not read again by a collect that listed it earlier', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      final bobsView = bob.keys.conversation(c.id);
      wire.failPosts = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      await bob.send(bobsView, 'while held');
      wire.failPosts = false;
      final got = <Incoming>[];
      dana.incoming.listen(got.add);
      // The collect lists the message, then waits; meanwhile a send reads
      // it, applies Dana's change and moves her on.
      final release = wire.holdNextCollectAnswer();
      final collecting = dana.collect();
      while (wire.collectAnswersHeld == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await dana.send(c, 'first thing');
      release();
      await collecting;
      expect([for (final m in got) m.text], ['while held']);
      expect(events(danaLog, 'undecryptable'), isEmpty);
    });

    test(
      'a welcome lost on the link goes again at the next catch-up',
      () async {
        wire.failOtherPosts = true;
        final c = await dana.open('bob-phone');
        expect(events(danaLog, 'welcome-failed'), hasLength(1));
        wire.failOtherPosts = false;
        await bob.collect();
        expect(events(bobLog, 'joined'), isEmpty);
        await dana.collect();
        expect(events(danaLog, 'welcome-sent'), hasLength(1));
        await bob.collect();
        expect(events(bobLog, 'joined'), hasLength(1));
        await dana.send(c, 'hello');
        final got = <Incoming>[];
        bob.incoming.listen(got.add);
        await bob.collect();
        expect([for (final m in got) m.text], ['hello']);
      },
    );

    test("the other's messages sent after their own change, while this "
        "phone's is held, are read too", () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      final bobsView = bob.keys.conversation(c.id);
      wire.failPosts = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      await bob.send(bobsView, 'before my change');
      await bob.refreshKeys(bobsView);
      await bob.send(bobsView, 'after my change');
      wire.failPosts = false;
      final got = <Incoming>[];
      dana.incoming.listen(got.add);
      await dana.collect();
      expect(
        [for (final m in got) m.text],
        [
          'before my change',
          'after my change',
        ],
      );
      expect(events(danaLog, 'undecryptable'), isEmpty);
      expect(events(danaLog, 'rejoined'), isEmpty);
      expect(await c.epoch(), await bobsView.epoch());
    });

    test('a collect while a key change is on its way to the server waits '
        'for it, and nothing is taken for lost', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      await dana.collect();
      final release = wire.hangPosts();
      final refreshing = dana.refreshKeys(c);
      final collecting = dana.collect();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      release();
      await refreshing;
      await collecting;
      expect(events(danaLog, 'commit-missing'), isEmpty);
      expect(events(danaLog, 'out-of-step'), isEmpty);
      expect(events(danaLog, 'rejoined'), isEmpty);
      await dana.send(c, 'after');
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['after']);
    });

    test('a send, a change that does not reach the server, then a send: '
        'the second is read too', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      await dana.send(c, 'one');
      wire.failPosts = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      wire.failPosts = false;
      await dana.send(c, 'two');
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['one', 'two']);
    });

    test('a second key change after a failed one offers the first before '
        'making the second, so the server keeps no gap', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      wire.failPosts = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      wire.failPosts = false;
      await dana.refreshKeys(c);
      for (var e = 0; e < 3; e++) {
        expect(
          await dana.mailbox.commitAfter(c.id, BigInt.from(e)),
          isNotNull,
          reason: 'the commit producing epoch ${e + 1}',
        );
      }
      await dana.send(c, 'after two changes');
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['after two changes']);
      expect(events(bobLog, 'undecryptable'), isEmpty);
    });

    test('after a restart, a key change before any send drops the held one '
        'and is made', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      wire.failPosts = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      wire.failPosts = false;
      final againLog = <Map<String, Object?>>[];
      final again = await Client.start(
        history: memoryHistory(),
        keys: dana.keys,
        mailbox: Mailbox(base: server.base),
        report: againLog.add,
      );
      addTearDown(again.mailbox.close);
      final view = dana.keys.conversation(c.id);
      final before = await view.epoch();
      await again.refreshKeys(view);
      expect(await view.epoch(), before + BigInt.one);
      expect(events(againLog, 'commit-missing'), isEmpty);
      expect(events(againLog, 'rejoined'), isEmpty);
      await again.send(view, 'after the restart and a change');
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['after the restart and a change']);
      expect(events(bobLog, 'undecryptable'), isEmpty);
    });

    test(
      'a key change whose link fails before it is made changes nothing',
      () async {
        final c = await alice.open('dana-phone');
        await dana.collect();
        final view = dana.keys.conversation(c.id);
        final before = await view.epoch();
        wire.failAll = true;
        await expectLater(dana.refreshKeys(view), throwsA(isA<MailboxError>()));
        wire.failAll = false;
        expect(await view.epoch(), before);
      },
    );

    test('a key change whose member lookup fails after it is made is kept '
        'and offered again', () async {
      final c = await alice.open('dana-phone');
      await dana.collect();
      final view = dana.keys.conversation(c.id);
      // Dana has never sent here, so Alice's Device id is not yet known.
      wire.failDeviceReads = true;
      await expectLater(dana.refreshKeys(view), throwsA(isA<MailboxError>()));
      wire.failDeviceReads = false;
      await dana.send(view, 'after the failed lookup');
      expect(events(danaLog, 'commit-reoffered'), hasLength(1));
      final got = <Incoming>[];
      alice.incoming.listen(got.add);
      await alice.collect();
      expect([for (final m in got) m.text], ['after the failed lookup']);
      expect(events(aliceLog, 'undecryptable'), isEmpty);
    });

    test("a send whose check overlaps the phone's own key change, whose "
        'offer fails: every message is read', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      await dana.send(c, 'one');
      final o = await dana.prepare(c, 'two');
      final release = wire.holdNextCommitRead();
      final delivering = dana.deliver(o);
      while (wire.commitReadsHeld == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      wire.failCommitPosts = true;
      final refreshing = dana.refreshKeys(c);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      release();
      await delivering;
      await expectLater(refreshing, throwsA(isA<MailboxError>()));
      wire.failCommitPosts = false;
      await dana.send(c, 'three');
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['one', 'two', 'three']);
      expect(events(bobLog, 'undecryptable'), isEmpty);
    });

    test("a send whose check overlaps the phone's own key change, whose "
        'offer is slow: the message is read', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      await dana.send(c, 'one');
      final o = await dana.prepare(c, 'two');
      final release = wire.holdNextCommitRead();
      final delivering = dana.deliver(o);
      while (wire.commitReadsHeld == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final releasePosts = wire.hangPosts();
      final refreshing = dana.refreshKeys(c);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      release();
      // Bob collects while the refresh's offer is still on its way.
      while (wire.held == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      releasePosts();
      await delivering;
      await bob.collect();
      await refreshing;
      await bob.collect();
      expect([for (final m in got) m.text], ['one', 'two']);
      expect(events(bobLog, 'undecryptable'), isEmpty);
    });

    test('a rejoin whose offer fails is kept and offered again', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await dana.send(c, 'one');
      await bob.collect();
      // The server takes Dana's change but the answer is lost; then her
      // held change is lost too (as if its state were), so she cannot
      // read her own commit back and must rejoin.
      wire.loseNextPostAnswer = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      await dana.keys.conversation(c.id).discard();
      // Dana's re-offer goes (and is refused: hers holds the epoch); her
      // rejoin's offer then fails.
      wire.commitPostsBeforeFailing = 1;
      await dana.collect();
      expect(events(danaLog, 'catch-up-failed'), hasLength(1));
      wire.commitPostsBeforeFailing = null;
      await dana.send(c, 'two');
      await bob.collect();
      expect([for (final m in got) m.text], ['one', 'two']);
      expect(events(bobLog, 'undecryptable'), isEmpty);
    });

    test('a start whose commit does not reach the server sends no welcome '
        'and keeps nothing; the next start works', () async {
      wire.failCommitPosts = true;
      await expectLater(dana.open('bob-phone'), throwsA(isA<MailboxError>()));
      wire.failCommitPosts = false;
      await bob.collect();
      expect(events(bobLog, 'joined'), isEmpty);
      final c = await dana.open('bob-phone');
      await bob.collect();
      expect(events(bobLog, 'joined'), hasLength(1));
      await dana.send(c, 'hello');
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['hello']);
    });

    test('a start whose answer was lost fails, sends no welcome, and the '
        'next start works', () async {
      wire.loseNextPostAnswer = true;
      await expectLater(dana.open('bob-phone'), throwsA(isA<MailboxError>()));
      await bob.collect();
      expect(events(bobLog, 'joined'), isEmpty);
      final c = await dana.open('bob-phone');
      await bob.collect();
      expect(events(bobLog, 'joined'), hasLength(1));
      await dana.send(c, 'hello');
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['hello']);
    });

    test('a re-offer that fails is kept for the next one', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      await dana.send(c, 'one');
      wire.failPosts = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      await expectLater(dana.send(c, 'two'), throwsA(isA<MailboxError>()));
      wire.failPosts = false;
      await dana.send(c, 'three');
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['one', 'three']);
      expect(events(bobLog, 'undecryptable'), isEmpty);
      // The change itself got there in the end, and was applied (the
      // failed re-offer threw before it could log).
      expect(events(danaLog, 'commit-reoffered'), hasLength(1));
      expect(await dana.mailbox.commitAfter(c.id, BigInt.one), isNotNull);
      expect(await c.epoch(), BigInt.two);
    });

    test('a held change that is not the one the server took (state gone '
        'wrong) is not taken for it: the phone rejoins', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      // The server takes Dana's change but the answer is lost; her held
      // change is then replaced by another, made outside the client.
      wire.loseNextPostAnswer = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      final view = dana.keys.conversation(c.id);
      await view.discard();
      await view.refreshKeys();
      await dana.send(view, 'after');
      expect(events(danaLog, 'out-of-step'), hasLength(1));
      expect(events(danaLog, 'rejoined'), hasLength(1));
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['after']);
      expect(events(bobLog, 'undecryptable'), isEmpty);
    });

    test('a rejoin whose commit never reached the server, then a restart: '
        'the kept commit is offered again, and a message written in that '
        'state goes', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      // As in the test above, but the rejoin's offer fails.
      wire.loseNextPostAnswer = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      final view = dana.keys.conversation(c.id);
      await view.discard();
      wire.commitPostsBeforeFailing = 1;
      await dana.collect();
      expect(events(danaLog, 'catch-up-failed'), hasLength(1));
      wire.commitPostsBeforeFailing = null;
      // Written in the rejoined state, which the server does not hold; the
      // app stops before sending it, so it waits in the outbox.
      await dana.prepare(view, 'written before the restart');
      // The app restarts on the same store; its outbox resends the message,
      // encrypted again.
      final againLog = <Map<String, Object?>>[];
      final again = await Client.start(
        history: dana.history,
        keys: dana.keys,
        mailbox: Mailbox(base: server.base),
        report: againLog.add,
      );
      addTearDown(again.mailbox.close);
      await again.resendOutbox();
      expect(events(againLog, 'commit-reoffered'), hasLength(1));
      expect(events(againLog, 'commit-missing'), isEmpty);
      expect(events(againLog, 'resent'), hasLength(1));
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['written before the restart']);
      expect(events(bobLog, 'undecryptable'), isEmpty);
    });

    test('a rejoin whose commit never reached the server and was not kept '
        '(the app died before saving it), then a restart: the first send '
        'finds it missing, rejoins, and encrypts the message again', () async {
      final c = await dana.open('bob-phone');
      await bob.collect();
      // As in the test above, but the rejoin's offer fails.
      wire.loseNextPostAnswer = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      final view = dana.keys.conversation(c.id);
      await view.discard();
      wire.commitPostsBeforeFailing = 1;
      await dana.collect();
      expect(events(danaLog, 'catch-up-failed'), hasLength(1));
      wire.commitPostsBeforeFailing = null;
      // Written in the rejoined state, which the server does not hold; the
      // app stops before sending it, so it waits in the outbox.
      await dana.prepare(view, 'written before the restart');
      // The app died before it kept the commit's bytes: its state is as
      // the rejoin saved it before deleting the stale conversation, the
      // snapshot it was joining from and the members' keys, and no commit
      // to offer. (This test used to wipe the whole state, which no death
      // leaves; the rejoin on a missing commit now needs that entry: S3,
      // thirty-fourth fresh review 2026-12-28.)
      final state =
          jsonDecode(utf8.decode(dana.history.state('client-state')!))
              as Map<String, Object?>;
      final k = conversationKey(c.id);
      expect((state['unoffered']! as Map<String, Object?>).keys, [k]);
      final from = await bob.mailbox.commitAfter(c.id, BigInt.one);
      state
        ..['unoffered'] = <String, Object?>{}
        ..['offered'] = <String, Object?>{}
        ..['rejoining'] = {
          k: {
            'groupInfo': hexOf(from!.extra[0]),
            'trusted': [
              for (final m in await bob.keys.conversations().single.members())
                hexOf(m.publicKey),
            ],
          },
        };
      dana.history.setState(
        'client-state',
        Uint8List.fromList(utf8.encode(jsonEncode(state))),
      );
      // The app restarts on the same store; its outbox resends the message,
      // encrypted again.
      final againLog = <Map<String, Object?>>[];
      final again = await Client.start(
        history: dana.history,
        keys: dana.keys,
        mailbox: Mailbox(base: server.base),
        report: againLog.add,
      );
      addTearDown(again.mailbox.close);
      await again.resendOutbox();
      expect(events(againLog, 'commit-missing'), hasLength(1));
      expect(events(againLog, 'rejoined'), hasLength(1));
      expect(events(againLog, 'resent'), hasLength(1));
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['written before the restart']);
      expect(events(bobLog, 'undecryptable'), isEmpty);
    });
  });
}

/// A mailbox that runs [between] once, just before the second page of a
/// paged read (found in review 2026-12-13: acknowledgements there shifted
/// the drain's next page).
class GapMailbox extends Mailbox {
  GapMailbox({required super.base, super.client});

  final List<List<Envelope>> pages = [];
  Future<void> Function(List<Envelope> firstPage)? between;

  @override
  Future<({List<Envelope> envelopes, bool more, DateTime? date})> collectPage({
    int count = 100,
    String? since,
    int offset = 0,
  }) async {
    if (since != null && between != null && pages.isNotEmpty) {
      final b = between!;
      between = null;
      await b(pages.last);
    }
    final got = await super.collectPage(
      count: count,
      since: since,
      offset: offset,
    );
    pages.add(got.envelopes);
    return got;
  }
}

/// A mailbox on which every blob reads as stored in one millisecond, the
/// first one's, each a few microseconds after the one written before it
/// (what fhir_db's `versionStamps` writes while the server's clock is
/// behind its last stamp), in fhirant's order for that: by id, a random
/// UUID; and that returns at most [cap] a page, as fhirant caps `_count`
/// (500), with `more` when more are left.
class SameInstantMailbox extends Mailbox {
  SameInstantMailbox({
    required super.base,
    super.client,
    this.cap = 1000,
    this.listInWriteOrder = false,
  });

  final int cap;

  /// List in the order written instead of by id: one of the orders a
  /// random id can give, fixed so a test knows which blob is where.
  final bool listInWriteOrder;
  int? _base;
  final Map<String, int> _real = {};

  /// Run once, just before the first read by position (`_offset`).
  Future<void> Function()? beforeOffsetRead;

  /// Run once, when a read first asks for what comes after the millisecond.
  Future<void> Function()? beforeNextMillisecondRead;

  /// The [n] oldest, in the order they were written.
  Future<List<Envelope>> oldest(int n) async =>
      (await super.collectPage(count: n)).envelopes;

  static int _micros(String instant) =>
      DateTime.parse(instant).microsecondsSinceEpoch;

  @override
  Future<({List<Envelope> envelopes, bool more, DateTime? date})> collectPage({
    int count = 100,
    String? since,
    int offset = 0,
  }) async {
    if (since != null && _base != null && _micros(since) ~/ 1000 > _base!) {
      final b = beforeNextMillisecondRead;
      beforeNextMillisecondRead = null;
      await b?.call();
      return (envelopes: const <Envelope>[], more: false, date: null);
    }
    if (offset > 0 && beforeOffsetRead != null) {
      final b = beforeOffsetRead!;
      beforeOffsetRead = null;
      await b();
    }
    final all = (await super.collectPage(count: 500)).envelopes.toList()
      ..sort((a, b) => _micros(a.stored!).compareTo(_micros(b.stored!)));
    if (all.isEmpty) {
      return (envelopes: const <Envelope>[], more: false, date: null);
    }
    _base ??= _micros(all.first.stored!) ~/ 1000;
    // Each a microsecond after the one written before it, as fhir_db's
    // clock stamps while behind (review: a stamp from the real
    // millisecond could tie under load), and kept once given, as a
    // stored stamp is, whatever is deleted later.
    for (final e in all) {
      _real[e.id] = _micros(e.stored!);
    }
    final rank =
        (_real.keys.toList()..sort((a, b) => _real[a]!.compareTo(_real[b]!)))
            .asMap()
            .map((i, id) => MapEntry(id, i));
    final faked = [
      for (final e in all)
        Envelope(
          id: e.id,
          label: e.label,
          bytes: e.bytes,
          extra: e.extra,
          from: e.from,
          sent: e.sent,
          stored: DateTime.fromMicrosecondsSinceEpoch(
            _base! * 1000 + rank[e.id]!,
            isUtc: true,
          ).toIso8601String(),
        ),
    ];
    if (!listInWriteOrder) {
      faked.sort((a, b) => a.id.compareTo(b.id));
    }
    final take = count < cap ? count : cap;
    final end = offset + take < faked.length ? offset + take : faked.length;
    return (
      envelopes: offset < faked.length
          ? faked.sublist(offset, end)
          : const <Envelope>[],
      more: end < faked.length,
      date: null,
    );
  }
}
