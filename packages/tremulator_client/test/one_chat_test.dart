// One chat for two phones (F01-STEP3-PLAN.md, "One chat for two phones"):
// the conversation's id is worked out from the two Device ids, the phone
// whose first commit the server keeps has made the chat, and an id taken
// by anyone else is skipped by both phones alike.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show Device;

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('one-chat');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);
  List<Object?> events(Device d) => [for (final e in d.log) e['event']];

  /// Mallory's own group under [id] with [victim] added: the commit, its
  /// snapshot and the welcome.
  Future<Change> forgery(Client mallory, Uint8List id, String victim) async {
    final kp = await mallory.mailbox.takeKeyPackage(victim);
    final fake = await mallory.keys.start(id: id);
    final change = await fake.add([kp!]);
    await fake.confirm();
    return change;
  }

  test('the id is the same from either phone, and differs by slot and by '
      'pair', () {
    final ab = oneToOneId('a', 'b', 0);
    expect(oneToOneId('b', 'a', 0), ab);
    expect(ab, hasLength(16));
    expect(oneToOneId('a', 'b', 1), isNot(ab));
    expect(oneToOneId('a', 'c', 0), isNot(ab));
    // The lengths are in the hash: 'ab' with 'c' is not 'a' with 'bc'.
    expect(oneToOneId('ab', 'c', 0), isNot(oneToOneId('a', 'bc', 0)));
  });

  test('opening a chat that exists returns it: twice from the phone that '
      'made it, and from the other once joined', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final first = await alice.open('bob-phone');
    final again = await alice.open('bob-phone');
    await bob.collect();
    final his = await bob.open('alice-phone');
    expect(conversationKey(again.id), conversationKey(first.id));
    expect(conversationKey(his.id), conversationKey(first.id));
    expect(
      first.id,
      pairChatId(
        alice.keys.identity.publicKey,
        bob.keys.identity.publicKey,
        0,
      ),
    );
    expect(alice.keys.conversations(), hasLength(1));
    expect(bob.keys.conversations(), hasLength(1));
    final got = <String>[];
    alice.incoming.listen((m) => got.add(m.text));
    await bob.send(his, 'from bob');
    await alice.collect();
    expect(got, ['from bob']);
    await alice.close();
    await bob.close();
  });

  test('a third phone that takes the first id of two others: both skip it, '
      'have one chat under the next, and its welcome under the first is '
      'not joined', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final m = device('mallory-phone');
    final alice = await a.start();
    final bob = await b.start();
    final mallory = await m.start();
    final bobId = bob.mailbox.device;
    final taken = pairChatId(
      alice.keys.identity.publicKey,
      bob.keys.identity.publicKey,
      0,
    );
    final change = await forgery(mallory, taken, bobId);
    expect(
      await mallory.mailbox.sendCommit(
        to: [bobId],
        conversation: taken,
        epoch: BigInt.one,
        commit: change.commit,
        groupInfo: change.snapshot.groupInfo,
      ),
      isTrue,
    );
    await mallory.mailbox.send(
      to: bobId,
      label: Label.welcome,
      bytes: change.welcome!,
    );
    await bob.collect();
    expect(bob.keys.conversations(), isEmpty, reason: '${events(b)}');
    expect(events(b), contains('welcome-forged'));
    final hers = await alice.open('bob-phone');
    final his = await bob.open('alice-phone');
    expect(
      hers.id,
      pairChatId(
        alice.keys.identity.publicKey,
        bob.keys.identity.publicKey,
        1,
      ),
    );
    expect(conversationKey(his.id), conversationKey(hers.id));
    expect(events(a), contains('slot-skipped'));
    expect(events(b), contains('slot-skipped'));
    final aliceGot = <String>[];
    final bobGot = <String>[];
    alice.incoming.listen((x) => aliceGot.add(x.text));
    bob.incoming.listen((x) => bobGot.add(x.text));
    await alice.send(hers, 'a');
    await bob.collect();
    await bob.send(his, 'b');
    await alice.collect();
    expect(bobGot, ['a']);
    expect(aliceGot, ['b']);
    expect(alice.keys.conversations(), hasLength(1));
    expect(bob.keys.conversations(), hasLength(1));
    await alice.close();
    await bob.close();
    await mallory.close();
  });

  test(
    "a third phone's welcome under two others' id, nothing of it on "
    'the server, is not joined, and the real chat then opens there',
    () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final m = device('mallory-phone');
      final alice = await a.start();
      final bob = await b.start();
      final mallory = await m.start();
      final bobId = bob.mailbox.device;
      final id = pairChatId(
        alice.keys.identity.publicKey,
        bob.keys.identity.publicKey,
        0,
      );
      final change = await forgery(mallory, id, bobId);
      await mallory.mailbox.send(
        to: bobId,
        label: Label.welcome,
        bytes: change.welcome!,
      );
      await bob.collect();
      expect(bob.keys.conversations(), isEmpty, reason: '${events(b)}');
      final hers = await alice.open('bob-phone');
      expect(hers.id, id);
      final got = <String>[];
      bob.incoming.listen((x) => got.add(x.text));
      await alice.send(hers, 'hello');
      await bob.collect();
      expect(got, ['hello'], reason: '${events(b)}');
      expect(bob.keys.conversations().single.id, id);
      await alice.close();
      await bob.close();
      await mallory.close();
    },
  );

  for (final restart in [false, true]) {
    test('both open at once and the loser never hears the server refuse '
        '(its answer is lost): its own copy goes at the next collect, it '
        'joins the chat that was kept and reads what was sent meanwhile'
        '${restart ? ', after a restart' : ''}', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      var bob = await b.start();
      // Bob's offer is held on the wire while Alice's is kept.
      final release = b.wire.hangPosts();
      final opening = bob
          .open(a.name)
          .then<Object>((c) => c, onError: (Object e) => e);
      while (b.wire.held == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final hers = await alice.open(b.name);
      await alice.send(hers, 'meanwhile');
      b.wire.loseNextPostAnswer = true;
      release();
      expect(await opening, isA<MailboxError>(), reason: '${events(b)}');
      expect(events(b), contains('open-unfinished'));
      expect(bob.keys.conversations(), hasLength(1));
      if (restart) {
        await bob.close();
        bob = await b.start();
      }
      final got = <String>[];
      bob.incoming.listen((x) => got.add(x.text));
      await bob.collect();
      expect(got, ['meanwhile'], reason: '${events(b)}');
      expect(events(b), contains('open-lost'));
      expect(events(b), isNot(contains('undecryptable')));
      final his = await bob.open(a.name);
      expect(conversationKey(his.id), conversationKey(hers.id));
      expect(bob.keys.conversations(), hasLength(1));
      expect(alice.keys.conversations(), hasLength(1));
      final back = <String>[];
      alice.incoming.listen((x) => back.add(x.text));
      await bob.send(his, 'reply');
      await alice.collect();
      expect(back, ['reply']);
      await alice.close();
      await bob.close();
    });
  }

  // Changed 2026-12-30 with the fix of review 39's V2 to V4. It said: the
  // open "fails after the wait, makes no second chat, and works once the
  // invitation is sent". An invitation is sent once, to a Device; one
  // that never comes left the chat closed to this phone for good. The
  // open now joins from the server's snapshot when the wait ends.
  test('an open to a peer who made the chat and whose invitation never '
      "comes joins the peer's chat from the server's snapshot after the "
      'wait, makes no second chat, a message goes each way, and the '
      'invitation sent later changes nothing', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await Client.start(
      keys: await b.keys(),
      history: await b.history(),
      mailbox: Mailbox(base: b.base, client: b.wire, uptime: b.uptime),
      report: b.log.add,
      bootCount: () => b.boots,
      collectRetry: const Duration(milliseconds: 50),
      // Long enough for a collect to read all that waits, under load:
      // the join from the snapshot follows one that found nothing.
      inviteWait: const Duration(seconds: 2),
    );
    // Alice's commit is kept; her welcome fails on the link.
    a.wire.failOtherPosts = true;
    final hers = await alice.open('bob-phone');
    expect(events(a), contains('welcome-failed'));
    final his = await bob.open('alice-phone');
    expect(conversationKey(his.id), conversationKey(hers.id));
    expect(events(b), contains('joined-from-snapshot'));
    expect(bob.keys.conversations(), hasLength(1));
    a.wire.failOtherPosts = false;
    final toAlice = <String>[];
    final toBob = <String>[];
    alice.incoming.listen((x) => toAlice.add(x.text));
    bob.incoming.listen((x) => toBob.add(x.text));
    await alice.collect();
    await bob.send(his, 'from bob');
    await alice.collect();
    expect(toAlice, ['from bob'], reason: '${events(a)}');
    await alice.send(alice.keys.conversation(hers.id), 'from alice');
    await bob.collect();
    await bob.collect();
    expect(toBob, ['from alice'], reason: '${events(b)}');
    expect(events(b), isNot(contains('undecryptable')));
    expect(bob.keys.conversations(), hasLength(1));
    expect(alice.keys.conversations(), hasLength(1));
    await alice.close();
    await bob.close();
  });

  test('the invitation never comes and the newest snapshot the server '
      'holds for the chat was signed by neither of the two: it is not '
      'joined from, and the open fails as it did', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final m = device('mallory-phone');
    final alice = await a.start();
    final mallory = await m.start();
    final bob = await Client.start(
      keys: await b.keys(),
      history: await b.history(),
      mailbox: Mailbox(base: b.base, client: b.wire, uptime: b.uptime),
      report: b.log.add,
      bootCount: () => b.boots,
      collectRetry: const Duration(milliseconds: 50),
      // Long enough for a collect to read all that waits, under load:
      // the join from the snapshot follows one that found nothing.
      inviteWait: const Duration(seconds: 2),
    );
    a.wire.failOtherPosts = true;
    final hers = await alice.open('bob-phone');
    // A third phone's own group under the id, posted as the next commit.
    final change = await forgery(mallory, hers.id, bob.mailbox.device);
    expect(
      await mallory.mailbox.sendCommit(
        to: [bob.mailbox.device],
        conversation: hers.id,
        epoch: BigInt.two,
        commit: change.commit,
        groupInfo: change.snapshot.groupInfo,
      ),
      isTrue,
      reason: 'the harness',
    );
    await expectLater(bob.open('alice-phone'), throwsA(isA<MailboxError>()));
    expect(bob.keys.conversations(), isEmpty, reason: '${events(b)}');
    expect(events(b), contains('rejoin-refused'));
    expect(events(b), isNot(contains('joined-from-snapshot')));
    // Nothing is left half done: a second open fails the same way.
    await expectLater(bob.open('alice-phone'), throwsA(isA<MailboxError>()));
    expect(bob.keys.conversations(), isEmpty, reason: '${events(b)}');
    await alice.close();
    await bob.close();
    await mallory.close();
  });
}
