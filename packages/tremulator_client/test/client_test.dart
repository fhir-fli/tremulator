import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/memory_history.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';

void main() {
  late TestServer server;
  late Client alice;
  late Client bob;
  late List<Map<String, Object?>> aliceLog;
  late List<Map<String, Object?>> bobLog;

  setUp(() async {
    server = await TestServer.start();
    aliceLog = [];
    bobLog = [];
    alice = await phone('alice-phone', server.base, log: aliceLog);
    bob = await phone('bob-phone', server.base, log: bobLog);
  });

  tearDown(() async {
    await alice.close();
    await bob.close();
    await server.stop();
  });

  test(
    'two phones talk through the server and it keeps nothing readable',
    () async {
      final c = await alice.open('bob-phone');
      final bobGot = <String>[];
      bob.incoming.listen((m) => bobGot.add(m.text));
      for (var i = 0; i < 10; i++) {
        await alice.send(c, 'a→b $i');
      }
      expect(await bob.collect(), 11, reason: 'the welcome and ten messages');
      expect(await bob.flushTicks(), isTrue);
      expect(bobGot, [for (var i = 0; i < 10; i++) 'a→b $i']);
      expect(bobLog.where((e) => e['event'] == 'joined').length, 1);

      final aliceGot = <String>[];
      alice.incoming.listen((m) => aliceGot.add(m.text));
      final bobsView = bob.keys.conversation(c.id);
      for (var i = 0; i < 10; i++) {
        await bob.send(bobsView, 'b→a $i');
      }
      // Ten messages, and the one report in which Bob ticked Alice's ten
      // delivered when he collected them (D9).
      expect(await alice.collect(), 11);
      expect(await alice.flushTicks(), isTrue);
      expect(aliceGot, [for (var i = 0; i < 10; i++) 'b→a $i']);
      expect(await alice.mailbox.pending(), 0);
      // Alice's report ticking Bob's ten delivered waits for Bob.
      expect(await bob.mailbox.pending(), 1, reason: 'commits not counted');
      expect(await bob.collect(), 1);
      expect(await bob.mailbox.pending(), 0);
    },
  );

  test('a wake-up ping makes the listener collect on its own', () async {
    final c = await alice.open('bob-phone');
    await bob.listen();
    final first = bob.incoming.first.timeout(const Duration(seconds: 10));
    await alice.send(c, 'ring ring');
    expect((await first).text, 'ring ring');
  });

  test("a phone whose commit lost the race takes the winner's and talks "
      'again', () async {
    final wire = Wire();
    final carolLog = <Map<String, Object?>>[];
    final carol = await phone(
      'carol-phone',
      server.base,
      log: carolLog,
      mailbox: Mailbox(base: server.base, client: wire),
    );
    addTearDown(carol.close);
    final a = await alice.open('carol-phone');
    await carol.collect();
    final b = carol.keys.conversation(a.id);
    expect(await a.epoch(), await b.epoch());

    // Both rotate keys at once. Carol's refresh catches up (nothing new),
    // makes her change, and her offer is held on the way; meanwhile
    // Alice's commit for the same epoch reaches the server first. Carol's
    // is refused, so inside refreshKeys she applies Alice's, which drops
    // her own: her change was held, so there is nothing to rejoin from.
    // (Two refreshes one after the other do not race: each catches up
    // first.)
    final release = wire.hangPosts();
    final carolRefresh = carol.refreshKeys(b);
    while (wire.held == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await alice.refreshKeys(a);
    release();
    await carolRefresh;
    final offers = carolLog.where((e) => e['event'] == 'refreshed-keys');
    expect(offers.single['commit-accepted'], isFalse);
    expect(carolLog.where((e) => e['event'] == 'out-of-step'), isEmpty);
    expect(carolLog.where((e) => e['event'] == 'rejoined'), isEmpty);
    expect(await b.confirmationTag(), await a.confirmationTag());

    await alice.collect();
    final a2 = alice.keys.conversation(a.id);
    final b2 = carol.keys.conversation(a.id);
    expect(await a2.epoch(), await b2.epoch());
    expect((await a2.members()).length, 2);

    final carolGot = <String>[];
    carol.incoming.listen((m) => carolGot.add(m.text));
    await alice.send(a2, 'still here');
    await carol.collect();
    expect(carolGot, ['still here']);
    final aliceGot = <String>[];
    alice.incoming.listen((m) => aliceGot.add(m.text));
    await carol.send(b2, 'me too');
    await alice.collect();
    expect(aliceGot, ['me too']);
  });

  test('a wake-up during a collect is not lost', () async {
    final wire = Wire();
    final carol = await phone(
      'carol-phone',
      server.base,
      mailbox: Mailbox(base: server.base, client: wire),
    );
    addTearDown(carol.close);
    final c = await alice.open('carol-phone');
    await carol.collect();
    final got = <String>[];
    carol.incoming.listen((m) => got.add(m.text));
    await alice.send(c, 'first');
    // Start a collect and hold it in its catch-up, after it has handed on
    // the first message; meanwhile a second message arrives with a second
    // wake-up. The second collect call must make the first go round again
    // rather than be dropped.
    final release = wire.holdNextCommitRead();
    final running = carol.collect();
    while (wire.commitReadsHeld == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await alice.send(c, 'second');
    final dropped = await carol.collect();
    expect(dropped, 0, reason: 'the call during a collect returns at once');
    release();
    await running;
    expect(got, ['first', 'second']);
  });

  test('call setup arrives labelled as a call, chat as a message', () async {
    final c = await alice.open('bob-phone');
    final got = <(Label, String)>[];
    bob.incoming.listen((m) => got.add((m.label, m.text)));
    await alice.send(c, 'hello');
    await alice.sendCall(c, '{"type":"offer"}');
    await bob.collect();
    expect(got, [
      (Label.message, 'hello'),
      (Label.call, '{"type":"offer"}'),
    ]);
  });

  test('lab keys written on first run come back the same', () async {
    final dir = Directory.systemTemp.createTempSync('tremulator-keys-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final first = await openLabKeys(dir, 'dana-phone');
    final public = first.identity.publicKey;
    await first.close();
    final again = await openLabKeys(dir, 'ignored-on-reopen');
    addTearDown(again.close);
    expect(again.identity.name, 'dana-phone');
    expect(again.identity.publicKey, public);
  });

  // A message costs one read (is there a commit beyond this phone's epoch?
  // D9) plus one request per peer. The read is what keeps a message from
  // being written in an epoch the others have left.
  // Changed 2026-12-31. It said "one commit check plus one request per
  // peer", 10 requests for 5 messages. Since the thirty-ninth fresh review
  // (V1) a member's Device is asked for at each send, never remembered: a
  // remembered one that its member had left took the message and nobody
  // read it. One more request for each peer.
  test('sending costs three commit checks plus two requests per peer: its '
      'Device, and the message', () async {
    final counter = _Counting();
    final carol = await Client.start(
      history: memoryHistory(),
      keys: await KeyStore.open(
        dbPath: ':memory:',
        storageKey: randomKey(),
        identity: await Identity.create('carol-phone'),
      ),
      mailbox: Mailbox(base: server.base, client: counter),
    );
    addTearDown(carol.close);
    final c = await carol.open('bob-phone');
    await carol.send(c, 'warm-up');
    counter.count = 0;
    for (var i = 0; i < 5; i++) {
      await carol.send(c, 'm$i');
    }
    // Two checks since 2027-01-01, one before and one after: a key change
    // that got in between lost the message (the plan, forty-sixth, 8). The
    // one after is made twice since 2027-01-02: believed at once, one wrong
    // empty answer lost it too (sixty-seventh, 5).
    expect(counter.count, 25);
  });

  test(
    'a collect that fails while the link is down is retried until what '
    'waits is fetched',
    () async {
      final link = _Link();
      final log = <Map<String, Object?>>[];
      final dana = await Client.start(
        history: memoryHistory(),
        keys: await KeyStore.open(
          dbPath: ':memory:',
          storageKey: randomKey(),
          identity: await Identity.create('dana-phone'),
        ),
        mailbox: Mailbox(base: server.base, client: link),
        report: log.add,
        collectRetry: const Duration(milliseconds: 200),
      );
      addTearDown(dana.close);
      final c = await alice.open('dana-phone');
      await dana.collect();
      await dana.listen();
      final got = dana.incoming.first.timeout(const Duration(seconds: 10));

      // The wake-up gets through; the collect it starts does not. One
      // message, so one wake-up: only a retry can fetch it.
      link.down = true;
      await alice.send(c, 'sent in the outage');
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (!log.any((e) => e['event'] == 'collect-failed')) {
        if (DateTime.now().isAfter(deadline)) {
          fail('the collect never failed: the test did not cut the link');
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      link.down = false;
      expect((await got).text, 'sent in the outage');
    },
  );

  test('a sign-in refusal stops the retries and is reported once', () async {
    final log = <Map<String, Object?>>[];
    var signedIn = true;
    var asks = 0;
    final fay = await Client.start(
      history: memoryHistory(),
      keys: await KeyStore.open(
        dbPath: ':memory:',
        storageKey: randomKey(),
        identity: await Identity.create('fay-phone'),
      ),
      mailbox: Mailbox(
        base: server.base,
        tokens: ({required fresh}) async {
          asks++;
          if (!signedIn) {
            throw const TokenRefused('signedOut');
          }
          return 'any';
        },
      ),
      report: log.add,
      collectRetry: const Duration(milliseconds: 100),
    );
    addTearDown(fay.close);
    final c = await alice.open('fay-phone');
    await fay.collect();
    await fay.listen();

    signedIn = false;
    await alice.send(c, 'after sign-out');
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!log.any((e) => e['event'] == 'sign-in-refused')) {
      if (DateTime.now().isAfter(deadline)) {
        fail('the refusal was never reported');
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final asked = asks;
    // Ten retry periods: an outage would be tried again each one.
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(asks, asked);
    expect(log.where((e) => e['event'] == 'sign-in-refused'), hasLength(1));
    expect(log.where((e) => e['event'] == 'collect-failed'), isEmpty);
    expect(fay.signInRefused, isTrue);
    expect(
      await fay.flushTicks(),
      isFalse,
      reason: 'nothing goes while refused',
    );
    expect(asks, asked, reason: 'and no token is asked for');

    // Let in again: resume fetches what waited.
    signedIn = true;
    final got = fay.incoming.first.timeout(const Duration(seconds: 10));
    await fay.resume();
    expect((await got).text, 'after sign-out');
    expect(fay.signInRefused, isFalse);
  });

  test('closing while a collect fails reports it and does not throw', () async {
    final link = _Link();
    final log = <Map<String, Object?>>[];
    final erin = await Client.start(
      history: memoryHistory(),
      keys: await KeyStore.open(
        dbPath: ':memory:',
        storageKey: randomKey(),
        identity: await Identity.create('erin-phone'),
      ),
      mailbox: Mailbox(base: server.base, client: link),
      report: log.add,
    );
    link.down = true;
    // Whoever started the collect sees it fail; close() must not throw it
    // a second time (calls10 cut120: the lab app exited 2 this way).
    final running = erin.collect();
    await expectLater(running, throwsA(isA<MailboxError>()));
    await erin.close();
    expect(
      log.where((e) => e['event'] == 'collect-failed-at-close'),
      hasLength(1),
    );
  });
}

/// A connection to the server that can be cut: while [down], every request
/// fails as a dead link's would.
class _Link extends http.BaseClient {
  final http.Client _inner = http.Client();
  bool down = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (down) {
      throw http.ClientException('link down', request.url);
    }
    return _inner.send(request);
  }
}

class _Counting extends http.BaseClient {
  final http.Client _inner = http.Client();
  int count = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    count++;
    return _inner.send(request);
  }
}
