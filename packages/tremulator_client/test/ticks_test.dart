import 'dart:convert';
import 'dart:typed_data';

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
}
