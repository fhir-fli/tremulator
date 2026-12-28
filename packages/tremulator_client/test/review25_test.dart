// Twenty-fifth fresh review of F01 step 3 (2026-12-28, against 98f03293).
// Whole flows against the test server, a forger acting as a third device.
// W1, W2, K1 and O5 failed at 98f03293 (measured by the review) and pass
// with the fixes; O6 and O7 passed there.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show CrashingHistory, Device;

/// Base64 with a line break after every 76 characters (MIME style). FHIR
/// base64Binary allows whitespace (datatypes.html regex
/// `(\s*([0-9a-zA-Z\+\=]){4}\s*)+`), and fhir_r4 0.19.1 accepts it.
String wrapped(Uint8List b) {
  final s = base64.encode(b);
  final out = StringBuffer();
  for (var i = 0; i < s.length; i += 76) {
    out.write(s.substring(i, i + 76 > s.length ? s.length : i + 76));
    if (i + 76 < s.length) out.write('\n');
  }
  return out.toString();
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review25');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  Future<http.Response> post(Map<String, Object?> res) => http.post(
    server.base.replace(path: '${server.base.path}/Communication'),
    headers: {'content-type': 'application/fhir+json'},
    body: jsonEncode(res),
  );

  // W1. Any device may post a Communication to Bob. One whose payload is
  // base64 with a line break (valid FHIR) parses in the mailbox's _read,
  // then Attachment.data.object (base64.decode, which refuses whitespace)
  // throws FormatException in _envelope, outside _read: every collect of
  // Bob's throws it, and the blob stays.
  test(
    'W1 a message blob with wrapped base64 does not stop collects',
    () async {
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
      final bobId = (await mallory.mailbox.findDevice('bob-phone'))!;
      // Any MLS message passes fhirant's content check; the opening commit
      // is readable by every device.
      final mls = (await mallory.mailbox.commitAfter(c.id, BigInt.zero))!.bytes;
      final posted = await post({
        'resourceType': 'Communication',
        'status': 'in-progress',
        'category': [
          {
            'coding': [
              {'system': labelSystem, 'code': Label.message.code},
            ],
          },
        ],
        'recipient': [
          {'reference': 'Device/$bobId'},
        ],
        'payload': [
          {
            'contentAttachment': {
              'contentType': mlsMediaType,
              'data': wrapped(mls),
            },
          },
        ],
      });
      expect(posted.statusCode, anyOf(200, 201), reason: posted.body);
      await alice.send(c, 'one');
      Object? thrown;
      try {
        await bob.collect();
      } on Object catch (e) {
        thrown = e;
      }
      expect(
        [thrown, bobGot],
        [
          null,
          ['one'],
        ],
        reason: 'thrown ${thrown.runtimeType}',
      );
      await alice.close();
      await bob.close();
      await mallory.close();
    },
  );

  // W2. A commit into the next epoch whose snapshot is Alice's own genuine
  // epoch-1 GroupInfo, base64 wrapped. commitAfter throws FormatException
  // from _envelope; every catch-up stops before its drain, so a send and a
  // collect throw a type nothing catches, and messages stop.
  test('W2 a commit with wrapped base64 does not stop messages', () async {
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
    await alice.send(c, 'one');
    await bob.collect();
    final first = (await mallory.mailbox.commitAfter(c.id, BigInt.zero))!;
    final hex = conversationKey(c.id);
    final posted = await post({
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
            'data': base64.encode(first.bytes),
          },
        },
        {
          'contentAttachment': {
            'contentType': mlsMediaType,
            'data': wrapped(first.extra[0]),
          },
        },
      ],
    });
    expect(posted.statusCode, anyOf(200, 201), reason: posted.body);
    Object? sendThrown;
    try {
      await alice.send(c, 'two');
    } on Object catch (e) {
      sendThrown = e;
    }
    Object? collectThrown;
    try {
      await bob.collect();
    } on Object catch (e) {
      collectThrown = e;
    }
    Object? resendThrown;
    try {
      await alice.resendOutbox();
    } on Object catch (e) {
      resendThrown = e;
    }
    try {
      await bob.collect();
    } on Object catch (e) {
      collectThrown ??= e;
    }
    expect(
      [
        sendThrown?.runtimeType,
        resendThrown?.runtimeType,
        collectThrown?.runtimeType,
        bobGot,
      ],
      [
        null,
        null,
        null,
        ['one', 'two'],
      ],
      reason:
          'send $sendThrown\ncollect $collectThrown\n'
          'alice ${[for (final e in a.log) e['event']]}\n'
          'bob ${[for (final e in b.log) e['event']]}',
    );
    await alice.close();
    await bob.close();
    await mallory.close();
  });

  // K1. As review24 R1 (junk commit into epoch 2 beside Alice's genuine
  // epoch-1 snapshot, now refused by epoch), then Alice changes her key.
  // Her offer for epoch 2 loses to Mallory's; the catch-up after it finds
  // Mallory's commit unreadable and calls _applyOwn, which merges Alice's
  // held change before comparing tags. The tags differ, the rejoin is
  // refused, and Alice is left in her own epoch 2 while Bob stays in 1.
  test(
    'K1 a key change after a refused rejoin does not stop messages',
    () async {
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
      final first = (await mallory.mailbox.commitAfter(c.id, BigInt.zero))!;
      expect(
        await mallory.mailbox.sendCommit(
          to: const [],
          conversation: c.id,
          epoch: BigInt.two,
          commit: first.bytes,
          groupInfo: first.extra[0],
        ),
        isTrue,
      );
      Object? refreshThrown;
      try {
        await alice.refreshKeys(alice.keys.conversations().single);
      } on Object catch (e) {
        refreshThrown = e;
      }
      final ac = alice.keys.conversations().single;
      final epochAfter = await ac.epoch();
      await alice.send(ac, 'two');
      await bob.collect();
      final bc = bob.keys.conversations().single;
      await bob.send(bc, 'three');
      await alice.collect();
      expect(
        [bobGot, aliceGot],
        [
          ['one', 'two'],
          ['three'],
        ],
        reason:
            'alice epoch after refresh $epochAfter, '
            'bob ${await bc.epoch()}, refresh threw $refreshThrown\n'
            'alice ${[for (final e in a.log) e['event']]}\n'
            'bob ${[for (final e in b.log) e['event']]}',
      );
      await alice.close();
      await bob.close();
      await mallory.close();
    },
  );

  // O5. As review24 O4: an open whose answer was lost, finished by a
  // collect. The retried open finds it in _opening, removes the entry from
  // memory, then saves; the store refuses that one save (a KeysError, as a
  // full disk or vault refusal gives). open throws, the app retries, the
  // entry is gone, and a second conversation is made.
  test('O5 a store failure in the retried open leaves one conversation per '
      'peer', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final h = CrashingHistory(await a.history(), 'none');
    final alice = await a.start(history: h);
    final bob = await b.start();
    a.wire.loseNextPostAnswer = true;
    await expectLater(alice.open('bob-phone'), throwsA(anything));
    await alice.collect();
    h
      ..crashAt = 'state'
      ..storeFails = 1;
    Object? firstRetry;
    try {
      await alice.open('bob-phone');
    } on Object catch (e) {
      firstRetry = e;
    }
    await alice.open('bob-phone');
    await alice.collect();
    await bob.collect();
    final events = [for (final e in a.log) e['event']];
    expect(
      alice.keys.conversations(),
      hasLength(1),
      reason: 'first retry threw $firstRetry\n$events',
    );
    await alice.close();
    await bob.close();
  });

  // O6 (expected to pass; checks the restart path). An unfinished open,
  // the app restarted, a collect finishes it, then the retried open.
  test(
    'O6 an unfinished open across a restart leaves one conversation',
    () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      var alice = await a.start();
      final bob = await b.start();
      final bobGot = <String>[];
      bob.incoming.listen((x) => bobGot.add(x.text));
      a.wire.loseNextPostAnswer = true;
      await expectLater(alice.open('bob-phone'), throwsA(anything));
      await alice.close();
      alice = await a.start();
      await alice.collect();
      final c = await alice.open('bob-phone');
      await bob.collect();
      await alice.send(c, 'hi');
      await bob.collect();
      expect(
        [alice.keys.conversations().length, bobGot],
        [
          1,
          ['hi'],
        ],
        reason: '${[for (final e in a.log) e['event']]}',
      );
      await alice.close();
      await bob.close();
    },
  );

  // O7 (expected to pass). The retried open meets a dead commit link: it
  // throws, and makes no second conversation.
  test('O7 a retried open with commit offers failing makes no second '
      'conversation', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    a.wire.loseNextPostAnswer = true;
    await expectLater(alice.open('bob-phone'), throwsA(anything));
    a.wire.failCommitPosts = true;
    Object? thrown;
    try {
      await alice.open('bob-phone');
    } on Object catch (e) {
      thrown = e;
    }
    a.wire.failCommitPosts = false;
    await alice.open('bob-phone');
    await bob.collect();
    expect(
      [
        thrown is MailboxError,
        alice.keys.conversations().length,
        bob.keys.conversations().length,
      ],
      [true, 1, 1],
      reason: 'thrown $thrown\n${[for (final e in a.log) e['event']]}',
    );
    await alice.close();
    await bob.close();
  });
}
