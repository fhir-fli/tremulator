// Seventeenth fresh review of F01 step 3 (2026-12-28, against 59c73c53).
// Each test failed at 59c73c53 (S2c is a control) and passes with its fix.
import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show Crash, CrashingHistory, Device;

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review17');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // resendOutbox runs unawaited after start and after every collect. It
  // catches MailboxError and KeysError only; a captive portal's answer is a
  // FormatException (ticks_test pins that for the tick path, which catches
  // Object). Here it escapes as an uncaught async error.
  test('S1 an automatic resend that meets a captive portal does not throw '
      'an uncaught error', () async {
    final errors = <Object>[];
    final done = Completer<void>();
    final a = device('alice-phone');
    final b = device('bob-phone');
    late Client alice;
    late Client bob;
    unawaited(
      runZonedGuarded(
        () async {
          alice = await a.start();
          bob = await b.start();
          final c = await alice.open('bob-phone');
          await bob.collect();
          a.wire.failPosts = true;
          try {
            await alice.send(c, 'behind a portal');
          } on Object {
            // The link is down: left in the outbox.
          }
          a.wire.failPosts = false;
          expect(alice.unsent(c.id), hasLength(1));
          a.wire.portalNextPost = true;
          // The collect starts the resend beside itself, unawaited.
          await alice.collect();
          await Future<void>.delayed(const Duration(seconds: 1));
          done.complete();
        },
        (e, s) => errors.add(e),
      ),
    );
    await done.future.timeout(const Duration(seconds: 20), onTimeout: () {});
    expect(
      errors,
      isEmpty,
      reason:
          'uncaught: $errors; alice events: '
          '${[for (final e in a.log) e['event']]}',
    );
    await alice.close();
    await bob.close();
  });

  // Listening collects as it starts since the sixtieth review's fixes. That
  // one is made to fail here, so the app's own collect, straight after, is
  // the one that reads what waits, as these tests need.
  Future<void> listenOnly(Device d, Client client) async {
    d.wire.failCollectReads = 1;
    await client.listen();
    for (var i = 0; i < 400; i++) {
      if (d.log.any((e) => e['event'] == 'collect-failed')) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('the harness');
  }

  // Twelfth review: "a wake-up folded into it meanwhile goes with the
  // retry". A collect the app started that throws (here its acknowledge
  // meets a dead link) folds the wake-up and nobody runs it: the message
  // that rang waits for the next wake-up or app collect.
  test('S2 a wake-up folded into an app collect that then throws is not '
      'lost', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.send(c, 'one');
    await listenOnly(b, bob);
    final got = <String>[];
    bob.incoming.listen((m) => got.add(m.text));
    final release = b.wire.holdNextCollectAnswer();
    final collecting = bob.collect();
    for (var i = 0; i < 400 && b.wire.collectAnswersHeld == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(b.wire.collectAnswersHeld, 1);
    // A message arrives while the app's collect is reading: its wake-up
    // is folded into that collect.
    await alice.send(c, 'two');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    b.wire.failDeletes = true;
    release();
    Object? err;
    try {
      await collecting;
    } on Object catch (e) {
      err = e;
    }
    expect(err, isA<MailboxError>());
    b.wire.failDeletes = false;
    // Well past collectRetry (2 s).
    await Future<void>.delayed(const Duration(seconds: 6));
    expect(
      got,
      containsAll(['one', 'two']),
      reason: 'bob events: ${[for (final e in b.log) e['event']]}',
    );
    await alice.close();
    await bob.close();
  });

  // S2's control: the same steps with the acknowledge going through hand
  // on both, so the wake-up did come during the app's collect.
  test('S2c control: with the acknowledge working both arrive', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.send(c, 'one');
    await listenOnly(b, bob);
    final got = <String>[];
    bob.incoming.listen((m) => got.add(m.text));
    final release = b.wire.holdNextCollectAnswer();
    final collecting = bob.collect();
    for (var i = 0; i < 400 && b.wire.collectAnswersHeld == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await alice.send(c, 'two');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    release();
    final n = await collecting;
    expect(got, ['one', 'two'], reason: 'collect returned $n');
    await alice.close();
    await bob.close();
  });

  // An app that dies inside open() before the held add is saved with its
  // welcome leaves a conversation in the key store that no peer can join.
  // keys.conversations() lists it at every start, so it is caught up at
  // every collect and keeps changing its key (D22), offering commits the
  // server stores for a group of one.
  test(
    'S3 an app that dies inside open leaves no conversation behind',
    () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final keys = await a.keys();
      final inner = await a.history();
      final store = CrashingHistory(inner, 'none');
      final dying = await a.start(
        keys: keys,
        history: store,
      );
      // From here: registering saves the state too, since the forty-first
      // review (the Device ids this phone has had).
      store.crashAt = 'state';
      final bob = await b.start();
      await expectLater(dying.open('bob-phone'), throwsA(isA<Crash>()));
      try {
        await dying.close();
      } on Object {
        await keys.close();
        await inner.close();
      }
      final alice = await a.start();
      // Decided at the first catch-up, against the server, not at start:
      // an add the server took is at epoch 0 too until applied (review18
      // R1), and start may have no server to ask.
      await alice.collect();
      expect(
        alice.keys.conversations(),
        isEmpty,
        reason: 'a conversation of one is left',
      );
      await alice.close();
      await bob.close();
    },
  );

  // S3's consequence under D22: the conversation of one is caught up at
  // every collect and changes its key once due, each change a commit the
  // server takes. Key age limit set to zero so it is due at once.
  test('S3b the conversation left by S3 changes its key and the server '
      'takes it', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final keys = await a.keys();
    final inner = await a.history();
    final store = CrashingHistory(inner, 'none');
    final dying = await a.start(
      keys: keys,
      history: store,
    );
    // From here: registering saves the state too, since the forty-first
    // review (the Device ids this phone has had).
    store.crashAt = 'state';
    final bob = await b.start();
    await expectLater(dying.open('bob-phone'), throwsA(isA<Crash>()));
    try {
      await dying.close();
    } on Object {
      await keys.close();
      await inner.close();
    }
    final alice = await Client.start(
      keys: await a.keys(),
      history: await a.history(),
      mailbox: Mailbox(
        base: server.base,
        client: a.wire,
        uptime: a.uptime,
        phoneClock: () => DateTime.now().toUtc(),
      ),
      report: a.log.add,
      bootCount: () => a.boots,
      keyChangeAfter: Duration.zero,
    );
    await alice.collect();
    await alice.keyChangesSettled;
    final changes = [
      for (final e in a.log)
        if (e['event'] == 'refreshed-keys') e,
    ];
    expect(
      changes,
      isEmpty,
      reason:
          'key changes in a conversation of '
          'one: $changes',
    );
    await alice.close();
    await bob.close();
  });
}
