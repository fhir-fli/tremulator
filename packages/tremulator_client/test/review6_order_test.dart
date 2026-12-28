// Written by the sixth fresh review of F01 step 3 (2026-12-27) against
// 0ca9b1ad.
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'kept_test.dart' show CrashingHistory, Device;
import 'review5_order_test.dart' show SentHistory;

/// A [Wire] that loses the answer of the next welcome POST (it reaches
/// the server), or answers every welcome POST with [refuseWelcomes].
class WelcomeWire extends Wire {
  bool loseNextWelcomeAnswer = false;
  int? refuseWelcomes;
  int welcomePosts = 0;

  bool _isWelcome(http.BaseRequest r) =>
      r.method == 'POST' &&
      r.url.path.endsWith('/Communication') &&
      r is http.Request &&
      r.body.contains('welcome');

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_isWelcome(request)) {
      welcomePosts++;
      final code = refuseWelcomes;
      if (code != null) {
        return http.StreamedResponse(
          Stream.value('{"resourceType":"OperationOutcome"}'.codeUnits),
          code,
          request: request,
        );
      }
      if (loseNextWelcomeAnswer) {
        loseNextWelcomeAnswer = false;
        final r = await super.send(request);
        await r.stream.drain<void>();
        throw http.ClientException('answer lost', request.url);
      }
    }
    return super.send(request);
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review6');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  Future<Client> startWith(Device d, Wire wire) async => Client.start(
    keys: await d.keys(),
    history: await d.history(),
    mailbox: Mailbox(
      base: d.base,
      client: wire,
      uptime: d.uptime,
      phoneClock: () => DateTime.now().toUtc(),
    ),
    report: d.log.add,
    bootCount: () => d.boots,
  );

  test('W1 a welcome whose answer was lost and goes twice is not taken for '
      'an attack, and the conversation works', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final wire = WelcomeWire();
    final alice = await startWith(a, wire);
    final bob = await b.start();
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    wire.loseNextWelcomeAnswer = true;
    final c = await alice.open('bob-phone');
    expect(a.log.where((e) => e['event'] == 'welcome-failed'), hasLength(1));
    // The welcome is on the server: Bob joins.
    await bob.collect();
    expect(bob.keys.conversations(), hasLength(1));
    await alice.send(c, 'one');
    await bob.collect();
    await bob.send(bob.keys.conversations().single, 'reply');
    final back = <Incoming>[];
    alice.incoming.listen(back.add);
    await alice.collect();
    await alice.send(c, 'two');
    await bob.collect();
    expect([for (final m in got) m.text], ['one', 'two']);
    expect([for (final m in back) m.text], ['reply']);
    // The sender cannot know the first copy arrived, so it goes again; the
    // second copy finds no key package and is set aside, not reported as
    // undecryptable.
    expect(wire.welcomePosts, 2);
    expect(
      [
        for (final e in b.log)
          if (e['event'] == 'undecryptable') e,
      ],
      isEmpty,
    );
    expect(b.log.where((e) => e['event'] == 'welcome-unmatched'), hasLength(1));
    await alice.close();
    await bob.close();
  });

  // _recordTicks sets _lastTick before the save that keeps the early
  // status; a store failure there leaves the blob on the server, and the
  // retry finds _lastTick equal and drops the status.
  for (final fails in [0, 1]) {
    test('W3 a status that came while its message was in the outbox '
        'survives one failed state save (fails=$fails)', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final hist = CrashingHistory(await a.history(), 'none');
      final alice = await a.start(history: hist);
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      // M reaches the server; Alice's answer is lost: M stays in her outbox.
      a.wire.loseNextPostAnswer = true;
      await expectLater(alice.send(c, 'M'), throwsA(isA<MailboxError>()));
      expect(alice.unsent(c.id), hasLength(1));
      await bob.collect();
      await bob.flushTicks();
      final ticks = <Tick>[];
      alice.ticks.listen(ticks.add);
      if (fails > 0) {
        hist
          ..crashAt = 'state'
          ..storeFails = fails;
      }
      await alice.collect();
      await alice.collect();
      await alice.resendOutbox();
      await alice.flushTicks();
      expect(alice.unsent(c.id), isEmpty);
      final kept = alice.messages(c.id).single;
      expect(kept.ticks, {
        'bob-phone': 1,
      }, reason: 'delivered never reached the row');
      expect(ticks, hasLength(1), reason: 'delivered never handed on');
      await alice.close();
      await bob.close();
    });
  }
  // _keep adds the in-memory handed id before the handed mark is written;
  // when that write fails the blob stays on the server, and the next
  // collect takes it for a repeat.
  for (final fails in [0, 1]) {
    test('W4 a message whose handed mark failed once is still handed on '
        '(fails=$fails)', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final hist = CrashingHistory(await b.history(), 'none');
      final alice = await a.start();
      final bob = await b.start(history: hist);
      final c = await alice.open('bob-phone');
      await bob.collect();
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await alice.send(c, 'M');
      if (fails > 0) {
        hist
          ..crashAt = 'handed'
          ..storeFails = fails;
      }
      await bob.collect();
      await bob.collect();
      printOnFailure('${[for (final e in b.log) e]}');
      expect(bob.messages(c.id), hasLength(1));
      expect(await bob.mailbox.pending(), 0);
      expect(
        [for (final m in got) m.text],
        ['M'],
        reason: 'kept, but never handed on',
      );
      await alice.close();
      await bob.close();
    });
  }
  // A message every recipient has whose filing failed is left out of
  // unsent() and is not in history: the sender sees it nowhere.
  test(
    'W5 a sent message whose filing failed is still shown somewhere',
    () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final hist = SentHistory(await a.history());
      final alice = await a.start(history: hist);
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      hist.sentFails = 1;
      await alice.send(c, 'kept by bob');
      expect(await bob.mailbox.pending(), 1);
      final shown = [
        for (final m in alice.messages(c.id)) m.text,
        for (final m in alice.unsent(c.id)) m.text,
      ];
      expect(shown, ['kept by bob'], reason: 'shown neither sent nor unsent');
      await alice.close();
      await bob.close();
    },
  );
}
