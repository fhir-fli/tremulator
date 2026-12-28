// Thirty-second fresh review of F01 step 3 (2026-12-28, against d8ba900f).
// The review reproduced nothing; this is its one traced suspicion that a
// test confirms. Each test states what it shows.
import 'dart:io';
// Forwards every KeyStore member but one to the real store: the class
// has too many to write out, and no seam for a test.
// ignore: deprecated_member_use
import 'dart:mirrors';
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
    tmp = Directory.systemTemp.createTempSync('review32');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // The twenty-third review's rule ("an open to this peer left unfinished
  // is finished, not doubled") held only for an open that had already
  // failed. Two opens at once (a double tap) both found nothing
  // unfinished, and each made its own conversation.
  test('O1 two opens to the same peer at once make one conversation, on '
      'both phones', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final both = await Future.wait([
      alice.open('bob-phone'),
      alice.open('bob-phone'),
    ]);
    expect(both[0].id, both[1].id);
    expect(alice.keys.conversations(), hasLength(1));
    await bob.collect();
    expect(bob.keys.conversations(), hasLength(1));
  });

  // A rejoin deletes the stale conversation, then joins again. A failure
  // between the two (the app killed, the key store refusing) left a
  // conversation the history knew and the key store did not: never caught
  // up again, and no message in or out (F01-STEP3-PLAN.md, "Open, older
  // than this step").
  for (final (restart, moved) in [
    (true, false),
    (false, false),
    (true, true),
    (false, true),
  ]) {
    test('R1 a rejoin that fails after the stale conversation is deleted is '
        'finished ${restart ? 'after a restart' : 'at the next collect'}'
        '${moved ? ', the conversation having moved on meanwhile' : ''}, '
        'and both phones still read each other', () async {
      final d = device('dana-phone');
      final b = device('bob-phone');
      final realKeys = await d.keys();
      final failing = _FailingRejoin(realKeys);
      final history = await d.history();
      var dana = await d.start(keys: failing, history: history);
      final bob = await b.start();
      final got = <String>[];
      bob.incoming.listen((m) => got.add(m.text));
      final c = await dana.open('bob-phone');
      await bob.collect();
      await dana.send(c, 'one');
      // Dana's key change reaches the server, its answer is lost, and her
      // held copy goes: she can only rejoin.
      d.wire.loseNextPostAnswer = true;
      await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
      await dana.keys.conversation(c.id).discard();
      failing.failNext = true;
      await dana.collect();
      expect(failing.failed, 1);
      expect(realKeys.conversations(), isEmpty, reason: 'deleted, not joined');
      if (moved) {
        // Bob changes his key meanwhile: the snapshot Dana kept is one
        // epoch old when she finishes.
        await bob.collect();
        await bob.refreshKeys(bob.keys.conversations().single);
      }
      if (restart) {
        final log = <Map<String, Object?>>[];
        dana = await Client.start(
          history: history,
          keys: realKeys,
          mailbox: Mailbox(base: server.base),
          report: log.add,
        );
        addTearDown(dana.mailbox.close);
      }
      await dana.collect();
      expect(realKeys.conversations(), hasLength(1));
      await dana.send(dana.keys.conversation(c.id), 'two');
      await bob.collect();
      expect(got, ['one', 'two']);
      final back = <String>[];
      dana.incoming.listen((m) => back.add(m.text));
      await bob.send(bob.keys.conversations().single, 'three');
      await dana.collect();
      expect(back, ['three']);
    });
  }
}

/// A key store whose next rejoin fails after the stale state is gone, as
/// a kill or a store failure between the two steps leaves it.
class _FailingRejoin implements KeyStore {
  _FailingRejoin(this._inner);
  final KeyStore _inner;
  bool failNext = false;
  int failed = 0;

  @override
  Future<Rejoined> rejoin(
    Snapshot snapshot, {
    required Uint8List id,
    required List<Uint8List> trusted,
  }) {
    if (failNext) {
      failNext = false;
      failed++;
      throw const KeysError('the key store failed');
    }
    return _inner.rejoin(snapshot, id: id, trusted: trusted);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      reflect(_inner).delegate(invocation);
}
