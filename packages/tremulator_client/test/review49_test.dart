// Forty-ninth fresh review of F01 step 3 (2027-01-01, against fc02e864): new
// tests against what the forty-eighth review's fixes changed (the time a tick
// carries, each conversation's resends and ticks by themselves, close with
// every request hurried) and what waits for what. The harness classes are
// review 37's and 47's, imported; the helpers other reviews' main() keep to
// themselves are repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' show Random;

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'review37_test.dart' hide main;
import 'review47_test.dart' show RPhone;

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review49');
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

  List<String> order(Phone p, Conversation c) => [
    for (final m in p.client!.messages(c.id, limit: 200)) m.text,
  ];

  String times(List<Phone> ps, Conversation c) => [
    for (final p in ps)
      for (final m in p.client!.messages(c.id)) '${p.name} ${m.text} ${m.time}',
  ].join('\n');

  /// What [p] shows, newest first, without the rows for what was not read.
  List<String> said(Phone p, Conversation c) => [
    for (final m in p.client!.messages(c.id, limit: 500))
      if (m.unreadable == 0) m.text,
  ];

  /// Waits for the [ms]th millisecond of a second to come.
  Future<void> atMillisecond(int ms) async {
    final wait = (ms - DateTime.now().millisecond) % 1000;
    await Future<void>.delayed(Duration(milliseconds: wait));
  }

  group('the time a tick carries', () {
    const ruled =
        'The plan (forty-eighth, 6 to 9): "its tick says so, and the sender '
        'shows that time", if "not later than the report"';

    for (final same in [true, false]) {
      test(
        'T1 the answer to her message is lost; he has it at once, and his '
        'tick is on her phone ${same ? 'within the same second' : 'in the '
                  'next second (the control)'}; he answers; then her '
        'phone can send again. $ruled. "When a message is due", Received: '
        '"the Date is cut to whole seconds, so a blob stored earlier in '
        'the second the answer was sent looks up to a second ahead of it"',
        () async {
          final (d, b, c) = await pair(
            retry: const Duration(seconds: 2),
            peerRetry: quick,
          );
          await atMillisecond(300);
          d.wire
            ..loseNextPostAnswer = true
            ..failPostsAfterLoss = true;
          await outcome(() => d.client!.send(c, 'give it?'));
          await b.client!.collect();
          await settle(b.client!);
          expect(b.got.last, 'give it?', reason: 'the harness');
          if (!same) {
            await atMillisecond(50);
          }
          await d.client!.collect();
          final there = DateTime.now().millisecond;
          // ignore: avoid_print
          print('T1: her collect ended at $there ms');
          await b.client!.send(b.realKeys.conversation(c.id), 'yes');
          d.wire.failPosts = false;
          await until(() => d.client!.unsent(c.id).isEmpty);
          await finish(d.client!);
          await finish(b.client!);
          await finish(d.client!);
          expect(order(b, c), ['yes', 'give it?', 'one']);
          expect(order(d, c), order(b, c), reason: times([d, b], c));
        },
      );
    }

    for (final MapEntry(:key, :value) in {
      'each store call fails once': storeFault(isStoreCall),
      'killed at each store call': storeFault(isStoreCall, kill: true),
      'each history call fails after its work': historyFailsAfterWriting(),
      'killed after each history call': historyDiesAfterWriting(),
      'each request fails': wireFault(loseAnswer: false),
      'killed at each answer': wireFault(loseAnswer: true, kill: true),
    }.entries) {
      for (final early in [true, false]) {
        test('T2 ($key) her message had arrived, the answer lost; '
            '${early ? 'his tick is here as it is sent again' : 'it has been '
                      'sent again as his tick comes'}. Both show one order, '
            'and it is delivered, without the app being started anew unless '
            'it died. $ruled', () async {
          final bad = <String>[];
          final n = await eachStep((at, s) async {
            final (d, b, c) = await pair(base: s.base);
            d.wire.loseNextPostAnswer = true;
            await outcome(() => d.client!.send(c, 'two'));
            b.wire.failOtherPosts = !early;
            await b.client!.collect();
            await settle(b.client!);
            if (!early) {
              b.wire.failOtherPosts = false;
              await d.client!.resendOutbox();
              await b.client!.send(b.realKeys.conversation(c.id), 'his');
              await settle(b.client!);
              await finish(b.client!, times: 1);
            } else {
              await b.client!.send(b.realKeys.conversation(c.id), 'his');
            }
            await Future<void>.delayed(const Duration(milliseconds: 1100));
            if (early) {
              // Her message does not go again until the step that is failed.
              d.wire.failOtherPosts = true;
              await d.client!.collect();
              await settle(d.client!);
              await d.client!.lookSettled;
              await Future<void>.delayed(const Duration(milliseconds: 300));
              d.wire.failOtherPosts = false;
              expect(d.client!.unsent(c.id).length, 1, reason: 'the harness');
            }
            final f = await value(d, at, () async {
              if (early) {
                await d.client!.resendOutbox();
              } else {
                await d.client!.collect();
              }
              await settle(d.client!);
            });
            if (d.faults.dead) {
              await d.restart();
            }
            for (var i = 0; i < 2; i++) {
              await finish(d.client!, times: 1);
              await d.client!.resendOutbox();
              await finish(b.client!, times: 1);
            }
            final ticks = [
              for (final m in d.client!.messages(c.id))
                if (m.text == 'two') '${m.ticks}',
            ];
            if ('${said(d, c)}' != '${said(b, c)}' ||
                said(d, c).length != 3 ||
                '$ticks' != '[{bob-phone: 1}]' ||
                d.client!.unsent(c.id).isNotEmpty) {
              bad.add(
                'at $at (${f.hit}): hers ${said(d, c)}, his ${said(b, c)}, '
                'ticks $ticks\n  ${told(d)}',
              );
            }
            await end([d, b]);
            return f.seen;
          });
          // ignore: avoid_print
          print('T2 $key, early $early: $n steps, ${bad.length} bad');
          expect(bad, isEmpty, reason: bad.join('\n'));
        }, timeout: long);
      }
    }

    test('T3 she scrolls back through the chat page by page as his tick moves '
        'a message of hers to an earlier place. Client.messages: "all after '
        '[olderThan]": each message is on one page', () async {
      final (d, b, c) = await pair(peerRetry: quick);
      d.wire.loseNextPostAnswer = true;
      await outcome(() => d.client!.send(c, 'give it?'));
      // His tick does not go for now; what he writes does.
      b.wire.gate = (_, code) async {
        if (code == Label.status.code) {
          throw http.ClientException('link down');
        }
      };
      await b.client!.collect();
      await settle(b.client!);
      for (final t in ['a', 'b', 'c']) {
        await b.client!.send(b.realKeys.conversation(c.id), t);
      }
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await d.client!.collect();
      await until(() => d.client!.unsent(c.id).isEmpty);
      await settle(d.client!);
      final first = d.client!.messages(c.id, limit: 2);
      final moved = <String>[];
      d.client!.moved.listen(
        (e) => moved.add(
          d.client!
              .messages(e.conversation)
              .singleWhere(
                (m) => conversationKey(m.id) == conversationKey(e.messageId),
              )
              .text,
        ),
      );
      b.wire.gate = null;
      await finish(b.client!);
      await finish(d.client!);
      final rest = d.client!.messages(
        c.id,
        limit: 20,
        olderThan: first.last.place,
      );
      // The reviewer's wanted each on one page though the list changed
      // between the two; ruled (the plan, forty-ninth, 6): the app is told
      // that a message moved, and goes by the id.
      expect(moved, ['give it?'], reason: told(d));
      final ids = <String>{};
      final seen = [
        for (final m in first.followedBy(rest))
          if (ids.add(conversationKey(m.id))) m.text,
      ];
      expect(seen.toSet(), {'give it?', 'a', 'b', 'c', 'one'});
      // ignore: avoid_print
      print('T3: page one ${[for (final m in first) m.text]}, all $seen');
      expect(seen.toSet().length, seen.length, reason: '$seen');
    });
  });

  group('given up', () {
    for (final change in [false, true]) {
      test(
        'G1 she gives up on a message that had arrived, and the app is '
        'killed at each store call of that; his tick comes meanwhile'
        '${change ? ', and a key change of his' : ''}. The brief of these '
        'reviews: no hang, and state survives a kill at any store call; '
        'the plan (forty-fifth, 7): a tick for it files it as sent',
        () async {
          final bad = <String>[];
          final n = await eachStep((at, s) async {
            final (d, b, c) = await pair(base: s.base);
            d.wire.loseNextPostAnswer = true;
            await outcome(() => d.client!.send(c, 'two'));
            b.wire.failOtherPosts = true;
            await b.client!.collect();
            await settle(b.client!);
            final u = d.client!.unsent(c.id).single;
            final f = await storeFault(isStoreCall, kill: true)(
              d,
              at,
              () => d.client!.discard(u),
            );
            b.wire.failOtherPosts = false;
            await finish(b.client!, times: 1);
            if (change) {
              await b.client!.refreshKeys(b.realKeys.conversation(c.id));
            }
            await d.restart();
            var hung = false;
            try {
              await d.client!.collect().timeout(const Duration(seconds: 20));
            } on TimeoutException {
              hung = true;
            } on Object {
              // The link's.
            }
            if (!hung) {
              await finish(d.client!, times: 2);
              await finish(b.client!, times: 1);
              await b.client!.send(b.realKeys.conversation(c.id), 'next');
              await finish(d.client!, times: 1);
            }
            if (hung ||
                '${said(d, c)}' != '[next, two, one]' ||
                '${d.got}' != '[next]' ||
                '${b.got}' != '[one, two]') {
              bad.add(
                'at $at (${f.hit}): hung $hung, hers ${said(d, c)}, got '
                '${d.got}, his ${b.got}\n  ${told(d)}',
              );
            }
            await end([d, b]);
            return f.seen;
          });
          // ignore: avoid_print
          print('G1 change $change: $n steps, ${bad.length} bad');
          expect(bad, isEmpty, reason: bad.join('\n'));
        },
        timeout: long,
      );
    }
  });

  // Added with the fixes, for one odd round of review44's I2 (seed 24, once
  // in the whole suite of 2027-01-01: Bob held one chat of two).
  test("I1 Bob's phone gets Carol's invitation while her Device is gone from "
      'the server, and joins it. He taps Start chat before her phone has '
      'registered again, and after. The plan, "One chat for two phones": '
      'the second time he is in the chat she made', () async {
    final a = phone('carol-phone', retry: quick);
    final b = phone('bob-phone', retry: quick);
    await a.start();
    await b.start();
    final ac = await a.client!.open(b.name);
    await http.delete(server.base.resolve('Device/${a.client!.device}'));
    await finish(b.client!);
    // Refused until the fifty-seventh fresh review (V1): its key is now
    // looked for in the Device's history.
    expect(b.count('welcome-refused'), 0, reason: told(b));
    expect(b.count('joined'), 1, reason: told(b));
    expect(
      await outcome(() => b.client!.open(a.name)),
      isA<MailboxError>(),
      reason: told(b),
    );
    await finish(a.client!);
    final bc = await b.client!.open(a.name);
    expect(bc.id, ac.id);
    expect(await bc.members(), hasLength(2));
    await finish(a.client!);
    await a.client!.send(a.realKeys.conversation(ac.id), 'hers');
    await b.client!.send(bc, 'his');
    await finish(a.client!);
    await finish(b.client!);
    expect(
      [a.got, b.got],
      [
        ['his'],
        ['hers'],
      ],
      reason: '${told(a)}\n${told(b)}',
    );
  });

  group('what waits for what', () {
    test('P1 a long message to Bob is on its way, slowly, as her key there '
        'falls due (50 messages, D22); Carol writes twice. The plan '
        '(forty-eighth, 3): one long message must not hold "everybody '
        "else's\": she has Carol's second within 5 s", () async {
      final (d, _, c) = await pair(retry: quick);
      final a = phone('carol-phone', retry: quick);
      await a.start();
      final ac = await a.client!.open(d.name);
      await finish(d.client!);
      for (var i = 0; i < 48; i++) {
        await d.client!.send(c, 'm$i');
      }
      final held = holdPost(d, Label.message);
      final slow = outcome(() => d.client!.send(c, 'x' * 20000));
      await held.there;
      await d.client!.send(c, 'the fiftieth');
      await a.client!.send(ac, 'first');
      unawaited(outcome(d.client!.collect));
      expect(await until(() => d.got.contains('first')), isNotNull);
      await a.client!.send(ac, 'second');
      unawaited(outcome(d.client!.collect));
      final took = await until(() => d.got.contains('second'));
      // ignore: avoid_print
      print('P1: her second after $took; ${told(d)}');
      held.go();
      await slow;
      final after = await until(() => d.got.contains('second'));
      // ignore: avoid_print
      print('P1: after the long one went: $after');
      expect(took, isNotNull, reason: 'not within 10 s');
      expect(took, lessThan(const Duration(seconds: 5)));
    });

    test('P2 her link goes silent with twelve chats open, a collect under '
        'way; she closes the app. The plan (forty-eighth, 4): "`close` waited '
        'out a slow answer, 91 s": once called, the request limit holds. 1 s '
        'here: closed within 6 s', () async {
      final (d, _, _) = await pair(
        retry: quick,
        setUp: (d, b) => d.requestTimeout = const Duration(seconds: 1),
      );
      for (var i = 0; i < 11; i++) {
        final p = phone('peer-$i');
        await p.start();
        await d.client!.open(p.name);
      }
      await finish(d.client!);
      var reads = 0;
      d.wire.gate = (what, _) async {
        if (what != 'GET Communication by recipient' || reads++ > 0) {
          await Future<void>.delayed(const Duration(minutes: 5));
          throw http.ClientException('link down');
        }
      };
      final hers = outcome(d.client!.collect);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final w = Stopwatch()..start();
      await d.client!.close();
      // ignore: avoid_print
      print('P2: close took ${w.elapsed}');
      d.client = null;
      await hers;
      expect(w.elapsed, lessThan(const Duration(seconds: 6)));
    }, timeout: long);

    test('P3 twelve people are each owed a tick and the link goes silent; she '
        'closes the app. As P2', () async {
      final d = phone('dana-phone', retry: quick)
        ..requestTimeout = const Duration(seconds: 1);
      await d.start();
      final peers = <RPhone>[];
      for (var i = 0; i < 12; i++) {
        final p = phone('peer-$i');
        await p.start();
        await p.client!.send(await p.client!.open(d.name), 'hi');
        // Her key packages are made again (Client._look).
        d.wire.gate = (_, code) async {
          if (code == Label.status.code) {
            throw http.ClientException('link down');
          }
        };
        await finish(d.client!, times: 1);
        peers.add(p);
      }
      expect(d.got.length, 12, reason: 'the harness');
      expect(d.client!.ticksWaiting, 12, reason: 'the harness');
      d.wire.gate = (_, _) async {
        await Future<void>.delayed(const Duration(minutes: 5));
        throw http.ClientException('link down');
      };
      unawaited(d.client!.flushTicks());
      final w = Stopwatch()..start();
      await d.client!.close();
      // ignore: avoid_print
      print('P3: close took ${w.elapsed}');
      d.client = null;
      expect(w.elapsed, lessThan(const Duration(seconds: 6)));
    }, timeout: long);

    test('P4 closing leaves no timer behind: Mailbox.close "Releases the HTTP '
        'client", and one left keeps the process, and what it holds, for the '
        'request limit', () async {
      final live = <Timer>{};
      await runZoned(
        () async {
          final m = Mailbox(base: server.base);
          await m.register(deviceName: 'x-phone', publicKey: randomKey());
          m.hurry();
          await m.pending();
          m.close();
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, f) {
            final t = parent.createTimer(zone, duration, f);
            if (duration >= const Duration(seconds: 20)) {
              live.add(t);
            }
            return t;
          },
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final left = live.where((t) => t.isActive).length;
      // ignore: avoid_print
      print('P4: $left timers left');
      expect(left, 0);
    });
  });

  group('closing', () {
    test(
      'C1 she closes the app at each request while she sends, calls, '
      'changes her key and collects, all at once. Client.close: "after any '
      'collect still running"; nothing thrown but a MailboxError, and after '
      'the next start each message is on both phones once, in one order',
      () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          final bobs = b.realKeys.conversation(c.id);
          for (final t in ['x', 'y']) {
            await b.client!.send(bobs, t);
          }
          await b.client!.sendCall(bobs, 'ring');
          final all = <Object>[];
          final f = await alsoAtRequest(() => d.client!.close())(
            d,
            at,
            () async => all.addAll(
              await Future.wait([
                outcome(() => d.client!.send(c, 'p')),
                outcome(d.client!.collect),
                outcome(() => d.client!.refreshKeys(c)),
                outcome(() => d.client!.send(c, 'q')),
                outcome(() => d.client!.sendCall(c, 'offer')),
              ]),
            ),
          );
          await d.restart();
          for (var i = 0; i < 2; i++) {
            await finish(d.client!, times: 1);
            await d.client!.resendOutbox();
            await finish(b.client!, times: 2);
          }
          await finish(d.client!, times: 1);
          final odd = [
            for (final o in all)
              if (o is! MailboxError && o is! KeysError && o is! int)
                if (o is Exception || o is Error) '${o.runtimeType}: $o',
          ];
          final hers = said(d, c);
          // What was kept and not handed on is read from history at start.
          if ('$hers' != '${said(b, c)}' ||
              hers.length != 5 ||
              hers.toSet().length != 5 ||
              d.client!.unsent(c.id).isNotEmpty ||
              rows(d.client!, c).isNotEmpty ||
              rows(b.client!, c).isNotEmpty ||
              odd.isNotEmpty) {
            bad.add(
              'at $at (${f.hit}): hers $hers, his ${said(b, c)}, unsent '
              '${d.client!.unsent(c.id).length}, threw ${f.threw}, odd $odd, '
              'rows ${rows(d.client!, c).length} ${rows(b.client!, c).length}'
              '\n  ${told(d)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('C1: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      },
      timeout: long,
    );
  });

  test(
    'W1 random: his connection drops, the app asks to listen, his Device is '
    'removed, his sign-in is refused for a while, requests fail. '
    'Client.listen: "Holds the wake-up connection open": in the end a '
    'message wakes him within 10 s, and his phone holds one socket',
    () async {
      final bad = <String>[];
      for (var seed = 0; seed < 12; seed++) {
        final r = Random(4950 + seed);
        final sockets = <WebSocket>[];
        final proxy = await _passing(server.base, sockets);
        final d = phone('dana-$seed', retry: quick);
        await d.start();
        final e = phone(
          'erin-$seed',
          base: Uri.parse('http://127.0.0.1:${proxy.port}'),
          retry: quick,
        )..signIn = true;
        await e.start();
        await e.client!.listen();
        final ec = await d.client!.open(e.name);
        await d.client!.send(ec, 'one');
        if (await until(() => e.got.contains('one')) == null) {
          bad.add('seed $seed: the first');
        }
        final steps = <String>[];
        for (var i = 0; i < 14; i++) {
          await Future<void>.delayed(Duration(milliseconds: r.nextInt(400)));
          switch (r.nextInt(7)) {
            case 0 || 1:
              steps.add('drop');
              for (final s in sockets.toList()) {
                unawaited(s.close());
              }
            case 2 || 3:
              steps.add('listen');
              unawaited(outcome(e.client!.listen));
            case 4:
              steps.add('refused ${!e.refused}');
              e.refused = !e.refused;
              if (!e.refused) {
                unawaited(e.client!.resume());
              }
            case 5:
              steps.add('requests fail ${!e.wire.failAll}');
              e.wire.failAll = !e.wire.failAll;
            case _:
              steps.add('Device removed');
              await http.delete(
                server.base.resolve('Device/${e.client!.device}'),
              );
          }
        }
        e.refused = false;
        e.wire.failAll = false;
        unawaited(outcome(e.client!.resume));
        // The longest wait between two tries here: 32 times 200 ms.
        await Future<void>.delayed(const Duration(seconds: 8));
        unawaited(outcome(e.client!.collect));
        await Future<void>.delayed(const Duration(seconds: 2));
        await outcome(() => d.client!.send(ec, 'last'));
        final took = await until(() => e.got.contains('last'));
        final open = sockets
            .where((s) => s.readyState == WebSocket.open)
            .length;
        if (took == null || open != 1 || e.got.length != 2) {
          bad.add(
            'seed $seed: took $took, sockets $open, got ${e.got}\n'
            '  $steps\n  ${told(e)}',
          );
        }
        // ignore: avoid_print
        print('W1 seed $seed: $took, $open sockets');
        await end([d, e]);
        await proxy.close(force: true);
      }
      expect(bad, isEmpty, reason: bad.join('\n'));
    },
    timeout: long,
  );

  test('R1 random: three people write to her and she to them, offline and on, '
      'answers lost, keys changed, apps restarted. In the end each chat has '
      'the same messages in the same order on both phones, each once (the '
      'plan, forty-seventh, 3: "both phones show one order")', () async {
    final bad = <String>[];
    var next = 0;
    Future<void> round(int seed) async {
      final r = Random(4900 + seed);
      final s = await TestServer.start();
      servers.add(s);
      final d = phone('dana-phone', base: s.base, retry: quick);
      await d.start();
      final peers = <RPhone, Conversation>{};
      for (final n in ['bob', 'carol', 'erin']) {
        final p = phone('$n-phone', base: s.base, retry: quick);
        await p.start();
        peers[p] = await d.client!.open(p.name);
        await finish(p.client!, times: 1);
      }
      final all = [d, ...peers.keys];
      void slow() {
        for (final p in all) {
          p.link.delay = () => Duration(milliseconds: r.nextInt(30));
        }
      }

      slow();
      final steps = <String>[];
      final running = <Future<Object>>[];
      for (var i = 0; i < 60; i++) {
        final q = peers.keys.elementAt(r.nextInt(3));
        final c = peers[q]!;
        final p = r.nextBool() ? d : q;
        final cl = p.client!;
        final chat = p.realKeys.conversation(c.id);
        await Future<void>.delayed(Duration(milliseconds: r.nextInt(60)));
        switch (r.nextInt(12)) {
          case < 5:
            final lost = r.nextInt(3) == 0;
            steps.add('${p.name} m$i to ${p == d ? q.name : d.name} $lost');
            if (lost) {
              p.wire.loseNextPostAnswer = true;
            }
            running.add(outcome(() => cl.send(chat, 'm$i')));
          case 5 || 6 || 7:
            steps.add('${p.name} collects');
            running.add(outcome(cl.collect));
          case 8:
            steps.add('${p.name} changes key');
            running.add(outcome(() => cl.refreshKeys(chat)));
          case 9:
            steps.add('${p.name} posts fail or not');
            p.wire.failPosts = !p.wire.failPosts;
          case 10:
            p.wire.failCommitReads = !p.wire.failCommitReads;
          case _:
            if (r.nextInt(3) == 0) {
              steps.add('${p.name} restarts');
              await Future.wait(running).timeout(const Duration(seconds: 60));
              await p.restart();
              slow();
            }
        }
      }
      try {
        await Future.wait(running).timeout(const Duration(seconds: 60));
      } on TimeoutException {
        bad.add('seed $seed: hung');
      }
      for (final p in all) {
        p.wire
          ..loseNextPostAnswer = false
          ..failPosts = false
          ..failCommitReads = false;
      }
      for (var i = 0; i < 4; i++) {
        for (final p in all) {
          await finish(p.client!, times: 2);
        }
        await until(
          () => all.every(
            (p) => peers.values.every((c) => p.client!.unsent(c.id).isEmpty),
          ),
        );
      }
      for (final MapEntry(key: q, value: c) in peers.entries) {
        final hers = said(d, c);
        final his = said(q, c);
        final lost = rows(d.client!, c).length + rows(q.client!, c).length;
        if ('$hers' != '$his' || hers.toSet().length != hers.length) {
          bad.add(
            'seed $seed: hers $hers\n  ${q.name} $his\n'
            '  ${times([d, q], c)}\n  ${steps.join('; ')}',
          );
        }
        if (lost > 0) {
          bad.add('seed $seed: $lost rows with ${q.name}');
        }
      }
      // ignore: avoid_print
      print(
        'R1 seed $seed ended\n'
        '${bad.where((b) => b.startsWith('seed $seed:')).join('\n')}',
      );
      await end(all);
      await s.stop();
      servers.remove(s);
    }

    await round(next++);
    await Future.wait([
      for (var w = 0; w < 4; w++)
        () async {
          while (next < 40) {
            await round(next++);
          }
        }(),
    ]);
    // ignore: avoid_print
    print('R1: 40 seeds, ${bad.length} bad');
    expect(bad, isEmpty, reason: bad.join('\n'));
  }, timeout: long);
}

/// A proxy in front of [to] that passes everything on; the websockets it let
/// through are added to [sockets].
Future<HttpServer> _passing(
  Uri to,
  List<WebSocket> sockets,
) async {
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final client = HttpClient();
  Future<void> handle(HttpRequest q) async {
    if (WebSocketTransformer.isUpgradeRequest(q)) {
      final near = await WebSocketTransformer.upgrade(q);
      final far = await WebSocket.connect('ws://${to.host}:${to.port}/ws');
      sockets.add(near);
      // What comes for a side already closed goes nowhere, as on a dropped
      // link; added to it, it threw out of the test.
      void pass(WebSocket into, Object? m) {
        try {
          into.add(m);
          // What dart:io throws for a closed one; its readyState can still
          // say open then (measured 2027-01-01).
          // ignore: avoid_catching_errors
        } on StateError {
          return;
        }
      }

      near.listen((m) => pass(far, m), onDone: far.close, onError: (_) {});
      far.listen((m) => pass(near, m), onDone: near.close, onError: (_) {});
      return;
    }
    final out = await client.openUrl(
      q.method,
      to.replace(path: q.uri.path, query: q.uri.query),
    );
    q.headers.forEach((name, values) {
      if (name != 'host' && name != 'content-length') {
        out.headers.set(name, values);
      }
    });
    final body = await q.expand((x) => x).toList();
    out
      ..contentLength = body.length
      ..add(body);
    final r = await out.close();
    final back = await r.expand((x) => x).toList();
    q.response.statusCode = r.statusCode;
    for (final name in ['content-type', 'date', 'location', 'etag']) {
      final v = r.headers.value(name);
      if (v != null) {
        q.response.headers.set(name, v);
      }
    }
    q.response
      ..contentLength = back.length
      ..add(back);
    await q.response.close();
  }

  s.listen((q) => unawaited(handle(q).then((_) {}, onError: (_) {})));
  return s;
}
