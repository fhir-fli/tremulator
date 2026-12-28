// Twelfth fresh review of F01 step 3 (2026-12-28, against c808f4b5).
// Left failing on purpose: each failure is a finding.
import 'dart:io';

import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show Device;

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review12');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  /// Alice and Bob in a conversation, then Alice restarted with no link,
  /// then the link back. Nothing has collected since.
  Future<(Client, Client, Conversation, Device)> offlineStart() async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    var alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.close();
    a.restart();
    a.wire.failAll = true;
    alice = await a.start();
    expect(alice.registered, isFalse);
    a.wire.failAll = false;
    return (alice, bob, alice.keys.conversation(c.id), a);
  }

  test(
    'R1 listen() works once the link is back after an offline start',
    () async {
      final (alice, bob, _, _) = await offlineStart();
      Object? err;
      try {
        await alice.listen();
      } on Object catch (e) {
        err = e;
      }
      expect(err, isNull, reason: 'listen threw: $err');
      await alice.close();
      await bob.close();
    },
  );

  test('R2 send works once the link is back after an offline start', () async {
    final (alice, bob, c, _) = await offlineStart();
    Object? err;
    try {
      await alice.send(c, 'link is back');
    } on Object catch (e) {
      err = e;
    }
    expect(err, isNull, reason: 'send threw: $err');
    await alice.close();
    await bob.close();
  });

  test('R3 a seen tick goes once the link is back after an offline start, '
      'with no collect', () async {
    final (alice, bob, c, a) = await offlineStart();
    final id = await bob.send(bob.keys.conversation(c.id), 'see me');
    // markSeen alone, as the app does when a message is shown; no collect
    // (a collect would register).
    final went = await alice.markSeen(c, [id]);
    await Future<void>.delayed(const Duration(seconds: 5));
    final fails = [
      for (final e in a.log)
        if (e['event'] == 'ticks-send-failed') e['error'],
    ];
    // Two expects: a record holding a matcher compares by ==, never as a
    // matcher, so the single expect failed even with (true, []).
    expect(went, isTrue);
    expect(fails, isEmpty);
    await alice.close();
    await bob.close();
  });

  test(
    'R4 open() works once the link is back after an offline start',
    () async {
      final (alice, bob, _, _) = await offlineStart();
      final carol = await device('carol-phone').start();
      Object? err;
      try {
        await alice.open('carol-phone');
      } on Object catch (e) {
        err = e;
      }
      expect(err, isNull, reason: 'open threw: $err');
      await alice.close();
      await bob.close();
      await carol.close();
    },
  );

  // Plan, "What the client gains": a store failure "leaves the blob on the
  // server for the next collect"; round 11: a broken-off collect "now
  // retries as a failed collect does" on a listening phone.
  test('R5 a listening phone retries a collect the app started that broke '
      'off on a store failure', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.send(c, 'waiting before listen');
    await bob.listen();
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    b.vault.refused.add('seal');
    // The app comes to the foreground and collects.
    await bob.collect();
    expect(got, isEmpty);
    b.vault.refused.clear();
    await Future<void>.delayed(const Duration(seconds: 6));
    expect(
      [for (final m in got) m.text],
      ['waiting before listen'],
      reason: 'bob events: ${[for (final e in b.log) e['event']]}',
    );
    await alice.close();
    await bob.close();
  });
}
