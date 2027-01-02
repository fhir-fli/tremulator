// Fifty-sixth fresh review of F01 step 3 (2027-01-01, against r55-fixes): new
// tests against what the library is given when it joins, the invitation sent
// again after a restored server, the waits of several failing chats, clocks
// set while the app runs, and calls and purges beside other steps. The harness
// classes are review 37's and 55's, imported; the helpers other reviews'
// main() keep to themselves are repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'review37_test.dart' hide main;
import 'review55_test.dart' show LPhone;

const _outcome = '{"resourceType":"OperationOutcome"}';

/// The label of a Communication the server holds.
String? _labelIn(Map<String, Object?> r) => switch (r['category']) {
  [{'coding': [{'code': final String c}, ...]}, ...] => c,
  _ => null,
};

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

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review56');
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

  ChatMessage named(Phone p, Conversation c, String text) =>
      p.client!.messages(c.id, limit: 500).firstWhere((m) => m.text == text);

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

  /// What one call threw, or 'done'.
  Future<Object> threw(Future<Object?> Function() op) => outcome(op);

  group('what the library refuses is the fault of the bytes (the plan, '
      'thirty-fourth, N5; errors.dart, BytesRefused): never the store, which '
      'would have the same bytes tried again for good', () {
    /// [bytes] with one byte changed, at every place, and cut short.
    Iterable<(String, Uint8List)> damaged(Uint8List bytes, int step) sync* {
      for (var i = 0; i < bytes.length; i += step) {
        for (final x in [0x01, 0x80, 0xff]) {
          yield ('byte $i ^ $x', Uint8List.fromList(bytes)..[i] ^= x);
        }
      }
      for (var n = 0; n < bytes.length; n += step) {
        yield ('cut to $n', Uint8List.sublistView(bytes, 0, n));
      }
      yield ('a byte more', Uint8List.fromList([...bytes, 0]));
    }

    test('F1 an invitation damaged at every byte', () async {
      final a = await keyStore('a');
      final b = await keyStore('b');
      final c = await a.start();
      final change = await c.add([await b.makeKeyPackage()]);
      final bad = <String>[];
      var n = 0;
      for (final (what, w) in damaged(change.welcome!, 1)) {
        n++;
        for (final (call, e) in [
          ('inspect', await threw(() => b.inspect(w))),
          ('join', await threw(() => b.join(w))),
        ]) {
          if (e is! BytesRefused && !(call == 'inspect' && e is Uint8List)) {
            bad.add('$call, $what: ${e.runtimeType} $e');
          }
        }
      }
      // ignore: avoid_print
      print('F1 $n damaged, ${bad.length} bad');
      // And the good one is joined still.
      expect(await threw(() => b.join(change.welcome!)), isA<Conversation>());
      await a.close();
      await b.close();
      expect(bad, isEmpty, reason: bad.take(20).join('\n'));
    }, timeout: long);

    test('F2 a snapshot damaged at every byte: refused before and at the '
        'rejoin', () async {
      final a = await keyStore('a');
      final b = await keyStore('b');
      final c = await a.start();
      final change = await c.add([await b.makeKeyPackage()]);
      await c.confirm();
      final trusted = [a.identity.publicKey, b.identity.publicKey];
      final bad = <String>[];
      var n = 0;
      for (final (what, g) in damaged(change.snapshot.groupInfo, 1)) {
        n++;
        final s = Snapshot(groupInfo: g);
        for (final (call, e) in [
          (
            'verify',
            await threw(
              () => b.verifySnapshot(
                s,
                id: c.id,
                trusted: trusted,
                epoch: BigInt.one,
              ),
            ),
          ),
          (
            'rejoin',
            await threw(() => b.rejoin(s, id: c.id, trusted: trusted)),
          ),
        ]) {
          if (e is! BytesRefused) {
            bad.add('$call, $what: ${e.runtimeType} $e');
          }
        }
      }
      // ignore: avoid_print
      print('F2 $n damaged, ${bad.length} bad');
      expect(b.conversations(), isEmpty);
      final r = await threw(
        () => b.rejoin(change.snapshot, id: c.id, trusted: trusted),
      );
      expect(r, isA<Rejoined>());
      await a.close();
      await b.close();
      expect(bad, isEmpty, reason: bad.take(20).join('\n'));
    }, timeout: long);

    for (final external in [false, true]) {
      test('F3 a ${external ? 'rejoin' : 'key change'} damaged at every '
          'byte', () async {
        final a = await keyStore('a');
        final b = await keyStore('b');
        final c = await a.start();
        final change = await c.add([await b.makeKeyPackage()]);
        await c.confirm();
        final his = await b.join(change.welcome!);
        final Uint8List commit;
        if (external) {
          final snapshot = await his.snapshot();
          await c.destroy();
          commit = (await a.rejoin(
            snapshot,
            id: his.id,
            trusted: [b.identity.publicKey],
          )).commit;
        } else {
          commit = (await c.refreshKeys()).commit;
        }
        final bad = <String>[];
        var n = 0;
        for (final (what, m) in damaged(commit, 1)) {
          n++;
          final e = await threw(() => his.receive(m));
          if (e is! BytesRefused) {
            bad.add('$what: ${e.runtimeType} $e');
          }
        }
        // ignore: avoid_print
        print('F3 $external $n damaged, ${bad.length} bad');
        expect(await threw(() => his.receive(commit)), isA<ReceivedChange>());
        await a.close();
        await b.close();
        expect(bad, isEmpty, reason: bad.take(20).join('\n'));
      }, timeout: long);
    }
  });

  group('the invitation sent again (the plan, fifty-fifth, 2: "kept until the '
      'other is heard from, and sent again with the commit")', () {
    for (final (what, inject) in [
      ('each request of hers fails', wireFault(loseAnswer: false)),
      ('the answer to each is lost', wireFault(loseAnswer: true)),
      (
        'she dies as each leaves',
        wireFault(loseAnswer: false, kill: true),
      ),
      (
        'she dies as each has arrived',
        wireFault(loseAnswer: true, kill: true),
      ),
      ('each store call of hers fails', storeFault(isStoreCall)),
      ('she dies at each store call', storeFault(isStoreCall, kill: true)),
    ]) {
      for (final joined in [false, true]) {
        test('I1 she starts a chat and writes; '
            '${joined ? 'he reads it and she has not heard; ' : ''}the server '
            'is put back to before the chat and she collects: $what in turn. '
            'She starts again. He reads what she writes next, once, and she '
            'him, in one chat', () async {
          final bad = <String>[];
          final n = await eachStep((at, s) async {
            final d = phone('dana-phone', base: s.base);
            final b = phone('bob-phone', base: s.base);
            await d.start();
            await b.start();
            await d.client!.lookSettled;
            await b.client!.lookSettled;
            final backup = await held(s.base, 'Communication');
            final c = await d.client!.open(b.name);
            await d.client!.send(c, 'one');
            if (joined) {
              await finish(b.client!, times: 1);
            }
            await putBack(s.base, backup);
            final f = await inject(d, at, () async {
              await outcome(d.client!.collect);
              await outcome(() => d.client!.send(its(d, c), 'two'));
              await settle(d.client!);
            });
            // Bob reads what is there before she is back.
            await finish(b.client!, times: 1);
            await d.restart();
            await bothFinish(d, b);
            await outcome(() => d.client!.send(its(d, c), 'three'));
            await bothFinish(b, d);
            final his = await outcome(() => b.client!.open(d.name));
            if (his is Conversation) {
              await outcome(() => b.client!.send(his, 'his'));
            }
            await bothFinish(d, b);
            final want = [if (joined) 'one', 'two', 'three'];
            final wrong = [
              if ('${b.got.where((t) => t != 'two')}' !=
                      '${want.where((t) => t != 'two')}' ||
                  b.got.where((t) => t == 'two').length > 1)
                'he read ${b.got}',
              // 'two' may have failed before it was in the outbox.
              if (!b.got.contains('two') && said(d, c).contains('two'))
                "'two' stands as sent and was not read",
              if ('${d.got}' != '[his]') 'she read ${d.got}',
              if (b.told.isNotEmpty || d.told.isNotEmpty)
                'rows ${b.told} ${d.told}',
              if (chats(d).length != 1 || '${chats(d)}' != '${chats(b)}')
                'chats ${chats(d)} ${chats(b)}',
            ];
            if (wrong.isNotEmpty) {
              bad.add('at $at (${f.hit}): $wrong\n  ${told(d)}\n  ${told(b)}');
            }
            await end([d, b]);
            return f.seen;
          });
          // ignore: avoid_print
          print('I1 $what joined $joined: $n steps, ${bad.length} bad');
          expect(bad, isEmpty, reason: bad.take(4).join('\n'));
        }, timeout: long);
      }
    }

    for (final times in [2, 3]) {
      test('I2 the server is put back to before the chat $times times, he '
          'having seen nothing; he then reads what she writes', () async {
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone', retry: quick);
        await d.start();
        await b.start();
        final backup = await held(server.base, 'Communication');
        final c = await d.client!.open(b.name);
        for (var i = 0; i < times; i++) {
          await outcome(() => d.client!.send(its(d, c), 'm$i'));
          if (i.isOdd) {
            await d.client!.refreshKeys(its(d, c));
          }
          await putBack(server.base, backup);
        }
        await outcome(() => d.client!.send(its(d, c), 'last'));
        await bothFinish(b, d);
        expect(b.got, ['last'], reason: '${told(d)}\n${told(b)}');
        expect(b.told, isEmpty);
      });
    }

    test('I3 the one invited has his Device removed and registers again '
        'before the server is put back to before the chat. He reads what she '
        'writes next', () async {
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone', retry: quick);
      await d.start();
      await b.start();
      final backup = await held(server.base, 'Communication');
      final c = await d.client!.open(b.name);
      await d.client!.send(c, 'one');
      final was = b.client!.device;
      await http.delete(server.base.resolve('Device/$was'));
      await b.client!.close();
      b.client = null;
      await b.start();
      await putBack(server.base, backup);
      await outcome(() => d.client!.send(its(d, c), 'two'));
      await bothFinish(b, d);
      await outcome(() => d.client!.send(its(d, c), 'three'));
      await bothFinish(b, d);
      expect(b.got, contains('three'), reason: '${told(d)}\n${told(b)}');
    });

    test('I4 once he has been heard from the invitation is not kept, nor '
        'sent again after a restored server', () async {
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone', retry: quick);
      await d.start();
      await b.start();
      final backup = await held(server.base, 'Communication');
      final c = await d.client!.open(b.name);
      await d.client!.send(c, 'one');
      await bothFinish(b, d);
      Map<String, Object?> state() =>
          jsonDecode(utf8.decode(d.realHistory.state('client-state')!))
              as Map<String, Object?>;
      expect(state()['invited'], isEmpty);
      final sent = d.count('welcome-sent');
      await putBack(server.base, backup);
      await d.restart();
      await outcome(() => d.client!.send(its(d, c), 'two'));
      await bothFinish(b, d);
      expect(b.got, ['one', 'two']);
      expect(d.count('welcome-sent'), sent);
    });
  });

  group('a key package used once (RFC 9420 section 10, rfc9420.txt: '
      '"KeyPackages are intended to be used only once and SHOULD NOT be '
      'reused")', () {
    for (final waits in [false, true]) {
      test(
        'S1 Dana and Bob have a chat; the server is put back to before it, '
        'so the key package she took is there again. '
        '${waits ? 'Bob collects, and then ' : 'Bob has not collected '
                  'when '}Carol starts a chat with him and writes. He reads '
        'it${waits ? '' : ', or a row counts it, and what she writes next'}',
        () async {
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
          if (waits) {
            await finish(b.client!);
          }
          final his = await k.client!.open(b.name);
          await k.client!.send(his, 'carols');
          await bothFinish(b, k);
          await outcome(() => k.client!.send(its(k, his), 'again'));
          await bothFinish(b, k);
          // ignore: avoid_print
          print(
            'S1 $waits: he read ${b.got}, rows ${b.told}; she shows '
            '${said(k, his)}\n  ${told(b)}',
          );
          // Carol's first was sealed for a key his phone deleted when it was
          // used, and no phone had told the server yet: nothing can read it
          // (RFC 9420 section 16.8 has the key deleted). It is counted by a
          // row, and she is read from then on.
          expect(
            b.got,
            ['one', if (waits) 'carols', 'again'],
            reason: told(b),
          );
          if (!waits) {
            expect(b.told, isNotEmpty, reason: told(b));
          }
        },
      );
    }
    test('S2 the same, and then time passes: Bob collects, starts his app '
        'again and Carol writes more. Her messages come without either '
        'doing anything else (the brief of these reviews: no message lost '
        'silently, two people end in one chat)', () async {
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
      await putBack(server.base, backup);
      await finish(b.client!);
      final his = await k.client!.open(b.name);
      for (var i = 0; i < 4; i++) {
        await outcome(() => k.client!.send(its(k, his), 'm$i'));
        await bothFinish(b, k);
        await b.restart();
        await k.restart();
        await bothFinish(b, k);
      }
      // ignore: avoid_print
      print(
        'S2 left alone: he read ${b.got}, rows ${b.told}, holds ${chats(b)}; '
        'her ticks ${[for (var i = 0; i < 4; i++) named(k, his, 'm$i').ticks]}',
      );
      final alone = [...b.got];
      final gave = await outcome(() => b.client!.open(k.name));
      await outcome(() => k.client!.send(its(k, his), 'after his tap'));
      await bothFinish(b, k);
      // ignore: avoid_print
      print('S2 he taps Start chat: $gave, he read ${b.got}');
      expect(alone, contains('m3'), reason: '${told(b)}\n${told(k)}');
    });
    test('S3 the same with an hour gone by (deviceCheck, 1 s here) before '
        'Carol comes: the used package is gone and he reads her', () async {
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone', retry: quick)
        ..deviceCheck = const Duration(seconds: 1);
      final k = phone('carol-phone', retry: quick);
      await b.start();
      await b.client!.lookSettled;
      await d.start();
      await k.start();
      final backup = await held(server.base, 'Communication');
      await d.client!.send(await d.client!.open(b.name), 'one');
      await bothFinish(b, d);
      await putBack(server.base, backup);
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      await finish(b.client!);
      await k.client!.send(await k.client!.open(b.name), 'carols');
      await bothFinish(b, k);
      expect(b.got, ['one', 'carols'], reason: told(b));
    });
  });

  group('how often a phone with failing chats collects (the plan, '
      'fifty-fifth, 3, and fifty-third, 4)', () {
    for (final (what, fails) in <(String, Set<int> Function(int))>[
      ('one after another', (n) => {n % 4}),
      ('two at a time, in turn', (n) => {n % 4, (n + 1) % 4}),
      (
        'two of them by turns with the other two',
        (n) {
          return n.isEven ? {0, 1} : {2, 3};
        },
      ),
      ('one each time and one of the others by turns', (n) => {0, 1 + n % 3}),
      ('by chance', (n) => {Random(n).nextInt(4), Random(n * 7).nextInt(4)}),
    ]) {
      test('W1 four chats fail $what, for 12 s at a retry of 200 ms; a fifth '
          'writes to her meanwhile and it is read within 10 s', () async {
        final b = phone('bob-phone', retry: quick);
        await b.start();
        final ids = <String>[];
        for (final n in ['a', 'b', 'c', 'd']) {
          final p = phone('$n-phone');
          await p.start();
          ids.add(conversationKey((await p.client!.open(b.name)).id));
          await finish(b.client!, times: 1);
          await end([p]);
        }
        final e = phone('e-phone');
        await e.start();
        final five = await e.client!.open(b.name);
        await finish(b.client!, times: 2);
        var collects = 0;
        b.reply = (r) {
          final q = r.url.queryParameters;
          if (r.method != 'GET') {
            return null;
          }
          if (q['status'] == 'in-progress' && q.containsKey('recipient')) {
            collects++;
          }
          final of = ids.indexWhere((k) => '${q['identifier']}'.contains(k));
          return of >= 0 && fails(collects).contains(of)
              ? (500, _outcome)
              : null;
        };
        await b.client!.listen();
        await outcome(b.client!.collect);
        await Future<void>.delayed(const Duration(seconds: 12));
        final alone = collects;
        final w = Stopwatch()..start();
        await e.client!.send(five, 'five');
        while (!b.got.contains('five') && w.elapsed.inSeconds < 20) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        // ignore: avoid_print
        print('W1 $what: $alone collects, read after ${w.elapsed}');
        expect(b.got, ['five']);
        expect(w.elapsed, lessThan(const Duration(seconds: 10)));
        expect(alone, lessThan(20), reason: told(b));
      });
    }
  });

  group('a call of her own while her rejoin waits (the plan: call setup goes '
      'in the epoch the others are in, twenty-sixth)', () {
    for (final (what, inject) in [
      ('each request fails', wireFault(loseAnswer: false)),
      ('the answer to each is lost', wireFault(loseAnswer: true)),
      ('each store call fails', storeFault(isStoreCall)),
      (
        'she dies at each store call',
        storeFault(isStoreCall, kill: true),
      ),
    ]) {
      test('R1 $what in turn of the collect in which she rejoins; then she '
          'calls. Where the call was taken it rings once', () async {
        final bad = <String>[];
        var rang = 0;
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          await breakStep(d, c);
          final f = await inject(d, at, () async {
            await outcome(d.client!.collect);
          });
          if (d.faults.dead) {
            await d.restart();
          }
          final gave = await outcome(
            () => d.client!.sendCall(its(d, c), 'ring'),
          );
          await bothFinish(b, d, rounds: 2);
          if (gave == 'done') {
            rang++;
          }
          if ((gave == 'done' && '${b.calls}' != '[ring]') ||
              b.calls.length > 1) {
            bad.add('at $at (${f.hit}): $gave, he was rung ${b.calls}');
          }
          if (gave != 'done') {
            final again = await outcome(
              () => d.client!.sendCall(its(d, c), 'again'),
            );
            await bothFinish(b, d, rounds: 2);
            if (again != 'done' || !b.calls.contains('again')) {
              bad.add('at $at (${f.hit}): $gave, then $again, ${b.calls}');
            }
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('R1 $what: $n steps, $rang rang, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('a purge beside the ticks', () {
    for (final (what, inject) in [
      ('each store call', alsoAtStoreCall),
      ('each request', alsoAtRequest),
    ]) {
      test('P1 he reads three messages, and as his phone sends the ticks the '
          'hour they are deleted in ends, at $what in turn. Her phone shows '
          'them read (the plan: "no extra purges"; ticks truthful)', () async {
        final bad = <String>[];
        var purged = 0;
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          final texts = ['x', 'y', 'z'];
          for (final t in texts) {
            await d.client!.send(c, t);
          }
          await finish(b.client!, times: 1);
          final ids = [for (final t in texts) named(b, c, t).id];
          final f =
              await inject(() async {
                b.wire.dateShift = const Duration(days: 10, hours: 2);
                await outcome(b.client!.mailbox.deviceHeld);
                await b.client!.purgesSettled;
              })(b, at, () async {
                await b.client!.markSeen(its(b, c), ids);
                await settle(b.client!);
              });
          await finish(b.client!, times: 1);
          await b.restart();
          b.wire.dateShift = const Duration(days: 10, hours: 2);
          await finish(b.client!, times: 2);
          await finish(d.client!, times: 2);
          purged += b.count('purged');
          final shows = [
            for (final t in texts) named(d, c, t).ticks['bob-phone'],
          ];
          if ('$shows' != '[2, 2, 2]') {
            bad.add('at $at (${f.hit}): $shows\n  ${told(b)}');
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('P1 $what: $n steps, $purged purges, ${bad.length} bad');
        expect(purged, greaterThan(0), reason: 'the harness');
        expect(bad, isEmpty, reason: bad.take(4).join('\n'));
      }, timeout: long);
    }
  });

  group('Start chat on a chat the phone holds', () {
    for (final how in ['fails', 'is answered 500']) {
      test('O1 each request of the tap $how. He is given the chat on the '
          'phone (the plan, O11: "with the link down, `open` gives the chat '
          'held")', () async {
        final (d, b, c) = await pair();
        final bad = <String>[];
        var n = 0;
        d.reply = (r) {
          n++;
          return null;
        };
        await d.client!.open(b.name);
        final all = n;
        for (var at = 0; at < all; at++) {
          n = 0;
          // From there on: the link is gone.
          d.reply = (r) {
            if (n++ < at) {
              return null;
            }
            if (how == 'fails') {
              throw const SocketException('link down');
            }
            return (500, _outcome);
          };
          final gave = await outcome(() => d.client!.open(b.name));
          if (gave is! Conversation || '${gave.id}' != '${c.id}') {
            bad.add('from request $at of $all: $gave');
          }
        }
        d.reply = null;
        // ignore: avoid_print
        print('O1 $how: $all requests, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      });
    }
  });

  group('blobs a stranger posts (the plan, A1, A2: one blob must not stop the '
      'other messages)', () {
    final odd = <String, Map<String, Object?>>{
      'data that is not base64': {
        'payload': [
          {
            'contentAttachment': {'contentType': 'message/mls', 'data': 'a!b'},
          },
        ],
      },
      'data cut short': {
        'payload': [
          {
            'contentAttachment': {
              'contentType': 'message/mls',
              'data': 'QUJDR',
            },
          },
        ],
      },
      'text for a payload': {
        'payload': [
          {'contentString': 'hello'},
        ],
      },
      'no payload': {},
      'a payload with an address only': {
        'payload': [
          {
            'contentAttachment': {'url': 'http://example.org/x'},
          },
        ],
      },
    };
    for (final label in [Label.message, Label.welcome, Label.commit]) {
      for (final MapEntry(key: what, value: body) in odd.entries) {
        test('B1 a ${label.code} with $what. He reads what Dana writes after '
            'it, and she him', () async {
          final (d, b, c) = await pair();
          final epoch = await its(d, c).epoch();
          final r = await http.post(
            server.base.resolve('Communication'),
            headers: {'content-type': 'application/fhir+json'},
            body: jsonEncode({
              'resourceType': 'Communication',
              'status': 'in-progress',
              'category': [
                {
                  'coding': [
                    {'system': labelSystem, 'code': label.code},
                  ],
                },
              ],
              if (label == Label.commit)
                'identifier': [
                  {
                    'system': commitSystem,
                    'value': '${conversationKey(c.id)}:${epoch + BigInt.one}',
                  },
                ],
              'recipient': [
                {'reference': 'Device/${b.client!.device}'},
              ],
              'sender': {'reference': 'Device/${d.client!.device}'},
              ...body,
            }),
          );
          final gave = await outcome(() => d.client!.send(c, 'after'));
          final problems = await finish(b.client!);
          final his = await outcome(() => b.client!.send(its(b, c), 'his'));
          await finish(d.client!);
          // ignore: avoid_print
          print(
            'B1 ${label.code} $what: the server said ${r.statusCode}; '
            '${gave is List ? 'sent' : gave}; he ${b.got}, she ${d.got}, '
            '${his is List ? 'sent' : his}; $problems',
          );
          expect(
            [b.got, d.got],
            [
              ['one', 'after'],
              ['his'],
            ],
            reason: '$r ${r.body}\n${told(d)}\n${told(b)}',
          );
        });
      }
    }
  });

  group("a phone's own clock is set while the app runs", () {
    for (final (who, off) in [
      ('Bob', const Duration(days: 400)),
      ('Bob', const Duration(days: -400)),
      ('Dana', const Duration(days: 400)),
      ('Dana', const Duration(days: -400)),
    ]) {
      test('C1 the clock of $who jumps $off and back again, the app started '
          'again each time. Each reads the other throughout, once, and no '
          'message goes before its time (the plan, "Purge time follows the '
          "server's clock\")", () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final p = who == 'Bob' ? b : d;
        final want = <String>['one'];
        final back = <String>[];
        for (final (i, now) in [
          off,
          off,
          Duration.zero,
          Duration.zero,
        ].indexed) {
          p.off = now;
          if (i.isEven) {
            await p.restart();
          }
          await d.client!.send(its(d, c), 'h$i');
          want.add('h$i');
          await bothFinish(b, d, rounds: 1);
          await b.client!.send(its(b, c), 'b$i');
          back.add('b$i');
          await bothFinish(d, b, rounds: 1);
          await p.client!.wake();
        }
        // And a third phone can still start a chat with that one.
        final k = phone('carol-phone', retry: quick);
        await k.start();
        final hers = await k.client!.open(p.name);
        await k.client!.send(hers, 'carol');
        await finish(p.client!);
        expect(
          [b.got.where((t) => t != 'carol'), d.got.where((t) => t != 'carol')],
          [want, back],
          reason: '${told(d)}\n${told(b)}',
        );
        expect(p.got.last, 'carol');
        expect(said(d, c).toSet(), {...want, ...back});
        expect(said(b, c).toSet(), {...want, ...back});
        expect([b.told, d.told], [isEmpty, isEmpty]);
        // ignore: avoid_print
        print(
          'C1 $who $off: key changes ${d.count('refreshed-keys')} '
          '${b.count('refreshed-keys')}',
        );
      });
    }
  });

  group('the server goes down and comes back restored from a backup while a '
      'phone is in the middle of something (the plan, fiftieth, 10: "each '
      'phone keeps its last 16 commits and puts back those the server has '
      'lost")', () {
    for (final (what, before) in [
      ('changes her key', 0),
      ('must rejoin', 0),
      ('must rejoin, after a key change of hers Bob has not seen', 1),
    ]) {
      for (final posted in [false, true]) {
        test('D1 Dana $what, Bob away: at each of her requests in turn the '
            'server ${posted ? 'takes it and then goes' : 'goes'} down, and '
            'comes back as it was before all of that. Each then reads the '
            'other', () async {
          final bad = <String>[];
          final n = await eachStep((at, s) async {
            final (d, b, c) = await pair(base: s.base);
            await bothFinish(d, b, rounds: 1);
            final backup = await held(s.base, 'Communication');
            for (var i = 0; i < before; i++) {
              await d.client!.refreshKeys(its(d, c));
            }
            final rejoins = what.startsWith('must');
            if (rejoins) {
              await breakStep(d, c);
            }
            // Down from that request until it is restored.
            var seen = 0;
            var down = false;
            String? hit;
            d.reply = (r) {
              if (down) {
                throw const SocketException('server down');
              }
              if (seen++ == at) {
                down = true;
                hit = '${r.method} ${_labelOf(r) ?? ''} ${r.url.path}';
                if (posted) {
                  d.wire.loseNextPostAnswer = r.method == 'POST';
                } else {
                  throw const SocketException('server down');
                }
              }
              return null;
            };
            await outcome(
              rejoins
                  ? d.client!.collect
                  : () => d.client!.refreshKeys(its(d, c)),
            );
            await settle(d.client!);
            await putBack(s.base, backup);
            d.reply = null;
            d.wire.loseNextPostAnswer = false;
            await finish(d.client!);
            final gave = await outcome(
              () => d.client!.send(its(d, c), 'hers'),
            );
            await bothFinish(b, d);
            final his = await outcome(
              () => b.client!.send(its(b, c), 'his'),
            );
            await bothFinish(d, b);
            await outcome(() => d.client!.open(b.name));
            await outcome(() => b.client!.open(d.name));
            await outcome(() => d.client!.send(its(d, c), 'hers 2'));
            await bothFinish(b, d);
            await outcome(() => b.client!.send(its(b, c), 'his 2'));
            await bothFinish(d, b);
            if ('${b.got}' != '[one, hers, hers 2]' ||
                '${d.got}' != '[his, his 2]') {
              bad.add(
                'at $at ($hit): he read ${b.got}, rows ${b.told}; she '
                '${d.got}, rows ${d.told}; ${gave is List ? 'sent' : gave}, '
                '${his is List ? 'sent' : his}; epochs '
                '${await its(d, c).epoch()} ${await its(b, c).epoch()}'
                '\n  ${told(d)}\n  ${told(b)}',
              );
            }
            await end([d, b]);
            return seen;
          });
          // ignore: avoid_print
          print('D1 $what, $posted: $n steps, ${bad.length} bad');
          expect(bad, isEmpty, reason: bad.join('\n'));
        }, timeout: long);
      }
    }
    for (final who in ['Dana', 'Bob']) {
      test('D2 the single case: the link fails as the commit of her rejoin '
          'leaves, and the server comes back as it was before the key change '
          'before it. Both start their apps again, and then $who changes the '
          'key. Each reads the other, before that and after', () async {
        final (d, b, c) = await pair();
        final backup = await held(server.base, 'Communication');
        await breakStep(d, c);
        var down = false;
        d.reply = (r) {
          // The commit sent twice under epoch 2 is the one before.
          if (_labelOf(r) == Label.commit.code &&
              (r as http.Request).body.contains('${conversationKey(c.id)}:3')) {
            down = true;
          }
          return down ? throw const SocketException('server down') : null;
        };
        await outcome(d.client!.collect);
        await settle(d.client!);
        expect(down, isTrue, reason: 'the harness');
        await putBack(server.base, backup);
        d.reply = null;
        await d.restart();
        await b.restart();
        await bothFinish(d, b);
        await outcome(() => d.client!.send(its(d, c), 'hers'));
        await bothFinish(b, d);
        await outcome(() => b.client!.send(its(b, c), 'his'));
        await bothFinish(d, b);
        final before = '${b.got} ${d.got}, rows ${b.told} ${d.told}';
        final p = who == 'Dana' ? d : b;
        final gave = await outcome(() => p.client!.refreshKeys(its(p, c)));
        await bothFinish(d, b);
        await outcome(() => d.client!.send(its(d, c), 'hers 2'));
        await bothFinish(b, d);
        await outcome(() => b.client!.send(its(b, c), 'his 2'));
        await bothFinish(d, b);
        // ignore: avoid_print
        print(
          'D2 $who: before $before; the key change $gave; after '
          '${b.got} ${d.got}, rows ${b.told} ${d.told}',
        );
        expect(
          [b.got, d.got],
          [
            ['one', 'hers', 'hers 2'],
            ['his', 'his 2'],
          ],
          reason: '${told(d)}\n${told(b)}',
        );
      });
    }
    for (final rejoined in [false, true]) {
      test('D3 Dana ${rejoined ? 'has joined again' : 'changed her key twice '
                    'and wrote'}; Bob collects and at each of his requests in '
          'turn the server goes down, and comes back as it was before all of '
          'that. Each then reads the other', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          await bothFinish(d, b, rounds: 1);
          final backup = await held(s.base, 'Communication');
          if (rejoined) {
            await breakStep(d, c);
            await d.client!.collect();
          } else {
            await d.client!.refreshKeys(its(d, c));
            await d.client!.refreshKeys(its(d, c));
          }
          await d.client!.send(its(d, c), 'two');
          var seen = 0;
          var down = false;
          b.reply = (r) {
            if (down || seen++ == at) {
              down = true;
              throw const SocketException('server down');
            }
            return null;
          };
          await outcome(b.client!.collect);
          await settle(b.client!);
          await putBack(s.base, backup);
          b.reply = null;
          // He is back first, and writes.
          await finish(b.client!);
          await outcome(() => b.client!.send(its(b, c), 'his'));
          await bothFinish(d, b);
          await outcome(() => d.client!.send(its(d, c), 'hers'));
          await bothFinish(b, d);
          await outcome(() => b.client!.send(its(b, c), 'his 2'));
          await bothFinish(d, b);
          // 'two' may be gone with the server, and 'his' written in an
          // epoch she has left: named limits of a restored server.
          if (!b.got.contains('hers') ||
              !d.got.contains('his 2') ||
              b.got.toSet().length != b.got.length ||
              d.got.toSet().length != d.got.length) {
            bad.add(
              'at $at: he read ${b.got}, rows ${b.told}; she ${d.got}, rows '
              '${d.told}\n  ${told(d)}\n  ${told(b)}',
            );
          }
          await end([d, b]);
          return seen;
        });
        // ignore: avoid_print
        print('D3 $rejoined: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    for (final rejoins in [false, true]) {
      test(
        "D4 the server is put back just as Dana's "
        '${rejoins ? 'rejoin' : 'key change'} goes to it, to before the '
        'change under it, which Bob, away, never had: it holds the later '
        'one alone. Each then reads the other (the plan, fiftieth, 10)',
        () async {
          final (d, b, c) = await pair(retry: quick, peerRetry: quick);
          await bothFinish(d, b, rounds: 1);
          final backup = await held(server.base, 'Communication');
          if (rejoins) {
            await breakStep(d, c);
          } else {
            await d.client!.refreshKeys(its(d, c));
          }
          var put = false;
          d.wire.gate = (what, posted) async {
            if (!put && posted == Label.commit.code) {
              put = true;
              await putBack(server.base, backup);
            }
          };
          await outcome(
            rejoins
                ? d.client!.collect
                : () => d.client!.refreshKeys(its(d, c)),
          );
          d.wire.gate = null;
          expect(put, isTrue, reason: 'the harness');
          await outcome(() => d.client!.send(its(d, c), 'hers'));
          await bothFinish(b, d);
          await outcome(() => b.client!.send(its(b, c), 'his'));
          await bothFinish(d, b);
          expect(
            [b.got.last, d.got.lastOrNull],
            ['hers', 'his'],
            reason: '${told(d)}\n${told(b)}',
          );
        },
      );
    }

    // For M1's seed 43, once in the whole suite of 2027-01-01 (r58-fixes).
    test(
      "D5 Bob's invitation is lost. Dana's key change reached the server and "
      'she must rejoin; he joins from the snapshot beside that change, and '
      'the server is put back to before it. He alone can give it back. Each '
      'then reads the other (the plan, fiftieth, 10)',
      () async {
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone', retry: quick);
        await d.start();
        await b.start();
        final c = await d.client!.open(b.name);
        for (final r in await held(server.base, 'Communication')) {
          if (jsonEncode(r['category']).contains('"${Label.welcome.code}"')) {
            await http.delete(server.base.resolve('Communication/${r['id']}'));
          }
        }
        final backup = await held(server.base, 'Communication');
        await breakStep(d, c);
        // Offered again, and the link goes before she reads the answer's
        // epoch: she has nothing left to offer.
        var offered = false;
        var down = true;
        d.reply = (r) {
          if (offered && down) {
            throw const SocketException('link down');
          }
          if (r is http.Request &&
              r.method == 'POST' &&
              r.body.contains('"${Label.commit.code}"')) {
            offered = true;
          }
          return null;
        };
        await outcome(d.client!.collect);
        expect(offered, isTrue, reason: 'the harness');
        expect(d.count('commit-reoffered'), 1, reason: 'the harness');
        final bc = await b.client!.open(d.name);
        expect(bc.id, c.id);
        expect(b.count('joined-from-snapshot'), 1, reason: 'the harness');
        await putBack(server.base, backup);
        down = false;
        await bothFinish(b, d);
        await outcome(() => b.client!.send(its(b, c), 'his'));
        await bothFinish(d, b);
        await outcome(() => d.client!.send(its(d, c), 'hers'));
        await bothFinish(b, d);
        expect(
          [b.got.lastOrNull, d.got.lastOrNull],
          ['hers', 'his'],
          reason: '${told(d)}\n${told(b)}',
        );
      },
    );

    test(
      'D6 the change under the newest is gone from the server, and neither '
      'phone has it to give back. Bob is before it, Dana after. Each then '
      'reads the other, one message of hers not read and counted (ours)',
      () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await bothFinish(d, b, rounds: 1);
        await d.client!.refreshKeys(its(d, c));
        final under = [
          for (final r in await held(server.base, 'Communication'))
            if (jsonEncode(r['identifier']).contains(':2"')) r['id'],
        ];
        expect(under, hasLength(1), reason: 'the harness');
        await d.client!.refreshKeys(its(d, c));
        d.realHistory.setState(
          'commits-${conversationKey(c.id)}',
          Uint8List.fromList(utf8.encode('{}')),
        );
        await http.delete(
          server.base.resolve('Communication/${under.single}'),
        );
        await outcome(() => d.client!.send(its(d, c), 'hers'));
        await bothFinish(b, d);
        await outcome(() => b.client!.send(its(b, c), 'his'));
        await bothFinish(d, b);
        await outcome(() => d.client!.send(its(d, c), 'hers 2'));
        await bothFinish(b, d);
        expect(b.count('gap-crossed'), isPositive, reason: told(b));
        expect(
          [b.got.last, d.got.lastOrNull],
          ['hers 2', 'his'],
          reason: '${told(d)}\n${told(b)}',
        );
        expect(b.got.contains('hers') || b.told.isNotEmpty, isTrue);
      },
    );
  });

  group('a snapshot beside a key change that is not its own (the plan, '
      'twenty-first and B1: a server answer that is wrong)', () {
    for (final what in [
      'signed wrong',
      'of the epoch before',
      'of another chat',
      'left out',
    ]) {
      test('N1 Dana changes her key and the snapshot beside it is $what when '
          'Bob reads it. Both go on, each message read once. Bob changes his; '
          'she must rejoin then, and both go on', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        Object? other;
        if (what == 'of another chat') {
          final k = phone('carol-phone');
          await k.start();
          await k.client!.open(b.name);
          for (final r in await held(server.base, 'Communication')) {
            if (_labelIn(r) == Label.commit.code && '$r'.contains(':1')) {
              if (!'${r['identifier']}'.contains(conversationKey(c.id))) {
                other = (r['payload']! as List)[1];
              }
            }
          }
        }
        for (final r in await held(server.base, 'Communication')) {
          if (what == 'of the epoch before' &&
              _labelIn(r) == Label.commit.code &&
              '${r['identifier']}'.contains(conversationKey(c.id))) {
            other = (r['payload']! as List)[1];
          }
        }
        await d.client!.refreshKeys(its(d, c));
        var changed = 0;
        for (final r in await held(server.base, 'Communication')) {
          final id = '${r['identifier']}';
          if (_labelIn(r) != Label.commit.code ||
              !id.contains(conversationKey(c.id)) ||
              !id.contains('${conversationKey(c.id)}:2')) {
            continue;
          }
          final payload = [...r['payload']! as List];
          switch (what) {
            case 'signed wrong':
              final at = (payload[1] as Map)['contentAttachment'] as Map;
              final bytes = base64Decode(at['data'] as String);
              // Its signature ends it (RFC 9420 section 12.4.3).
              bytes[bytes.length - 1] ^= 1;
              payload[1] = {
                'contentAttachment': {...at, 'data': base64Encode(bytes)},
              };
            case 'left out':
              payload.removeAt(1);
            case _:
              payload[1] = other;
          }
          changed++;
          final a = await http.put(
            server.base.resolve('Communication/${r['id']}'),
            headers: {'content-type': 'application/fhir+json'},
            body: jsonEncode({...r, 'payload': payload}),
          );
          expect(a.statusCode, anyOf(200, 201), reason: a.body);
        }
        expect(changed, 1, reason: 'the harness');
        await d.client!.send(its(d, c), 'two');
        await bothFinish(b, d);
        await b.client!.send(its(b, c), 'his');
        await bothFinish(d, b);
        // The next key change brings a good one.
        await b.client!.refreshKeys(its(b, c));
        await bothFinish(d, b);
        await breakStep(d, c);
        await finish(d.client!);
        await outcome(() => d.client!.send(its(d, c), 'three'));
        await bothFinish(b, d);
        await outcome(() => b.client!.send(its(b, c), 'four'));
        await bothFinish(d, b);
        expect(
          [b.got, d.got],
          [
            ['one', 'two', 'three'],
            ['his', 'four'],
          ],
          reason: '${told(d)}\n${told(b)}',
        );
        expect([b.told, d.told], [isEmpty, isEmpty]);
        expect((await its(b, c).members()).length, 2);
      });
    }
  });

  test('G1 Bob, in no chat yet, has his Device taken away by the '
      'administrator, and a new phone registers under his name with new '
      'keys, the old key packages still on the server. Dana starts a chat '
      'and each reads the other', () async {
    final old = phone('bob-phone');
    final b = phone('bob-phone', retry: quick);
    final d = phone('dana-phone', retry: quick);
    await old.start();
    await old.client!.lookSettled;
    final was = old.client!.device;
    await end([old]);
    await http.delete(server.base.resolve('Device/$was'));
    await b.start();
    await d.start();
    final c = await d.client!.open(b.name);
    await d.client!.send(c, 'one');
    await bothFinish(b, d);
    await b.client!.send(its(b, c), 'his');
    await bothFinish(d, b);
    expect(
      [b.got, d.got],
      [
        ['one'],
        ['his'],
      ],
      reason: '${told(d)}\n${told(b)}',
    );
  });

  test('N2 phones with names a hospital might give: each opens the chat and '
      r'is read (R4B search.html escapes only "$", ",", "|" and a backslash, '
      'which are left out here as known)', () async {
    final bad = <String>[];
    for (final name in [
      "Dr. O'Brien & co",
      'Ward 4 + ICU #2',
      '100% night phone?',
      'Jos\u00e9 \u00c5ngstr\u00f6m',
      'Jose\u0301',
      '\u5185\u79d1 \u{1F3E5}',
      'a=b;c/d:e',
      '"quoted" <tag>',
      'two  spaces',
    ]) {
      final s = await TestServer.start();
      servers.add(s);
      final d = phone('dana-phone', base: s.base, retry: quick);
      final b = phone(name, base: s.base, retry: quick);
      await d.start();
      await b.start();
      final c = await outcome(() => d.client!.open(name));
      if (c is! Conversation) {
        bad.add('$name: $c');
        continue;
      }
      await d.client!.send(c, 'one');
      await bothFinish(b, d);
      await outcome(() => b.client!.send(its(b, c), 'his'));
      await bothFinish(d, b);
      if ('${b.got}${d.got}' != '[one][his]' ||
          named(d, c, 'one').ticks[name] != 1) {
        bad.add('$name: ${b.got} ${d.got} ${named(d, c, 'one').ticks}');
      }
      await end([d, b]);
    }
    expect(bad, isEmpty, reason: bad.join('\n'));
  });

  // The clock Dart itself reads, moved: needs tool/clock.c loaded first
  // (tool/client_suite.sh does that). Skipped without it.
  final wall = DynamicLibrary.process();
  final canSet = wall.providesSymbol('r56_set');
  for (final off in [
    Duration.zero,
    const Duration(hours: -1),
    const Duration(minutes: -2),
    const Duration(hours: 1),
  ]) {
    test('T1 Dana made the chat and her invitation is not on the server '
        'yet. Bob taps Start chat (it waits 4 s at most, inviteWait), and '
        "his phone's clock is set by $off a second later. He has an answer "
        'within 15 s (the brief of these reviews: no hang)', () async {
      void set(Duration by) =>
          wall.lookupFunction<Void Function(Long), void Function(int)>(
            'r56_set',
          )(
            by.inSeconds,
          );
      addTearDown(() => set(Duration.zero));
      final d = phone('dana-phone');
      final b = phone('bob-phone', retry: quick)
        ..inviteWait = const Duration(seconds: 4);
      await d.start();
      await b.start();
      d.reply = (r) =>
          _labelOf(r) == Label.welcome.code ? (500, _outcome) : null;
      await d.client!.open(b.name);
      final w = Stopwatch()..start();
      Object? gave;
      final tap = outcome(() => b.client!.open(d.name)).then((g) {
        gave = g;
        return w.elapsed;
      });
      await Future<void>.delayed(const Duration(seconds: 1));
      final before = DateTime.now();
      set(off);
      expect(
        DateTime.now().difference(before).inMinutes,
        closeTo(off.inMinutes, 1),
        reason: 'the harness',
      );
      await Future.any([
        tap,
        Future<void>.delayed(const Duration(seconds: 15)),
      ]);
      // ignore: avoid_print
      print('T1 $off: ${w.elapsed} $gave');
      expect(gave, isNotNull, reason: told(b));
    }, skip: canSet ? false : 'no clock to move');
  }

  test(
    'M1 random: three people, a chat for each two, as review 55 M1, with the '
    'server put back three times, once perhaps to before any chat, Devices '
    'removed, and clocks that jump. Nothing is shown twice, each two end in '
    'one chat, and once all are back each reads the others',
    () async {
      final bad = <String>[];
      var next = 0;
      Future<void> round(int seed) async {
        final r = Random(56000 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final ps = [
          for (final n in ['dana', 'bob', 'carol'])
            phone('$n-phone', base: s.base, retry: quick),
        ];
        for (final p in ps) {
          await p.start();
        }
        final steps = <String>[];
        Future<Object> say(LPhone p, LPhone q, String t) => outcome(() async {
          final c = await p.client!.open(q.name);
          return p.client!.send(c, t);
        });
        void faulty({required bool on}) {
          for (final p in ps) {
            p.wire.loseNextPostAnswer = false;
            p.reply = !on
                ? null
                : (q) {
                    switch (r.nextInt(40)) {
                      case 0:
                        throw const SocketException('link down');
                      case 1 when q.method == 'POST':
                        p.wire.loseNextPostAnswer = true;
                    }
                    return null;
                  };
          }
        }

        var backup = await held(s.base, 'Communication');
        faulty(on: true);
        for (var i = 0; i < 24; i++) {
          if (i % 8 == 3 && r.nextBool()) {
            steps.add('BACKUP');
            backup = await held(s.base, 'Communication');
          }
          if (i % 8 == 6) {
            steps.add('PUT BACK');
            // Nobody reaches a server that is being restored.
            for (final p in ps) {
              p.reply = (_) => throw const SocketException('server down');
            }
            await Future<void>.delayed(const Duration(milliseconds: 100));
            await putBack(s.base, backup);
            faulty(on: true);
          }
          final running = <Future<Object?>>[];
          for (var j = 1 + r.nextInt(3); j > 0; j--) {
            final p = ps[r.nextInt(3)];
            final q = ps[(ps.indexOf(p) + 1 + r.nextInt(2)) % 3];
            final mine = p.realKeys.conversations();
            final c = mine.isEmpty ? null : mine[r.nextInt(mine.length)];
            switch (r.nextInt(13)) {
              case < 4:
                steps.add('${p.name} to ${q.name} m$i.$j');
                running.add(say(p, q, 'm$i.$j ${p.name}'));
              case < 7:
                steps.add('${p.name} collects');
                running.add(outcome(p.client!.collect));
              case 7 when c != null:
                steps.add('${p.name} new key');
                running.add(outcome(() => p.client!.refreshKeys(c)));
              case 8 when c != null:
                final ms = [
                  for (final m in p.client!.messages(c.id, limit: 500))
                    if (!m.outgoing && m.unreadable == 0) m.id,
                ];
                steps.add('${p.name} reads ${ms.length}');
                running.add(outcome(() => p.client!.markSeen(c, ms)));
              case 9:
                steps.add("${p.name}'s Device removed");
                running.add(
                  outcome(
                    () => http.delete(
                      s.base.resolve('Device/${p.client!.device}'),
                    ),
                  ),
                );
              case 10 when c != null:
                steps.add('${p.name} calls');
                running.add(outcome(() => p.client!.sendCall(c, 'c$i.$j')));
              case 11:
                await Future.wait(running);
                running.clear();
                if (r.nextBool() && c != null) {
                  steps.add('${p.name} must rejoin');
                  await outcome(c.discard);
                  p.wire.loseNextPostAnswer = true;
                  await outcome(() => p.client!.refreshKeys(c));
                  await outcome(c.discard);
                } else {
                  p.off = Duration(hours: r.nextInt(9) - 4);
                  steps.add('${p.name} starts again, clock ${p.off}');
                  final again = await outcome(p.restart);
                  if (again is! Client) {
                    steps.add('failed $again');
                  }
                  faulty(on: true);
                }
              case _:
            }
          }
          final ended = await Future.wait(
            running,
          ).timeout(const Duration(seconds: 90), onTimeout: () => ['hung']);
          if (ended.contains('hung')) {
            bad.add('seed $seed hung: ${steps.join('; ')}');
            break;
          }
        }
        faulty(on: false);
        for (var i = 0; i < 2; i++) {
          for (final p in ps) {
            await finish(p.client!, times: 1);
          }
          for (final p in ps) {
            await p.restart();
            await finish(p.client!, times: 1);
          }
        }
        for (var i = 0; i < 2; i++) {
          for (final p in ps) {
            await finish(p.client!, times: 2);
          }
        }
        final gave = <Object>[];
        for (final end in ['last', 'end']) {
          for (final p in ps) {
            for (final q in ps) {
              if (p != q) {
                gave.add(await say(p, q, '$end ${p.name} ${q.name}'));
                await finish(q.client!, times: 1);
              }
            }
          }
        }
        for (final p in ps) {
          await finish(p.client!);
        }
        final wrong = <String>[
          for (final p in ps) ...[
            if (chats(p).length != 2) '${p.name} holds ${chats(p)}',
            if (p.got.toSet().length != p.got.length)
              '${p.name} twice ${p.got}',
            for (final q in ps)
              if (p != q && !q.got.contains('end ${p.name} ${q.name}'))
                'not read: end ${p.name} ${q.name}',
            for (final c in p.realKeys.conversations())
              if ((await c.members()).length != 2) '${p.name}: not two in it',
          ],
        ];
        if (wrong.isNotEmpty) {
          bad.add(
            'seed $seed: $wrong; $gave\n  ${steps.join('; ')}\n  '
            '${[for (final p in ps) told(p)].join('\n  ')}',
          );
        }
        // ignore: avoid_print
        print('M1 seed $seed, ${bad.length} bad so far');
        await end(ps);
        await s.stop();
        servers.remove(s);
      }

      await (await keyStore('first')).close();
      await Future.wait([
        for (var w = 0; w < 5; w++)
          () async {
            while (next < 60) {
              await round(next++);
            }
          }(),
      ]);
      expect(bad, isEmpty, reason: bad.join('\n'));
    },
    timeout: long,
  );
}
