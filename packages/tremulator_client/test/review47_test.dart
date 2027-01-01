// Forty-seventh fresh review of F01 step 3 (2027-01-01, against 96c784e0):
// new tests against what the forty-sixth review's fixes changed (a key change
// that gets in between a send's check and its arrival, above all) and parts
// no recent review had reached. The harness classes are review 37's, 45's and
// 46's, imported; the helpers other reviews' main() keep to themselves are
// repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' show Random, min;

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'review37_test.dart' hide main;
import 'review45_test.dart' show Router;

/// A link with a speed and a delay. An answer comes back once its bytes have
/// had the time they need at [bytesPerSecond], one answer at a time.
class SlowLink extends http.BaseClient {
  SlowLink(this._inner);
  final http.Client _inner;
  int? bytesPerSecond;

  /// How long each request waits before it leaves.
  Duration Function()? delay;

  /// The largest answer given so far.
  int largest = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final wait = delay?.call();
    if (wait != null) {
      await Future<void>.delayed(wait);
    }
    final up = bytesPerSecond;
    if (up != null) {
      await Future<void>.delayed(
        Duration(microseconds: (request.contentLength ?? 0) * 1000000 ~/ up),
      );
    }
    final r = await _inner.send(request);
    final body = await r.stream.toBytes();
    if (body.length > largest) {
      largest = body.length;
    }
    final rate = bytesPerSecond;
    return http.StreamedResponse(
      // In pieces as they come, as a real link gives them: the whole at once
      // after the wait looked like a link on which nothing comes (changed
      // with the fix of S1 and S2, the plan, forty-seventh, 4).
      rate == null ? Stream.value(body) : _pieces(body, rate),
      r.statusCode,
      contentLength: body.length,
      request: r.request,
      headers: r.headers,
      reasonPhrase: r.reasonPhrase,
    );
  }

  static Stream<List<int>> _pieces(List<int> body, int rate) async* {
    const size = 1400;
    for (var i = 0; i < body.length; i += size) {
      final piece = body.sublist(i, min(i + size, body.length));
      await Future<void>.delayed(
        Duration(microseconds: piece.length * 1000000 ~/ rate),
      );
      yield piece;
    }
  }

  @override
  void close() => _inner.close();
}

/// A phone whose clock, link, sign-in, request timeout and key limits a test
/// can set.
class RPhone extends Phone {
  RPhone(super.name, super.dir, super.base);

  Duration clockOff = Duration.zero;
  Duration requestTimeout = const Duration(seconds: 30);
  Duration deviceCheck = const Duration(hours: 1);
  bool signIn = false;
  bool refused = false;
  int drainPage = 200;
  late SlowLink link;

  /// Call setup handed on, over every run.
  final List<String> calls = [];
  final List<(String, int)> ticked = [];

  @override
  Future<Client> start({Duration limit = const Duration(days: 10)}) async {
    faults = Faults();
    wire = TestWire(faults, posted);
    link = SlowLink(wire);
    realKeys = await KeyStore.open(
      dbPath: '${dir.path}/keys.db',
      storageKey: storageKey,
      identity: await identity,
      now: () => DateTime.now().toUtc().add(clockOff),
    );
    realHistory = await openHistory(
      dbPath: '${dir.path}/history.db',
      storageKey: storageKey,
      account: name,
      vault: vault,
    );
    final c = client = await Client.start(
      keys: FaultyKeys(realKeys, faults),
      history: FaultyHistory(realHistory, faults),
      mailbox: Mailbox(
        base: base,
        client: link,
        uptime: uptime,
        requestTimeout: requestTimeout,
        phoneClock: () => DateTime.now().toUtc().add(clockOff),
        tokens: !signIn
            ? null
            : ({required fresh}) async {
                if (refused) {
                  throw const TokenRefused('signed out');
                }
                return 'a token';
              },
      ),
      report: log.add,
      collectRetry: retry,
      inviteWait: inviteWait ?? const Duration(seconds: 10),
      bootCount: () => 3,
      limit: limit,
      deviceCheck: deviceCheck,
      drainPage: drainPage,
    );
    c.incoming.listen(
      (m) => (m.label == Label.call ? calls : got).add(m.text),
    );
    c.unreadable.listen((m) => told.add(m.unreadable));
    c.ticks.listen((t) => ticked.add((conversationKey(t.messageId), t.status)));
    return c;
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review47');
  });
  tearDown(() async {
    for (final p in phones) {
      if (p.client != null) {
        await p.kill();
      }
    }
    phones.clear();
    await server.stop();
    for (final s in servers) {
      await s.stop();
    }
    servers.clear();
    tmp.deleteSync(recursive: true);
  });

  const long = Timeout(Duration(minutes: 20));
  const quiet = Duration(hours: 6);
  const quick = Duration(milliseconds: 200);

  var dirs = 0;
  RPhone phone(String name, {Uri? base, Duration retry = quiet}) {
    final p = RPhone(
      name,
      Directory('${tmp.path}/p${dirs++}')..createSync(),
      base ?? server.base,
    )..retry = retry;
    phones.add(p);
    return p;
  }

  Future<Object> outcome(Future<Object?> Function() op) =>
      op().then<Object>((v) => v ?? 'done', onError: (Object e) => e);

  Future<List<String>> finish(Client cl, {int times = 3}) async {
    final problems = <String>[];
    for (var i = 0; i < times; i++) {
      try {
        await cl.collect().timeout(const Duration(seconds: 60));
      } on Object catch (e) {
        problems.add('a later collect threw ${e.runtimeType}: $e');
      }
      await settle(cl);
      await cl.lookSettled;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return problems;
  }

  String told(Phone p) => [
    for (final e in p.log)
      [
        '${e['event']}',
        if (e['count'] != null) ' ${e['count']}',
        if (e['error'] != null) ' (${e['error']})',
      ].join(),
  ].join(', ');

  Future<Duration?> until(
    bool Function() when, {
    Duration most = const Duration(seconds: 10),
  }) async {
    final w = Stopwatch()..start();
    while (!when()) {
      if (w.elapsed > most) {
        return null;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return w.elapsed;
  }

  Future<(RPhone, RPhone, Conversation)> pair({
    Uri? base,
    Duration retry = quiet,
    Duration peerRetry = quiet,
    void Function(RPhone d, RPhone b)? setUp,
  }) async {
    final d = phone('dana-phone', base: base, retry: retry);
    final b = phone('bob-phone', base: base, retry: peerRetry);
    setUp?.call(d, b);
    final dana = await d.start();
    final bob = await b.start();
    final c = await dana.open(b.name);
    await bob.collect();
    await dana.send(c, 'one');
    for (var i = 0; i < 3; i++) {
      await bob.collect();
      await settle(bob);
      await dana.collect();
      await settle(dana);
    }
    expect(b.got, ['one'], reason: 'the harness');
    return (d, b, c);
  }

  Future<int> eachStep(Future<int> Function(int? at, TestServer s) one) async {
    Future<int> round(int? at) async {
      final s = await TestServer.start();
      servers.add(s);
      final n = await one(at, s);
      await s.stop();
      servers.remove(s);
      return n;
    }

    final n = await round(null);
    var next = 0;
    await Future.wait([
      for (var w = 0; w < 6; w++)
        () async {
          while (next < n) {
            await round(next++);
          }
        }(),
    ]);
    return n;
  }

  Future<void> end(List<Phone> ps) async {
    for (final p in ps) {
      await p.kill();
      p.client = null;
    }
  }

  /// Holds the first post of [label] on [p]'s link: [there] completes once it
  /// is held, [go] lets it leave.
  ({Future<void> there, void Function() go}) holdPost(Phone p, Label label) {
    final there = Completer<void>();
    final go = Completer<void>();
    p.wire.gate = (_, code) async {
      if (code == label.code && !there.isCompleted) {
        there.complete();
        await go.future;
      }
    };
    return (there: there.future, go: go.complete);
  }

  group('a key change gets in first', () {
    for (final MapEntry(:key, :value) in {
      'each request fails once': wireFault(loseAnswer: false),
      'each answer is lost': wireFault(loseAnswer: true),
      'killed at each request': wireFault(loseAnswer: false, kill: true),
      'killed at each answer': wireFault(loseAnswer: true, kill: true),
      'each store call fails once': storeFault(isStoreCall),
      'killed at each store call': storeFault(isStoreCall, kill: true),
      'each history call fails after its work': historyFailsAfterWriting(),
      'killed after each history call': historyDiesAfterWriting(),
    }.entries) {
      test('X1 ($key) as Bob changes his key in front of her message. The '
          'plan (forty-sixth, 8): "it is sent again if need be": after the '
          'next tries he has it once, no row is left, and she has it once, '
          'delivered', () async {
        final bad = <String>[];
        var crossed = 0;
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          final bobs = b.realKeys.conversation(c.id);
          final f = await value(d, at, () async {
            final held = holdPost(d, Label.message);
            final hers = outcome(() => d.client!.send(c, 'two'));
            await Future.any([held.there, hers]);
            await b.client!.refreshKeys(bobs);
            held.go();
            final r = await hers;
            await settle(d.client!);
            if (r is Error) {
              throw r;
            }
          });
          d.wire.gate = null;
          crossed += d.count('crossed-key-change');
          if (d.faults.dead) {
            await d.restart();
          }
          await until(
            () => d.client!.unsent(c.id).isEmpty,
            most: const Duration(seconds: 5),
          );
          for (var i = 0; i < 2; i++) {
            await finish(b.client!);
            await finish(d.client!);
          }
          final kept = d.client!.messages(c.id).any((m) => m.text == 'two');
          final hers = [
            for (final m in d.client!.messages(c.id))
              if (m.text == 'two') '${m.ticks}',
          ].join();
          final his = b.got.where((t) => t == 'two').length;
          final rows = b.client!
              .messages(c.id)
              .where((m) => m.unreadable > 0)
              .length;
          // A store that failed before the message was kept: never written.
          final never = !kept && his == 0 && d.client!.unsent(c.id).isEmpty;
          if (rows != 0 ||
              (!never &&
                  (his != 1 ||
                      hers != '{bob-phone: 1}' ||
                      d.client!.unsent(c.id).isNotEmpty))) {
            bad.add(
              'at $at (${f.hit}; threw ${f.threw}): hers $hers, his $his, '
              'rows $rows, unsent ${d.client!.unsent(c.id).length}\n  '
              '${told(d)}\n  BOB ${told(b)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('X1 $key: $n steps, $crossed crossings, ${bad.length} bad');
        expect(crossed, greaterThan(0), reason: 'the harness');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    for (final MapEntry(:key, :value) in {
      'each request fails once': wireFault(loseAnswer: false),
      'killed at each answer': wireFault(loseAnswer: true, kill: true),
      'each store call fails once': storeFault(isStoreCall),
      'killed at each store call': storeFault(isStoreCall, kill: true),
    }.entries) {
      test('X7 ($key) as Bob changes his key in front of her delivered tick. '
          'DECISIONS.md D9: a tick is kept until the server takes it: after '
          'the next tries he is told once', () async {
        final bad = <String>[];
        var crossed = 0;
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          final bobs = b.realKeys.conversation(c.id);
          final id = await b.client!.send(bobs, 'from Bob');
          final f = await value(d, at, () async {
            final held = holdPost(d, Label.status);
            final hers = outcome(() async {
              await d.client!.collect();
              await settle(d.client!);
              return null;
            });
            await Future.any([held.there, hers]);
            await b.client!.refreshKeys(bobs);
            held.go();
            await hers;
          });
          d.wire.gate = null;
          crossed += d.count('crossed-key-change');
          if (d.faults.dead) {
            await d.restart();
          }
          for (var i = 0; i < 2; i++) {
            await finish(d.client!);
            await finish(b.client!);
          }
          final events = [
            for (final t in b.ticked)
              if (t.$1 == conversationKey(id)) t.$2,
          ];
          final row = b.client!
              .messages(c.id)
              .singleWhere((m) => m.text == 'from Bob')
              .ticks;
          final shown = d.client!
              .messages(c.id)
              .where((m) => m.text == 'from Bob')
              .length;
          if ('$events' != '[1]' || '$row' != '{dana-phone: 1}' || shown != 1) {
            bad.add(
              'at $at (${f.hit}; threw ${f.threw}): told $events, row $row, '
              'she has it $shown times\n  ${told(d)}\n  BOB ${told(b)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('X7 $key: $n steps, $crossed crossings, ${bad.length} bad');
        expect(crossed, greaterThan(0), reason: 'the harness');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    test('X2 her offer is on its way as Bob changes his key; she hangs up '
        'before it gets there. calls.dart (_onSignal) rings for a fresh '
        'offer number 0 of a call it does not know and ignores a hang-up '
        'for one, so the offer must not come after the hang-up', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      final held = holdPost(d, Label.call);
      final offer = outcome(() => d.client!.sendCall(c, 'offer'));
      await held.there;
      await b.client!.refreshKeys(b.realKeys.conversation(c.id));
      await outcome(() => d.client!.sendCall(c, 'hangup'));
      held.go();
      await offer;
      await finish(b.client!);
      expect(
        b.calls,
        // It wanted the offer first or not at all until 2027-01-01, when
        // calls.dart came to know a call hung up before its offer came
        // (the plan, forty-eighth, 2): now both, in either order.
        unorderedEquals(['offer', 'hangup']),
        reason: told(b),
      );
      expect(
        d.count('crossed-key-change'),
        1,
        reason: 'the harness: ${told(d)}',
      );
    });

    test(
      'X3 her message is held by the link as Bob changes his key, and the '
      'one she writes next goes first; then the first gets there. Both '
      'phones show the two in one order, whatever it is. '
      'Client._notAfter: "both phones date one message the same way"',
      () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        // Held after it is stored: her question whether a change got in first.
        final held = holdPost(d, Label.message);
        final first = outcome(() => d.client!.send(c, 'first'));
        await held.there;
        await b.client!.refreshKeys(b.realKeys.conversation(c.id));
        final asked = Completer<void>();
        final answer = Completer<void>();
        var posted = false;
        d.wire.gate = (what, code) async {
          if (!posted) {
            posted = true;
            return;
          }
          if (what == 'GET Communication by identifier' && !asked.isCompleted) {
            asked.complete();
            await answer.future;
          }
        };
        posted = true;
        held.go();
        await asked.future;
        await outcome(() => d.client!.send(c, 'second'));
        await b.client!.send(b.realKeys.conversation(c.id), 'answer');
        answer.complete();
        await first;
        await finish(b.client!);
        await finish(d.client!);
        List<String> order(Client cl) => [
          for (final m in cl.messages(c.id)) m.text,
        ];
        expect(
          d.count('crossed-key-change'),
          1,
          reason: 'the harness: ${told(d)}',
        );
        expect(
          order(d.client!),
          order(b.client!),
          reason: [
            for (final p in [d, b])
              for (final m in p.client!.messages(c.id))
                '${p.name} ${m.text} ${m.time}',
          ].join('\n'),
        );
      },
    );

    test('X4 the same, and the link is gone before she can ask: it is back '
        '3 s later. Bob has the message as sent when it reached him, and '
        'writes in between: one order on both phones', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      final held = holdPost(d, Label.message);
      final first = outcome(() => d.client!.send(c, 'give it?'));
      await held.there;
      await b.client!.refreshKeys(b.realKeys.conversation(c.id));
      d.wire.failCommitReads = true;
      held.go();
      await first;
      await b.client!.send(b.realKeys.conversation(c.id), 'hello?');
      await Future<void>.delayed(const Duration(seconds: 3));
      d.wire.failCommitReads = false;
      await until(() => d.client!.unsent(c.id).isEmpty);
      await finish(b.client!);
      await finish(d.client!);
      List<String> order(Client cl) => [
        for (final m in cl.messages(c.id)) m.text,
      ];
      expect(
        order(d.client!),
        order(b.client!),
        reason: [
          for (final p in [d, b])
            for (final m in p.client!.messages(c.id))
              '${p.name} ${m.text} ${m.time}',
        ].join('\n'),
      );
    });

    test('X8 a message written with no link goes an hour (here 6 s) later; '
        'the server answers when it stored it, and then the link fails '
        'before she can ask about key changes. She gives up on it, and '
        'Bob\'s tick comes. The plan, "When a message is due": a sent '
        "message's time is the stored time the server gives: it stands "
        'after what he wrote in between, as it does on his phone', () async {
      final (d, b, c) = await pair();
      d.wire.failPosts = true;
      await outcome(() => d.client!.send(c, 'late'));
      await Future<void>.delayed(const Duration(seconds: 3));
      await b.client!.send(b.realKeys.conversation(c.id), 'between');
      await Future<void>.delayed(const Duration(seconds: 3));
      await d.client!.collect();
      await settle(d.client!);
      await d.client!.resendOutbox();
      d.wire.failPosts = false;
      d.wire.gate = (_, code) async {
        if (code == Label.message.code) {
          d.wire
            ..gate = null
            ..failCommitReads = true;
        }
      };
      await d.client!.resendOutbox();
      b.wire.failOtherPosts = true;
      await b.client!.collect();
      await settle(b.client!);
      expect(b.got, ['one', 'late'], reason: 'the harness: ${told(d)}');
      final gave = await outcome(
        () => d.client!.discard(d.client!.unsent(c.id).single),
      );
      expect(gave, true, reason: told(d));
      d.wire.failCommitReads = false;
      b.wire.failOtherPosts = false;
      await finish(b.client!);
      await finish(d.client!);
      List<String> order(Client cl) => [
        for (final m in cl.messages(c.id)) m.text,
      ];
      expect(order(b.client!), ['late', 'between', 'one']);
      expect(
        order(d.client!),
        order(b.client!),
        reason: [
          for (final p in [d, b])
            for (final m in p.client!.messages(c.id))
              '${p.name} ${m.text} ${m.time}',
        ].join('\n'),
      );
    });

    for (final what in ['gives up', 'closes the app']) {
      test('X5 a key change got in front of her message and she $what as it '
          'is being sent again. No hang; in the end her phone shows as sent '
          'exactly what Bob has', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final held = holdPost(d, Label.message);
        final hers = outcome(() => d.client!.send(c, 'two'));
        await held.there;
        await b.client!.refreshKeys(b.realKeys.conversation(c.id));
        held.go();
        await until(() => d.count('crossed-key-change') > 0);
        final w = Stopwatch()..start();
        if (what == 'gives up') {
          final u = d.client!.unsent(c.id);
          if (u.isNotEmpty) {
            await outcome(() => d.client!.discard(u.single));
          }
        } else {
          await d.client!.close();
        }
        await hers;
        expect(w.elapsed, lessThan(const Duration(seconds: 15)));
        if (what != 'gives up') {
          d.client = null;
          await d.start();
        }
        await until(() => d.client!.unsent(c.id).isEmpty);
        await finish(b.client!);
        await finish(d.client!);
        final sent = [
          for (final m in d.client!.messages(c.id)) m.text,
        ].reversed;
        expect(sent, b.got, reason: told(d));
      });
    }

    test('X6 random and all at once, over a link that takes 0 to 60 ms: both '
        'write, lose answers, change keys, give up, read and restart, none '
        'waiting for the one before. In the end each has what the other '
        'shows as sent, once, delivered, and no row is left but for a '
        'message a key change got in front of and its writer then gave '
        'up', () async {
      final bad = <String>[];
      var next = 0;
      var crossed = 0;
      Future<void> round(int seed) async {
        final r = Random(4700 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final (d, b, c) = await pair(
          base: s.base,
          retry: quick,
          peerRetry: quick,
        );
        void slow() {
          for (final p in [d, b]) {
            p.link.delay = () => Duration(milliseconds: r.nextInt(60));
          }
        }

        slow();
        final steps = <String>[];
        final gaveUp = {d: 0, b: 0};
        final running = <Future<Object>>[];
        for (var i = 0; i < 40; i++) {
          final p = r.nextBool() ? d : b;
          final cl = p.client!;
          final chat = p.realKeys.conversation(c.id);
          await Future<void>.delayed(Duration(milliseconds: r.nextInt(50)));
          switch (r.nextInt(12)) {
            case 0 || 1 || 2 || 3 || 4:
              steps.add('${p.name} sends m$i');
              if (r.nextInt(5) == 0) {
                p.wire.loseNextPostAnswer = true;
              }
              running.add(outcome(() => cl.send(chat, 'm$i')));
            case 5:
              final u = cl.unsent(c.id);
              if (u.isNotEmpty) {
                final one = u[r.nextInt(u.length)];
                steps.add('${p.name} gives up ${one.text}');
                running.add(
                  outcome(() => cl.discard(one)).then((g) {
                    steps.add('gave up ${one.text}: $g');
                    if (g == true) {
                      gaveUp[p] = gaveUp[p]! + 1;
                    }
                    return g;
                  }),
                );
              }
            case 6 || 7:
              steps.add('${p.name} collects');
              running.add(outcome(cl.collect));
            case 8 || 9 || 10:
              steps.add('${p.name} changes key');
              running.add(outcome(() => cl.refreshKeys(chat)));
            case 11:
              if (r.nextInt(3) == 0) {
                steps.add('${p.name} restarts');
                await Future.wait(running).timeout(
                  const Duration(seconds: 60),
                );
                await p.restart();
                slow();
              }
          }
        }
        try {
          await Future.wait(running).timeout(const Duration(seconds: 60));
        } on TimeoutException {
          bad.add('seed $seed: hung\n${steps.join('; ')}');
        }
        for (final p in [d, b]) {
          p.wire.loseNextPostAnswer = false;
        }
        for (var i = 0; i < 3; i++) {
          await finish(d.client!, times: 2);
          await finish(b.client!, times: 2);
        }
        await until(
          () =>
              d.client!.unsent(c.id).isEmpty && b.client!.unsent(c.id).isEmpty,
          most: const Duration(seconds: 20),
        );
        for (var i = 0; i < 2; i++) {
          await finish(d.client!);
          await finish(b.client!);
        }
        crossed += d.count('crossed-key-change');
        crossed += b.count('crossed-key-change');
        for (final (p, q) in [(d, b), (b, d)]) {
          final sent = [
            for (final m in p.client!.messages(c.id, limit: 200))
              if (m.outgoing) m.text,
          ]..sort();
          final had = [...q.got]..sort();
          final rows = [
            for (final m in p.client!.messages(c.id, limit: 200)) m.unreadable,
          ].fold(0, (n, u) => n + u);
          if ('$sent' != '$had' ||
              p.client!.unsent(c.id).isNotEmpty ||
              rows > gaveUp[q]! ||
              p.client!
                  .messages(c.id, limit: 200)
                  .any((m) => m.outgoing && m.ticks[q.name] != 1)) {
            bad.add(
              'seed $seed: ${p.name} sent $sent\n  the other has $had\n  '
              'unsent ${p.client!.unsent(c.id).length}, rows ${p.told}\n  '
              '${steps.join('; ')}\n  ${told(p)}\n  OTHER ${told(q)}',
            );
          }
        }
        await end([d, b]);
        await s.stop();
        servers.remove(s);
      }

      await round(next++);
      await Future.wait([
        for (var w = 0; w < 4; w++)
          () async {
            while (next < 120) {
              await round(next++);
            }
          }(),
      ]);
      // ignore: avoid_print
      print('X6: 120 seeds, $crossed crossings, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);
  });

  group('wake-ups', () {
    test('L1 his app listens; the link goes, and the app, back on the screen, '
        'asks to listen again, which fails; the link comes back. '
        'Client._wantWakeups: "Whether the app asked for wake-ups '
        '([listen]): kept through a dropped socket ... so they come back": '
        'a message reaches him with nothing asked', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      await b.client!.listen();
      await d.client!.send(c, 'two');
      expect(await until(() => b.got.contains('two')), isNotNull);
      b.wire.failAll = true;
      expect(await outcome(b.client!.listen), isA<MailboxError>());
      b.wire.failAll = false;
      await d.client!.send(c, 'three');
      expect(
        await until(() => b.got.contains('three')),
        isNotNull,
        reason: told(b),
      );
    });

    test('L2 his sign-in is refused as the app asks to listen; he is let in '
        'again, and the app calls resume(). Client.resume: "Starts again '
        'after a sign-in refusal"; "Wake-ups the refusal stopped come back '
        'too": a message reaches him', () async {
      final (d, b, c) = await pair(
        retry: quick,
        peerRetry: quick,
        setUp: (d, b) => b.signIn = true,
      );
      b.refused = true;
      expect(await outcome(b.client!.listen), isA<MailboxSignInError>());
      b.refused = false;
      await b.client!.resume();
      await d.client!.send(c, 'two');
      expect(
        await until(() => b.got.contains('two')),
        isNotNull,
        reason: told(b),
      );
    });

    test('L3 his sign-in is refused, and meanwhile the network changes under '
        'the open connection, so it dies and is noticed (the plan, '
        'forty-fifth, 1); he is let in again after that. As L2', () async {
      final router = await Router.start(server.base.port);
      addTearDown(router.stop);
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone', base: router.base, retry: quick)
        ..signIn = true;
      await d.start();
      await b.start();
      await b.client!.listen();
      final c = await d.client!.open(b.name);
      expect(await until(() => b.count('joined') > 0), isNotNull);
      b.refused = true;
      await d.client!.send(c, 'two');
      expect(await until(() => b.client!.signInRefused), isNotNull);
      router.forget();
      expect(
        await until(
          () => b.count('wake-up-closed') > 0,
          most: const Duration(seconds: 100),
        ),
        isNotNull,
        reason: told(b),
      );
      await Future<void>.delayed(const Duration(seconds: 1));
      b.refused = false;
      await b.client!.resume();
      expect(await until(() => b.got.contains('two')), isNotNull);
      expect(await until(() => b.count('listening') > 1), isNotNull);
      await d.client!.send(c, 'three');
      expect(
        await until(() => b.got.contains('three')),
        isNotNull,
        reason: told(b),
      );
    }, timeout: long);
  });

  group('what is left running', () {
    test('U2 Bob wrote to her, and his Device is then removed for good; her '
        'delivered tick cannot go. The plan (forty-third, B2) spaced the '
        'tries of a chat that can never be rejoined, "as the sends are", '
        'each wait twice the last: from the tenth second to the twentieth '
        'her phone makes at most 20 requests (200 ms retry)', () async {
      final (d, b, _) = await pair(retry: quick);
      await b.client!.send(b.realKeys.conversations().single, 'hi');
      await http.delete(server.base.resolve('Device/${b.client!.device}'));
      await d.client!.collect();
      expect(d.got, ['hi']);
      await Future<void>.delayed(const Duration(seconds: 10));
      d.wire.requests = 0;
      await Future<void>.delayed(const Duration(seconds: 10));
      // ignore: avoid_print
      print('U2: ${d.wire.requests} requests in 10 s');
      expect(d.wire.requests, lessThanOrEqualTo(20), reason: 'requests');
    });
  });

  group('a slow link', () {
    test('S1 a hundred messages of 1,500 letters wait for Bob, who is on P1 '
        '(docs/NETWORK-CONDITIONS.md: rural 2G, 50 kbit/s; here ten times '
        'that, with a tenth of the 30 s a request may take). Each alone '
        'would be there in a fraction of it. Client.collectRetry: "tries '
        'again": he has them in the end', () async {
      final (d, b, c) = await pair(
        retry: quick,
        setUp: (d, b) => b
          ..requestTimeout = const Duration(seconds: 3)
          ..retry = quick,
      );
      for (var i = 0; i < 100; i++) {
        await d.client!.send(c, '$i ${'x' * 1500}');
      }
      await b.client!.listen();
      b.link.bytesPerSecond = 62500;
      // One more, whose wake-up starts the collect.
      await d.client!.send(c, 'last');
      await until(
        () => b.got.length == 102,
        most: const Duration(seconds: 60),
      );
      // ignore: avoid_print
      print(
        'S1: ${b.got.length - 1} of 101; largest answer ${b.link.largest} B; '
        '${b.wire.collectReads} collect reads',
      );
      expect(b.got, hasLength(102), reason: told(b));
    }, timeout: long);

    test(
      'S2 one message of 200,000 letters waits for Bob on that link, and '
      "then Carol's 'hello'. The plan (thirty-fifth, in _collectNow): one "
      "conversation must not stop every other's messages: he has hers",
      () async {
        final (d, b, c) = await pair(
          retry: quick,
          setUp: (d, b) => b
            ..requestTimeout = const Duration(seconds: 3)
            ..retry = quick,
        );
        final a = phone('carol-phone', retry: quick);
        await a.start();
        final ac = await a.client!.open(b.name);
        await finish(b.client!);
        await d.client!.send(c, 'x' * 200000);
        await b.client!.listen();
        b.link.bytesPerSecond = 62500;
        await a.client!.send(ac, 'hello');
        await until(
          () => b.got.contains('hello'),
          most: const Duration(seconds: 60),
        );
        expect(b.got, contains('hello'), reason: told(b));
      },
      timeout: long,
    );

    test('S3 she sends one of 200,000 letters over that link: it takes longer '
        'than a request may be silent, and goes. Added with the fix', () async {
      final (d, b, c) = await pair(
        retry: quick,
        setUp: (d, b) => d
          ..requestTimeout = const Duration(seconds: 3)
          ..retry = quick,
      );
      d.link.bytesPerSecond = 62500;
      final w = Stopwatch()..start();
      await outcome(() => d.client!.send(c, 'x' * 200000));
      expect(w.elapsed, greaterThan(const Duration(seconds: 3)));
      expect(d.client!.unsent(c.id), isEmpty, reason: told(d));
      await finish(b.client!);
      expect(b.got.last, hasLength(200000));
    }, timeout: long);

    test('S4 a link that goes silent half way through an answer: the request '
        'is given up after the limit, and he has the message when it is '
        'back. Added with the fix', () async {
      final (d, b, c) = await pair(
        retry: quick,
        setUp: (d, b) => b
          ..requestTimeout = const Duration(seconds: 1)
          ..retry = quick,
      );
      await d.client!.send(c, 'two');
      // 1,400 B every 7 s.
      b.link.bytesPerSecond = 200;
      final w = Stopwatch()..start();
      expect(await outcome(b.client!.collect), isA<MailboxError>());
      expect(w.elapsed, lessThan(const Duration(seconds: 6)));
      b.link.bytesPerSecond = null;
      await b.client!.collect();
      expect(b.got, ['one', 'two']);
    });
  });

  group('a clock that was wrong', () {
    for (final days in [100, -100]) {
      test("K1 Dana's phone was $days days off as she opened the chat, and is "
          'right since. DECISIONS.md D22: a phone changes its own key once '
          'it is 7 days old: 8 days later it has been changed', () async {
        final (d, _, c) = await pair(
          setUp: (d, b) => d.clockOff = Duration(days: days),
        );
        d.clockOff = Duration.zero;
        await d.restart();
        await finish(d.client!);
        await d.client!.keyChangesSettled;
        final before = await d.realKeys.conversation(c.id).epoch();
        d.clockOff = const Duration(days: 8);
        await d.restart();
        await finish(d.client!);
        await d.client!.keyChangesSettled;
        final after = await d.realKeys.conversation(c.id).epoch();
        expect(
          d.count('refreshed-keys'),
          greaterThan(0),
          reason: 'epoch $before, then $after; ${told(d)}',
        );
      });
    }
  });

  group('names', () {
    for (final (one, other) in [
      ('Dana', 'dana'),
      ('José', 'Jose'),
      ('straße', 'strasse'),
      // The same letters composed and decomposed (Unicode NFC, NFD).
      ('Jos\u00e9', 'Jose\u0301'),
      ('Dana M', 'Dana  M'),
      ('a+b', 'a b'),
      ('50%', '50%25'),
      ('a&b', 'a'),
    ]) {
      test('N1 "$one" and "$other" are two people. mailbox.dart, _nameValue: '
          'a phone given "the Device of another" "took its messages off the '
          'server": each has a Device of its own, and Carol reaches the one '
          'she asked for', () async {
        final p = phone(one);
        final q = phone(other);
        await p.start();
        await q.start();
        expect(p.client!.device, isNot(q.client!.device));
        final a = phone('carol-phone');
        await a.start();
        final to = await a.client!.open(other);
        await a.client!.send(to, 'for the second');
        await finish(q.client!);
        await finish(p.client!);
        expect(
          [q.got, p.got],
          [
            ['for the second'],
            isEmpty,
          ],
        );
      });
    }
  });

  group('too large', () {
    for (final restart in [false, true]) {
      test('D1 a message too large (17 MB) is refused, and she gives up on it '
          '${restart ? 'after starting the app again with no link' : 'at '
                    'once, before the phone has tried it again'}. The plan '
          '(forty-sixth, 4): "It never arrived, so it is not '
          'kept"', () async {
        final (d, _, c) = await pair();
        final sent = await outcome(
          () => d.client!.send(c, 'x' * (17 * 1024 * 1024)),
        );
        expect(sent, isA<TooLarge>());
        if (restart) {
          await d.restart();
          d.wire.failAll = true;
        }
        Object gave = false;
        for (var i = 0; i < 50 && gave == false; i++) {
          gave = await outcome(
            () => d.client!.discard(d.client!.unsent(c.id).single),
          );
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(gave, true, reason: told(d));
        final kept = d.realHistory.outboxState('client-state')!.length;
        expect(kept, lessThan(100000), reason: 'bytes kept in the state');
      }, timeout: long);
    }
  });

  test('T1 texts a person can write, or paste: each comes as it was sent, '
      'and her own phone shows the same', () async {
    final (d, b, c) = await pair();
    final texts = [
      '',
      ' ',
      '\u0000',
      'a\u0000b',
      '\u{1F469}\u200d\u2695\ufe0f',
      '\u202eevil',
      '"}],{"',
      'line\r\nline\n',
      'x' * 300000,
    ];
    for (final t in texts) {
      await d.client!.send(c, t);
    }
    await finish(b.client!);
    await finish(d.client!);
    expect(b.got.skip(1), texts);
    for (final p in [d, b]) {
      expect(
        [for (final m in p.client!.messages(c.id)) m.text].reversed.skip(1),
        texts,
        reason: p.name,
      );
    }
  });
}
