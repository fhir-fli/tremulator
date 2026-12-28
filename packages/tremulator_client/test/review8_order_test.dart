// From the eighth fresh review of F01 step 3 (2026-12-27, traced against
// 2d96c490; the reviewer could not run tests, so these were written here
// and seen failing on 2d96c490's client).
import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show CrashingHistory, Device;

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review8');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // A collect that claims a message while a send's catch-up holds the
  // conversation lock: the catch-up's drain skipped the claimed blob and
  // moved the epoch past it, and the collect then read it one epoch late.
  test('Y1 a collect that reaches a message while a send is catching up '
      'reads it', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    var bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    await bob.close();
    await alice.send(c, 'm');
    await alice.refreshKeys(c);
    bob = await b.start();
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    final release = b.wire.holdNextCommitRead();
    final sending = bob.send(bob.keys.conversation(c.id), 'reply');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final collecting = bob.collect();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    release();
    await sending;
    await collecting;
    await bob.collect();
    expect(b.log.where((e) => e['event'] == 'undecryptable'), isEmpty);
    expect([for (final m in got) m.text], ['m']);
    await alice.close();
    await bob.close();
  });

  // A collect that found a blob a drain had claimed acknowledged it at
  // once, while the drain was still keeping it: a store failure in the
  // drain then lost the message.
  test('Y2 a blob a catch-up is still handling is not acknowledged by a '
      'collect, so a store failure loses nothing', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    var bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    await bob.close();
    await alice.send(c, 'm');
    await alice.refreshKeys(c);
    final gate = Completer<void>();
    final held = CrashingHistory(await b.history(), 'none')
      ..hold = gate
      ..failAfterHold = true;
    bob = await b.start(history: held);
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    // The send's catch-up drains the message and stops at its taken mark.
    final sending = bob
        .send(bob.keys.conversation(c.id), 'reply')
        .then<void>((_) {}, onError: (_) {});
    await held.reached.future;
    final collecting = bob.collect();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    // The taken mark fails: the blob must still be on the server.
    gate.complete();
    await sending;
    await collecting;
    held.failAfterHold = false;
    await bob.collect();
    await bob.collect();
    expect([for (final m in got) m.text], ['m']);
    expect(await bob.mailbox.pending(), 0);
    await alice.close();
    await bob.close();
  });

  // The clock's save runs inside the server request: a store failure there
  // made a send the server had taken look failed, so the message showed
  // unsent and could be discarded though Bob had it.
  test('Y3 a send whose clock save fails is still sent', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final held = CrashingHistory(await a.history(), 'none');
    final alice = await a.start(history: held);
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    held
      ..crashAt = 'clock'
      ..storeFails = 1;
    await alice.send(c, 'm');
    expect(alice.unsent(c.id), isEmpty);
    expect(a.log.where((e) => e['event'] == 'clock-unsaved'), hasLength(1));
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    await bob.collect();
    expect([for (final m in got) m.text], ['m']);
    await alice.close();
    await bob.close();
  });

  // The purge timer was set only on a server answer's reading, which comes
  // before the row it would follow: a client idle after its first message
  // had no timer for that row's hour.
  test(
    'Y4 a purge is scheduled once the first message is kept or filed',
    () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      expect(alice.purgeScheduled, isFalse);
      expect(bob.purgeScheduled, isFalse);
      await alice.send(c, 'm');
      expect(alice.purgeScheduled, isTrue);
      await bob.collect();
      expect(bob.purgeScheduled, isTrue);
      await alice.close();
      await bob.close();
    },
  );
}
