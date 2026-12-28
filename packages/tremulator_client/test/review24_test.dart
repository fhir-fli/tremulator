// Twenty-fourth fresh review of F01 step 3 (2026-12-28, against eb88c563).
// Whole flows against the test server, a forger acting as a third device.
// R1, R2 and O4 failed at eb88c563 (measured) and pass with the fixes;
// R3 and R3b passed there.
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show Device;

/// Answers a search by commit identifier with its entries in reverse
/// order, standing in for a server that lists matches by random id
/// (fhir_db searches without _sort order by id).
class NewestCommitFirst extends http.BaseClient {
  NewestCommitFirst(this.inner);
  final http.Client inner;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final r = await inner.send(request);
    final q = request.url.queryParameters['identifier'] ?? '';
    if (request.method != 'GET' || !q.startsWith(commitSystem)) {
      return r;
    }
    final body = await r.stream.bytesToString();
    final b = jsonDecode(body) as Map<String, Object?>;
    final entries = (b['entry'] as List<Object?>?)?.reversed.toList();
    if (entries != null) {
      b['entry'] = entries;
    }
    final out = utf8.encode(jsonEncode(b));
    return http.StreamedResponse(
      Stream.value(out),
      r.statusCode,
      headers: {...r.headers, 'content-length': '${out.length}'},
      request: request,
    );
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review24');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // The signer check accepts any GroupInfo a member ever signed. Alice's
  // own epoch-1 snapshot sits on the server beside her opening commit,
  // readable by any device. Mallory posts junk as the commit into epoch 2
  // with that genuine snapshot beside it. Alice and Bob each find the
  // commit unreadable, pass the signer check (Alice signed it), destroy
  // their state and rejoin epoch 1 by external commit, each landing in an
  // epoch 2 of their own: the server's epoch 2 is Mallory's, so neither
  // rejoin commit is taken.
  test('R1 a member-signed snapshot replayed beside a junk commit does not '
      'stop messages', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final m = device('mallory-phone');
    final alice = await a.start();
    final bob = await b.start();
    final mallory = await m.start();
    final bobGot = <String>[];
    bob.incoming.listen((x) => bobGot.add(x.text));
    final aliceGot = <String>[];
    alice.incoming.listen((x) => aliceGot.add(x.text));
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.send(c, 'one');
    await bob.collect();
    expect(bobGot, ['one']);
    // Mallory reads the opening commit's snapshot (signed by Alice).
    final first = (await mallory.mailbox.commitAfter(c.id, BigInt.zero))!;
    final genuine = first.extra[0];
    final took = await mallory.mailbox.sendCommit(
      to: const [],
      conversation: c.id,
      epoch: BigInt.two,
      commit: first.bytes, // any bytes the members cannot apply at epoch 1
      groupInfo: genuine,
    );
    expect(took, isTrue);
    await alice.send(c, 'two');
    await bob.collect();
    final bc = bob.keys.conversations().single;
    await bob.send(bc, 'three');
    await alice.collect();
    final aEvents = [for (final e in a.log) e['event']];
    final bEvents = [for (final e in b.log) e['event']];
    expect(bobGot, ['one', 'two'], reason: 'alice $aEvents\nbob $bEvents');
    expect(aliceGot, ['three'], reason: 'alice $aEvents\nbob $bEvents');
    await alice.close();
    await bob.close();
    await mallory.close();
  });

  // A commit posted with no snapshot beside it (one payload). The walk's
  // out-of-step branch calls _rejoin, which reads newest.extra[0]
  // unguarded.
  test('R2 a commit posted with no snapshot does not stop messages', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final m = device('mallory-phone');
    final alice = await a.start();
    final bob = await b.start();
    final mallory = await m.start();
    final bobGot = <String>[];
    bob.incoming.listen((x) => bobGot.add(x.text));
    final c = await alice.open('bob-phone');
    await bob.collect();
    // Mallory copies the opening commit's resource, renames it into
    // epoch 2 and drops the snapshot.
    final hex = conversationKey(c.id);
    final r = await http.get(
      server.base.replace(
        path: '${server.base.path}/Communication',
        queryParameters: {'identifier': '$commitSystem|$hex:1'},
      ),
    );
    final bundle = jsonDecode(r.body) as Map<String, Object?>;
    final res =
        Map<String, Object?>.from(
            ((bundle['entry']! as List).single as Map)['resource']! as Map,
          )
          ..remove('id')
          ..remove('meta');
    res['identifier'] = [
      {'system': commitSystem, 'value': '$hex:2'},
    ];
    res['payload'] = [(res['payload']! as List).first];
    final posted = await http.post(
      server.base.replace(path: '${server.base.path}/Communication'),
      headers: {'content-type': 'application/fhir+json'},
      body: jsonEncode(res),
    );
    expect(posted.statusCode, anyOf(200, 201), reason: posted.body);
    Object? thrown;
    try {
      await alice.send(c, 'two');
    } on Object catch (e) {
      thrown = e;
    }
    Object? bobThrown;
    for (var i = 0; i < 2; i++) {
      try {
        await bob.collect();
      } on Object catch (e) {
        bobThrown = e;
      }
    }
    final aEvents = [for (final e in a.log) e['event']];
    final bEvents = [for (final e in b.log) e['event']];
    expect(
      [thrown, bobThrown, bobGot],
      [
        null,
        null,
        ['two'],
      ],
      reason: 'alice $aEvents\nbob $bEvents',
    );
    await alice.close();
    await bob.close();
    await mallory.close();
  });

  // O2 retries open at once. Here a collect (a wake-up, the retry timer,
  // the app's own) runs first and finishes the unfinished open: its
  // catch-up offers the add again, applies it and sends the welcome,
  // clearing _unoffered and _unwelcomed. The open the app then retries
  // (the first one threw) finds nothing unfinished and makes a second
  // conversation with the same peer.
  test('O4 open retried after a collect finished the first leaves one '
      'conversation per peer', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    a.wire.loseNextPostAnswer = true;
    await expectLater(alice.open('bob-phone'), throwsA(anything));
    await alice.collect();
    await alice.open('bob-phone');
    await alice.collect();
    await bob.collect();
    final events = [for (final e in a.log) e['event']];
    expect(alice.keys.conversations(), hasLength(1), reason: '$events');
    expect(bob.keys.conversations(), hasLength(1), reason: '$events');
    await alice.close();
    await bob.close();
  });

  // Conditional create is the poster's choice: the If-None-Exist header
  // is sent by Mailbox.sendCommit, not required by the server. Mallory
  // posts, without it, a second commit under the identifier of the epoch
  // the members are in, with a snapshot of her own beside it. The
  // self-check reads commitAfter(current - 1), finds hers, takes the
  // members for out of step, the signer check refuses the rejoin, and
  // _catchUpWalk returns without walking on: Bob's key change into the
  // next epoch is never applied by Alice.
  test('R3 a second commit posted under a taken epoch does not stop the '
      'walk', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final m = device('mallory-phone');
    final alice = await a.start();
    final bob = await b.start();
    final mallory = await m.start();
    final bobGot = <String>[];
    bob.incoming.listen((x) => bobGot.add(x.text));
    final aliceGot = <String>[];
    alice.incoming.listen((x) => aliceGot.add(x.text));
    final c = await alice.open('bob-phone');
    await bob.collect();
    final hex = conversationKey(c.id);
    final fake = await mallory.keys.start(id: c.id);
    await fake.refreshKeys();
    await fake.confirm();
    final fakeInfo = (await fake.snapshot()).groupInfo;
    final r = await http.get(
      server.base.replace(
        path: '${server.base.path}/Communication',
        queryParameters: {'identifier': '$commitSystem|$hex:1'},
      ),
    );
    final bundle = jsonDecode(r.body) as Map<String, Object?>;
    final res =
        Map<String, Object?>.from(
            ((bundle['entry']! as List).single as Map)['resource']! as Map,
          )
          ..remove('id')
          ..remove('meta');
    final payload = (res['payload']! as List).toList();
    payload[1] = {
      'contentAttachment': {
        'contentType':
            ((payload[1] as Map)['contentAttachment'] as Map)['contentType'],
        'data': base64.encode(fakeInfo),
      },
    };
    res['payload'] = payload;
    final posted = await http.post(
      server.base.replace(path: '${server.base.path}/Communication'),
      headers: {'content-type': 'application/fhir+json'},
      body: jsonEncode(res),
    );
    expect(posted.statusCode, anyOf(200, 201), reason: posted.body);
    final again = await http.get(
      server.base.replace(
        path: '${server.base.path}/Communication',
        queryParameters: {'identifier': '$commitSystem|$hex:1'},
      ),
    );
    final n = ((jsonDecode(again.body) as Map)['entry'] as List).length;
    final firstIsForged =
        (await mallory.mailbox.commitAfter(
          c.id,
          BigInt.zero,
        ))!.extra[0].length ==
        fakeInfo.length;
    // ignore: avoid_print
    print('R3 entries under hex:1: $n; forged first: $firstIsForged');
    final bc = bob.keys.conversations().single;
    await bob.refreshKeys(bc);
    await alice.send(c, 'x');
    await bob.collect();
    await bob.send(bc, 'y');
    await alice.collect();
    final aEvents = [for (final e in a.log) e['event']];
    final bEvents = [for (final e in b.log) e['event']];
    expect(
      [bobGot, aliceGot],
      [
        ['x'],
        ['y'],
      ],
      reason:
          'entries under hex:1: $n; forged first: $firstIsForged\n'
          'alice $aEvents\nbob $bEvents',
    );
    await alice.close();
    await bob.close();
    await mallory.close();
  });

  test('R3b as R3, the server listing the forged duplicate first', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final m = device('mallory-phone');
    final alice = await Client.start(
      keys: await a.keys(),
      history: await a.history(),
      mailbox: Mailbox(
        base: server.base,
        client: NewestCommitFirst(a.wire),
        uptime: a.uptime,
        phoneClock: () => DateTime.now().toUtc(),
      ),
      report: a.log.add,
      bootCount: () => a.boots,
    );
    final bob = await b.start();
    final mallory = await m.start();
    final bobGot = <String>[];
    bob.incoming.listen((x) => bobGot.add(x.text));
    final aliceGot = <String>[];
    alice.incoming.listen((x) => aliceGot.add(x.text));
    final c = await alice.open('bob-phone');
    await bob.collect();
    final hex = conversationKey(c.id);
    final fake = await mallory.keys.start(id: c.id);
    await fake.refreshKeys();
    await fake.confirm();
    final fakeInfo = (await fake.snapshot()).groupInfo;
    final r = await http.get(
      server.base.replace(
        path: '${server.base.path}/Communication',
        queryParameters: {'identifier': '$commitSystem|$hex:1'},
      ),
    );
    final bundle = jsonDecode(r.body) as Map<String, Object?>;
    final res =
        Map<String, Object?>.from(
            ((bundle['entry']! as List).single as Map)['resource']! as Map,
          )
          ..remove('id')
          ..remove('meta');
    final payload = (res['payload']! as List).toList();
    payload[1] = {
      'contentAttachment': {
        'contentType':
            ((payload[1] as Map)['contentAttachment'] as Map)['contentType'],
        'data': base64.encode(fakeInfo),
      },
    };
    res['payload'] = payload;
    final posted = await http.post(
      server.base.replace(path: '${server.base.path}/Communication'),
      headers: {'content-type': 'application/fhir+json'},
      body: jsonEncode(res),
    );
    expect(posted.statusCode, anyOf(200, 201), reason: posted.body);
    final bc = bob.keys.conversations().single;
    await bob.refreshKeys(bc);
    await alice.send(c, 'x');
    await bob.collect();
    await bob.send(bc, 'y');
    await alice.collect();
    final aEvents = [for (final e in a.log) e['event']];
    final bEvents = [for (final e in b.log) e['event']];
    expect(
      [bobGot, aliceGot],
      [
        ['x'],
        ['y'],
      ],
      reason: 'alice $aEvents\nbob $bEvents',
    );
    await alice.close();
    await bob.close();
    await mallory.close();
  });
}
