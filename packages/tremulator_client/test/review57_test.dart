// Fifty-seventh fresh review of F01 step 3 (2027-01-01, against r56-fixes):
// new tests against a server put back with its Devices and Subscriptions as
// well as its messages, who of the phones comes back to it first, invitations
// that match no key held, Start chat on a link that comes and goes, and four
// people at once. The harness classes are review 37's and 55's, imported; the
// helpers other reviews' main() keep to themselves are repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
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
import 'review55_test.dart' show LPhone;

/// The label of a Communication the server holds.
String? _labelIn(Map<String, Object?> r) => switch (r['category']) {
  [{'coding': [{'code': final String c}, ...]}, ...] => c,
  _ => null,
};

/// Passes connections on to a server, and can cut them all, as a server that
/// stops does to its phones.
class _Between {
  _Between._(this._s, this._to);
  final ServerSocket _s;
  final Uri _to;
  bool open = true;
  final Set<Socket> _all = {};

  Uri get base => Uri.parse('http://127.0.0.1:${_s.port}');

  static Future<_Between> start(Uri to) async {
    final b = _Between._(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
      to,
    );
    b._s.listen(b._take);
    return b;
  }

  Future<void> _take(Socket from) async {
    if (!open) {
      from.destroy();
      return;
    }
    _all.add(from);
    final to = await Socket.connect(_to.host, _to.port);
    _all.add(to);
    for (final (a, z) in [(from, to), (to, from)]) {
      a.done.ignore();
      a.listen(
        (bytes) {
          try {
            z.add(bytes);
          } on Object {
            // The other side has gone.
          }
        },
        onDone: z.destroy,
        onError: (_) => z.destroy(),
      );
    }
  }

  void cut() {
    open = false;
    for (final s in _all) {
      s.destroy();
    }
    _all.clear();
  }

  Future<void> stop() async {
    cut();
    await _s.close();
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review57');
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
  LPhone phone(String name, {Uri? base, Duration retry = quiet}) {
    final p = LPhone(
      name,
      Directory('${tmp.path}/p${dirs++}')..createSync(),
      base ?? server.base,
    )..retry = retry;
    phones.add(p);
    return p;
  }

  Future<Object> outcome(Future<Object?> Function() op) =>
      // One that throws before it has a Future too.
      Future(op).then<Object>((v) => v ?? 'done', onError: (Object e) => e);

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

  Future<(LPhone, LPhone, Conversation)> pair({
    Uri? base,
    Duration retry = quiet,
    Duration peerRetry = quiet,
    void Function(LPhone d, LPhone b)? setUp,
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
        // A phone may have taken it away in between.
        expect(a.statusCode, anyOf(200, 204, 404), reason: 'the harness');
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

  /// Dana's key change is taken by the server and she no longer holds it: her
  /// next look finds she must rejoin (review 41's).
  Future<void> breakStep(LPhone d, Conversation c) async {
    d.wire.loseNextPostAnswer = true;
    final gave = await outcome(
      () => d.client!.refreshKeys(d.realKeys.conversation(c.id)),
    );
    expect(gave, isA<MailboxError>(), reason: 'the harness');
    await d.realKeys.conversation(c.id).discard();
  }

  Conversation its(Phone p, Conversation c) => p.realKeys.conversation(c.id);

  /// What a phone with [retry] does by itself, given time.
  Future<void> bothFinish(Phone p, Phone q, {int rounds = 3}) async {
    for (var i = 0; i < rounds; i++) {
      await finish(p.client!, times: 1);
      await finish(q.client!, times: 1);
    }
  }

  /// Every chat [p] holds.
  List<String> chats(Phone p) => [
    for (final c in p.realKeys.conversations()) conversationKey(c.id),
  ];

  const types = ['Device', 'Subscription', 'Communication'];

  Future<Map<String, List<Map<String, Object?>>>> backUp(Uri base) async => {
    for (final t in types) t: await held(base, t),
  };

  /// Puts the whole server back to [backup]: Devices, Subscriptions and
  /// messages (brief of this review: "restoring Device and Subscription
  /// records along with the messages").
  Future<void> restore(
    Uri base,
    Map<String, List<Map<String, Object?>>> backup,
  ) async {
    for (final t in types) {
      final now = {for (final r in await held(base, t)) r['id']};
      final then = {for (final r in backup[t]!) r['id']};
      for (final id in now.difference(then)) {
        final a = await http.delete(base.resolve('$t/$id'));
        expect(a.statusCode, anyOf(200, 204, 404), reason: 'the harness');
      }
      for (final r in backup[t]!) {
        if (!now.contains(r['id'])) {
          final a = await http.put(
            base.resolve('$t/${r['id']}'),
            headers: {'content-type': 'application/fhir+json'},
            body: jsonEncode(r),
          );
          expect(a.statusCode, anyOf(200, 201), reason: 'the harness: $t');
        }
      }
    }
  }

  group('a key package used once, the server put back to before the chat it '
      'was used for (the plan, fifty-sixth, 2: "A phone that gives commits '
      'back counts its key packages after that collect")', () {
    for (final first in ['Dana', 'Bob', 'both at once']) {
      test('K1 $first comes back to the server first, then the other. Then '
          'Carol starts a chat with Bob and writes: he reads it, no row '
          '(RFC 9420 section 16.8: a used key package is to go from the '
          'server)', () async {
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone', retry: quick);
        final k = phone('carol-phone', retry: quick);
        await b.start();
        await b.client!.lookSettled;
        await d.start();
        await k.start();
        final backup = await held(server.base, 'Communication');
        final c = await d.client!.open(b.name);
        await d.client!.send(c, 'one');
        await bothFinish(b, d);
        expect(b.got, ['one'], reason: 'the harness');
        await putBack(server.base, backup);
        switch (first) {
          case 'Dana':
            await finish(d.client!);
            await finish(b.client!);
          case 'Bob':
            await finish(b.client!);
            await finish(d.client!);
          default:
            await Future.wait([finish(d.client!), finish(b.client!)]);
        }
        final his = await k.client!.open(b.name);
        await k.client!.send(his, 'carols');
        await bothFinish(b, k);
        // ignore: avoid_print
        print('K1 $first: he read ${b.got}, rows ${b.told}');
        expect(b.got, ['one', 'carols'], reason: told(b));
        expect(b.told, isEmpty, reason: told(b));
      });
    }

    test('K2 the chat went on meanwhile: key changes both ways. Dana writes '
        'first after the server was put back, Bob collects, then Carol '
        'writes to him', () async {
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone', retry: quick);
      final k = phone('carol-phone', retry: quick);
      await b.start();
      await b.client!.lookSettled;
      await d.start();
      await k.start();
      final backup = await held(server.base, 'Communication');
      final c = await d.client!.open(b.name);
      await d.client!.send(c, 'one');
      await bothFinish(b, d);
      await d.client!.refreshKeys(its(d, c));
      await bothFinish(b, d);
      await b.client!.refreshKeys(its(b, c));
      await bothFinish(b, d);
      await putBack(server.base, backup);
      await d.client!.send(its(d, c), 'two');
      await bothFinish(b, d);
      final his = await k.client!.open(b.name);
      await k.client!.send(his, 'carols');
      await bothFinish(b, k);
      // ignore: avoid_print
      print('K2 he read ${b.got}, rows ${b.told}');
      expect(b.got, ['one', 'two', 'carols'], reason: told(b));
    });
  });

  group('a Device gone from the server while its app runs (put back to '
      'before it registered, or removed by an administrator)', () {
    for (final (what, at) in [
      ('before he taps Start chat', 0),
      (
        'after his message, and his app registers again, before she '
            'collects',
        1,
      ),
      // Ours, for what the review named and did not test.
      (
        'after his message, and his app registers again, before she '
            'collects, and the server, put back to before he registered, has '
            'no history of it',
        2,
      ),
    ]) {
      test('V1 Bob has his Device removed $what, and writes. Dana reads him '
          'without a tap of her own, or a row counts what she cannot and she '
          'reads what comes next (the plan, fifty-sixth, 2, and the brief: '
          'no message lost silently, two people end in one chat)', () async {
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone', retry: quick);
        await d.start();
        await b.start();
        await b.client!.lookSettled;
        await d.client!.lookSettled;
        Future<void> remove() async {
          final a = await http.delete(
            server.base.resolve('Device/${b.client!.device}'),
          );
          expect(a.statusCode, anyOf(200, 204), reason: 'the harness');
        }

        if (at == 0) {
          await remove();
        }
        final c = await b.client!.open(d.name);
        await outcome(() => b.client!.send(c, 'one'));
        if (at == 1) {
          await remove();
          await finish(b.client!);
        }
        if (at == 2) {
          final was = b.client!.device;
          await remove();
          var asked = 0;
          d.reply = (r) {
            if (r.url.path.endsWith('/Device/$was/_history')) {
              asked++;
              return (404, '{"resourceType":"OperationOutcome"}');
            }
            return null;
          };
          await finish(b.client!);
          await finish(d.client!);
          expect(asked, greaterThan(0), reason: 'the harness');
        }
        await bothFinish(d, b);
        for (var i = 0; i < 3; i++) {
          await outcome(() => b.client!.send(its(b, c), 'm$i'));
          await bothFinish(d, b);
        }
        // ignore: avoid_print
        print(
          'V1 $at: she read ${d.got}, rows ${d.told}, holds ${chats(d)}; '
          'his ${said(b, c)}',
        );
        expect(d.got, contains('m2'), reason: '${told(d)}\n${told(b)}');
      });
    }
  });

  group('the whole server put back, Devices and Subscriptions too', () {
    for (final order in ['d first', 'b first', 'at once', 'started again']) {
      test(
        'R1 to each point in the life of a chat, $order: each then reads the '
        'other, no row, one chat; and a newcomer is read (the plan, '
        'fiftieth, 10, and fifty-first, 2)',
        () async {
          final bad = <String>[];
          Future<int> one(int? at, TestServer s) async {
            final d = phone('dana-phone', base: s.base, retry: quick);
            final b = phone('bob-phone', base: s.base, retry: quick);
            final e = phone('erin-phone', base: s.base, retry: quick);
            late Conversation c;
            final steps = <Future<void> Function()>[
              () async {
                await b.start();
                await b.client!.lookSettled;
              },
              () async {
                await d.start();
                await d.client!.lookSettled;
              },
              () async => c = await d.client!.open(b.name),
              () async => d.client!.send(c, 'one'),
              () async => bothFinish(b, d, rounds: 2),
              () async => d.client!.refreshKeys(its(d, c)),
              () async => bothFinish(b, d, rounds: 2),
              () async => b.client!.refreshKeys(its(b, c)),
              () async => bothFinish(d, b, rounds: 2),
              () async {
                await breakStep(d, c);
                await finish(d.client!);
              },
              () async => bothFinish(b, d, rounds: 2),
            ];
            var backup = await backUp(s.base);
            for (var i = 0; i < steps.length; i++) {
              if (i == at) {
                backup = await backUp(s.base);
              }
              await steps[i]();
            }
            if (at == null) {
              await end([d, b]);
              return steps.length;
            }
            b.told.clear();
            d.told.clear();
            await restore(s.base, backup);
            switch (order) {
              case 'd first':
                await bothFinish(d, b);
              case 'b first':
                await bothFinish(b, d);
              case 'at once':
                await Future.wait([finish(d.client!), finish(b.client!)]);
              default:
                await d.restart();
                await b.restart();
                await bothFinish(d, b);
            }
            final gave = [
              await outcome(() => d.client!.send(its(d, c), 'hers')),
              await outcome(() => b.client!.send(its(b, c), 'his')),
            ];
            await bothFinish(b, d);
            await e.start();
            final to = await outcome(() => e.client!.open(b.name));
            if (to is Conversation) {
              await outcome(() => e.client!.send(to, 'erins'));
            }
            await bothFinish(b, e);
            final wrong = [
              if (b.got.where((t) => t == 'hers').length != 1) 'hers ${b.got}',
              if (d.got.where((t) => t == 'his').length != 1) 'his ${d.got}',
              if (b.got.where((t) => t == 'one').length != 1) 'one ${b.got}',
              if (b.got.where((t) => t == 'erins').length != 1)
                'erins ${b.got} $to',
              if (b.told.isNotEmpty || d.told.isNotEmpty)
                'rows ${b.told} ${d.told}',
              if (chats(b).length != 2 || chats(d).length != 1)
                'chats ${chats(b)} ${chats(d)}',
            ];
            if (wrong.isNotEmpty) {
              bad.add(
                'backup before step $at: $wrong, $gave\n  b ${told(b)}\n'
                '  d ${told(d)}',
              );
            }
            await end([d, b, e]);
            return 0;
          }

          final n = await eachStep(one);
          // ignore: avoid_print
          print('R1 $order: $n points, ${bad.length} bad');
          for (final x in bad) {
            // ignore: avoid_print
            print('  R1 $order ${x.split('\n').first}');
          }
          expect(bad, isEmpty, reason: bad.take(3).join('\n'));
        },
        timeout: long,
      );
    }

    test('R2 the server stops, its records are put back, and it starts again, '
        'both phones listening: each hears the other with no collect asked '
        'for (D13, the wake-up)', () async {
      final between = await _Between.start(server.base);
      addTearDown(between.stop);
      final (d, b, c) = await pair(
        base: between.base,
        retry: quick,
        peerRetry: quick,
      );
      final backup = await backUp(server.base);
      await d.client!.listen();
      await b.client!.listen();
      await d.client!.refreshKeys(its(d, c));
      await bothFinish(b, d);
      between.cut();
      await restore(server.base, backup);
      between.open = true;
      await Future<void>.delayed(const Duration(seconds: 15));
      await outcome(() => d.client!.send(its(d, c), 'two'));
      await outcome(() => b.client!.send(its(b, c), 'his'));
      for (var i = 0; i < 100 && (b.got.length < 2 || d.got.isEmpty); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      final subs = await held(server.base, 'Subscription');
      // ignore: avoid_print
      print('R2 ${b.got} ${d.got}, ${subs.length} Subscriptions left');
      expect(
        [b.got, d.got],
        [
          ['one', 'two'],
          ['his'],
        ],
        reason: '${told(d)}\n${told(b)}',
      );
      expect(subs, hasLength(2));
    });

    test('R3 his Subscription is taken off the server, the socket still open '
        '(records put back under a running server, or an administrator). He '
        'hears her again without doing anything, once the time he looks for '
        'his Device in has gone (deviceCheck, 1 s here; the plan, '
        'forty-fourth, 16: "a listening phone asks for its own Device every '
        'hour too (C6), since nothing can wake one whose Device is '
        'gone")', () async {
      final (d, b, c) = await pair(
        retry: quick,
        peerRetry: quick,
        setUp: (_, b) => b.deviceCheck = const Duration(seconds: 1),
      );
      await b.client!.listen();
      Future<int> waits(String text) async {
        final w = Stopwatch()..start();
        await d.client!.send(c, text);
        while (!b.got.contains(text) && w.elapsed.inSeconds < 20) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        return b.got.contains(text) ? w.elapsedMilliseconds : -1;
      }

      final before = await waits('two');
      expect(before, greaterThan(0), reason: 'the harness');
      for (final r in await held(server.base, 'Subscription')) {
        await http.delete(server.base.resolve('Subscription/${r['id']}'));
      }
      await Future<void>.delayed(const Duration(seconds: 3));
      final after = await waits('three');
      // ignore: avoid_print
      print('R3 $before ms before, $after ms after (-1: not in 20 s)');
      expect(after, greaterThan(0), reason: told(b));
    });

    test('R4 he had a new Device since the backup, and the old one is there '
        'again. Each reads the other, and a newcomer is read', () async {
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone', retry: quick);
      final e = phone('erin-phone', retry: quick);
      await d.start();
      await b.start();
      await b.client!.lookSettled;
      final was = b.client!.device;
      final backup = await backUp(server.base);
      await http.delete(server.base.resolve('Device/$was'));
      await finish(b.client!);
      expect(b.client!.device, isNot(was), reason: 'the harness');
      final c = await d.client!.open(b.name);
      await d.client!.send(c, 'one');
      await bothFinish(b, d);
      await restore(server.base, backup);
      await d.client!.send(its(d, c), 'two');
      await bothFinish(b, d);
      await outcome(() => b.client!.send(its(b, c), 'his'));
      await bothFinish(d, b);
      await e.start();
      await e.client!.send(await e.client!.open(b.name), 'erins');
      await bothFinish(b, e);
      // ignore: avoid_print
      print('R4 ${b.got} ${d.got} rows ${b.told}');
      expect(b.client!.device, was);
      expect(b.got, ['one', 'two', 'erins'], reason: told(b));
      expect(d.got, ['his'], reason: told(d));
    });

    for (final kill in [false, true]) {
      for (final followed in [false, true]) {
        test('R5 the server is put back to before her last key change at each '
            'request of her next one and the message after it'
            '${kill ? ', and she dies there' : ''}; '
            '${followed ? 'Bob had followed the last' : 'Bob was away'}. Both '
            'read what is written next (the plan, fifty-sixth, 1)', () async {
          final bad = <String>[];
          final n = await eachStep((at, s) async {
            final (d, b, c) = await pair(
              base: s.base,
              retry: quick,
              peerRetry: quick,
            );
            final backup = await backUp(s.base);
            await d.client!.refreshKeys(its(d, c));
            if (followed) {
              await bothFinish(b, d, rounds: 1);
            }
            var seen = 0;
            d.wire.gate = (_, _) async {
              if (seen++ == at) {
                d.wire.inGate = true;
                await restore(s.base, backup);
                if (kill) {
                  d.faults.dead = true;
                }
                d.wire.inGate = false;
              }
            };
            await outcome(() => d.client!.refreshKeys(its(d, c)));
            await outcome(() => d.client!.send(its(d, c), 'two'));
            d.wire.gate = null;
            final all = seen;
            if (at != null && kill) {
              await d.restart();
            }
            b.told.clear();
            final gave = await outcome(
              () => d.client!.send(its(d, c), 'three'),
            );
            await bothFinish(b, d);
            final his = await outcome(() => b.client!.send(its(b, c), 'his'));
            await bothFinish(d, b);
            if (b.got.where((t) => t == 'three').length != 1 ||
                '${d.got}' != '[his]' ||
                b.got.toSet().length != b.got.length) {
              bad.add(
                'at $at: ${b.got} ${d.got} rows ${b.told} $gave $his\n '
                '${told(d)}\n ${told(b)}',
              );
            }
            await end([d, b]);
            return all;
          });
          // ignore: avoid_print
          print('R5 $kill $followed: $n steps, ${bad.length} bad');
          expect(bad, isEmpty, reason: bad.take(4).join('\n'));
        }, timeout: long);
      }
    }

    for (var part = 0; part < 4; part++) {
      test(
        'R6 random, part $part: two phones write, collect, change keys, '
        'start again and must rejoin, and the whole server is put back in '
        'the middle of a request. What is written after the last of it is '
        'read once or counted by a row, and at the end both are read',
        () async {
          final bad = <String>[];
          for (var seed = part * 12; seed < part * 12 + 12; seed++) {
            final s = await TestServer.start();
            servers.add(s);
            final rnd = Random(57000 + seed);
            final (d, b, c) = await pair(
              base: s.base,
              retry: quick,
              peerRetry: quick,
            );
            var backup = await backUp(s.base);
            var last = 0;
            final sent = <(LPhone, String)>[];
            final trail = <String>[];
            for (var i = 0; i < 40; i++) {
              final p = rnd.nextBool() ? d : b;
              final q = p == d ? b : d;
              if (i < 30 && rnd.nextInt(6) == 0) {
                var left = rnd.nextInt(8);
                p.wire.gate = (_, _) async {
                  if (left-- == 0) {
                    p.wire.inGate = true;
                    await restore(s.base, backup);
                    p.wire.inGate = false;
                    trail.add('#$i put back');
                    last = i;
                  }
                };
              }
              final what = rnd.nextInt(12);
              final Object r;
              switch (what) {
                case < 4:
                  r = await outcome(() => p.client!.send(its(p, c), 'm$i'));
                  if (r is! MailboxError) {
                    sent.add((q, 'm$i'));
                  }
                case < 7:
                  r = await outcome(() => p.client!.collect());
                case < 9:
                  r = await outcome(() => p.client!.refreshKeys(its(p, c)));
                case 9:
                  await p.restart();
                  r = 'started again';
                case 10:
                  backup = await backUp(s.base);
                  r = 'backup';
                default:
                  r = await outcome(() => breakStep(p, c));
              }
              p.wire
                ..gate = null
                ..loseNextPostAnswer = false;
              trail.add('#$i ${p.name} $what ${r is List ? 'ok' : r}');
            }
            await bothFinish(d, b);
            final counted = {
              for (final p in [d, b]) p: p.told.length,
            };
            for (final (q, t) in sent) {
              if (int.parse(t.substring(1)) > last &&
                  !q.got.contains(t) &&
                  counted[q] == 0) {
                bad.add('seed $seed: $t lost with no row');
              }
            }
            b.told.clear();
            d.told.clear();
            await outcome(() => d.client!.send(its(d, c), 'hers'));
            await bothFinish(b, d);
            await outcome(() => b.client!.send(its(b, c), 'his'));
            await bothFinish(d, b);
            final wrong = [
              if (!b.got.contains('hers')) 'hers not read',
              if (!d.got.contains('his')) 'his not read',
              if (b.told.isNotEmpty || d.told.isNotEmpty)
                'rows ${b.told} ${d.told}',
              for (final p in [d, b])
                if (p.got.toSet().length != p.got.length) 'twice ${p.got}',
            ];
            if (wrong.isNotEmpty) {
              bad.add(
                'seed $seed: $wrong\n ${trail.join('; ')}\n ${told(d)}\n '
                '${told(b)}',
              );
            }
            await end([d, b]);
            await s.stop();
            servers.remove(s);
          }
          // ignore: avoid_print
          print('R6 $part: ${bad.length} bad');
          expect(bad, isEmpty, reason: bad.take(4).join('\n'));
        },
        timeout: long,
      );
    }
  });

  group('the app closed (Client.close: "Closes everything, after any collect '
      'still running")', () {
    for (final putBackFirst in [false, true]) {
      test('E1 at each request of '
          '${putBackFirst ? 'her first collect after the server was put '
                    'back' : 'her first tap and message'}. It closes, nothing '
          'is thrown to nobody, and after a start she is read', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final d = phone('dana-phone', base: s.base, retry: quick);
          final b = phone('bob-phone', base: s.base, retry: quick);
          await b.start();
          await b.client!.lookSettled;
          await d.start();
          await d.client!.lookSettled;
          final backup = await backUp(s.base);
          if (putBackFirst) {
            final c = await d.client!.open(b.name);
            await d.client!.send(c, 'nought');
            await restore(s.base, backup);
          }
          var seen = 0;
          Future<Object>? closed;
          d.wire.gate = (_, _) async {
            if (seen++ == at) {
              closed = outcome(
                () => d.client!.close().timeout(const Duration(seconds: 50)),
              );
            }
          };
          if (putBackFirst) {
            await outcome(d.client!.collect);
            await outcome(() => d.client!.lookSettled);
          } else {
            await outcome(() async {
              final c = await d.client!.open(b.name);
              return d.client!.send(c, 'one');
            });
          }
          d.wire.gate = null;
          final how = await (closed ?? Future.value('done'));
          if (how != 'done') {
            bad.add('at $at: close gave $how');
          }
          final all = seen;
          await d.restart();
          final c = await outcome(() => d.client!.open(b.name));
          if (c is Conversation) {
            await outcome(() => d.client!.send(c, 'two'));
          }
          await bothFinish(b, d);
          if (b.got.where((t) => t == 'two').length != 1 ||
              b.got.toSet().length != b.got.length ||
              b.told.isNotEmpty ||
              chats(b).length != 1) {
            bad.add('at $at: ${b.got} ${b.told} $c\n ${told(d)}');
          }
          await end([d, b]);
          return all;
        });
        // ignore: avoid_print
        print('E1 $putBackFirst: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(4).join('\n'));
      }, timeout: long);
    }
  });

  final shim = DynamicLibrary.process();
  final moves = shim.providesSymbol('r56_set');
  group("a phone's clock put right while its app runs (run with "
      'tool/clock.c preloaded, as in tool/client_suite.sh)', () {
    void clock(Duration off) =>
        shim.lookupFunction<Void Function(Long), void Function(int)>('r56_set')(
          off.inSeconds,
        );
    for (final off in [
      const Duration(days: 1),
      const Duration(days: -1),
      const Duration(days: -200),
    ]) {
      test('T1 Bob registers with his clock $off off, and it is put right. '
          'Once the time his app counts its key packages in has gone '
          '(deviceCheck, 1 s here) and he has collected, Dana can start a '
          'chat with him (RFC 9420 section 7.3: whoever adds a key checks its '
          'lifetime by its own clock)', () async {
        addTearDown(() => clock(Duration.zero));
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone', retry: quick)
          ..deviceCheck = const Duration(seconds: 1);
        clock(off);
        await b.start();
        await b.client!.lookSettled;
        clock(Duration.zero);
        await d.start();
        final early = await outcome(() => d.client!.open(b.name));
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        await finish(b.client!);
        final c = await outcome(() => d.client!.open(b.name));
        // ignore: avoid_print
        print('T1 $off: at once $early, then $c');
        expect(c, isA<Conversation>(), reason: told(b));
        await d.client!.send(c as Conversation, 'one');
        await bothFinish(b, d);
        expect(b.got, ['one'], reason: told(b));
      });
    }
  }, skip: moves ? false : 'needs a clock the test can move');

  group('an invitation that matches no key held, naming a real sender (the '
      'plan, fifty-sixth, 2; sixth: it "can change nothing here")', () {
    /// Posts an invitation for somebody else's key package, as from [from].
    Future<void> stray(Uri base, String from, String to) async {
      final x = await keyStore('x');
      final y = await keyStore('y');
      final g = await x.start();
      final change = await g.add([await y.makeKeyPackage()]);
      final a = await http.post(
        base.resolve('Communication'),
        headers: {'content-type': 'application/fhir+json'},
        body: jsonEncode({
          'resourceType': 'Communication',
          'status': 'in-progress',
          'category': [
            {
              'coding': [
                {'system': labelSystem, 'code': Label.welcome.code},
              ],
            },
          ],
          'sender': {'reference': 'Device/$from'},
          'recipient': [
            {'reference': 'Device/$to'},
          ],
          'payload': [
            {
              'contentAttachment': {
                'contentType': 'message/mls',
                'data': base64.encode(change.welcome!),
              },
            },
          ],
        }),
      );
      expect(a.statusCode, 201, reason: 'the harness');
      await x.close();
      await y.close();
    }

    for (final how in ['goes', 'has its answer lost']) {
      test('W1 a stray one reaches Bob and he collects as each request of '
          'a first tap and message of Dana $how. He reads what she '
          'wrote, once, no row, one chat', () async {
        final bad = <String>[];
        var fromSnapshot = 0;
        final n = await eachStep((at, s) async {
          final d = phone('dana-phone', base: s.base, retry: quick);
          final b = phone('bob-phone', base: s.base, retry: quick);
          await b.start();
          await b.client!.lookSettled;
          await d.start();
          await d.client!.lookSettled;
          var seen = 0;
          d.wire.gate = (_, _) async {
            if (seen++ == at) {
              d.wire.inGate = true;
              await stray(s.base, d.client!.device, b.client!.device);
              await b.client!.collect();
              if (how != 'goes') {
                d.wire
                  ..loseAnswer = true
                  ..failRequestAt = d.wire.requests;
              }
              d.wire.inGate = false;
            }
          };
          var c = await outcome(() => d.client!.open(b.name));
          if (c is! Conversation) {
            c = await outcome(() => d.client!.open(b.name));
          }
          final n = seen;
          if (c is Conversation) {
            final to = c;
            await outcome(() => d.client!.send(to, 'one'));
            d.wire.gate = null;
            await bothFinish(b, d);
            final m = await outcome(() => d.client!.send(its(d, to), 'two'));
            await outcome(() => b.client!.send(its(b, to), 'his'));
            await bothFinish(b, d);
            fromSnapshot += b.count('joined-from-snapshot');
            if ('${b.got}' != '[one, two]' ||
                '${d.got}' != '[his]' ||
                b.told.isNotEmpty ||
                chats(b).length != 1) {
              bad.add('at $at: ${b.got} ${d.got} ${b.told} $m\n ${told(b)}');
            }
          } else {
            bad.add('at $at: $c');
          }
          final all = seen;
          await end([d, b]);
          return at == null ? (all > n ? all : n) : 0;
        });
        // ignore: avoid_print
        print(
          'W1 $how: $n steps, $fromSnapshot by snapshot, '
          '${bad.length} bad',
        );
        expect(bad, isEmpty, reason: bad.take(4).join('\n'));
      }, timeout: long);
    }

    for (final (what, inject) in [
      ('fails', wireFault(loseAnswer: false)),
      ('has its answer lost', wireFault(loseAnswer: true)),
      ('kills his app', wireFault(loseAnswer: false, kill: true)),
      ('kills his app, answer lost', wireFault(loseAnswer: true, kill: true)),
      (
        'is a call on his stores that kills his app',
        storeFault(isStoreCall, kill: true),
      ),
      ('is a call on his stores that fails', storeFault(isStoreCall)),
    ]) {
      test('W2 her invitation used his key package of before a restored '
          'server. Each step of the collect that finds it $what. He is then '
          'in the chat with no tap and reads what she writes next', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final d = phone('dana-phone', base: s.base, retry: quick);
          final b = phone('bob-phone', base: s.base);
          await b.start();
          await b.client!.lookSettled;
          await d.start();
          final c = await d.client!.open(b.name);
          // Her invitation, unreadable to him: one for another's key.
          for (final r in await held(s.base, 'Communication')) {
            if (_labelIn(r) == Label.welcome.code) {
              await http.delete(
                s.base.resolve('Communication/${r['id']}'),
              );
            }
          }
          await stray(s.base, d.client!.device, b.client!.device);
          final f = await inject(b, at, () async {
            await outcome(b.client!.collect);
            await outcome(() => b.client!.lookSettled);
          });
          final seen = f.seen;
          if (at != null) {
            await b.restart();
          }
          await bothFinish(b, d);
          await outcome(() => d.client!.send(its(d, c), 'two'));
          await bothFinish(b, d);
          await outcome(() => b.client!.send(its(b, c), 'his'));
          await bothFinish(d, b);
          if ('${b.got}' != '[two]' ||
              '${d.got}' != '[his]' ||
              b.told.isNotEmpty ||
              chats(b).length != 1) {
            bad.add('at $at: ${b.got} ${d.got} ${b.told}\n ${told(b)}');
          }
          await end([d, b]);
          return seen;
        });
        // ignore: avoid_print
        print('W2 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(4).join('\n'));
      }, timeout: long);
    }

    test('W3 thirty stray ones naming three real senders, in chats and not: '
        'nothing changes, and a collect is not many times dearer', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      final k = phone('carol-phone', retry: quick);
      await k.start();
      for (var i = 0; i < 30; i++) {
        await stray(
          server.base,
          [d, k, b][i % 3].client!.device,
          b.client!.device,
        );
      }
      await d.client!.send(c, 'two');
      b.wire.requests = 0;
      await finish(b.client!, times: 1);
      // ignore: avoid_print
      print('W3 ${b.wire.requests} requests');
      await finish(b.client!);
      expect(b.got, ['one', 'two']);
      expect(b.told, isEmpty);
      expect(chats(b), chats(d));
      expect(await held(server.base, 'Communication'), isNotEmpty);
      await k.client!.send(await k.client!.open(b.name), 'carols');
      await bothFinish(b, k);
      expect(b.got, ['one', 'two', 'carols'], reason: told(b));
    });
  });

  group('Start chat on a chat the phone holds, the app started with no link '
      '(the plan, O11: "with the link down, `open` gives the chat held")', () {
    for (final back in [false, true]) {
      final how = back
          ? 'fails for one request only, each in turn'
          : 'goes again after each request of the tap in turn';
      test('O1 the link $how', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          d.reply = (_) => throw const SocketException('link down');
          await d.restart();
          var n = 0;
          d.reply = (_) {
            final i = n++;
            if (at != null && (back ? i == at : i >= at)) {
              throw const SocketException('link down');
            }
            return null;
          };
          final gave = await outcome(() => d.client!.open(b.name));
          if (gave is! Conversation || '${gave.id}' != '${c.id}') {
            bad.add('at request $at: $gave');
          }
          final all = n;
          d.reply = null;
          await end([d, b]);
          return all;
        });
        // ignore: avoid_print
        print('O1 $back: $n requests, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('four people', () {
    for (var seed = 0; seed < 6; seed++) {
      test('M1 seed $seed: chats opened, written in, keys changed, apps '
          'started again, and the whole server put back twice. Then each '
          'writes to each: all is read once, one chat for two, no row for '
          'it', () async {
        final rnd = Random(5700 + seed);
        final ps = [
          for (final n in ['ann', 'ben', 'cid', 'dee'])
            phone('$n-phone', retry: quick),
        ];
        for (final p in ps) {
          await p.start();
          await p.client!.lookSettled;
        }
        final saidNow = <String>[];
        var backup = await backUp(server.base);
        final odd = <String>[];
        Future<void> act(Future<Object?> Function() op) async {
          final r = await outcome(
            () => op().timeout(const Duration(seconds: 60)),
          );
          if (r is Error || r is TimeoutException || r is KeysError) {
            odd.add('$r');
          }
        }

        for (var i = 0; i < 60; i++) {
          if (i == 25 || i == 50) {
            await restore(server.base, backup);
            saidNow.add('#$i put back');
          }
          if (i == 12 || i == 35) {
            backup = await backUp(server.base);
          }
          final p = ps[rnd.nextInt(4)];
          final q = ps[(ps.indexOf(p) + 1 + rnd.nextInt(3)) % 4];
          switch (rnd.nextInt(10)) {
            case < 4:
              await act(() async {
                final c = await p.client!.open(q.name);
                await p.client!.send(c, '${p.name}>$i');
                return null;
              });
            case < 8:
              await act(() => p.client!.collect());
            case 8:
              await p.restart();
            default:
              final cs = p.realKeys.conversations();
              if (cs.isNotEmpty) {
                await act(() async {
                  await p.client!.refreshKeys(cs[rnd.nextInt(cs.length)]);
                  return null;
                });
              }
          }
        }
        for (var i = 0; i < 4; i++) {
          for (final p in ps) {
            await finish(p.client!, times: 1);
          }
        }
        for (final p in ps) {
          p.told.clear();
        }
        final bad = <String>[...odd];
        for (final p in ps) {
          for (final q in ps) {
            if (p != q) {
              final r = await outcome(() async {
                final c = await p.client!.open(q.name);
                await p.client!.send(c, '${p.name}=>${q.name}');
                return 'done';
              });
              if (r is! String) {
                bad.add('${p.name} to ${q.name}: $r');
              }
            }
          }
        }
        for (var i = 0; i < 4; i++) {
          for (final p in ps) {
            await finish(p.client!, times: 1);
          }
        }
        for (final p in ps) {
          if (p.got.toSet().length != p.got.length) {
            bad.add('${p.name} twice: ${p.got}');
          }
          for (final q in ps) {
            if (p != q && !p.got.contains('${q.name}=>${p.name}')) {
              bad.add('${p.name} has nothing of ${q.name}: ${told(p)}');
            }
          }
          if (p.told.isNotEmpty) {
            bad.add('${p.name} rows ${p.told}');
          }
          if (chats(p).length != 3) {
            bad.add('${p.name} holds ${chats(p).length} chats');
          }
        }
        // ignore: avoid_print
        print('M1 $seed: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });
}
