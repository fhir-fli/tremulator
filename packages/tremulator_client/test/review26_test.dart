// Twenty-sixth fresh review of F01 step 3 (2026-12-28, against c31ec58b).
// Whole flows against the test server.
//
// C1 fails at c31ec58b: call setup is encrypted in whatever epoch the
// caller holds, with no catch-up (Client._sendAs), so after the peer's key
// change (D22: every 50 messages or 7 days, made by a collect) it is
// written in an epoch the peer has left and cannot be read (openmls
// max_past_epochs 0). A chat message in the same state goes through
// deliver's catch-up and is resealed (D9, "Found 2026-12-13"): C1-control
// passes.
// D1, D2, C1 and C2 failed at c31ec58b (measured by the review) and pass
// with the fixes; the chat controls passed there.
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
    tmp = Directory.systemTemp.createTempSync('review26');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  for (final call in [true, false]) {
    test(
      call
          ? 'C1 call setup sent after the peer changed its key reaches it'
          : 'C1-control a chat message in the same state reaches it',
      () async {
        final a = device('alice-phone');
        final b = device('bob-phone');
        final alice = await a.start();
        final bob = await b.start();
        final bobGot = <(Label, String)>[];
        bob.incoming.listen((m) => bobGot.add((m.label, m.text)));
        final c = await alice.open('bob-phone');
        await bob.collect();
        // Bob changes his key; Alice has not collected since.
        await bob.refreshKeys(bob.keys.conversations().single);
        final bobEpoch = await bob.keys.conversations().single.epoch();
        final aliceEpoch = await c.epoch();
        if (call) {
          await alice.sendCall(c, '{"type":"offer"}');
        } else {
          await alice.send(c, 'hello');
        }
        await bob.collect();
        expect(
          bobGot,
          [
            if (call)
              (Label.call, '{"type":"offer"}')
            else
              (Label.message, 'hello'),
          ],
          reason:
              'alice epoch $aliceEpoch, bob epoch $bobEpoch\n'
              'bob ${[for (final e in b.log) e['event']]}',
        );
        await alice.close();
        await bob.close();
      },
    );
  }

  // C2 fails at c31ec58b: an open whose welcome failed (welcome-failed),
  // then call setup with the link back. A chat message here sends the
  // welcome first and waits if it cannot (fifth fresh review); sendCall
  // sends the call first, which Bob cannot read, and the welcome only at
  // Alice's next catch-up. C2-control passes.
  for (final call in [true, false]) {
    test(
      call
          ? 'C2 call setup after a failed welcome reaches the peer'
          : 'C2-control a chat message after a failed welcome reaches it',
      () async {
        final a = device('alice-phone');
        final b = device('bob-phone');
        final alice = await a.start();
        final bob = await b.start();
        final bobGot = <(Label, String)>[];
        bob.incoming.listen((m) => bobGot.add((m.label, m.text)));
        a.wire.failOtherPosts = true;
        final c = await alice.open('bob-phone');
        a.wire.failOtherPosts = false;
        if (call) {
          await alice.sendCall(c, '{"type":"offer"}');
        } else {
          await alice.send(c, 'hello');
        }
        await bob.collect();
        expect(
          bobGot,
          [
            if (call)
              (Label.call, '{"type":"offer"}')
            else
              (Label.message, 'hello'),
          ],
          reason:
              'alice ${[for (final e in a.log) e['event']]}\n'
              'bob ${[for (final e in b.log) e['event']]}',
        );
        await alice.close();
        await bob.close();
      },
    );
  }

  // D1 fails at c31ec58b. Five more commits under an epoch the server
  // already holds, posted plainly (no If-None-Exist), beside Bob's honest
  // key change: a junk commit with Bob's own genuine epoch-2 GroupInfo.
  // commitAfter asks for one (`_count=1`, no `_sort`) and is answered a
  // duplicate; Alice, behind, cannot read it, rejoins from Bob's genuine
  // snapshot into epoch 3, and Bob's epoch-2 message is lost. With one
  // duplicate it was answered first in 3 of 5 runs.
  test(
    'D1 a duplicate commit in a taken epoch does not lose messages',
    () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final m = device('mallory-phone');
      final alice = await a.start();
      final bob = await b.start();
      final mallory = await m.start();
      final aliceGot = <String>[];
      alice.incoming.listen((x) => aliceGot.add(x.text));
      final c = await alice.open('bob-phone');
      await bob.collect();
      final bc = bob.keys.conversations().single;
      await bob.refreshKeys(bc);
      final honest = (await mallory.mailbox.commitAfter(c.id, BigInt.one))!;
      final opening = (await mallory.mailbox.commitAfter(c.id, BigInt.zero))!;
      final hex = conversationKey(c.id);
      late http.Response posted;
      for (var i = 0; i < 5; i++) {
        posted = await http.post(
          server.base.replace(path: '${server.base.path}/Communication'),
          headers: {'content-type': 'application/fhir+json'},
          body: jsonEncode({
            'resourceType': 'Communication',
            'status': 'in-progress',
            'category': [
              {
                'coding': [
                  {'system': labelSystem, 'code': Label.commit.code},
                ],
              },
            ],
            'identifier': [
              {'system': commitSystem, 'value': '$hex:2'},
            ],
            'payload': [
              {
                'contentAttachment': {
                  'contentType': mlsMediaType,
                  'data': base64.encode(opening.bytes),
                },
              },
              {
                'contentAttachment': {
                  'contentType': mlsMediaType,
                  'data': base64.encode(honest.extra[0]),
                },
              },
            ],
          }),
        );
      }
      final seen = (await mallory.mailbox.commitAfter(c.id, BigInt.one))!;
      await bob.send(bc, 'two');
      await alice.collect();
      await bob.collect();
      await alice.send(c, 'three');
      final bobGot = <String>[];
      bob.incoming.listen((x) => bobGot.add(x.text));
      await bob.collect();
      expect(
        [aliceGot, bobGot],
        [
          ['two'],
          ['three'],
        ],
        reason:
            'post ${posted.statusCode}; commitAfter answers the '
            '${seen.id == honest.id ? 'honest' : 'duplicate'} one\n'
            'alice ${[for (final e in a.log) e['event']]}\n'
            'bob ${[for (final e in b.log) e['event']]}',
      );
      await alice.close();
      await bob.close();
      await mallory.close();
    },
  );

  // D2. As D1, but five duplicates, each a junk commit with no snapshot:
  // a member behind the honest commit that is answered a duplicate cannot
  // read it, its rejoin is refused (no snapshot), and it stays in the old
  // epoch while the other member is in the new one.
  test('D2 duplicate commits with no snapshot in a taken epoch do not stop '
      'messages', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final m = device('mallory-phone');
    final alice = await a.start();
    final bob = await b.start();
    final mallory = await m.start();
    final aliceGot = <String>[];
    alice.incoming.listen((x) => aliceGot.add(x.text));
    final bobGot = <String>[];
    bob.incoming.listen((x) => bobGot.add(x.text));
    final c = await alice.open('bob-phone');
    await bob.collect();
    final bc = bob.keys.conversations().single;
    await bob.refreshKeys(bc);
    final honest = (await mallory.mailbox.commitAfter(c.id, BigInt.one))!;
    final opening = (await mallory.mailbox.commitAfter(c.id, BigInt.zero))!;
    final hex = conversationKey(c.id);
    for (var i = 0; i < 5; i++) {
      final posted = await http.post(
        server.base.replace(path: '${server.base.path}/Communication'),
        headers: {'content-type': 'application/fhir+json'},
        body: jsonEncode({
          'resourceType': 'Communication',
          'status': 'in-progress',
          'category': [
            {
              'coding': [
                {'system': labelSystem, 'code': Label.commit.code},
              ],
            },
          ],
          'identifier': [
            {'system': commitSystem, 'value': '$hex:2'},
          ],
          'payload': [
            {
              'contentAttachment': {
                'contentType': mlsMediaType,
                'data': base64.encode(opening.bytes),
              },
            },
          ],
        }),
      );
      expect(posted.statusCode, 201);
    }
    final seen = (await mallory.mailbox.commitAfter(c.id, BigInt.one))!;
    await bob.send(bc, 'two');
    await alice.collect();
    await alice.send(c, 'three');
    await bob.collect();
    await bob.send(bc, 'four');
    await alice.collect();
    expect(
      [aliceGot, bobGot],
      [
        ['two', 'four'],
        ['three'],
      ],
      reason:
          'commitAfter answers the '
          '${seen.id == honest.id ? 'honest' : 'duplicate'} one; '
          'alice epoch ${await c.epoch()}, bob ${await bc.epoch()}\n'
          'alice ${[for (final e in a.log) e['event']]}\n'
          'bob ${[for (final e in b.log) e['event']]}',
    );
    await alice.close();
    await bob.close();
    await mallory.close();
  });
}
