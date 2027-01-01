import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_client/src/content.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/memory_history.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';

/// D9: the sender sees that a message was delivered and seen. Ticks are
/// MIMI message status reports (draft-mahy-mimi-message-status-02) inside
/// the encryption; message ids are MIMI content's (draft-ietf-mimi-content-10
/// section 3.3).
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

  test('messages sent while Bob is away are ticked delivered, then seen, '
      'by the ids Alice sent them under', () async {
    final c = await alice.open('bob-phone');
    // Bob is not collecting: Alice sends three into the void.
    final sent = [
      for (var i = 0; i < 3; i++) await alice.send(c, 'hb $i'),
    ];
    final ticks = <Tick>[];
    alice.ticks.listen(ticks.add);

    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    await bob.collect();
    expect(await bob.flushTicks(), isTrue);
    expect([for (final m in got) m.text], ['hb 0', 'hb 1', 'hb 2']);
    expect([for (final m in got) m.messageId], sent);
    expect({for (final m in got) m.senderName}, {'alice-phone'});

    await alice.collect();
    expect([for (final t in ticks) t.status], [1, 1, 1]);
    expect([for (final t in ticks) t.messageId], sent);
    expect({for (final t in ticks) t.senderName}, {'bob-phone'});

    // Bob reads the first two.
    final bobsView = bob.keys.conversation(c.id);
    await bob.markSeen(bobsView, [got[0].messageId!, got[1].messageId!]);
    ticks.clear();
    await alice.collect();
    expect([for (final t in ticks) t.status], [2, 2]);
    expect([for (final t in ticks) t.messageId], sent.sublist(0, 2));
  });

  test('a tick is never ticked back, and nothing is left waiting', () async {
    final c = await alice.open('bob-phone');
    await alice.send(c, 'one');
    await bob.collect();
    await bob.flushTicks();
    await alice.collect();
    await bob.collect();
    expect(await bob.mailbox.pending(), 0);
    expect(await alice.mailbox.pending(), 0);
    expect(
      aliceLog.where((e) => e['event'] == 'ticks-sent'),
      isEmpty,
      reason: 'Alice received only a report, which gets no tick',
    );
    expect(bobLog.where((e) => e['event'] == 'ticks-sent').length, 1);
  });

  test('delivering the same message again leaves one copy on the server '
      'and one message at Bob', () async {
    final c = await alice.open('bob-phone');
    final o = await alice.prepare(c, 'resent');
    await alice.deliver(o);
    await alice.deliver(o);
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    expect(await bob.collect(), 2, reason: 'the welcome and one message');
    expect([for (final m in got) m.text], ['resent']);
  });

  test('the same message encrypted twice is handed on once', () async {
    final c = await alice.open('bob-phone');
    final plain = Content.create(
      contentType: textType,
      content: Uint8List.fromList(utf8.encode('twice')),
      senderUri: senderUri('alice-phone'),
      roomUri: roomUri(c.id),
    ).encode();
    for (var i = 0; i < 2; i++) {
      await alice.mailbox.send(
        to: bob.device,
        label: Label.message,
        bytes: await c.encrypt(plain),
      );
    }
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    await bob.collect();
    expect([for (final m in got) m.text], ['twice']);
    expect(bobLog.where((e) => e['event'] == 'duplicate').length, 1);
  });

  test(
    'a message naming another sender in its extensions is refused',
    () async {
      final c = await alice.open('bob-phone');
      final forged = Content.create(
        contentType: textType,
        content: Uint8List.fromList(utf8.encode('from carol, honest')),
        senderUri: senderUri('carol-phone'),
        roomUri: roomUri(c.id),
      ).encode();
      await alice.mailbox.send(
        to: bob.device,
        label: Label.message,
        bytes: await c.encrypt(forged),
      );
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect(got, isEmpty);
      expect(
        bobLog.where((e) => e['event'] == 'bad-content').single['error'],
        'uri mismatch',
      );
    },
  );

  test('a chat blob that is not MIMI content is refused', () async {
    final c = await alice.open('bob-phone');
    await alice.mailbox.send(
      to: bob.device,
      label: Label.message,
      bytes: await c.encrypt(Uint8List.fromList(utf8.encode('plain old'))),
    );
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    await bob.collect();
    expect(got, isEmpty);
    expect(bobLog.where((e) => e['event'] == 'bad-content').length, 1);
  });

  test(
    'ticks queued as each message is shown, during the collect, all go',
    () async {
      // The lab client marks each message seen as it arrives, while the
      // collect is still acknowledging: ticks queued behind a running flush
      // must not wait for some later collect.
      final c = await alice.open('bob-phone');
      final sent = [
        for (var i = 0; i < 4; i++) await alice.send(c, 'm $i'),
      ];
      final seen = <Future<bool>>[];
      bob.incoming.listen(
        (m) => seen.add(
          bob.markSeen(bob.keys.conversation(m.conversation), [m.messageId!]),
        ),
      );
      await bob.collect();
      await Future.wait(seen);
      // Not flushTicks(): a new flush here would send whatever the earlier
      // ones left behind and hide the defect. Wait for the running one.
      while (bob.flushInFlight != null) {
        await bob.flushInFlight;
      }
      expect(bob.ticksWaiting, 0, reason: 'nothing left stranded');
      final ticks = <Tick>[];
      alice.ticks.listen(ticks.add);
      await alice.collect();
      expect(
        {for (final t in ticks.where((t) => t.status == 1)) hexOf(t.messageId)},
        {for (final id in sent) hexOf(id)},
      );
      expect(
        {for (final t in ticks.where((t) => t.status == 2)) hexOf(t.messageId)},
        {for (final id in sent) hexOf(id)},
      );
    },
  );

  group('a tick caught by an outage', () {
    late Client carol;
    late Wire wire;
    late List<Map<String, Object?>> carolLog;

    setUp(() async {
      carolLog = [];
      wire = Wire();
      carol = await Client.start(
        history: memoryHistory(),
        keys: await keyStore('carol-phone'),
        mailbox: Mailbox(base: server.base, client: wire),
        report: carolLog.add,
        collectRetry: const Duration(milliseconds: 200),
      );
    });

    tearDown(() async => carol.close());

    test(
      'waits, goes when the link is back, and the collect never fails',
      () async {
        final c = await alice.open('carol-phone');
        final id = await alice.send(c, 'during the cut');
        wire.failPosts = true;
        final got = <Incoming>[];
        carol.incoming.listen(got.add);
        await carol.collect();
        expect([for (final m in got) m.text], ['during the cut']);
        expect(await carol.flushTicks(), isFalse);
        expect(
          carolLog.where((e) => e['event'] == 'ticks-send-failed'),
          isNotEmpty,
        );
        wire.failPosts = false;
        // The retry timer sends it on its own.
        await Future<void>.delayed(const Duration(milliseconds: 600));
        expect(
          carolLog.where((e) => e['event'] == 'ticks-sent'),
          hasLength(1),
          reason: 'the retry timer sent it, before anyone asked',
        );
        expect(await carol.flushTicks(), isTrue);
        final ticks = <Tick>[];
        alice.ticks.listen(ticks.add);
        await alice.collect();
        expect(
          [for (final t in ticks) (hexOf(t.messageId), t.status)],
          [(hexOf(id), 1)],
        );
      },
    );

    test(
      'whose answer was lost is sent again as the same report: one copy',
      () async {
        final c = await alice.open('carol-phone');
        final id = await alice.send(c, 'answer lost');
        wire.loseNextPostAnswer = true;
        await carol.collect();
        await settle(carol);
        expect(
          carolLog
              .where((e) => e['event'] == 'ticks-send-failed')
              .single['error'],
          contains('answer lost'),
        );
        expect(await carol.flushTicks(), isTrue);
        final ticks = <Tick>[];
        alice.ticks.listen(ticks.add);
        await alice.collect();
        expect(
          [for (final t in ticks) (hexOf(t.messageId), t.status)],
          [(hexOf(id), 1)],
          reason: 'one report on the server, not two',
        );
      },
    );
  });

  group('a report held after a failure (no retry timer)', () {
    late Client carol;
    late Wire wire;
    late List<Map<String, Object?>> carolLog;

    setUp(() async {
      carolLog = [];
      wire = Wire();
      carol = await Client.start(
        history: memoryHistory(),
        keys: await keyStore('carol-phone'),
        mailbox: Mailbox(base: server.base, client: wire),
        report: carolLog.add,
        collectRetry: const Duration(hours: 1),
      );
    });

    tearDown(() async => carol.close());

    test('the collect is not held by a tick whose send hangs', () async {
      final c = await alice.open('carol-phone');
      await alice.send(c, 'one');
      final release = wire.hangPosts();
      final got = <Incoming>[];
      carol.incoming.listen(got.add);
      await carol.collect().timeout(const Duration(seconds: 10));
      expect([for (final m in got) m.text], ['one']);
      expect(carol.flushInFlight, isNotNull, reason: 'the tick still hangs');
      release();
      expect(await carol.flushTicks(), isTrue);
    });

    test("an answer that is not the server's (a captive portal page) is "
        'kept and tried again, and nothing escapes', () async {
      final c = await alice.open('carol-phone');
      final id = await alice.send(c, 'behind a portal');
      wire.portalNextPost = true;
      await carol.collect();
      await settle(carol);
      expect(
        carolLog
            .where((e) => e['event'] == 'ticks-send-failed')
            .single['error'],
        // The mailbox refuses an answer that is not a FHIR server's before
        // parsing it (eighteenth fresh review 2026-12-28); it was a
        // FormatException from the parse before.
        contains('is not a FHIR server answer'),
      );
      expect(carol.ticksWaiting, 1, reason: 'kept for the next try');
      expect(await carol.flushTicks(), isTrue);
      final ticks = <Tick>[];
      alice.ticks.listen(ticks.add);
      await alice.collect();
      expect(
        [for (final t in ticks) (hexOf(t.messageId), t.status)],
        [
          (hexOf(id), 1),
        ],
      );
    });

    test('a conversation this phone can no longer write to: ticks dropped '
        'after five tries, and the flush says so', () async {
      final c = await alice.open('carol-phone');
      await alice.send(c, 'then gone');
      wire.failPosts = true;
      final got = <Incoming>[];
      carol.incoming.listen(got.add);
      await carol.collect();
      expect(await carol.flushTicks(), isFalse);
      wire.failPosts = false;
      await carol.keys.conversation(got.single.conversation).destroy();
      final results = [for (var i = 0; i < 5; i++) await carol.flushTicks()];
      expect(results, everyElement(isFalse));
      expect(
        carolLog.where((e) => e['event'] == 'ticks-dropped').single['count'],
        1,
      );
      expect(carol.ticksWaiting, 0);
      expect(await carol.flushTicks(), isTrue, reason: 'nothing left');
    });

    test('a collect interrupted mid-way keeps the ticks for what it handed '
        'on until it can write in the epoch the sender is in', () async {
      final c = await alice.open('carol-phone');
      await carol.collect();
      await settle(carol);
      final first = await alice.send(c, 'before the refresh');
      await alice.refreshKeys(c);
      await alice.send(c, 'after the refresh');
      // The first message is handed on; the second needs Carol to fetch
      // Alice's commit, and that read fails.
      wire.failCommitReads = true;
      final got = <Incoming>[];
      carol.incoming.listen(got.add);
      await carol.collect();
      expect([for (final m in got) m.text], ['before the refresh']);
      expect(
        carolLog.where((e) => e['event'] == 'collect-interrupted'),
        hasLength(1),
      );
      // The tick waits: Carol cannot read the commit, so she cannot write
      // in the epoch Alice is in, and a tick written in the one Alice left
      // would be unreadable to her (D9).
      await settle(carol);
      expect(carol.ticksWaiting, 1);
      expect(carolLog.where((e) => e['event'] == 'ticks-sent'), isEmpty);
      // The reads come back: the tick goes, in Alice's epoch, and she reads
      // it.
      wire.failCommitReads = false;
      expect(await carol.flushTicks(), isTrue);
      final ticks = <Tick>[];
      alice.ticks.listen(ticks.add);
      await alice.collect();
      expect([for (final t in ticks) t.messageId], [first]);
      expect([for (final t in ticks) t.status], [1]);
    });

    test('a key failure that passes (a rejoin) is retried, and the count '
        'starts again after it', () async {
      final c = await alice.open('carol-phone');
      final id = await alice.send(c, 'across a rejoin');
      wire.failPosts = true;
      await carol.collect();
      await settle(carol);
      wire.failPosts = false;
      final cc = carol.keys.conversation(c.id);
      final trusted = [for (final m in await cc.members()) m.publicKey];
      await cc.destroy();
      for (var i = 0; i < 4; i++) {
        expect(await carol.flushTicks(), isFalse);
      }
      // Carol rejoins from Alice's snapshot and offers her commit, as the
      // client's own rejoin does.
      final rejoined = await carol.keys.rejoin(
        await c.snapshot(),
        id: c.id,
        trusted: trusted,
      );
      final rc = rejoined.conversation;
      expect(
        await carol.mailbox.sendCommit(
          to: [alice.device],
          conversation: rc.id,
          epoch: await rc.epoch(),
          commit: rejoined.commit,
          groupInfo: (await rc.snapshot()).groupInfo,
        ),
        isTrue,
      );
      await alice.collect();
      expect(await carol.flushTicks(), isTrue);
      expect(carolLog.where((e) => e['event'] == 'ticks-dropped'), isEmpty);
      final ticks = <Tick>[];
      alice.ticks.listen(ticks.add);
      await alice.collect();
      expect(
        [for (final t in ticks) (hexOf(t.messageId), t.status)],
        [
          (hexOf(id), 1),
        ],
      );
      // Four failures after a success do not drop: the count restarted
      // (without the restart these would make eight, past the five).
      await rc.destroy();
      expect(await carol.markSeen(rc, [id]), isFalse);
      for (var i = 0; i < 3; i++) {
        expect(await carol.flushTicks(), isFalse);
      }
      expect(carolLog.where((e) => e['event'] == 'ticks-dropped'), isEmpty);
    });

    test('a link failure between key failures restarts the count', () async {
      final c = await alice.open('carol-phone');
      await alice.send(c, 'keys, link, keys');
      wire.failPosts = true;
      await carol.collect();
      await settle(carol);
      final cc = carol.keys.conversation(c.id);
      final trusted = [for (final m in await cc.members()) m.publicKey];
      await cc.destroy();
      for (var i = 0; i < 4; i++) {
        expect(await carol.flushTicks(), isFalse);
      }
      // Back in the conversation, the server holding the commit she came by:
      // now the link is what fails.
      final back = await carol.keys.rejoin(
        await c.snapshot(),
        id: c.id,
        trusted: trusted,
      );
      expect(
        await alice.mailbox.sendCommit(
          to: [alice.device],
          conversation: c.id,
          epoch: await back.conversation.epoch(),
          commit: back.commit,
          groupInfo: (await back.conversation.snapshot()).groupInfo,
        ),
        isTrue,
      );
      expect(await carol.flushTicks(), isFalse);
      expect(
        carolLog.last,
        containsPair('error', contains('link down')),
      );
      await cc.destroy();
      // Four more key failures: four in a row, not eight.
      for (var i = 0; i < 4; i++) {
        expect(await carol.flushTicks(), isFalse);
      }
      expect(carolLog.where((e) => e['event'] == 'ticks-dropped'), isEmpty);
    });

    test("a report rewritten after the writer's epoch moved, read twice "
        'by a member still in the old one, is handed on once', () async {
      // The lab client's pattern: seen straight after it is received, so
      // delivered and read go out in one report.
      final c = await alice.open('carol-phone');
      await alice.send(c, 'one');
      carol.incoming.listen((m) {
        unawaited(
          carol.markSeen(carol.keys.conversation(m.conversation), [
            m.messageId!,
          ]),
        );
      });
      wire
        ..loseNextPostAnswer = true
        ..failPostsAfterLoss = true;
      await carol.collect();
      await settle(carol);
      expect(carol.ticksWaiting, greaterThan(0));
      wire.failPosts = false;
      // Carol's epoch moves; Alice, not yet collecting, stays in the old one
      // and so can read the copy the server kept from the lost answer.
      await carol.refreshKeys(carol.keys.conversation(c.id));
      expect(await carol.flushTicks(), isTrue);
      final ticks = <Tick>[];
      alice.ticks.listen(ticks.add);
      await alice.collect();
      expect([for (final t in ticks) t.status], [1, 2]);
      expect(aliceLog.where((e) => e['event'] == 'duplicate'), hasLength(1));
    });

    test('a held report is written again when the epoch moved', () async {
      final c = await alice.open('carol-phone');
      final id = await alice.send(c, 'before the refresh');
      wire.loseNextPostAnswer = true;
      await carol.collect();
      await settle(carol);
      expect(carol.ticksWaiting, 1, reason: 'the answer was lost');
      // Alice rotates her keys. Before she moves on she reads what waits
      // for her in the old epoch: the copy the server kept from the lost
      // answer. Carol follows into the new epoch, and that collect's flush
      // writes the held report again in it; Alice drops that copy by its id.
      final ticks = <Tick>[];
      alice.ticks.listen(ticks.add);
      await alice.refreshKeys(c);
      await carol.collect();
      await settle(carol);
      expect(carol.ticksWaiting, 0);
      expect(carolLog.where((e) => e['event'] == 'resealed'), hasLength(1));
      await alice.collect();
      expect(
        [for (final t in ticks) (hexOf(t.messageId), t.status)],
        [
          (hexOf(id), 1),
        ],
      );
      expect(aliceLog.where((e) => e['event'] == 'undecryptable'), isEmpty);
      expect(aliceLog.where((e) => e['event'] == 'duplicate'), hasLength(1));
    });
  });

  test('ticks still waiting at close are counted', () async {
    final log = <Map<String, Object?>>[];
    final wire = Wire();
    final dave = await Client.start(
      history: memoryHistory(),
      keys: await keyStore('dave-phone'),
      mailbox: Mailbox(base: server.base, client: wire),
      report: log.add,
      collectRetry: const Duration(hours: 1),
    );
    final c = await alice.open('dave-phone');
    await alice.send(c, 'never ticked');
    wire.failPosts = true;
    await dave.collect();
    await settle(dave);
    expect(dave.ticksWaiting, 1);
    await dave.close();
    expect(
      log.where((e) => e['event'] == 'ticks-waiting-at-close').single['count'],
      1,
    );
  });

  test('a resend after Bob already collected reaches him as a replay, '
      'refused, and he still has the message once', () async {
    final c = await alice.open('bob-phone');
    final o = await alice.prepare(c, 'late resend');
    await alice.deliver(o);
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    await bob.collect();
    // Bob's collect deleted the first copy, so the server finds no match
    // for the upload key and stores the resend.
    await alice.deliver(o);
    expect(await bob.mailbox.pending(), 1);
    await bob.collect();
    expect([for (final m in got) m.text], ['late resend']);
    expect(bobLog.where((e) => e['event'] == 'undecryptable').length, 1);
  });

  test('the same tick in two reports is handed on once', () async {
    // Two different reports naming the same tick, as when markSeen is
    // called twice for one message. (A rewritten report keeps its id and is
    // dropped as a duplicate before this check.) Built by hand.
    final c = await alice.open('bob-phone');
    final id = await alice.send(c, 'one');
    await bob.collect();
    await settle(bob);
    final bc = bob.keys.conversation(c.id);
    for (var i = 0; i < 2; i++) {
      final report = Content.create(
        contentType: statusType,
        content: encodeStatus([(messageId: id, status: Status.read.code)]),
        senderUri: senderUri('bob-phone'),
        roomUri: roomUri(c.id),
      ).encode();
      await bob.mailbox.send(
        to: alice.device,
        label: Label.message,
        bytes: await bc.encrypt(report),
      );
    }
    final ticks = <Tick>[];
    alice.ticks.listen(ticks.add);
    await alice.collect();
    expect(
      [for (final t in ticks) (hexOf(t.messageId), t.status)],
      [
        (hexOf(id), 1),
        (hexOf(id), 2),
      ],
    );
  });

  test('a status that changes back is handed on each time (status-02 '
      'section 3: read, then unread, then read)', () async {
    final c = await alice.open('bob-phone');
    final id = await alice.send(c, 'one');
    await bob.collect();
    await settle(bob);
    final bc = bob.keys.conversation(c.id);
    for (final status in [2, 0, 2]) {
      final report = Content.create(
        contentType: statusType,
        content: encodeStatus([(messageId: id, status: status)]),
        senderUri: senderUri('bob-phone'),
        roomUri: roomUri(c.id),
      ).encode();
      await bob.mailbox.send(
        to: alice.device,
        label: Label.message,
        bytes: await bc.encrypt(report),
      );
    }
    final ticks = <Tick>[];
    alice.ticks.listen(ticks.add);
    await alice.collect();
    expect([for (final t in ticks) t.status], [1, 2, 0, 2]);
  });

  test('GFM-MIMI markdown is received, with its type (section 7.1)', () async {
    final c = await alice.open('bob-phone');
    final md = Content.create(
      contentType: markdownType,
      content: Uint8List.fromList(utf8.encode('**K 6.8**, repeat now')),
      senderUri: senderUri('alice-phone'),
      roomUri: roomUri(c.id),
    ).encode();
    await alice.mailbox.send(
      to: bob.device,
      label: Label.message,
      bytes: await c.encrypt(md),
    );
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    await bob.collect();
    expect(got.single.text, '**K 6.8**, repeat now');
    expect(got.single.contentType, markdownType);
  });
}
