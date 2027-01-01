// Fifty-first fresh review of F01 step 3 (2027-01-01, against r50-fixes): new
// tests against the fiftieth's fixes (commits put back on a restored server,
// bodies too large, ticks in halves, blobs the server will not delete,
// Subscriptions) and what 46 to 50 did not reach. The harness classes are
// review 37's and 50's, imported; the helpers other reviews' main() keep to
// themselves are repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/src/connect_io.dart' show connectSocket;
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'review37_test.dart' hide main;
import 'review47_test.dart' show SlowLink;
import 'review50_test.dart' show ZPhone;

/// The client between a phone and its wire: answers [QPhone.reply] gives
/// stand in for the server's.
class _Replies extends http.BaseClient {
  _Replies(this._inner, this._p);
  final http.Client _inner;
  final QPhone _p;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final reply = _p.reply?.call(request);
    if (reply == null) {
      return _inner.send(request);
    }
    final body = utf8.encode(reply.$2);
    return http.StreamedResponse(
      Stream.value(body),
      reply.$1,
      contentLength: body.length,
      request: request,
      headers: {'content-type': 'application/fhir+json'},
    );
  }

  @override
  void close() => _inner.close();
}

const _outcome = '{"resourceType":"OperationOutcome"}';

/// The label of a posted Communication.
String? _labelOf(http.BaseRequest r) {
  if (r is! http.Request || r.method != 'POST') {
    return null;
  }
  if (jsonDecode(r.body) case {
    'category': [
      {
        'coding': [{'code': final String c}, ...],
      },
      ...,
    ],
  }) {
    return c;
  }
  return null;
}

/// A [ZPhone] whose websocket can be refused, and whose server's answers a
/// test can write.
class QPhone extends ZPhone {
  QPhone(super.name, super.dir, super.base);

  /// A status and body given in place of the server's answer.
  (int, String)? Function(http.BaseRequest request)? reply;

  /// Called as the websocket is opened; throws to refuse it.
  void Function()? onSocket;

  @override
  Future<Client> start({Duration limit = const Duration(days: 10)}) async {
    faults = Faults();
    wire = TestWire(faults, posted);
    link = SlowLink(wire);
    realKeys = await KeyStore.open(
      dbPath: '${dir.path}/keys.db',
      storageKey: storageKey,
      identity: await identity,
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
        client: _Replies(link, this),
        uptime: uptime,
        requestTimeout: requestTimeout,
        tokens: tokens,
        connectSocket: (u, h) {
          onSocket?.call();
          return connectSocket(u, h);
        },
      ),
      report: log.add,
      collectRetry: retry,
      inviteWait: inviteWait ?? const Duration(seconds: 10),
      bootCount: () => 3,
      limit: limit,
      deviceCheck: deviceCheck,
      drainPage: drainPage,
      keyChangeAfterMessages: keyMessages,
      keyChangeAfter: keyAge,
    );
    c.incoming.listen(
      (m) => (m.label == Label.call ? calls : got).add(m.text),
    );
    c.unreadable.listen((m) => told.add(m.unreadable));
    c.ticks.listen((t) => ticked.add((conversationKey(t.messageId), t.status)));
    onClient?.call(c);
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
    tmp = Directory.systemTemp.createTempSync('review51');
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
  QPhone phone(String name, {Uri? base, Duration retry = quiet}) {
    final p = QPhone(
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
        if (e['epoch'] != null) ' @${e['epoch']}',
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

  Future<(QPhone, QPhone, Conversation)> pair({
    Uri? base,
    Duration retry = quiet,
    Duration peerRetry = quiet,
    void Function(QPhone d, QPhone b)? setUp,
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

  List<String> said(Phone p, Conversation c) => [
    for (final m in p.client!.messages(c.id, limit: 500))
      if (m.unreadable == 0) m.text,
  ];

  Future<void> end(List<Phone> ps) async {
    for (final p in ps) {
      await p.kill();
      p.client = null;
    }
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
      for (var w = 0; w < 5; w++)
        () async {
          while (next < n) {
            await round(next++);
          }
        }(),
    ]);
    return n;
  }

  Future<List<Map<String, Object?>>> held(Uri base, String type) async {
    final r = await http.get(
      base.replace(path: '/$type', queryParameters: {'_count': '400'}),
    );
    return [
      for (final e in ((jsonDecode(r.body) as Map)['entry'] as List?) ?? [])
        (e as Map)['resource'] as Map<String, Object?>,
    ];
  }

  /// Puts the server back to what it held at [backup]: what came since is
  /// gone, and what went since is there again.
  Future<void> putBack(Uri base, List<Map<String, Object?>> backup) async {
    final now = await held(base, 'Communication');
    final then = {for (final r in backup) r['id']};
    final there = {for (final r in now) r['id']};
    for (final r in now) {
      if (!then.contains(r['id'])) {
        final a = await http.delete(base.resolve('Communication/${r['id']}'));
        expect(a.statusCode, anyOf(200, 204), reason: 'the harness');
      }
    }
    for (final r in backup) {
      if (!there.contains(r['id'])) {
        final a = await http.put(
          base.resolve('Communication/${r['id']}'),
          headers: {'content-type': 'application/fhir+json'},
          body: jsonEncode(r),
        );
        expect(a.statusCode, anyOf(200, 201), reason: 'the harness');
      }
    }
  }

  Future<int> subscriptions() async {
    final r = await http.get(
      server.base.replace(
        path: '/Subscription',
        queryParameters: {'_summary': 'count'},
      ),
    );
    return (jsonDecode(r.body) as Map)['total'] as int;
  }

  group('Subscriptions', () {
    test('W1 the link goes as his app opens its wake-up connection, the '
        'Subscription just made, ten times over the day; each time it comes '
        'back. The one in use is the only one left (the plan, fiftieth, 11: '
        '"Their ids are kept and removed at the next listen")', () async {
      final b = phone('bob-phone');
      await b.start();
      for (var i = 0; i < 10; i++) {
        b.onSocket = () {
          b.wire.failAll = true;
          throw const SocketException('link down');
        };
        expect(await outcome(b.client!.listen), isA<MailboxError>());
        b.wire.failAll = false;
        b.onSocket = null;
      }
      await b.client!.listen();
      await until(() => false, most: const Duration(seconds: 1));
      await b.client!.listen();
      await until(() => false, most: const Duration(seconds: 1));
      expect(await subscriptions(), 1);
    });

    test('W2 the app is closed at each request of listen(), the link up; '
        'started again it listens. Only the one in use is left (the plan, '
        'fiftieth, 11: "close removes its own")', () async {
      final bad = <String>[];
      final b = phone('bob-phone');
      await b.start();
      for (var at = 0; at < 6; at++) {
        final f = await alsoAtRequest(() => b.client!.close())(
          b,
          at,
          () => b.client!.listen(),
        );
        await b.restart();
        await b.client!.listen();
        await until(() => false, most: const Duration(seconds: 1));
        final n = await subscriptions();
        if (n != 1) {
          bad.add('at $at (${f.hit}): $n');
        }
      }
      expect(bad, isEmpty, reason: bad.join('\n'));
    });

    test('W2b the app is closed just after listen() was called, not waited '
        'for, at moments 0 to 60 ms on; ten times', () async {
      final b = phone('bob-phone');
      for (var i = 0; i < 10; i++) {
        await b.start();
        unawaited(outcome(b.client!.listen));
        await Future<void>.delayed(Duration(milliseconds: 6 * i));
        await b.client!.close();
        await b.realHistory.close();
      }
      await b.start();
      await b.client!.listen();
      await until(() => false, most: const Duration(seconds: 1));
      expect(await subscriptions(), 1);
    });

    test('W3 three old Subscriptions, slow to delete; the app listens twice '
        'and closes as they go. Nothing is thrown with nobody to catch it, '
        'and the next start leaves one', () async {
      final b = phone('bob-phone');
      for (var i = 0; i < 3; i++) {
        await b.start();
        await b.client!.listen();
        await b.kill();
      }
      await b.start();
      b.wire.gate = (what, _) async {
        if (what.startsWith('DELETE')) {
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
      };
      await b.client!.listen();
      await b.client!.listen();
      await b.client!.close();
      await Future<void>.delayed(const Duration(seconds: 3));
      await b.start();
      await b.client!.listen();
      await until(() => false, most: const Duration(seconds: 1));
      expect(await subscriptions(), 1);
      await b.client!.close();
      b.client = null;
      expect(await subscriptions(), 0);
    });

    test('W5 his sign-in is refused as he listens, and his wake-up socket '
        'drops; let in again he resumes. He is woken, by one Subscription, '
        'the only one (Client.resume: "Wake-ups the refusal stopped come '
        'back too")', () async {
      var refuse = false;
      final (d, b, c) = await pair(
        peerRetry: quick,
        setUp: (d, b) => b.tokens = ({required fresh}) async {
          if (refuse) {
            throw const TokenRefused('signed out');
          }
          return 'a token';
        },
      );
      await b.client!.listen();
      for (var i = 0; i < 3; i++) {
        refuse = true;
        await outcome(b.client!.collect);
        await outcome(b.client!.listen);
        refuse = false;
        await b.client!.resume();
        await until(() => b.count('listening') == i + 2);
        await until(() => false, most: const Duration(seconds: 1));
      }
      await d.client!.send(c, 'two');
      await until(() => b.got.length == 2);
      expect(b.got, ['one', 'two'], reason: told(b));
      expect(await subscriptions(), 1);
    });

    test('W4 the link goes silent and the app, listening, is closed: within '
        'its limit of 1 s and the 5 s a websocket may take (the plan, '
        'forty-ninth, 4)', () async {
      final (_, b, _) = await pair(
        peerRetry: quick,
        setUp: (d, b) => b.requestTimeout = const Duration(seconds: 1),
      );
      await b.client!.listen();
      b.wire.gate = (_, _) => Completer<void>().future;
      unawaited(outcome(b.client!.collect));
      final w = Stopwatch()..start();
      await b.client!.close();
      // ignore: avoid_print
      print('W4: ${w.elapsed}');
      expect(w.elapsed, lessThan(const Duration(seconds: 8)));
    });
  });

  group('too large', () {
    test('G1 her message was refused as too large; the limit is raised and '
        'it goes, the answer lost, and the app is killed. Started with no '
        'link, she gives up on it. He has read it: his tick brings it back '
        'as sent (the plan, forty-fifth, 7: "comes back as sent when a tick '
        'for it does")', () async {
      final (d, b, c) = await pair();
      d.reply = (r) =>
          _labelOf(r) == Label.message.code ? (413, _outcome) : null;
      expect(
        await outcome(() => d.client!.send(c, 'two')),
        isA<TooLarge>(),
        reason: 'the harness',
      );
      await d.restart();
      await until(() => d.count('resend-refused') > 0);
      await d.kill();
      // The limit is raised.
      d.reply = null;
      await d.start();
      d.wire.gate = (_, code) async {
        if (code == Label.message.code) {
          d.wire.loseNextPostAnswer = true;
          d.wire.failPostsAfterLoss = true;
        }
      };
      await outcome(() => d.client!.resendOutbox());
      await until(() => d.count('resend-failed') > 0);
      await d.kill();
      await finish(b.client!);
      expect(b.got, ['one', 'two'], reason: 'the harness');
      d.reply = (_) => throw const SocketException('link down');
      await d.start();
      await outcome(() => d.client!.collect());
      final u = d.client!.unsent(c.id);
      expect(u.length, 1, reason: 'the harness');
      expect(await d.client!.discard(u.first), isTrue, reason: 'the harness');
      d.reply = null;
      await finish(d.client!);
      await finish(b.client!);
      await finish(d.client!);
      expect(said(d, c), said(b, c), reason: told(d));
    });

    for (final what in [413, 403]) {
      test('O1 ($what) the server never takes the first change of the chat '
          'Dana starts with Bob; Bob starts one with her, which it takes. '
          'Carol, in another chat, writes to Dana. Dana has it. The plan '
          '(thirty-fifth): one conversation that fails must not stop "every '
          "other conversation's messages for good\"", () async {
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone', retry: quick);
        final a = phone('carol-phone', retry: quick);
        for (final p in [d, b, a]) {
          await p.start();
        }
        final ac = await a.client!.open(d.name);
        await finish(d.client!);
        d.reply = (r) =>
            _labelOf(r) == Label.commit.code ? (what, _outcome) : null;
        final hers = await outcome(() => d.client!.open(b.name));
        final bc = await outcome(() => b.client!.open(d.name));
        expect(bc, isA<Conversation>(), reason: 'the harness');
        await finish(d.client!);
        await a.client!.send(ac, 'from carol');
        await finish(d.client!);
        await until(() => d.got.isNotEmpty, most: const Duration(seconds: 5));
        await b.client!.send(bc as Conversation, 'from bob');
        await finish(d.client!);
        await until(
          () => d.got.length == 2,
          most: const Duration(seconds: 5),
        );
        expect(d.got, ['from carol', 'from bob'], reason: '$hers; ${told(d)}');
      });
    }

    for (final what in [413, 403]) {
      test('O2 ($what) the server never takes the invitation of the chat Dana '
          'starts. Bob taps Start chat too and joins without it (the plan: '
          '"joined from the snapshot"), and writes. Dana has it, and what '
          'she writes goes', () async {
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone', retry: quick);
        await d.start();
        await b.start();
        d.reply = (r) =>
            _labelOf(r) == Label.welcome.code ? (what, _outcome) : null;
        final c = await d.client!.open(b.name);
        final his = await outcome(() => b.client!.open(d.name));
        expect(his, isA<Conversation>(), reason: 'the harness');
        final sent = await outcome(
          () => b.client!.send(his as Conversation, 'his'),
        );
        expect(sent, isA<Uint8List>(), reason: 'the harness');
        await finish(d.client!);
        await until(() => d.got.isNotEmpty, most: const Duration(seconds: 5));
        final hers = await outcome(() => d.client!.send(c, 'hers'));
        await until(() => d.client!.unsent(c.id).isEmpty);
        await finish(b.client!);
        expect(
          [d.got, b.got],
          [
            ['his'],
            ['hers'],
          ],
          reason: '$hers; ${told(d)}',
        );
      });
    }

    for (final MapEntry(:key, :value) in {
      'each store call fails once': storeFault(isStoreCall),
      'killed at each store call': storeFault(isStoreCall, kill: true),
      'killed at each request': wireFault(loseAnswer: false, kill: true),
      'killed, each answer lost': wireFault(loseAnswer: true, kill: true),
    }.entries) {
      test('K1 ($key) her key change was taken and its answer lost, and the '
          'server then takes no change any more (413), while she writes. '
          'Both go on, each message once (Client.refreshKeys)', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          d.wire.gate = (_, code) async {
            if (code == Label.commit.code) {
              d.wire.loseNextPostAnswer = true;
            }
          };
          await outcome(() => d.client!.refreshKeys(c));
          d.wire.gate = null;
          d.reply = (r) =>
              _labelOf(r) == Label.commit.code ? (413, _outcome) : null;
          await outcome(
            () => b.client!.send(b.realKeys.conversation(c.id), 'his'),
          );
          final f = await value(d, at, () async {
            await outcome(() => d.client!.send(c, 'two'));
          });
          if (d.faults.dead) {
            await d.restart();
          }
          await finish(d.client!, times: 2);
          await outcome(
            () => d.client!.send(d.realKeys.conversation(c.id), 'three'),
          );
          await until(() => d.client!.unsent(c.id).isEmpty);
          await finish(b.client!, times: 2);
          await outcome(
            () => b.client!.send(b.realKeys.conversation(c.id), 'his 2'),
          );
          await finish(d.client!, times: 2);
          const wantB = '[one, two, three]';
          if ('${b.got}' != wantB && '${b.got}' != '[one, three]' ||
              (!b.got.contains('two') && said(d, c).contains('two')) ||
              said(d, c).where((t) => t.startsWith('his')).length != 2 ||
              d.got.toSet().length != d.got.length ||
              rows(d.client!, c).isNotEmpty ||
              rows(b.client!, c).isNotEmpty) {
            bad.add(
              'at $at (${f.hit}): his ${b.got}, hers ${said(d, c)}\n'
              '  ${told(d)}\n  ${told(b)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('K1 $key: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('ticks in halves', () {
    test('H1 his report of delivered and read for her messages is taken, the '
        'answer lost, and is then refused as too large (413). No message '
        'goes back from read to delivered on her phone (the plan, D9: a '
        'status goes back only when he says so)', () async {
      final (d, b, c) = await pair(peerRetry: quick);
      b.wire.failOtherPosts = true;
      // A report of its own, tried and waiting: what follows goes in the
      // next, delivered and read together.
      await d.client!.send(c, 'first');
      await finish(b.client!, times: 1);
      final ids = <Uint8List>[
        for (var i = 0; i < 10; i++) await d.client!.send(c, 'm$i'),
      ];
      await finish(b.client!, times: 1);
      await b.client!.markSeen(b.realKeys.conversation(c.id), ids);
      await settle(b.client!);
      b.wire.failOtherPosts = false;
      var first = true;
      final sizes = <int>[];
      b.reply = (r) {
        if (_labelOf(r) != Label.status.code) {
          return null;
        }
        final size = (r as http.Request).body.length;
        sizes.add(size);
        if (first && size > 1500) {
          first = false;
          b.wire.loseNextPostAnswer = true;
          return null;
        }
        return size > 1500 ? (413, _outcome) : null;
      };
      await until(() => b.client!.ticksWaiting == 0);
      await finish(d.client!);
      final back = <String>[];
      for (final id in ids) {
        final seen = [
          for (final (m, s) in d.ticked)
            if (m == conversationKey(id)) s,
        ];
        if ('$seen' != '[1, 2]' && '$seen' != '[2]') {
          back.add('$seen');
        }
      }
      // ignore: avoid_print
      print('H1: split ${b.count('ticks-split')}, $sizes, $back');
      expect(b.count('ticks-split'), greaterThan(0), reason: 'the harness');
      expect(back, isEmpty, reason: told(b));
    });

    for (final MapEntry(:key, :value) in {
      'killed at each store call': storeFault(isStoreCall, kill: true),
      'killed at each request': wireFault(loseAnswer: false, kill: true),
      'killed, each answer lost': wireFault(loseAnswer: true, kill: true),
      'each answer lost': wireFault(loseAnswer: true),
    }.entries) {
      test('H2 ($key) as his report of 16 is sent in halves. Each of her '
          'messages ends read, the next one too (the plan: "No tick is '
          'lost")', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base, peerRetry: quick);
          b.wire.failOtherPosts = true;
          final ids = <Uint8List>[
            for (var i = 0; i < 8; i++) await d.client!.send(c, 'm$i'),
          ];
          await finish(b.client!, times: 1);
          final bc = b.realKeys.conversation(c.id);
          await b.client!.markSeen(bc, ids);
          await settle(b.client!);
          b.wire.failOtherPosts = false;
          b.reply = (r) =>
              _labelOf(r) == Label.status.code &&
                  (r as http.Request).body.length > 1300
              ? (413, _outcome)
              : null;
          final f = await value(b, at, () async {
            await b.client!.flushTicks();
          });
          if (b.faults.dead) {
            await b.restart();
          }
          await finish(b.client!, times: 1);
          await until(() => b.client!.ticksWaiting == 0);
          await finish(d.client!, times: 2);
          final got = {
            for (final m in d.client!.messages(c.id))
              if (m.text.startsWith('m')) m.text: m.ticks['bob-phone'],
          };
          if (got.length != 8 || got.values.any((t) => t != 2)) {
            bad.add('at $at (${f.hit}): $got\n  ${told(b)}');
          }
          if (at == null) {
            expect(b.count('ticks-split'), greaterThan(0), reason: told(b));
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('H2 $key: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('what the server answers', () {
    for (final status in [401, 403, 404, 409, 429, 500, 503]) {
      test('E1 ($status) the server deletes nothing of his for three starts '
          'of his app: an invitation, a message, a call, a tick, an unread '
          'blob. Each is shown once; once it deletes again nothing is left '
          '(the plan, fiftieth, 8: "the blob left until it is next '
          'read")', () async {
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone', retry: quick);
        await d.start();
        await b.start();
        b.reply = (r) => r.method == 'DELETE' ? (status, _outcome) : null;
        final c = await d.client!.open(b.name);
        await outcome(b.client!.collect);
        await until(() => b.count('joined') > 0);
        await d.client!.send(c, 'one');
        await d.client!.sendCall(c, 'ring');
        await finish(b.client!, times: 2);
        await until(
          () => b.got.isNotEmpty && b.calls.isNotEmpty,
          most: const Duration(seconds: 5),
        );
        final his = await outcome(
          () => b.client!.send(b.realKeys.conversation(c.id), 'his'),
        );
        await finish(d.client!);
        for (var i = 0; i < 3; i++) {
          await b.restart();
          await finish(b.client!);
        }
        await d.client!.send(c, 'two');
        await d.client!.refreshKeys(c);
        await d.client!.send(c, 'three');
        await finish(b.client!);
        await until(
          () => b.got.length > 2,
          most: const Duration(seconds: 5),
        );
        b.reply = null;
        await finish(b.client!);
        await finish(d.client!);
        await finish(b.client!);
        expect(
          [b.got, b.calls, d.got, rows(b.client!, c).length],
          [
            ['one', 'two', 'three'],
            ['ring'],
            ['his'],
            0,
          ],
          reason: '$his; ${told(b)}',
        );
        expect(await b.client!.mailbox.pending(), 0);
        expect(b.client!.messages(c.id).last.ticks, isEmpty);
        expect(
          b.client!.messages(c.id).where((m) => m.text == 'his').single.ticks,
          {'dana-phone': 1},
        );
      });
    }

    for (final status in [403, 500]) {
      test('E2 ($status) the server answers so each time his phone reads the '
          'Device of Mallory, who sent him an invitation. Dana, in another '
          'chat, writes. He has it (the plan, thirty-seventh, D1: such an '
          'answer must not stop every collect for good)', () async {
        final (d, b, c) = await pair(peerRetry: quick);
        final m = phone('mallory-phone', retry: quick);
        await m.start();
        b.reply = (r) =>
            r.method == 'GET' &&
                r.url.path.endsWith('Device/${m.client!.device}')
            ? (status, _outcome)
            : null;
        await m.client!.open(b.name);
        await finish(b.client!);
        await d.client!.send(c, 'two');
        await finish(b.client!);
        await until(
          () => b.got.length == 2,
          most: const Duration(seconds: 5),
        );
        expect(b.got, ['one', 'two'], reason: told(b));
      });
    }

    for (final status in [401, 403, 404, 409, 429, 500, 503]) {
      test('E3 ($status) each request of a collect, a send and a key change '
          'is answered so once. Each message comes once, in order, with no '
          'row, and is ticked', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          await outcome(
            () => b.client!.send(b.realKeys.conversation(c.id), 'his'),
          );
          var seen = 0;
          String? hit;
          d.reply = (r) {
            if (seen++ == at) {
              hit = '${r.method} ${r.url.path} ${_labelOf(r)}';
              return (status, _outcome);
            }
            return null;
          };
          await outcome(d.client!.collect);
          await outcome(() => d.client!.send(c, 'two'));
          await outcome(() => d.client!.refreshKeys(c));
          await settle(d.client!);
          final made = seen;
          d.reply = null;
          await finish(d.client!, times: 2);
          await until(() => d.client!.unsent(c.id).isEmpty);
          await finish(b.client!, times: 2);
          await finish(d.client!, times: 2);
          final hers = d.client!.messages(c.id);
          if ('${b.got}' != '[one, two]' ||
              '${d.got}' != '[his]' ||
              said(d, c).length != 3 ||
              '${said(d, c)}' != '${said(b, c)}' ||
              rows(d.client!, c).isNotEmpty ||
              rows(b.client!, c).isNotEmpty ||
              hers.any((m) => m.outgoing && m.ticks['bob-phone'] != 1)) {
            bad.add(
              'at $at ($hit): his ${b.got}, hers ${said(d, c)} ${d.got}\n'
              '  ${told(d)}\n  ${told(b)}',
            );
          }
          await end([d, b]);
          return made;
        });
        // ignore: avoid_print
        print('E3 $status: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    test('E5 random: two people write, read, change keys, call and start again '
        'while one request in twelve is answered with some status (403, 404, '
        '409, 413, 429, 500, 503) or its answer is lost. In the end each has '
        'each message once, in one order, no row, each ticked read', () async {
      final bad = <String>[];
      var next = 0;
      Future<void> round(int seed) async {
        final r = Random(52000 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final (d, b, c) = await pair(
          base: s.base,
          retry: quick,
          peerRetry: quick,
          setUp: (d, b) {
            d.keyMessages = 3;
            b.keyAge = const Duration(seconds: 2);
          },
        );
        final ps = [d, b];
        var calm = false;
        for (final p in ps) {
          p.reply = (q) {
            if (calm || r.nextInt(12) != 0) {
              return null;
            }
            if (q.method == 'POST' && r.nextBool()) {
              p.wire.loseNextPostAnswer = true;
              return null;
            }
            final may = [
              403,
              429,
              500,
              503,
              if (q.method == 'DELETE') 409,
              if (q.method == 'POST' && _labelOf(q) != Label.message.code) 413,
            ];
            return (may[r.nextInt(may.length)], _outcome);
          };
        }
        final steps = <String>[];
        final wrote = <String>{};
        final running = <Future<Object>>[];
        for (var i = 0; i < 40; i++) {
          final p = ps[r.nextInt(2)];
          final conv = p.realKeys.conversation(c.id);
          await Future<void>.delayed(Duration(milliseconds: r.nextInt(50)));
          switch (r.nextInt(12)) {
            case < 5:
              wrote.add('m$i');
              steps.add('${p.name} m$i');
              running.add(outcome(() => p.client!.send(conv, 'm$i')));
            case < 8:
              running.add(outcome(p.client!.collect));
            case 8:
              steps.add('${p.name} changes');
              running.add(outcome(() => p.client!.refreshKeys(conv)));
            case 9:
              running.add(
                outcome(
                  () => p.client!.markSeen(conv, [
                    for (final m in p.client!.messages(c.id))
                      if (!m.outgoing) m.id,
                  ]),
                ),
              );
            case 10:
              steps.add('${p.name} starts again');
              await Future.wait(running).timeout(
                const Duration(seconds: 90),
                onTimeout: () {
                  bad.add('seed $seed: hung');
                  return [];
                },
              );
              calm = true;
              await p.restart();
              calm = false;
            case _:
              running.add(outcome(() => p.client!.sendCall(conv, 'c$i')));
          }
        }
        await Future.wait(running).timeout(
          const Duration(seconds: 90),
          onTimeout: () {
            bad.add('seed $seed: hung at the end');
            return [];
          },
        );
        calm = true;
        for (var i = 0; i < 4; i++) {
          for (final p in ps) {
            p.wire.loseNextPostAnswer = false;
            await finish(p.client!, times: 2);
          }
          await until(
            () => ps.every((p) => p.client!.unsent(c.id).isEmpty),
            most: const Duration(seconds: 20),
          );
        }
        for (final p in ps) {
          await p.client!.markSeen(p.realKeys.conversation(c.id), [
            for (final m in p.client!.messages(c.id, limit: 500))
              if (!m.outgoing) m.id,
          ]);
        }
        for (final p in ps) {
          await finish(p.client!, times: 1);
        }
        final hers = said(d, c);
        final his = said(b, c);
        final unread = [
          for (final p in ps)
            for (final m in p.client!.messages(c.id, limit: 500))
              if (m.outgoing && m.ticks.values.join() != '2') m.text,
        ];
        if ('$hers' != '$his' ||
            hers.length != wrote.length + 1 ||
            hers.toSet().length != hers.length ||
            ps.any((p) => p.got.toSet().length != p.got.length) ||
            // Call setup may come twice: it is sent again after a key change,
            // and the call code drops the second (the plan, forty-eighth, 2).
            rows(d.client!, c).isNotEmpty ||
            rows(b.client!, c).isNotEmpty ||
            unread.isNotEmpty ||
            await d.client!.mailbox.pending() != 0) {
          bad.add(
            'seed $seed: wrote $wrote\n  hers $hers\n  his  $his\n  rows '
            '${rows(d.client!, c).length} ${rows(b.client!, c).length}, '
            'unread $unread, calls ${d.calls} ${b.calls}\n'
            '  ${steps.join('; ')}\n  ${told(d)}\n  ${told(b)}',
          );
        }
        // ignore: avoid_print
        print('E5 seed $seed ended, ${bad.length} bad so far');
        await end(ps);
        await s.stop();
        servers.remove(s);
      }

      await (await keyStore('first')).close();
      await Future.wait([
        for (var w = 0; w < 5; w++)
          () async {
            while (next < 50) {
              await round(next++);
            }
          }(),
      ]);
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);

    test('E4 each look at the commits is answered with nothing once (a wrong '
        'empty answer), as she starts again, collects and writes, he having '
        'changed his key and written. Nothing is lost (the plan, '
        'thirty-fourth, S3)', () async {
      final bad = <String>[];
      final n = await eachStep((at, s) async {
        final (d, b, c) = await pair(
          base: s.base,
          retry: quick,
          peerRetry: quick,
        );
        await d.client!.refreshKeys(c);
        await finish(b.client!, times: 1);
        final bc = b.realKeys.conversation(c.id);
        await b.client!.send(bc, 'before');
        await b.client!.refreshKeys(bc);
        await b.client!.send(bc, 'after');
        await d.restart();
        var seen = 0;
        d.reply = (r) =>
            r.method == 'GET' &&
                (r.url.queryParameters['identifier'] ?? '').contains(
                  commitSystem,
                ) &&
                seen++ == at
            ? (200, '{"resourceType":"Bundle","type":"searchset","total":0}')
            : null;
        final dc = d.realKeys.conversation(c.id);
        await outcome(d.client!.collect);
        await outcome(() => d.client!.send(dc, 'two'));
        await outcome(() => d.client!.refreshKeys(dc));
        await settle(d.client!);
        final made = seen;
        d.reply = null;
        await finish(d.client!, times: 2);
        await until(() => d.client!.unsent(c.id).isEmpty);
        await finish(b.client!, times: 2);
        await finish(d.client!, times: 1);
        if ('${b.got}' != '[one, two]' ||
            '${d.got}' != '[before, after]' ||
            rows(d.client!, c).isNotEmpty ||
            rows(b.client!, c).isNotEmpty) {
          bad.add(
            'at $at: his ${b.got}, hers ${d.got}\n'
            '  ${told(d)}\n  ${told(b)}',
          );
        }
        await end([d, b]);
        return made;
      });
      // ignore: avoid_print
      print('E4: $n steps, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);
  });

  group('the server put back from a backup', () {
    test('P1 random: key changes by both, either of them away for a while, '
        'the server put back to some moment, either app started again or '
        'killed on the way. Once both have been back, what each writes is '
        'read once by the other, no row is made, and two are in the chat '
        '(the plan, fiftieth, 10)', () async {
      final bad = <String>[];
      var next = 0;
      Future<void> round(int seed) async {
        final r = Random(51000 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final (d, b, c) = await pair(
          base: s.base,
          retry: quick,
          peerRetry: quick,
        );
        final ps = [d, b];
        final steps = <String>[];
        final changes = 1 + r.nextInt(seed % 5 == 0 ? 15 : 5);
        final backupAt = r.nextInt(changes);
        final away = r.nextInt(3);
        final awayFrom = r.nextInt(changes + 1);
        late List<Map<String, Object?>> backup;
        for (var i = 0; i < changes; i++) {
          if (i == backupAt) {
            backup = await held(s.base, 'Communication');
            steps.add('backup');
          }
          final here = [
            for (final (j, p) in ps.indexed)
              if (away != j || i < awayFrom) p,
          ];
          final p = here[r.nextInt(here.length)];
          await outcome(
            () => p.client!.refreshKeys(p.realKeys.conversation(c.id)),
          );
          if (r.nextInt(3) == 0) {
            await outcome(
              () => p.client!.send(p.realKeys.conversation(c.id), 'w$i'),
            );
            steps.add('${p.name} changes and writes');
          } else {
            steps.add('${p.name} changes');
          }
          for (final q in here) {
            await finish(q.client!, times: 1);
          }
        }
        await putBack(s.base, backup);
        steps.add('put back');
        final order = r.nextBool() ? ps : ps.reversed.toList();
        for (final p in order) {
          switch (r.nextInt(3)) {
            case 0:
              await p.restart();
              steps.add('${p.name} starts again');
              await finish(p.client!, times: 1);
            case 1:
              await p.restart();
              final at = r.nextInt(25);
              final f = await wireFault(
                loseAnswer: r.nextBool(),
                kill: true,
              )(p, at, () => p.client!.collect());
              steps.add('${p.name} starts again, killed at ${f.hit}');
              await p.restart();
              await finish(p.client!, times: 1);
            case _:
              steps.add('${p.name} goes on');
              await finish(p.client!, times: 1);
          }
          if (r.nextInt(3) == 0) {
            await outcome(
              () => p.client!.refreshKeys(p.realKeys.conversation(c.id)),
            );
            steps.add('${p.name} changes');
          }
        }
        for (var i = 0; i < 3; i++) {
          for (final p in ps) {
            await finish(p.client!, times: 1);
          }
        }
        final before = [for (final p in ps) rows(p.client!, c).length];
        final sent = <Object>[];
        for (var i = 0; i < 3; i++) {
          for (final p in ps) {
            sent.add(
              await outcome(
                () => p.client!.send(
                  p.realKeys.conversation(c.id),
                  'end ${p.name} $i',
                ),
              ),
            );
            if (i == 1) {
              await outcome(
                () => p.client!.refreshKeys(p.realKeys.conversation(c.id)),
              );
            }
          }
          for (final p in ps) {
            await finish(p.client!, times: 1);
          }
        }
        for (final p in ps) {
          await until(() => p.client!.unsent(c.id).isEmpty);
          await finish(p.client!, times: 1);
        }
        List<String> ends(Phone p) => [
          for (final t in p.got)
            if (t.startsWith('end')) t,
        ];
        final want = [
          [for (var i = 0; i < 3; i++) 'end bob-phone $i'],
          [for (var i = 0; i < 3; i++) 'end dana-phone $i'],
        ];
        final after = [for (final p in ps) rows(p.client!, c).length];
        final members = [
          for (final p in ps)
            (await p.realKeys.conversation(c.id).members()).length,
        ];
        if ('${[ends(d), ends(b)]}' != '$want' ||
            '$before' != '$after' ||
            '$members' != '[2, 2]' ||
            ps.any((p) => p.got.toSet().length != p.got.length)) {
          bad.add(
            'seed $seed: hers ${d.got}, his ${b.got}, rows $before $after, '
            'members $members\n  ${steps.join('; ')}\n'
            '  ${sent.whereType<MailboxError>()}\n'
            '  ${told(d)}\n  ${told(b)}',
          );
        }
        // ignore: avoid_print
        print('P1 seed $seed ended, ${bad.length} bad so far');
        await end(ps);
        await s.stop();
        servers.remove(s);
      }

      await (await keyStore('first')).close();
      await Future.wait([
        for (var w = 0; w < 5; w++)
          () async {
            while (next < 80) {
              await round(next++);
            }
          }(),
      ]);
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);

    for (final restart in [true, false]) {
      test('P2 Dana changed her key, Bob was away, and the server is put back '
          'to before it. Bob comes back and changes his own. Dana'
          '${restart ? ', her app started again,' : "'s app still runs; she"} '
          'writes. Bob reads it, or she is not shown it as sent (the plan: a '
          'message "stays there, shown as not sent, until the server has '
          'taken it", and no message is lost)', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final backup = await held(server.base, 'Communication');
        await d.client!.refreshKeys(c);
        await putBack(server.base, backup);
        await b.client!.refreshKeys(b.realKeys.conversation(c.id));
        if (restart) {
          await d.restart();
        }
        await outcome(
          () => d.client!.send(d.realKeys.conversation(c.id), 'two'),
        );
        await until(() => d.client!.unsent(c.id).isEmpty);
        await finish(b.client!);
        await finish(d.client!);
        await finish(b.client!);
        // ignore: avoid_print
        print('P2: ${b.got}, rows ${rows(b.client!, c).length}');
        expect(b.got, ['one', 'two'], reason: '${told(d)}\n${told(b)}');
      });
    }

    test('P4 Dana changed her key, Bob was away, and the server is put back '
        "to before it. Dana's app still runs: she writes, and only then "
        'collects. Bob comes back in between. He reads it, in the end: his '
        'phone holds the chat, hers the change he lacks (the plan, fiftieth, '
        '10: "Each phone ... puts back those the server has lost")', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      final backup = await held(server.base, 'Communication');
      await d.client!.refreshKeys(c);
      await putBack(server.base, backup);
      await outcome(() => d.client!.send(c, 'two'));
      await until(() => d.client!.unsent(c.id).isEmpty);
      await finish(b.client!);
      await finish(d.client!);
      await finish(b.client!);
      await outcome(() => d.client!.send(c, 'three'));
      await finish(b.client!);
      // ignore: avoid_print
      print(
        'P4: ${b.got}, rows ${rows(b.client!, c).length}, hers '
        '${said(d, c)}, put back ${d.count('commit-put-back')}',
      );
      expect(
        b.got,
        ['one', 'two', 'three'],
        reason: '${told(d)}\n${told(b)}',
      );
    });

    test('P3 Dana starts a chat and writes while Bob is away; the server is '
        'put back to before it. Bob comes back. Dana writes again, Bob taps '
        'Start chat, and both write: one chat, all of it read', () async {
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone', retry: quick);
      await d.start();
      await b.start();
      final backup = await held(server.base, 'Communication');
      final c = await d.client!.open(b.name);
      await d.client!.send(c, 'lost with the server');
      await putBack(server.base, backup);
      await d.restart();
      await finish(d.client!);
      await finish(b.client!);
      final his = await outcome(() => b.client!.open(d.name));
      expect(his, isA<Conversation>(), reason: told(b));
      await finish(d.client!);
      final dc = d.realKeys.conversation(c.id);
      await outcome(() => d.client!.send(dc, 'hers'));
      await outcome(() => b.client!.send(his as Conversation, 'his'));
      await finish(b.client!);
      await finish(d.client!);
      await finish(b.client!);
      expect((his as Conversation).id, c.id);
      expect(
        [b.got, d.got],
        [
          ['hers'],
          ['his'],
        ],
        reason: '${told(d)}\n${told(b)}',
      );
    });
  });

  group('the app is told', () {
    test('M1 his tick came before her message was filed as sent, and the '
        'store fails once as the tick is written into its row. The client '
        'writes it by itself a moment later. Her app reads the list anew '
        'each time it is told something: it then shows the tick '
        '(Client.moved: "This phone\'s messages whose place changed"; '
        'Client.ticks)', () async {
      final (d, b, c) = await pair(retry: quick);
      await finish(d.client!);
      Map<String, int>? shown;
      void look() => shown = d.client!.messages(c.id).first.ticks;
      d.client!.moved.listen((_) => look());
      d.client!.ticks.listen((_) => look());
      d.client!.incoming.listen((_) => look());
      d.wire.loseNextPostAnswer = true;
      await outcome(() => d.client!.send(c, 'two'));
      d.wire.failPosts = true;
      await finish(b.client!, times: 1);
      await finish(d.client!, times: 1);
      var failed = false;
      d.faults.on = (call, _) {
        if (!failed && call == 'h:update') {
          failed = true;
          throw const KeysError('history: disk I/O error');
        }
      };
      d.wire.failPosts = false;
      await until(
        () =>
            failed &&
            d.client!.messages(c.id).first.text == 'two' &&
            d.client!.messages(c.id).first.ticks.isNotEmpty,
      );
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(failed, isTrue, reason: 'the harness: ${told(d)}');
      expect(d.client!.messages(c.id).first.ticks, {'bob-phone': 1});
      expect(shown, {'bob-phone': 1}, reason: told(d));
    });
  });

  group('not reached by 46 to 50', () {
    test('R1 the server says his Device is gone each time, so his phone '
        'collects ever further apart; a collect then breaks off over one '
        'failure of his store. The message comes within a second or two, '
        'not at the far-off time (the plan, forty-fourth, B2)', () async {
      final (d, b, c) = await pair(peerRetry: quick);
      b.reply = (r) =>
          r.method == 'GET' && r.url.path.endsWith('Device/${b.client!.device}')
          ? (404, _outcome)
          : null;
      await finish(b.client!, times: 1);
      await until(
        () => b.count('device-gone') >= 6,
        most: const Duration(seconds: 30),
      );
      await d.client!.send(c, 'two');
      var failed = false;
      b.faults.on = (call, _) {
        if (!failed && call == 'h:keep') {
          failed = true;
          throw const KeysError('history: disk I/O error');
        }
      };
      await outcome(b.client!.collect);
      expect(failed, isTrue, reason: 'the harness');
      final took = await until(() => b.got.length == 2);
      // ignore: avoid_print
      print('R1: $took');
      expect(took, isNotNull);
      expect(took, lessThan(const Duration(seconds: 2)), reason: told(b));
    });

    for (final MapEntry(:key, :value) in {
      'the purge at each store call': null,
      'and each store call fails once': storeFault(isStoreCall),
    }.entries) {
      test('R2 ($key) a purge runs as her message is filed, his tick for it '
          'waiting. The old message goes, the new one stands with its tick '
          '(the plan, "Deleting")', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final d = phone('dana-phone', base: s.base);
          final b = phone('bob-phone', base: s.base);
          await d.start();
          await b.start();
          final c = await d.client!.open(b.name);
          await finish(b.client!, times: 1);
          const old = Duration(days: 11);
          d.wire.dateShift = -old;
          await d.restart();
          d.wire.dateShift = -old;
          await finish(d.client!, times: 1);
          final dc = d.realKeys.conversation(c.id);
          await d.client!.send(dc, 'old');
          // Back to today: the purge is refused until the step.
          var mayPurge = false;
          void holdPurge(String call, Invocation _) {
            if (call == 'h:purge' && !mayPurge) {
              throw const KeysError('not yet');
            }
          }

          d.faults.on = holdPurge;
          d.wire.dateShift = Duration.zero;
          d.wire.gate = (_, code) async {
            if (code == Label.message.code) {
              d.wire.loseNextPostAnswer = true;
            }
          };
          await outcome(() => d.client!.send(dc, 'new'));
          d.wire.gate = null;
          await finish(b.client!, times: 1);
          d.wire.failPosts = true;
          await finish(d.client!, times: 1);
          d.wire.failPosts = false;
          await d.client!.purgesSettled;
          mayPurge = true;
          final Faulted f;
          if (value == null) {
            f = await alsoAtStoreCall(() => d.client!.wake())(
              d,
              at,
              () => d.client!.resendOutbox(),
            );
          } else {
            f = await value(d, at, () async {
              await Future.wait([
                outcome(() => d.client!.wake()),
                outcome(() => d.client!.resendOutbox()),
              ]);
            });
          }
          await finish(d.client!, times: 2);
          await outcome(() => d.client!.resendOutbox());
          await d.client!.wake();
          await d.client!.purgesSettled;
          final ms = d.client!.messages(c.id);
          if ('${[for (final m in ms) m.text]}' != '[new]' ||
              '${ms.first.ticks}' != '{bob-phone: 1}' ||
              b.got.where((t) => t == 'new').length != 1 ||
              d.client!.unsent(c.id).isNotEmpty) {
            bad.add(
              'at $at (${f.hit}): '
              '${[for (final m in ms) '${m.text} ${m.ticks}']} his ${b.got}\n'
              '  ${told(d)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('R2 $key: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });
}
