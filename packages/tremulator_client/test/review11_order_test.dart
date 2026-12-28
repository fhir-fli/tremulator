// Eleventh fresh review of F01 step 3 (2026-12-28, against 9e0bdb29).
// Each test states the plan sentence it checks. Left failing on purpose.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart' show settle;
import 'kept_test.dart' show CrashingHistory, Device;

/// Captures the client's saved state at the moment the outbox row is
/// marked sent: what the storage-key file holds just before the filing.
class PeekAtFiling extends CrashingHistory {
  PeekAtFiling(History inner) : super(inner, 'none');
  String? stateAtFiling;

  @override
  Future<void> sentQueued(
    int row,
    Uint8List id,
    DateTime time,
    DateTime due,
  ) {
    final s = inner.state('client-state');
    stateAtFiling = s == null ? null : utf8.decode(s);
    return inner.sentQueued(row, id, time, due);
  }
}

String hex(Uint8List b) =>
    [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review11');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // Plan, "What the client gains": a store failure "leaves the blob on the
  // server for the next collect". D9: a failed collect is "retried every
  // collectRetry". A listening phone gets one wake-up per message.
  test('S1 a listening phone collects again after a store failure, with no '
      'second wake-up', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    await bob.listen();
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    // Bob's vault refuses for a moment (phone locking): the new hour for
    // this message cannot be sealed.
    b.vault.refused.add('seal');
    await alice.send(c, 'one wake-up only');
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(got, isEmpty);
    b.vault.refused.clear();
    // Three times the default collectRetry (2 s), no new message.
    await Future<void>.delayed(const Duration(seconds: 6));
    expect(
      b.log.where((e) => e['event'] == 'collect-interrupted'),
      isNotEmpty,
    );
    expect([for (final m in got) m.text], ['one wake-up only']);
    await alice.close();
    await bob.close();
  });

  // Plan, "Deleting": a leftover copy "does not show the text, sender or
  // time"; the erase test: "try to read anything of the purged message
  // ... its text, sender and time". The client state lives under the
  // storage key, which "outlives the purge", and "a rollback journal is
  // unlinked, not overwritten".
  test(
    "S2 a sent message's time is never written under the storage key",
    () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final peek = PeekAtFiling(await a.history());
      final alice = await a.start(history: peek);
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      final id = await alice.send(c, 'when was this sent?');
      final state = peek.stateAtFiling!;
      expect(
        state.contains(hex(id)),
        isFalse,
        reason: 'storage-key state at filing: $state',
      );
      await alice.close();
      await bob.close();
    },
  );

  // Plan, table row `_lastTick`: lost on restart means "a tick repeats";
  // "Deleting": `_lastTick` entries are kept a further limit past their
  // message's due hour. A tick for a message this phone holds no row for
  // (purged, or another member's) is checked against _lastTick only.
  test('S3 a repeated status for a message with no row is not handed on '
      'again after a restart', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    var alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    final bc = bob.keys.conversation(c.id);
    // Stands for one of Alice's messages already purged on her phone.
    final r = Random.secure();
    final gone = Uint8List.fromList([
      for (var i = 0; i < 32; i++) r.nextInt(256),
    ]);
    var ticks = <Tick>[];
    var sub = alice.ticks.listen(ticks.add);
    // Past S4's window, so only the restart is tested here.
    await settle(bob);
    await bob.markSeen(bc, [gone]);
    await alice.collect();
    expect(ticks, hasLength(1));
    await bob.markSeen(bc, [gone]);
    await alice.collect();
    expect(ticks, hasLength(1), reason: 'dropped within one run');
    await sub.cancel();
    await alice.close();
    alice = await a.start();
    ticks = <Tick>[];
    sub = alice.ticks.listen(ticks.add);
    await bob.markSeen(bc, [gone]);
    await alice.collect();
    expect(ticks, isEmpty, reason: 'the same status after a restart');
    await sub.cancel();
    await alice.close();
    await bob.close();
  });

  // D9 / markSeen's doc: "True if every queued tick has gone; false if
  // some wait for the link, and will go on their own". The flush a
  // collect starts is shared until its whenComplete clears it.
  test('S4 a seen tick marked just after a collect goes, and markSeen does '
      'not say it went when it did not', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    final id = await alice.send(c, 'see me');
    await bob.collect();
    await settle(bob);
    // The app shows the message once the collect returns.
    await bob.collect();
    final went = await bob.markSeen(bob.keys.conversation(c.id), [id]);
    final waiting = bob.ticksWaiting;
    await Future<void>.delayed(const Duration(seconds: 3));
    await alice.collect();
    expect(alice.messages(c.id).single.ticks, {'bob-phone': 2});
    expect((went, waiting), isNot((true, 1)));
    await alice.close();
    await bob.close();
  });
}
