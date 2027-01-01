// Sixtieth fresh review of F01 step 3 (2027-01-01, against r59-fixes): new
// tests of two Devices of one name, registering with no key package taken,
// tokens that end, closing while the phone looks at its Device, markSeen
// before a kill, a Subscription the server gives with an odd status, and
// outcome entries in a page. The harness classes are review 37's and 51's,
// imported; the helpers other reviews' main() keep to themselves are
// repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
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
import 'review51_test.dart' show QPhone;

const _outcome = '{"resourceType":"OperationOutcome"}';

typedef Hers = QPhone;

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  // The MLS library is loaded once, before phones start side by side.
  setUpAll(() => Identity.create('first'));
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review60');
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
  Hers phone(String name, {Uri? base, Duration retry = quiet}) {
    final p = Hers(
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

  Future<(Hers, Hers, Conversation)> pair({
    Uri? base,
    Duration retry = quiet,
    Duration peerRetry = quiet,
    void Function(Hers d, Hers b)? setUp,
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

  Conversation its(Phone p, Conversation c) => p.realKeys.conversation(c.id);

  /// What a phone with [retry] does by itself, given time.
  Future<void> bothFinish(Phone p, Phone q, {int rounds = 3}) async {
    for (var i = 0; i < rounds; i++) {
      await finish(p.client!, times: 1);
      await finish(q.client!, times: 1);
    }
  }

  /// Waits for [what], 50 ms at a time, [most] at most.
  Future<bool> until(
    bool Function() what, {
    Duration most = const Duration(seconds: 20),
  }) async {
    final w = Stopwatch()..start();
    while (!what() && w.elapsed < most) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return what();
  }

  Future<List<String>> subs(Uri base) async => [
    for (final r in await held(base, 'Subscription')) '${r['id']}',
  ];

  Future<void> remove(Uri base, String what) async {
    final a = await http.delete(base.resolve(what));
    expect(a.statusCode, anyOf(200, 204), reason: 'the harness: $what');
  }

  /// Posts a second Device record like [p]'s own; its id.
  Future<String> copyOf(Phone p, {Uri? base}) async {
    final on = base ?? server.base;
    final mine = (await held(on, 'Device')).firstWhere(
      (r) => r['id'] == p.client!.device,
    );
    final a = await http.post(
      on.resolve('Device'),
      headers: {'content-type': 'application/fhir+json'},
      body: jsonEncode({...mine}..remove('id')),
    );
    expect(a.statusCode, 201, reason: 'the harness');
    return (jsonDecode(a.body) as Map)['id'] as String;
  }

  /// Writes Device [id] back unchanged, as an administrator who saves its
  /// form does: its lastUpdated is new.
  Future<void> touch(String id, {Uri? base}) async {
    final at = (base ?? server.base).resolve('Device/$id');
    final now = await http.get(at);
    final a = await http.put(
      at,
      headers: {'content-type': 'application/fhir+json'},
      body: now.body,
    );
    expect(a.statusCode, 200, reason: 'the harness ${a.body}');
  }

  group('two Devices of his name and key (review 59, J3: "It takes the '
      'oldest with its own key, and reads what is sent to the others")', () {
    test('J1 a copy is there as his app starts. His own record is then saved '
        'again by an administrator, so the copy is the oldest. He reads what '
        'she writes, and Carol, new, can open a chat with him', () async {
      final (d, b, c) = await pair();
      final was = b.client!.device;
      final copy = await copyOf(b);
      await b.restart();
      await finish(b.client!);
      expect(b.client!.device, was, reason: 'the harness');
      await touch(was);
      expect(await d.client!.mailbox.findDevice(b.name), copy);
      await d.client!.send(c, 'two');
      await bothFinish(b, d);
      final e = phone('carol-phone');
      await e.start();
      final o = await outcome(() => e.client!.open(b.name));
      final under = [
        for (final r in await held(server.base, 'Communication'))
          if (jsonEncode(r['category']).contains(Label.keyPackage.code))
            (r['sender']! as Map)['reference'],
      ];
      // ignore: avoid_print
      print('J1 key packages under ${under.toSet()}, his $was, copy $copy');
      // ignore: avoid_print
      print('J1 he ${b.got}, Carol $o\n${told(b)}');
      expect(b.got, ['one', 'two'], reason: 'what she wrote');
      expect(o, isA<Conversation>(), reason: '$o');
    });

    test(
      'J2 the copy comes while his app runs, and his own record is then '
      'saved again. He reads what she writes, his app left running',
      () async {
        final (d, b, c) = await pair(
          retry: quick,
          peerRetry: quick,
          setUp: (_, b) => b.deviceCheck = const Duration(seconds: 1),
        );
        await b.client!.listen();
        final was = b.client!.device;
        await copyOf(b);
        await touch(was);
        await d.client!.send(c, 'two');
        final heard = await until(
          () => b.got.contains('two'),
          most: const Duration(seconds: 10),
        );
        await finish(b.client!);
        final running = [...b.got];
        await b.restart();
        await finish(b.client!);
        // ignore: avoid_print
        print('J2 heard $heard, running $running, started again ${b.got}');
        expect(running, ['one', 'two']);
      },
    );

    test(
      'J3 the copy is the oldest and she writes to it, his app closed; the '
      'copy is then removed as one too many, and his app starts. He reads '
      'it, or a row says he cannot (client.dart, _registerNow: "what waits '
      'for an id this phone had is looked for after a restart too")',
      () async {
        final (d, b, c) = await pair();
        final was = b.client!.device;
        final copy = await copyOf(b);
        // A start at which the phone takes both for its own.
        await b.restart();
        await finish(b.client!);
        await touch(was);
        await b.kill();
        await d.client!.send(c, 'two');
        await remove(server.base, 'Device/$copy');
        await b.start();
        await finish(b.client!);
        await bothFinish(d, b);
        final left = [
          for (final r in await held(server.base, 'Communication'))
            if (jsonEncode(r['recipient']).contains(copy)) r['id'],
        ];
        // ignore: avoid_print
        print(
          'J3 he ${b.got} ${b.told}, left $left, hers unsent '
          '${d.client!.unsent(c.id).length}\n${told(b)}',
        );
        expect(b.got, ['one', 'two'], reason: 'left for the copy: $left');
      },
    );

    test(
      'J4 his own is removed while his app runs, a copy there; then the '
      'copy too. He reads what she writes each time, and is one Device',
      () async {
        final (d, b, c) = await pair();
        await copyOf(b);
        await b.restart();
        await finish(b.client!);
        for (var i = 0; i < 2; i++) {
          await d.client!.send(c, 'x$i');
          await remove(server.base, 'Device/${b.client!.device}');
          await finish(b.client!, times: 4);
          await d.client!.send(c, 'y$i');
          await bothFinish(b, d);
        }
        final e = phone('carol-phone');
        await e.start();
        final o = await outcome(() => e.client!.open(b.name));
        expect(b.got, ['one', 'x0', 'y0', 'x1', 'y1'], reason: told(b));
        expect(b.told, isEmpty);
        expect(o, isA<Conversation>(), reason: '$o');
      },
    );

    for (var part = 0; part < 4; part++) {
      test('J5 random, part $part: copies of both phones come and go, their '
          'own records are removed, the apps start again, both write, read, '
          'change keys, and others open chats with them. At the end each has '
          'read all, once, no row', () async {
        final bad = <String>[];
        for (var seed = part * 100; seed < part * 100 + 8; seed++) {
          final rnd = Random(seed);
          final s = await TestServer.start();
          servers.add(s);
          final (d, b, c) = await pair(base: s.base);
          final want = {
            d: <String>[],
            b: <String>['one'],
          };
          final did = <String>[];
          final copies = {d: <String>[], b: <String>[]};
          for (var i = 0; i < 30; i++) {
            final p = rnd.nextBool() ? d : b;
            final q = p == d ? b : d;
            final who = p == d ? 'd' : 'b';
            switch (rnd.nextInt(10)) {
              case 0:
                // One whose own record is gone has registered again first.
                await finish(p.client!, times: 2);
                copies[p]!.add(await copyOf(p, base: s.base));
                await p.restart();
                did.add('$who copy+start');
              case 1 when copies[p]!.isNotEmpty:
                final id = copies[p]!.removeLast();
                if (p.client!.device != id) {
                  await finish(p.client!, times: 1);
                }
                await http.delete(s.base.resolve('Device/$id'));
                did.add('$who copy gone');
              case 2:
                await http.delete(
                  s.base.resolve('Device/${p.client!.device}'),
                );
                copies[p]!.remove(p.client!.device);
                did.add('$who own gone');
              case 3:
                await p.restart();
                did.add('$who start');
              case 4:
                await outcome(() => p.client!.refreshKeys(its(p, c)));
                did.add('$who keys');
              case 5 || 6 || 7:
                final t = '$who$i';
                want[q]!.add(t);
                await outcome(() => p.client!.send(its(p, c), t));
                did.add('$who writes $t');
              default:
                await outcome(p.client!.collect);
                did.add('$who reads');
            }
          }
          await d.restart();
          await b.restart();
          await bothFinish(d, b, rounds: 5);
          final e = phone('carol-phone', base: s.base);
          await e.start();
          for (final p in [d, b]) {
            final o = await outcome(() => e.client!.open(p.name));
            if (o is! Conversation) {
              bad.add('$seed: open ${p.name} $o');
            }
            if ('${[...p.got]..sort()}' != '${[...want[p]!]..sort()}' ||
                // One told and taken down again is the plan's own (D9).
                rows(p.client!, c).isNotEmpty ||
                p.client!.unsent(c.id).isNotEmpty) {
              bad.add(
                '$seed: ${p.name} read ${p.got} of ${want[p]}, rows '
                '${p.told}, unsent ${p.client!.unsent(c.id).length}\n'
                '${did.join(', ')}\n${told(p)}',
              );
            }
          }
          if ('${said(d, c)}' != '${said(b, c)}') {
            bad.add('$seed: order ${said(d, c)} ${said(b, c)}');
          }
          await end([d, b, e]);
          await s.stop();
          servers.remove(s);
        }
        // ignore: avoid_print
        print('J5 $part: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  /// The server takes no key package of [p]'s while [on] says so.
  void refusePackages(Hers p, bool Function() on, {int status = 403}) {
    p.reply = (r) =>
        on() &&
            r is http.Request &&
            r.method == 'POST' &&
            r.body.contains('"${Label.keyPackage.code}"')
        ? (status, _outcome)
        : null;
  }

  group('registering while the server takes no key package (K1 of the '
      'fifty-ninth, ours)', () {
    for (final status in [403, 413, 422, 503]) {
      test('K1 refused ($status) for 4 s from the first start, then taken: '
          'with nobody touching his phone five are there, and Dana can start '
          'a chat', () async {
        var on = true;
        final b = phone('bob-phone', retry: quick);
        refusePackages(b, () => on, status: status);
        await b.start();
        expect(b.client!.registered, isTrue, reason: told(b));
        await Future<void>.delayed(const Duration(seconds: 4));
        final asked = b.wire.requests;
        on = false;
        final there = await until(
          () => b.count('key-packages-published') > 0,
          most: const Duration(seconds: 15),
        );
        await b.client!.lookSettled;
        final d = phone('dana-phone');
        await d.start();
        final o = await outcome(() => d.client!.open(b.name));
        // ignore: avoid_print
        print('K1 $status: $asked requests, $there, $o');
        expect(there, isTrue, reason: told(b));
        expect(o, isA<Conversation>());
        expect(asked, lessThan(60));
      });
    }

    test('K2 refused for good: what his phone keeps does not grow with each '
        'try', () async {
      final b = phone('bob-phone', retry: const Duration(milliseconds: 20));
      refusePackages(b, () => true);
      await b.start();
      var made = 0;
      b.faults.on = (call, _) {
        if (call == 'k:makeKeyPackage') {
          made++;
        }
      };
      final file = File('${b.dir.path}/keys.db');
      final from = file.lengthSync();
      await Future<void>.delayed(const Duration(seconds: 20));
      // ignore: avoid_print
      print(
        'K2 made $made key packages in 20 s and put none out, looks '
        '${b.count('look-failed')}, keys.db $from then ${file.lengthSync()}',
      );
      expect(made, lessThan(10));
    });

    test('K3 his app starts with no link; the link is back and the server '
        'refuses key packages; the link goes and comes as he registers. He '
        'reads what waits and hears what comes', () async {
      final (d, b, c) = await pair(peerRetry: quick);
      await d.client!.send(c, 'two');
      await b.kill();
      for (final r in await held(server.base, 'Communication')) {
        if (jsonEncode(r).contains('"${Label.keyPackage.code}"') &&
            jsonEncode(r['sender']).contains('/${b.client!.device}"')) {
          await remove(server.base, 'Communication/${r['id']}');
        }
      }
      var down = true;
      var n = 0;
      b.reply = (r) {
        if (down || (n++ % 5 == 3 && n < 60)) {
          throw const SocketException('link down');
        }
        return r is http.Request &&
                r.method == 'POST' &&
                r.body.contains('"${Label.keyPackage.code}"')
            ? (403, _outcome)
            : null;
      };
      await b.start();
      final l = outcome(b.client!.listen);
      await Future<void>.delayed(const Duration(seconds: 1));
      down = false;
      await l;
      final first = await until(() => b.got.contains('two'));
      await until(() => b.count('listening') > 0);
      await d.client!.send(c, 'three');
      final second = await until(() => b.got.contains('three'));
      expect([first, second], [true, true], reason: told(b));
      expect(b.got, ['one', 'two', 'three']);
      expect(b.told, isEmpty);
    });
  });

  group('a token that ends', () {
    for (final uses in [1, 2, 3, 7]) {
      test('T1 each token is good for $uses request(s), then the server '
          'answers 401 until it is given another (Mailbox: "asked again once '
          'whenever the server refuses one"). Start chat, messages, a key '
          'change, ticks and wake-ups all go, each once', () async {
        final left = <String, int>{};
        var n = 0;
        void tokens(Hers p) {
          var now = '';
          p
            ..tokens = ({required fresh}) async {
              if (fresh || now.isEmpty) {
                now = 't${n++}';
                left[now] = uses;
              }
              return now;
            }
            ..reply = (r) {
              final t = (r.headers['Authorization'] ?? '').replaceFirst(
                'Bearer ',
                '',
              );
              final l = left[t] ?? 0;
              left[t] = l - 1;
              return l > 0 ? null : (401, _outcome);
            };
        }

        final (d, b, c) = await pair(
          retry: quick,
          peerRetry: quick,
          setUp: (d, b) {
            tokens(d);
            tokens(b);
          },
        );
        await d.client!.listen();
        await b.client!.listen();
        final gave = <Object>[];
        for (var i = 0; i < 5; i++) {
          gave
            ..add(await outcome(() => d.client!.send(c, 'd$i')))
            ..add(await outcome(() => b.client!.send(its(b, c), 'b$i')));
          if (i == 2) {
            gave.add(await outcome(() => b.client!.refreshKeys(its(b, c))));
          }
        }
        await until(() => b.got.length >= 6 && d.got.length >= 5);
        await bothFinish(d, b);
        // ignore: avoid_print
        print('T1 $uses: $n tokens, $gave');
        expect(b.got, ['one', for (var i = 0; i < 5; i++) 'd$i']);
        expect(d.got, [for (var i = 0; i < 5; i++) 'b$i']);
        expect(gave.whereType<MailboxError>(), isEmpty, reason: '$gave');
        expect([...b.told, ...d.told], isEmpty);
        expect(d.client!.signInRefused, isFalse);
        expect(
          [
            for (final m in d.client!.messages(c.id))
              if (m.outgoing) m.ticks.isNotEmpty,
          ],
          everyElement(isTrue),
        );
      });
    }
  });

  group('markSeen that could not save, and the app then killed', () {
    for (final (what, inject) in [
      ('fails', storeFault(isStoreCall)),
      ('fails with its work done', historyFailsAfterWriting()),
    ]) {
      test('M1 one store call in markSeen $what, no link, and the app is '
          'killed. Started again, the app marks them seen again if it was '
          'told it failed. She sees each read, once, and never delivered '
          'after read (the plan, D9)', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          await d.client!.send(c, 'two');
          await bothFinish(b, d);
          final ids = [
            for (final m in b.client!.messages(c.id)) m.id,
          ];
          b.reply = (_) => throw const SocketException('link down');
          final f = await inject(
            b,
            at,
            () => b.client!.markSeen(its(b, c), ids),
          );
          await b.kill();
          b.reply = null;
          await b.start();
          if (f.threw != null) {
            await outcome(() => b.client!.markSeen(its(b, c), ids));
          }
          await bothFinish(b, d);
          for (final id in ids) {
            final seen = [
              for (final t in d.ticked)
                if (t.$1 == conversationKey(id)) t.$2,
            ];
            if ('$seen' != '[1, 2]') {
              bad.add('at $at (${f.hit}), threw ${f.threw}: $seen');
            }
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('M1 $what: $n calls, ${bad.length} bad\n${bad.join('\n')}');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    test('M2 every save fails for a while; he marks the same two seen five '
        'times, the app telling him each time. She sees each read once, and '
        'one report or two goes, not five', () async {
      final (d, b, c) = await pair();
      await d.client!.send(c, 'two');
      await bothFinish(b, d);
      final ids = [for (final m in b.client!.messages(c.id)) m.id];
      var on = true;
      b.faults.on = (call, _) {
        if (on && (call == 'h:setOutboxState' || call == 'h:setState')) {
          throw const KeysError('full');
        }
      };
      final gave = <Object>[
        for (var i = 0; i < 5; i++)
          await outcome(() => b.client!.markSeen(its(b, c), ids)),
      ];
      on = false;
      final had = b.posted.where((l) => l == Label.status.code).length;
      await b.client!.flushTicks();
      await bothFinish(b, d);
      final reports =
          b.posted.where((l) => l == Label.status.code).length - had;
      // ignore: avoid_print
      print('M2 $gave, $reports reports, ${d.ticked.map((t) => t.$2)}');
      expect(d.ticked.where((t) => t.$2 == 2), hasLength(2));
      expect(reports, lessThan(3));
      expect(b.client!.ticksWaiting, 0);
    });
  });

  group('his Subscription, as the server gives it', () {
    for (final (what, body) in <(String, Map<String, Object?>?)>[
      ('a status no code list has', {'status': 'paused'}),
      ('no status (StructureDefinition-Subscription has it 1..1)', {}),
      ('a null status', {'status': null}),
      ('an answer with no body', null),
    ]) {
      test('S1 $what, each time it is read. He hears her, one Subscription is '
          'there, his key packages are counted, and the phone does not ask '
          'without end', () async {
        final (d, b, c) = await pair(
          retry: quick,
          peerRetry: quick,
          setUp: (_, b) => b.deviceCheck = const Duration(seconds: 1),
        );
        await b.client!.listen();
        var asked = 0;
        b.reply = (r) {
          if (r.method != 'GET' || !r.url.path.contains('/Subscription/')) {
            return null;
          }
          asked++;
          return (
            200,
            body == null
                ? ''
                : jsonEncode({
                    'resourceType': 'Subscription',
                    'id': r.url.pathSegments.last,
                    'reason': 'r',
                    'criteria': 'Communication?status=in-progress',
                    'channel': {'type': 'websocket'},
                    ...body,
                  }),
          );
        };
        final e = phone('carol-phone');
        await e.start();
        final o = await outcome(() => e.client!.open(b.name));
        await Future<void>.delayed(const Duration(seconds: 10));
        await d.client!.send(c, 'two');
        final heard = await until(() => b.got.contains('two'));
        await b.client!.lookSettled;
        final his = await b.client!.mailbox.keyPackagesHeld();
        final now = await subs(server.base);
        // ignore: avoid_print
        print('S1 $what: asked $asked, heard $heard, $his there, $now, $o');
        expect(asked, inInclusiveRange(1, 40));
        expect(heard, isTrue);
        expect(now, hasLength(1));
        expect(his, 5);
      });
    }
  });

  group('an entry of a page that is no match (hl7.fhir.r4b.core 4.3.0, '
      'CodeSystem-search-entry-mode, outcome: "An OperationOutcome that '
      'provides additional information about the processing of a search")', () {
    const entry = {
      'resource': {
        'resourceType': 'OperationOutcome',
        'issue': [
          {'severity': 'warning', 'code': 'not-supported'},
        ],
      },
      'search': {'mode': 'outcome'},
    };
    test('P1 the first page of a collect holds that alone and a next link. He '
        'reads what waits', () async {
      final (d, b, c) = await pair();
      await d.client!.send(c, 'two');
      var given = 0;
      b.reply = (r) {
        final q = r.url.queryParameters;
        if (r.method != 'GET' ||
            !q.containsKey('recipient') ||
            q.containsKey('_offset') ||
            q.containsKey('_lastUpdated')) {
          return null;
        }
        given++;
        return (
          200,
          jsonEncode({
            'resourceType': 'Bundle',
            'type': 'searchset',
            'link': [
              {
                'relation': 'next',
                'url':
                    '${r.url.replace(queryParameters: {...q, '_offset': '0'})}',
              },
            ],
            'entry': [entry],
          }),
        );
      };
      final o = await outcome(b.client!.collect);
      await finish(b.client!);
      // ignore: avoid_print
      print('P1 given $given, $o, ${b.got}');
      expect(given, isPositive);
      expect(b.got, ['one', 'two'], reason: '$o');
    });
  });

  group('closing', () {
    test('C1 his app is closed at each request and each store call as his '
        'phone looks at its Device and makes key packages, and as it '
        'registers for listen() after a start with no link. Close ends, '
        'nothing is thrown past it, and his next start has five out and reads '
        'all, once', () async {
      for (final listens in [false, true]) {
        final bad = <String>[];
        Future<int> one(int? at, TestServer s) async {
          final (d, b, c) = await pair(base: s.base);
          await d.client!.send(c, 'two');
          Future<void> none() async {
            for (final r in await held(s.base, 'Communication')) {
              if (jsonEncode(r).contains('"${Label.keyPackage.code}"') &&
                  jsonEncode(r['sender']).contains('/${b.client!.device}"')) {
                await http.delete(
                  s.base.resolve('Communication/${r['id']}'),
                );
              }
            }
          }

          if (listens) {
            await b.kill();
            await none();
            b.reply = (_) => throw const SocketException('link down');
            await b.start();
            b.reply = null;
          } else {
            await none();
            b.client!.refreshKeys(its(b, c)).ignore();
          }
          var n = 0;
          Future<void>? closing;
          String? where;
          void step(String what) {
            if (n++ == at && closing == null) {
              where = what;
              closing = b.client!.close();
            }
          }

          b.faults.on = (call, _) => step(call);
          b.wire.gate = (what, _) async => step(what);
          await outcome(listens ? b.client!.listen : b.client!.collect);
          await b.client!.lookSettled;
          final w = Stopwatch()..start();
          final o = await outcome(
            () => (closing ?? b.client!.close()).timeout(
              const Duration(seconds: 20),
            ),
          );
          final took = w.elapsed;
          b.faults.on = null;
          b.wire.gate = null;
          await b.start();
          await finish(b.client!);
          final there = await b.client!.mailbox.keyPackagesHeld();
          if (o != 'done' ||
              '${b.got}' != '[one, two]' ||
              b.told.isNotEmpty ||
              there != 5 ||
              took > const Duration(seconds: 10)) {
            bad.add('at $at ($where): $o in $took, ${b.got}, $there there');
          }
          if (listens) {
            await b.client!.listen();
            await until(
              () => false,
              most: const Duration(milliseconds: 300),
            );
            final left = await subs(s.base);
            if (left.length != 1) {
              bad.add('at $at ($where): Subscriptions $left');
            }
          }
          await end([d, b]);
          return n;
        }

        final n = await eachStep(one);
        // ignore: avoid_print
        print('C1 $listens: $n steps, ${bad.length} bad\n${bad.join('\n')}');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }
    }, timeout: long);
  });

  group('left alone, wake-ups on', () {
    test('L1 his Subscription or his Device is gone, and from each request '
        'on that his phone makes to put it right his sign-in is refused, '
        'until he is let in 1 s later. He hears her by himself, and one '
        'Subscription is there (Client.resume; A1 and A2 of the fifty-ninth, '
        'at every step)', () async {
      for (final what in ['Subscription', 'Device']) {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          var refused = false;
          var n = 0;
          var armed = false;
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
            setUp: (_, b) => b
              ..deviceCheck = const Duration(seconds: 2)
              ..tokens = ({required fresh}) async {
                if (armed && n++ == at) {
                  refused = true;
                }
                return refused ? throw const TokenRefused('out') : 'x';
              },
          );
          await b.client!.listen();
          await finish(b.client!, times: 1);
          if (what == 'Device') {
            await http.delete(
              s.base.resolve('Device/${b.client!.device}'),
            );
          } else {
            for (final id in await subs(s.base)) {
              await http.delete(s.base.resolve('Subscription/$id'));
            }
          }
          armed = true;
          await Future<void>.delayed(const Duration(milliseconds: 4500));
          final asked = n;
          armed = false;
          await Future<void>.delayed(const Duration(seconds: 1));
          final was = b.client!.signInRefused;
          refused = false;
          await b.client!.resume();
          await Future<void>.delayed(const Duration(milliseconds: 1500));
          await d.client!.send(c, 'two');
          final heard = await until(
            () => b.got.contains('two'),
            most: const Duration(milliseconds: 1500),
          );
          await finish(b.client!, times: 1);
          final now = await subs(s.base);
          if (!heard || '${b.got}' != '[one, two]' || now.length != 1) {
            bad.add(
              'at $at: refused $was, heard $heard, ${b.got}, $now\n'
              '${told(b)}',
            );
          }
          await end([d, b]);
          return asked > 25 ? 25 : asked;
        });
        // ignore: avoid_print
        print('L1 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: '$what ${bad.join('\n')}');
      }
    }, timeout: long);

    for (var part = 0; part < 4; part++) {
      test('Z1 random, part $part: both listen, nobody collects by hand. They '
          'write, read, call, change keys; answers are lost, requests '
          'refused, tokens end, sign-ins are refused, Devices copied and '
          'removed, Subscriptions turned off or removed, sockets dropped, '
          'apps killed. Left alone at the end, each has read all, once, sees '
          'it read, the same order, no row', () async {
        final bad = <String>[];
        for (var seed = part * 100; seed < part * 100 + 7; seed++) {
          final rnd = Random(seed);
          final s = await TestServer.start();
          servers.add(s);
          var calm = false;
          final out = <Hers, bool>{};
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
            setUp: (d, b) {
              for (final p in [d, b]) {
                var k = 0;
                p
                  ..deviceCheck = const Duration(seconds: 1)
                  ..keyMessages = 6
                  ..tokens = ({required fresh}) async => out[p] ?? false
                      ? throw const TokenRefused('out')
                      : 't${fresh ? ++k : k}';
              }
            },
          );
          for (final p in [d, b]) {
            p.reply = (r) {
              if (calm) {
                return null;
              }
              final x = rnd.nextInt(1000);
              if (x < 15) {
                throw const SocketException('link down');
              }
              if (x < 25) {
                return (401, _outcome);
              }
              return x < 35 ? (const [403, 429, 500][x % 3], _outcome) : null;
            };
            await outcome(p.client!.listen);
          }
          final want = {
            d: <String>[],
            b: <String>['one'],
          };
          final did = <String>[];
          final running = <Future<Object>>[];
          for (var i = 0; i < 40; i++) {
            final p = rnd.nextBool() ? d : b;
            final q = p == d ? b : d;
            final who = p == d ? 'd' : 'b';
            final k = rnd.nextInt(20);
            did.add('$who$k');
            switch (k) {
              case < 8:
                final t = '$who$i';
                want[q]!.add(t);
                final sent = outcome(() => p.client!.send(its(p, c), t));
                running.add(sent);
                // In its order: the next waits for it.
                await sent;
              case 8:
                running.add(outcome(() => p.client!.refreshKeys(its(p, c))));
              case 9:
                running.add(
                  outcome(() => p.client!.sendCall(its(p, c), 'call$i')),
                );
              case 10 || 11:
                running.add(
                  outcome(
                    () => p.client!.markSeen(its(p, c), [
                      for (final m in p.client!.messages(c.id))
                        if (!m.outgoing) m.id,
                    ]),
                  ),
                );
              case 12:
                p.wire.loseNextPostAnswer = true;
              case 13:
                out[p] = true;
                await Future<void>.delayed(const Duration(milliseconds: 400));
                out[p] = false;
                await p.client!.resume();
              case 14:
                final mine = p.client!.registered ? p.client!.device : null;
                if (mine != null) {
                  await http.delete(s.base.resolve('Device/$mine'));
                }
              case 15:
                for (final r in await held(s.base, 'Subscription')) {
                  if (rnd.nextBool()) {
                    await http.delete(
                      s.base.resolve('Subscription/${r['id']}'),
                    );
                  }
                }
              case 16:
                await p.kill();
                final was = calm;
                calm = true;
                await p.start();
                calm = was;
                await outcome(p.client!.listen);
                running.add(outcome(p.client!.collect));
              case 17:
                running.add(outcome(p.client!.listen));
              default:
                await Future<void>.delayed(
                  Duration(milliseconds: rnd.nextInt(600)),
                );
            }
          }
          calm = true;
          for (final p in [d, b]) {
            p.wire.loseNextPostAnswer = false;
            out[p] = false;
            await p.client!.resume();
          }
          await Future.wait(running).timeout(
            const Duration(seconds: 60),
            onTimeout: () {
              bad.add('$seed: something did not end');
              return const [];
            },
          );
          bool all() => [d, b].every(
            (p) =>
                p.got.toSet().containsAll(want[p]!) &&
                p.client!.unsent(c.id).isEmpty,
          );
          final read = await until(all, most: const Duration(seconds: 30));
          for (final p in [d, b]) {
            await outcome(
              () => p.client!.markSeen(its(p, c), [
                for (final m in p.client!.messages(c.id))
                  if (!m.outgoing) m.id,
              ]),
            );
          }
          bool seen(Hers p) => p.client!
              .messages(c.id, limit: 500)
              .where((m) => m.outgoing)
              .every(
                (m) =>
                    m.ticks.values.every((t) => t == 2) && m.ticks.isNotEmpty,
              );
          final ticked = await until(
            () => seen(d) && seen(b),
            most: const Duration(seconds: 30),
          );
          final problems = <String>[
            if (!read) 'not all read',
            if (!ticked) 'not all seen as read',
            for (final p in [d, b]) ...[
              if ('${[...p.got]..sort()}' != '${[...want[p]!]..sort()}')
                '${p.name} read ${p.got} of ${want[p]}',
              if (rows(p.client!, c).isNotEmpty) '${p.name} rows ${p.told}',
            ],
            if ('${said(d, c)}' != '${said(b, c)}')
              'order ${said(d, c)} ${said(b, c)}',
          ];
          if (problems.isNotEmpty) {
            bad.add(
              '$seed: ${problems.join('; ')}\n${did.join(' ')}\n'
              ' ${told(d)}\n ${told(b)}',
            );
          }
          // ignore: avoid_print
          print('Z1 seed $seed ended, $problems');
          await end([d, b]);
          await s.stop();
          servers.remove(s);
        }
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  test('J6 a copy is there as his app starts, and it listens; the copy is '
      'then the oldest. He hears what she writes with nobody touching his '
      'phone, and his call from her rings (review 59, J3: "reads what is '
      'sent to the others")', () async {
    final (d, b, c) = await pair(retry: quick, peerRetry: quick);
    final copy = await copyOf(b);
    await b.restart();
    await b.client!.listen();
    await finish(b.client!);
    await touch(b.client!.device);
    expect(await d.client!.mailbox.findDevice(b.name), copy);
    await d.client!.send(c, 'two');
    await d.client!.sendCall(c, 'ring');
    final heard = await until(
      () => b.got.contains('two') && b.calls.contains('ring'),
    );
    expect(heard, isTrue, reason: told(b));
    expect(b.got, ['one', 'two']);
    expect(b.calls, ['ring']);
  });

  group('the server holds two copies of one upload of hers, the answer lost '
      "(two servers' records merged, as in J3 of the fifty-ninth): each "
      'further try is answered 412 (R4B http.html, conditional create)', () {
    for (final what in [Label.message, Label.welcome]) {
      test('U1 of a ${what.code}. Bob is away. What she writes after goes '
          'too, and once back he reads all, once', () async {
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone');
        await d.start();
        await b.start();
        Conversation? c;
        if (what == Label.message) {
          c = await d.client!.open(b.name);
          await b.client!.collect();
        }
        // The first try reaches the server, is copied there, and its
        // answer is lost.
        var lost = false;
        d.wire.gate = (_, posted) async {
          if (!lost && posted == what.code) {
            lost = true;
            d.wire.loseNextPostAnswer = true;
          }
        };
        final Object first;
        if (what == Label.message) {
          first = await outcome(() => d.client!.send(c!, 'two'));
        } else {
          final o = await outcome(() => d.client!.open(b.name));
          first = o;
          c = o as Conversation;
        }
        var copied = 0;
        for (final r in await held(server.base, 'Communication')) {
          if (r['identifier'] != null &&
              jsonEncode(r['category']).contains('"${what.code}"')) {
            final a = await http.post(
              server.base.resolve('Communication'),
              headers: {'content-type': 'application/fhir+json'},
              body: jsonEncode({...r}..remove('id')),
            );
            expect(a.statusCode, 201, reason: 'the harness');
            copied++;
          }
        }
        expect(copied, 1, reason: 'the harness $first');
        final gave = <Object>[
          for (var i = 0; i < 3; i++)
            await outcome(() => d.client!.send(c!, 'after$i')),
        ];
        await Future<void>.delayed(const Duration(seconds: 5));
        final unsent = [
          for (final m in d.client!.unsent(c!.id)) m.text,
        ];
        await finish(b.client!);
        final once = [...b.got];
        await Future<void>.delayed(const Duration(seconds: 8));
        await bothFinish(b, d);
        // ignore: avoid_print
        print(
          'U1 ${what.code}: $first, ${gave.map((g) => '$g'.split('{').first)}'
          ', unsent after 5 s $unsent, he read $once then ${b.got}',
        );
        expect(b.got, [
          if (what == Label.message) 'two',
          for (var i = 0; i < 3; i++) 'after$i',
        ]);
        expect(b.told, isEmpty);
        expect(unsent, isEmpty);
      });
    }
  });

  for (var part = 0; part < 4; part++) {
    test('Z2 random, part $part: three people tap Start chat with each other, '
        'write, read and start their apps again while Devices are copied and '
        'removed, key packages refused for a while, tokens end, answers are '
        'lost. Left alone and each chat tapped once more, each two have one '
        'chat, nobody else in it, and each has read the others once', () async {
      final bad = <String>[];
      for (var seed = part * 100; seed < part * 100 + 7; seed++) {
        final rnd = Random(seed);
        final s = await TestServer.start();
        servers.add(s);
        var calm = false;
        final ps = [
          for (final n in ['dana', 'bob', 'carol'])
            phone('$n-phone', base: s.base, retry: quick),
        ];
        final noPackages = <Hers>{};
        final did = <String>[];
        final want = {for (final p in ps) p: <String>[]};
        for (final p in ps) {
          p
            ..deviceCheck = const Duration(seconds: 1)
            ..inviteWait = const Duration(seconds: 4)
            ..keyMessages = 5
            ..reply = (r) {
              if (calm) {
                return null;
              }
              if (noPackages.contains(p) &&
                  r is http.Request &&
                  r.method == 'POST' &&
                  r.body.contains('"${Label.keyPackage.code}"')) {
                return (403, _outcome);
              }
              final x = rnd.nextInt(1000);
              if (x < 15) {
                throw const SocketException('link down');
              }
              return x < 25 ? (const [403, 429, 500][x % 3], _outcome) : null;
            };
          await p.start();
          await outcome(p.client!.listen);
        }
        final running = <Future<Object>>[];
        final held2 = <(Hers, Hers), Conversation>{};
        for (var i = 0; i < 35; i++) {
          final p = ps[rnd.nextInt(3)];
          final q = ps[(ps.indexOf(p) + 1 + rnd.nextInt(2)) % 3];
          final k = rnd.nextInt(16);
          did.add('${p.name[0]}${q.name[0]}$k');
          switch (k) {
            case < 6:
              final cl = p.client;
              running.add(
                outcome(() async {
                  final c = await cl!.open(q.name);
                  if (identical(cl, p.client)) {
                    held2[(p, q)] = c;
                  }
                  return c;
                }),
              );
              if (rnd.nextBool()) {
                await running.last;
              }
            case < 10:
              if (held2.containsKey((p, q))) {
                final c = its(p, held2[(p, q)]!);
                final t = '${p.name[0]}${q.name[0]}$i';
                want[q]!.add(t);
                await outcome(() => p.client!.send(c, t));
                if (!p.client!.unsent(c.id).any((m) => m.text == t) &&
                    !said(p, c).contains(t)) {
                  // Never in the outbox: the app was told.
                  want[q]!.remove(t);
                }
              }
            case 10:
              p.wire.loseNextPostAnswer = true;
            case 11 when p.client!.registered:
              // His record may be gone by now.
              await outcome(() => copyOf(p, base: s.base));
              calm = true;
              await p.restart();
              calm = false;
              held2.removeWhere((k, _) => k.$1 == p);
              await outcome(p.client!.listen);
              // What waits is asked for; listen() alone does not (W1).
              running.add(outcome(p.client!.collect));
            case 12 when p.client!.registered:
              await http.delete(
                s.base.resolve('Device/${p.client!.device}'),
              );
            case 13:
              if (!noPackages.remove(p)) {
                noPackages.add(p);
              }
            case 14:
              calm = true;
              await p.restart();
              calm = false;
              held2.removeWhere((k, _) => k.$1 == p);
              await outcome(p.client!.listen);
              // What waits is asked for; listen() alone does not (W1).
              running.add(outcome(p.client!.collect));
            default:
              await Future<void>.delayed(
                Duration(milliseconds: rnd.nextInt(700)),
              );
          }
        }
        calm = true;
        for (final p in ps) {
          p.wire.loseNextPostAnswer = false;
        }
        final problems = <String>[];
        await Future.wait(running).timeout(
          const Duration(seconds: 60),
          onTimeout: () {
            problems.add('a tap did not end');
            return const [];
          },
        );
        await Future<void>.delayed(const Duration(seconds: 2));
        for (final (i, j) in [(0, 1), (1, 2), (2, 0)]) {
          final ids = <String>{};
          for (final (p, q) in [(ps[i], ps[j]), (ps[j], ps[i])]) {
            Object o = '';
            for (var n = 0; n < 3 && o is! Conversation; n++) {
              o = await outcome(() => p.client!.open(q.name));
            }
            if (o is! Conversation) {
              problems.add('${p.name} to ${q.name}: $o');
              continue;
            }
            ids.add(conversationKey(o.id));
            final who = {
              for (final m in await its(p, o).members()) m.name,
            };
            if ('${who.toList()..sort()}' != '${[p.name, q.name]..sort()}') {
              problems.add('${p.name} to ${q.name}: in it are $who');
            }
          }
          if (ids.length != 1) {
            problems.add('${ps[i].name}, ${ps[j].name}: chats $ids');
          }
        }
        final read = await until(
          () => ps.every((p) => p.got.toSet().containsAll(want[p]!)),
        );
        // What was written before someone joined by the snapshot alone can
        // not be read: a row says so (the plan, fifty-sixth, 2).
        for (final p in ps) {
          // Kept by a run that was killed before it told the app: in the
          // history, which the app reads at start.
          final kept = {
            for (final c in p.realKeys.conversations()) ...said(p, c),
          };
          final lost = want[p]!.toSet().difference({...p.got, ...kept});
          final counted = [
            for (final e in held2.entries)
              if (e.key.$1 == p)
                for (final m in rows(p.client!, e.value)) m.unreadable,
          ];
          if (p.got.toSet().length != p.got.length ||
              lost.length > counted.fold(0, (a, n) => a + n)) {
            problems.add(
              '${p.name} read ${p.got} of ${want[p]}, lost $lost, '
              'rows $counted ${p.told}',
            );
          }
        }
        // ignore: avoid_print
        print(
          'Z2 seed $seed ended, all read $read, '
          '${want.values.map((w) => w.length)}, $problems',
        );
        if (problems.isNotEmpty) {
          bad.add(
            '$seed: ${problems.join('; ')}\n${did.join(' ')}\n'
            '${ps.map(told).join('\n')}',
          );
        }
        await end(ps);
        await s.stop();
        servers.remove(s);
      }
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);
  }

  group('the first listen() of a run (the plan, forty-eighth, 1: "Whoever '
      'asked for the new connection, what came meanwhile is collected")', () {
    test('W1 she wrote while his app was closed. It starts and listens, as '
        'keepCollecting (lab.dart) has the lab app do, and nothing else '
        'happens. He is told of her message', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      await b.kill();
      await d.client!.send(c, 'two');
      await b.start();
      await b.client!.listen();
      final heard = await until(
        () => b.got.contains('two'),
        most: const Duration(seconds: 10),
      );
      final waits = await b.client!.mailbox.pending();
      // ignore: avoid_print
      print('W1 heard $heard, $waits waiting\n${told(b)}');
      expect(heard, isTrue, reason: '$waits waiting on the server');
    });

    test('W2 his app starts, collects, and listens; her message reaches the '
        'server just before his Subscription does. He is told of it with '
        'nobody writing again', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      await b.restart();
      await finish(b.client!);
      var sent = false;
      b.wire.gate = (made, _) async {
        if (made == 'POST Subscription' && !sent) {
          sent = true;
          await d.client!.send(c, 'two');
        }
      };
      await b.client!.listen();
      expect(sent, isTrue, reason: 'the harness');
      final heard = await until(
        () => b.got.contains('two'),
        most: const Duration(seconds: 10),
      );
      final waits = await b.client!.mailbox.pending();
      // ignore: avoid_print
      print('W2 heard $heard, $waits waiting');
      expect(heard, isTrue, reason: '$waits waiting on the server');
    });

    test('W3 the same start with no link, which comes back (the control): he '
        'is told', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      await b.kill();
      await d.client!.send(c, 'two');
      var down = true;
      b.reply = (_) => down ? throw const SocketException('link down') : null;
      await b.start();
      unawaited(outcome(b.client!.listen));
      await Future<void>.delayed(const Duration(seconds: 1));
      down = false;
      final heard = await until(() => b.got.contains('two'));
      expect(heard, isTrue, reason: told(b));
    });
  });
}
