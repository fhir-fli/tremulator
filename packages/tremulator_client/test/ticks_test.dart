import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/src/content.dart';
import 'package:tremulator_client/tremulator_client.dart';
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
      expect(await bob.flushTicks(), isTrue);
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
    late _Wire wire;
    late List<Map<String, Object?>> carolLog;

    setUp(() async {
      carolLog = [];
      wire = _Wire();
      carol = await Client.start(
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
        expect(
          await carol.flushTicks(),
          isFalse,
          reason: 'the answer was lost',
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

/// Bob's or Carol's end of the wire. [failPosts]: every POST fails as a dead
/// link's would (reads and deletes still go). [loseNextPostAnswer]: the next
/// POST reaches the server, and its answer is lost on the way back.
class _Wire extends http.BaseClient {
  final http.Client _inner = http.Client();
  bool failPosts = false;
  bool loseNextPostAnswer = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.method == 'POST' && failPosts) {
      throw http.ClientException('link down', request.url);
    }
    final r = await _inner.send(request);
    if (request.method == 'POST' && loseNextPostAnswer) {
      loseNextPostAnswer = false;
      await r.stream.drain<void>();
      throw http.ClientException('answer lost', request.url);
    }
    return r;
  }
}
