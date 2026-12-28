// Twenty-third fresh review of F01 step 3 (2026-12-28, against 6e8c09d7).
// Whole flows against the test server. Each test states what it shows.
// W4b, W5 and O2 failed at 6e8c09d7 (measured) and pass with the fixes;
// W4 and O3 passed there.
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show Device;

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review23');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // The welcome check (_differsFromServer) passes whenever the server
  // holds no commit into the welcome's epoch. A forgery made at epoch 2
  // (one self-update, then the add) is checked against the commit into
  // epoch 2, which does not exist, and is kept.
  test('W4 a forged welcome at an epoch the server holds no commit for is '
      'not joined, and the real conversation loses nothing', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final m = device('mallory-phone');
    final alice = await a.start();
    final bob = await b.start();
    final mallory = await m.start();
    final got = <String>[];
    bob.incoming.listen((x) => got.add(x.text));
    // Alice's commit goes; her welcome is held.
    final release = a.wire.holdNextOtherPost();
    final opening = alice.open('bob-phone');
    while (a.wire.otherPostsHeld == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final id = alice.keys.conversations().single.id;
    final bobId = (await mallory.mailbox.findDevice('bob-phone'))!;
    final kp = await mallory.mailbox.takeKeyPackage(bobId);
    final fake = await mallory.keys.start(id: id);
    await fake.refreshKeys();
    await fake.confirm();
    final change = await fake.add([kp!]);
    await fake.confirm();
    expect(await fake.epoch(), BigInt.two);
    await mallory.mailbox.send(
      to: bobId,
      label: Label.welcome,
      bytes: change.welcome!,
    );
    await bob.collect();
    release();
    final c = await opening;
    await alice.send(c, 'one');
    await bob.collect();
    await alice.send(c, 'two');
    await bob.collect();
    final events = [for (final e in b.log) e['event']];
    expect(got, ['one', 'two'], reason: '$events');
    await alice.close();
    await bob.close();
    await mallory.close();
  });

  // As W4, Bob not collecting until the first message is waiting.
  test('W4b as W4, the forgery, the real welcome and the first message '
      'collected in one collect', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final m = device('mallory-phone');
    final alice = await a.start();
    final bob = await b.start();
    final mallory = await m.start();
    final got = <String>[];
    bob.incoming.listen((x) => got.add(x.text));
    // Alice's commit goes; her welcome is held.
    final release = a.wire.holdNextOtherPost();
    final opening = alice.open('bob-phone');
    while (a.wire.otherPostsHeld == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final id = alice.keys.conversations().single.id;
    final bobId = (await mallory.mailbox.findDevice('bob-phone'))!;
    final kp = await mallory.mailbox.takeKeyPackage(bobId);
    final fake = await mallory.keys.start(id: id);
    await fake.refreshKeys();
    await fake.confirm();
    final change = await fake.add([kp!]);
    await fake.confirm();
    expect(await fake.epoch(), BigInt.two);
    await mallory.mailbox.send(
      to: bobId,
      label: Label.welcome,
      bytes: change.welcome!,
    );
    release();
    final c = await opening;
    await alice.send(c, 'one');
    await bob.collect();
    await alice.send(c, 'two');
    await bob.collect();
    final events = [for (final e in b.log) e['event']];
    expect(got, ['one', 'two'], reason: '$events');
    await alice.close();
    await bob.close();
    await mallory.close();
  });

  // A forger who also posts the commit into her welcome's epoch, under
  // the conversation's id, passes the welcome check outright. And the
  // posted commit alone moves Alice: her next send catches up, cannot read
  // it, and rejoins from the GroupInfo beside it, into Mallory's group.
  test('W5 a commit posted by a non-member under a conversation id does '
      "not move the members into the poster's group", () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final m = device('mallory-phone');
    final alice = await a.start();
    final bob = await b.start();
    final mallory = await m.start();
    final bobGot = <String>[];
    bob.incoming.listen((x) => bobGot.add(x.text));
    final malloryGot = <String>[];
    mallory.incoming.listen((x) => malloryGot.add(x.text));
    final c = await alice.open('bob-phone');
    await bob.collect();
    // Mallory finds the id the way any device can: a search of the
    // commits on the server (test server, authentication as it starts).
    final r = await http.get(
      server.base.replace(
        path: '${server.base.path}/Communication',
        queryParameters: {'category': '$labelSystem|${Label.commit.code}'},
      ),
    );
    final found = <String>[];
    final bundle = jsonDecode(r.body) as Map<String, Object?>;
    for (final e in (bundle['entry'] as List<Object?>?) ?? const []) {
      final res = (e! as Map<String, Object?>)['resource']! as Map;
      for (final i in (res['identifier'] as List<Object?>?) ?? const []) {
        final v = (i! as Map)['value'] as String?;
        if (v != null) {
          found.add(v);
        }
      }
    }
    final hex = conversationKey(c.id);
    expect(found, contains('$hex:1'), reason: 'search ${r.statusCode}');
    final fake = await mallory.keys.start(id: c.id);
    await fake.refreshKeys();
    await fake.confirm();
    final change = await fake.refreshKeys();
    await fake.confirm();
    expect(await fake.epoch(), BigInt.two);
    final took = await mallory.mailbox.sendCommit(
      to: const [],
      conversation: c.id,
      epoch: BigInt.two,
      commit: change.commit,
      groupInfo: change.snapshot.groupInfo,
    );
    expect(took, isTrue);
    await alice.send(c, 'secret');
    await bob.collect();
    await mallory.collect();
    final aEvents = [for (final e in a.log) e['event']];
    final held = alice.keys.conversation(c.id);
    final members = await held.members();
    expect(
      malloryGot,
      isEmpty,
      reason:
          'alice events $aEvents; members $members; bob got $bobGot; '
          'mallory events ${[for (final e in m.log) e['event']]}',
    );
    expect(bobGot, ['secret'], reason: 'alice events $aEvents');
    await alice.close();
    await bob.close();
    await mallory.close();
  });

  // open() kept after its offer failed past posting, and the app retries.
  test('O2 open retried after a lost answer leaves one conversation per '
      'peer', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    a.wire.loseNextPostAnswer = true;
    await expectLater(alice.open('bob-phone'), throwsA(anything));
    final c2 = await alice.open('bob-phone');
    await alice.collect();
    await bob.collect();
    await alice.send(c2, 'hi');
    await bob.collect();
    expect(
      alice.keys.conversations(),
      hasLength(1),
      reason: '${[for (final e in a.log) e['event']]}',
    );
    expect(bob.keys.conversations(), hasLength(1));
    await alice.close();
    await bob.close();
  });

  // A kept, unfinished conversation used by send before any catch-up.
  test('O3 send into the conversation an open left unfinished reaches the '
      'peer', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final got = <String>[];
    bob.incoming.listen((x) => got.add(x.text));
    a.wire.loseNextPostAnswer = true;
    await expectLater(alice.open('bob-phone'), throwsA(anything));
    final c = alice.keys.conversations().single;
    expect(await c.epoch(), BigInt.zero);
    await alice.send(c, 'early');
    await bob.collect();
    expect(got, ['early'], reason: '${[for (final e in a.log) e['event']]}');
    await alice.close();
    await bob.close();
  });
}
