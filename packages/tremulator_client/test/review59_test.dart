// Fifty-ninth fresh review of F01 step 3 (2027-01-01, against r58-fixes): new
// tests of the wake-up connection when a refusal or a new Device falls
// between two steps of it, what a server that refuses one kind of request
// does to the rest, markSeen on a failing store, pages a server may give,
// many chats at a start, blobs anyone can post and paging through a chat.
// The harness classes are review 37's and 51's, imported; the helpers other
// reviews' main() keep to themselves are repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random, min;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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
    tmp = Directory.systemTemp.createTempSync('review59');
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

  group('the wake-up connection, a refusal or a new Device between two of its '
      'steps', () {
    test('A1 his Subscription is found gone; before the app has listened '
        'again his sign-in is refused, and he is let in. He hears her at '
        'once, not only when the server is next asked (Client.resume: '
        '"Wake-ups the refusal stopped come back too", nineteenth fresh '
        'review)', () async {
      var refused = false;
      final (d, b, c) = await pair(
        retry: const Duration(seconds: 1),
        peerRetry: const Duration(seconds: 1),
        setUp: (_, b) => b
          ..deviceCheck = const Duration(seconds: 12)
          ..tokens = ({required fresh}) async =>
              refused ? throw const TokenRefused('out') : 'x',
      );
      await b.client!.listen();
      for (final id in await subs(server.base)) {
        await remove(server.base, 'Subscription/$id');
      }
      expect(
        await until(() => b.count('wake-up-gone') == 1),
        isTrue,
        reason: 'the harness ${told(b)}',
      );
      refused = true;
      await outcome(() => b.client!.send(its(b, c), 'his'));
      expect(b.client!.signInRefused, isTrue, reason: 'the harness');
      await Future<void>.delayed(const Duration(seconds: 2));
      refused = false;
      await b.client!.resume();
      await Future<void>.delayed(const Duration(seconds: 2));
      await d.client!.send(c, 'two');
      final heard = await until(
        () => b.got.contains('two'),
        most: const Duration(seconds: 5),
      );
      // ignore: avoid_print
      print('A1 heard $heard, ${await subs(server.base)}\n${told(b)}');
      expect(heard, isTrue, reason: told(b));
    });

    test('A2 his Device is removed and his phone has a new one; before the '
        'app has listened again his sign-in is refused, and he is let in. He '
        'hears her (the same)', () async {
      var refused = false;
      final (d, b, c) = await pair(
        retry: const Duration(seconds: 1),
        peerRetry: const Duration(seconds: 1),
        setUp: (_, b) => b
          ..deviceCheck = const Duration(seconds: 2)
          ..tokens = ({required fresh}) async =>
              refused ? throw const TokenRefused('out') : 'x',
      );
      await b.client!.listen();
      final was = b.client!.device;
      final had = b.count('key-packages-published');
      await remove(server.base, 'Device/$was');
      expect(
        await until(() => b.count('key-packages-published') > had),
        isTrue,
        reason: 'the harness ${told(b)}',
      );
      refused = true;
      await outcome(() => b.client!.send(its(b, c), 'his'));
      expect(b.client!.signInRefused, isTrue, reason: 'the harness');
      expect(b.client!.device, isNot(was), reason: 'the harness');
      await Future<void>.delayed(const Duration(seconds: 2));
      refused = false;
      await b.client!.resume();
      await Future<void>.delayed(const Duration(seconds: 2));
      await d.client!.send(c, 'two');
      final heard = await until(() => b.got.contains('two'));
      // ignore: avoid_print
      print('A2 heard $heard\n${told(b)}');
      expect(heard, isTrue, reason: told(b));
    });

    test('A3 the app listens again as the phone finds its Device gone and '
        'registers, the request that makes the Subscription slow. He hears '
        'her (_registerNow: "The wake-ups asked for are for the id that is '
        'gone")', () async {
      final (d, b, c) = await pair(
        retry: quick,
        peerRetry: quick,
        setUp: (_, b) => b.deviceCheck = const Duration(seconds: 1),
      );
      await b.client!.listen();
      await finish(b.client!, times: 1);
      final was = b.client!.device;
      final go = Completer<void>();
      var waiting = false;
      b.wire.gate = (what, _) async {
        if (what == 'POST Subscription' && !waiting) {
          waiting = true;
          await go.future;
        }
      };
      final listening = outcome(b.client!.listen);
      await until(() => waiting);
      final had = b.count('key-packages-published');
      await remove(server.base, 'Device/$was');
      await outcome(b.client!.collect);
      expect(
        await until(() => b.count('key-packages-published') > had),
        isTrue,
        reason: 'the harness ${told(b)}',
      );
      await Future<void>.delayed(const Duration(milliseconds: 500));
      go.complete();
      expect(await listening, 'done', reason: 'the harness');
      await Future<void>.delayed(const Duration(seconds: 3));
      await d.client!.send(c, 'two');
      final heard = await until(() => b.got.contains('two'));
      final theirs = [
        for (final r in await held(server.base, 'Subscription')) r['criteria'],
      ];
      // ignore: avoid_print
      print(
        'A3 heard $heard, his Device ${b.client!.device}, was $was, '
        '$theirs'
        '\n${told(b)}',
      );
      expect(heard, isTrue, reason: told(b));
    });

    for (final status in ['requested', 'active', 'error', 'off']) {
      test('A4 the server gives his Subscription as $status. The app makes '
          'another only for off (hl7.fhir.r4b.core 4.3.0, '
          'CodeSystem-subscription-status), and he hears her', () async {
        final (d, b, c) = await pair(
          retry: quick,
          peerRetry: quick,
          setUp: (_, b) => b.deviceCheck = const Duration(seconds: 1),
        );
        await b.client!.listen();
        final first = await subs(server.base);
        var asked = 0;
        b.reply = (r) {
          if (r.method != 'GET' ||
              !r.url.path.endsWith('/Subscription/${first.single}')) {
            return null;
          }
          asked++;
          return (
            200,
            jsonEncode({
              'resourceType': 'Subscription',
              'id': first.single,
              'status': status,
              'reason': 'r',
              'criteria': 'Communication?status=in-progress',
              'channel': {'type': 'websocket'},
            }),
          );
        };
        await Future<void>.delayed(const Duration(seconds: 4));
        await d.client!.send(c, 'two');
        final heard = await until(() => b.got.contains('two'));
        final now = await subs(server.base);
        // ignore: avoid_print
        print('A4 $status: asked $asked, heard $heard, $first then $now');
        expect(asked, isPositive);
        expect(heard, isTrue);
        expect(now, status == 'off' ? isNot(first) : first);
        expect(now, hasLength(1));
      });
    }

    for (final what in ['refused', 'dead', 'by turns with the count']) {
      test('A5 each read of his Subscription is $what, for 15 s in which '
          'deviceCheck is as far from the retry as it is in the app. What '
          'the phone asks grows no faster than the longest wait lets it, key '
          'packages stay five, and he hears her (the plan, forty-second: each '
          'wait twice the last up to 32 times collectRetry)', () async {
        var n = 0;
        final (d, b, c) = await pair(
          retry: const Duration(milliseconds: 20),
          peerRetry: const Duration(milliseconds: 20),
          setUp: (_, b) => b.deviceCheck = const Duration(seconds: 5),
        );
        await b.client!.listen();
        b.reply = (r) {
          final sub =
              r.method == 'GET' && r.url.path.contains('/Subscription/');
          final count =
              r.method == 'GET' &&
              (r.url.queryParameters['category'] ?? '').endsWith('key-package');
          switch (what) {
            case 'refused' when sub:
              return (403, _outcome);
            case 'dead' when sub:
              throw const SocketException('link down');
            case 'by turns with the count' when sub || count:
              return (n++).isEven ? (500, _outcome) : null;
          }
          return null;
        };
        await Future<void>.delayed(const Duration(milliseconds: 5200));
        b.wire.requests = 0;
        final from = b.count('look-failed');
        await Future<void>.delayed(const Duration(seconds: 10));
        final asked = b.wire.requests;
        final looks = b.count('look-failed') - from;
        await d.client!.send(c, 'two');
        final heard = await until(() => b.got.contains('two'));
        b.reply = null;
        final there = await d.client!.mailbox.keyPackagesHeld();
        final his = await b.client!.mailbox.keyPackagesHeld();
        // ignore: avoid_print
        print('A5 $what: $asked requests, $looks failed looks in 10 s, $his');
        expect(heard, isTrue);
        expect(there, 5);
        expect(his, 5);
        // 10 s at one look each 640 ms, and the few before the wait is full.
        expect(looks, lessThan(25));
      });
    }
  });

  group('markSeen on a store that fails (not reached by 58)', () {
    for (final (what, inject) in [
      ('fails', storeFault(isStoreCall)),
      ('fails with its work done', historyFailsAfterWriting()),
    ]) {
      test('M1 he reads two messages and each call on his stores in markSeen '
          '$what, once; nothing else happens in the chat. She sees both read, '
          'once (Client.markSeen: "false if some wait for the link, and will '
          'go on their own")', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          await d.client!.listen();
          await b.client!.listen();
          await d.client!.send(c, 'two');
          await until(() => b.got.length == 2);
          await until(
            () => d.ticked.where((t) => t.$2 == 1).length == 2,
          );
          await settle(b.client!);
          await finish(b.client!, times: 1);
          final ids = [
            for (final m in b.client!.messages(c.id)) m.id,
          ];
          final f = await inject(
            b,
            at,
            () => b.client!.markSeen(its(b, c), ids),
          );
          if (f.threw != null && b.client!.ticksWaiting == 0) {
            // Nothing was queued and the app was told: it calls again.
            await outcome(() => b.client!.markSeen(its(b, c), ids));
          }
          final read = await until(
            () => d.ticked.where((t) => t.$2 == 2).length >= 2,
            most: const Duration(seconds: 8),
          );
          final twos = d.ticked.where((t) => t.$2 == 2).length;
          if (!read || twos != 2) {
            bad.add(
              'at $at (${f.hit}): threw ${f.threw}; read ticks $twos, '
              '${b.client!.ticksWaiting} waiting',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('M1 $what: $n calls, ${bad.length} bad\n${bad.join('\n')}');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  // Ours, for what the review named and did not reach.
  test('K1 the server takes no key package from him, ever, and his app starts. '
      'He still reads what was sent to him, and writes (the plan, fiftieth, '
      '8: one refused request stops nothing else)', () async {
    final (d, b, c) = await pair();
    await d.client!.send(c, 'two');
    await b.client!.close();
    for (final r in await held(server.base, 'Communication')) {
      if (jsonEncode(r).contains('"${Label.keyPackage.code}"') &&
          jsonEncode(r['sender']).contains('/${b.client!.device}"')) {
        await http.delete(server.base.resolve('Communication/${r['id']}'));
      }
    }
    b.reply = (r) =>
        r is http.Request &&
            r.method == 'POST' &&
            r.body.contains('"${Label.keyPackage.code}"')
        ? (403, '{"resourceType":"OperationOutcome"}')
        : null;
    await b.restart();
    await outcome(b.client!.collect);
    await outcome(() => b.client!.send(its(b, c), 'his'));
    await bothFinish(d, b);
    expect(b.count('key-packages-refused'), isPositive, reason: told(b));
    expect(
      [b.got.last, d.got],
      [
        'two',
        ['his'],
      ],
      reason: told(b),
    );
  });

  group('pages a FHIR server may give (the plan, D9: "The end is the '
      "server's last page (no next link), not a short one\")", () {
    for (final always in [false, true]) {
      test('P1 the first page of a collect is empty and has a next link, '
          '${always ? 'each time' : 'once'}. She reads what waits (R4B '
          'http.html 3.1.0.14, Paging, as mailbox.dart collectPage cites it: '
          'a client follows the links)', () async {
        final (d, b, c) = await pair();
        await b.client!.send(its(b, c), 'his');
        var given = 0;
        d.reply = (r) {
          final q = r.url.queryParameters;
          if (r.method != 'GET' ||
              !q.containsKey('recipient') ||
              q.containsKey('_offset') ||
              q.containsKey('_lastUpdated') ||
              (!always && given > 0)) {
            return null;
          }
          given++;
          final next = r.url.replace(
            queryParameters: {...q, '_offset': '0'},
          );
          return (
            200,
            jsonEncode({
              'resourceType': 'Bundle',
              'type': 'searchset',
              'link': [
                {'relation': 'next', 'url': '$next'},
              ],
            }),
          );
        };
        final threw = <Object>[];
        for (var i = 0; i < 4; i++) {
          final o = await outcome(
            () => d.client!.collect().timeout(const Duration(seconds: 20)),
          );
          if (o is! int) {
            threw.add('${o.runtimeType}: $o');
          }
          await settle(d.client!);
        }
        // ignore: avoid_print
        print('P1 $always: given $given, read ${d.got}, threw $threw');
        expect(given, isPositive);
        expect(d.got, ['his'], reason: '$threw');
        expect(threw, isEmpty);
      });
    }

    test('P2 an empty page with a next link in the middle of a backlog: all '
        'is read once, in order', () async {
      final (d, b, c) = await pair();
      for (var i = 0; i < 25; i++) {
        await b.client!.send(its(b, c), 'm$i');
      }
      d.drainPage = 10;
      await d.restart();
      var pages = 0;
      d.reply = (r) {
        final q = r.url.queryParameters;
        if (r.method == 'GET' &&
            q.containsKey('recipient') &&
            q.containsKey('_lastUpdated') &&
            pages++ == 0) {
          return (
            200,
            '{"resourceType":"Bundle","type":"searchset","link":'
                '[{"relation":"next","url":"http://x/"}]}',
          );
        }
        return null;
      };
      for (var i = 0; i < 3; i++) {
        await d.client!.collect();
      }
      expect(pages, isPositive);
      expect(d.got, [for (var i = 0; i < 25; i++) 'm$i'], reason: told(d));
      expect(d.told, isEmpty);
    });

    for (final n in [90, 150, 250, 450]) {
      test('P3 $n of her messages nobody has collected, all stored in one '
          'millisecond (a server whose clock was put back stamps them 1 us '
          'apart: client.dart _readCrowded; fhirant sorts by the millisecond '
          'and then the id: _inWriteOrder). Mailbox.uncollected gives them '
          'all and ends', () async {
        final rnd = Random(59);
        final all = [
          for (var i = 0; i < n; i++)
            (
              id: '${rnd.nextInt(1 << 30)}-$i',
              at: '2027-01-01T10:00:00.005${'$i'.padLeft(3, '0')}Z',
            ),
        ]..sort((a, b) => a.id.compareTo(b.id));
        var asked = 0;
        final box = Mailbox(
          base: Uri.parse('http://x'),
          client: MockClient((r) async {
            const type = {'content-type': 'application/fhir+json'};
            if (r.method == 'POST') {
              return http.Response('{"id":"me"}', 201, headers: type);
            }
            if (asked++ > 200) {
              throw http.ClientException('asked 200 times', r.url);
            }
            final q = r.url.queryParameters;
            final from = int.parse(q['_offset'] ?? '0');
            final to = min(from + int.parse(q['_count']!), n);
            return http.Response(
              jsonEncode({
                'resourceType': 'Bundle',
                'type': 'searchset',
                'entry': [
                  for (final e
                      in from < n ? all.sublist(from, to) : all.take(0))
                    {
                      'resource': {
                        'resourceType': 'Communication',
                        'id': e.id,
                        'meta': {'lastUpdated': e.at},
                        'status': 'in-progress',
                      },
                    },
                ],
              }),
              200,
              headers: type,
            );
          }),
        );
        await box.register(deviceName: 'd', publicKey: Uint8List(32));
        final got = await outcome(box.uncollected);
        final what = got is List ? '${got.length}' : '$got';
        // ignore: avoid_print
        print('P3 $n: $asked requests, $what');
        expect(got, isA<List<Envelope>>());
        expect((got as List).length, n);
      });
    }
  });

  group('what anyone who can post can do beyond one row of "could not be '
      'read"', () {
    Future<void> post(Uri base, Map<String, Object?> c) async {
      final a = await http.post(
        base.resolve('Communication'),
        headers: {'content-type': 'application/fhir+json'},
        body: jsonEncode(c),
      );
      if (a.statusCode != 201) {
        throw HttpException('${a.statusCode} ${a.body}');
      }
    }

    Map<String, Object?> blob(
      String label, {
      String? from,
      String? to,
      Object? payload,
    }) => {
      'resourceType': 'Communication',
      'status': 'in-progress',
      'category': [
        {
          'coding': [
            {'system': labelSystem, 'code': label},
          ],
        },
      ],
      if (from != null) 'sender': {'reference': from},
      if (to != null)
        'recipient': [
          {'reference': 'Device/$to'},
        ],
      'payload': ?payload,
    };

    Object data(String base64) => [
      {
        'contentAttachment': {'contentType': mlsMediaType, 'data': base64},
      },
    ];

    test('J1 blobs cut, changed and mislabelled, with odd senders and '
        'payloads, as many as the server takes. Each collect ends, and what '
        'Bob writes is read', () async {
      final (d, b, c) = await pair();
      await b.client!.send(its(b, c), 'two');
      await b.client!.refreshKeys(its(b, c));
      final e = phone('eve-phone');
      await e.start();
      await e.client!.open(d.name);
      final real = <String>[
        for (final r in await held(server.base, 'Communication'))
          for (final p in (r['payload'] as List?) ?? const [])
            ((p as Map)['contentAttachment'] as Map)['data'] as String,
      ];
      expect(real.length, greaterThan(8), reason: 'the harness');
      final me = d.client!.device;
      final his = b.client!.device;
      final rnd = Random(591);
      final labels = [for (final l in Label.values) l.code];
      final froms = [
        null,
        'Device/$his',
        'Device/$me',
        'Device/never-was',
        'Device/',
        'Device/a b/c?d=e',
        'Patient/$his',
        'urn:uuid:00000000-0000-0000-0000-000000000000',
      ];
      var taken = 0;
      final refusals = <String>{};
      for (var i = 0; i < 400; i++) {
        final x = base64.decode(real[rnd.nextInt(real.length)]);
        final bytes = switch (rnd.nextInt(5)) {
          0 => x.sublist(0, rnd.nextInt(x.length)),
          1 => Uint8List.fromList([...x, 1, 2, 3]),
          2 => Uint8List(0),
          3 => x,
          _ => () {
            final y = Uint8List.fromList(x);
            for (var k = rnd.nextInt(4) + 1; k > 0; k--) {
              y[rnd.nextInt(min(y.length, 120))] = rnd.nextInt(256);
            }
            return y;
          }(),
        };
        final payload = switch (rnd.nextInt(12)) {
          0 => null,
          1 => [
            {'contentString': 'x'},
          ],
          2 => data('abc'),
          3 => data('####'),
          4 => data(' ${base64.encode(bytes)}\n'),
          _ => data(base64.encode(bytes)),
        };
        try {
          await post(
            server.base,
            blob(
              labels[rnd.nextInt(labels.length)],
              from: froms[rnd.nextInt(froms.length)],
              to: me,
              payload: payload,
            ),
          );
          taken++;
        } on HttpException catch (x) {
          refusals.add('$x'.split('{').first);
        }
      }
      final odd = <String>{};
      for (var i = 0; i < 12; i++) {
        final o = await outcome(
          () => d.client!.collect().timeout(const Duration(seconds: 90)),
        );
        if (o is! int) {
          odd.add('${o.runtimeType}: $o');
        }
        await settle(d.client!);
        await d.client!.lookSettled;
      }
      await b.client!.send(its(b, c), 'three');
      await bothFinish(d, b);
      final hers = await outcome(() => d.client!.send(its(d, c), 'hers'));
      await bothFinish(b, d);
      final left = await d.client!.mailbox.pending();
      // ignore: avoid_print
      print(
        'J1 $taken taken, refusals $refusals, odd $odd, left $left, she '
        '${d.got}, $hers, he ${b.got}',
      );
      expect(odd, isEmpty);
      expect(d.got, ['two', 'three']);
      expect(b.got, ['one', 'hers']);
    }, timeout: long);

    for (final (what, make) in <(String, List<Object> Function(List<String>))>[
      (
        'a changed signature',
        (real) => [
          for (final k in real)
            data(
              base64.encode(
                base64.decode(k)..last ^= 1,
              ),
            ),
        ],
      ),
      ('bytes that are no base64', (_) => [data('abc'), data('####')]),
      (
        'nothing in them',
        (_) => [
          data(''),
          [
            {'contentString': 'x'},
          ],
        ],
      ),
    ]) {
      test('J2 key packages with $what are posted as his. Six people after '
          'another tap Start chat, and each gets one; his app starts again '
          'and is registered (the plan, forty-fourth: his key packages are '
          'made up again; fifty-fourth, 4: a damaged copy costs nobody a '
          'tap)', () async {
        final b = phone('bob-phone');
        await b.start();
        await b.client!.lookSettled;
        final his = b.client!.device;
        final real = [
          for (final r in await held(server.base, 'Communication'))
            ((((r['payload']! as List).first as Map)['contentAttachment']
                    as Map)['data']
                as String),
        ];
        expect(real, hasLength(5), reason: 'the harness');
        var taken = 0;
        for (final p in make(real)) {
          final o = await outcome(
            () => post(
              server.base,
              blob('key-package', from: 'Device/$his', payload: p),
            ),
          );
          if (o == 'done') {
            taken++;
          }
        }
        final gave = <Object>[];
        for (var i = 0; i < 8; i++) {
          final p = phone('p$i-phone');
          await p.start();
          final c = await outcome(() => p.client!.open(b.name));
          gave.add(c is Conversation ? 'chat' : c);
          await finish(b.client!, times: 2);
        }
        await b.restart();
        await finish(b.client!, times: 1);
        // ignore: avoid_print
        print(
          'J2 $what: $taken taken, $gave, ${b.client!.registered}, '
          '${await b.client!.mailbox.keyPackagesHeld()} there\n${told(b)}',
        );
        expect(gave, everyElement('chat'));
        expect(b.client!.registered, isTrue);
      });
    }

    test('J3 a second Device record with his name is on the server (two '
        "servers' records merged, or posted). His app starts again: he still "
        'reads what was sent to him before and after, or is told', () async {
      final (d, b, c) = await pair();
      await d.client!.send(c, 'two');
      final mine = (await held(
        server.base,
        'Device',
      )).firstWhere((r) => r['id'] == b.client!.device);
      final a = await http.post(
        server.base.resolve('Device'),
        headers: {'content-type': 'application/fhir+json'},
        body: jsonEncode({...mine}..remove('id')),
      );
      expect(a.statusCode, 201, reason: 'the harness');
      await b.restart();
      final o = await outcome(b.client!.collect);
      await bothFinish(b, d);
      // ignore: avoid_print
      print('J3 collect $o, he ${b.got}, ${b.client!.registered}\n${told(b)}');
      expect(b.got, ['one', 'two'], reason: '$o');
    });
  });

  group('a server that refuses one kind of request for a while (the plan, '
      'fiftieth, 8)', () {
    const kinds = <String>[
      'GET Device/',
      'GET Device?',
      'POST Device',
      'GET recipient',
      'GET commits',
      'GET packages',
      'POST message',
      'POST status',
      'POST commit',
      'POST key-package',
      'DELETE Communication',
      'GET Subscription',
      'POST Subscription',
      'DELETE Subscription',
    ];
    String kindOf(http.BaseRequest r) {
      final path = r.url.path;
      final q = r.url.queryParameters;
      if (r.method == 'POST' && path.endsWith('Communication')) {
        final body = (r as http.Request).body;
        for (final l in Label.values) {
          if (body.contains('"code":"${l.code}"')) {
            return 'POST ${l.code}';
          }
        }
      }
      if (path.endsWith('/Communication')) {
        return q.containsKey('recipient')
            ? 'GET recipient'
            : q.containsKey('identifier')
            ? 'GET commits'
            : 'GET packages';
      }
      final type = path.split('/')[1];
      if (r.method == 'GET' && type == 'Device') {
        return path.endsWith('/Device') ? 'GET Device?' : 'GET Device/';
      }
      return '${r.method} $type';
    }

    /// A row that is taken down once the message is sealed again and read is
    /// the plan's own (D9; "U11b (the app is told 1 then 0)").
    bool rows(Phone p, Conversation c) =>
        p.client!.messages(c.id).any((m) => m.unreadable > 0);

    for (final status in [401, 403, 429, 500]) {
      test('F1 each kind of request in turn is answered $status for 3 s to '
          'both phones while they write, read, listen and change keys. Then, '
          'left alone, each has read all the other wrote, once, no row, and '
          'sees it read or delivered', () async {
        final bad = <String>[];
        var next = 0;
        Future<void> one(int at) async {
          final kind = kinds[at];
          final s = await TestServer.start();
          servers.add(s);
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
            setUp: (d, b) {
              for (final p in [d, b]) {
                p
                  ..deviceCheck = const Duration(seconds: 1)
                  ..keyMessages = 4
                  ..tokens = ({required fresh}) async => 'x';
              }
            },
          );
          await d.client!.listen();
          await b.client!.listen();
          var on = true;
          for (final p in [d, b]) {
            p.reply = (r) =>
                on && kindOf(r) == kind ? (status, _outcome) : null;
          }
          final running = <Future<Object>>[];
          for (var i = 0; i < 6; i++) {
            running
              ..add(outcome(() => d.client!.send(c, 'd$i')))
              ..add(outcome(() => b.client!.send(its(b, c), 'b$i')));
            await Future<void>.delayed(const Duration(milliseconds: 500));
          }
          on = false;
          await Future.wait(running).timeout(
            const Duration(seconds: 60),
            onTimeout: () {
              bad.add('$kind: a send did not end');
              return const [];
            },
          );
          final well = await until(
            () =>
                b.got.length >= 7 &&
                d.got.length >= 6 &&
                d.client!.unsent(c.id).isEmpty &&
                b.client!.unsent(c.id).isEmpty &&
                d.client!
                    .messages(c.id)
                    .where((m) => m.outgoing)
                    .every((m) => m.ticks.isNotEmpty) &&
                b.client!
                    .messages(c.id)
                    .where((m) => m.outgoing)
                    .every((m) => m.ticks.isNotEmpty),
            most: const Duration(seconds: 40),
          );
          final wantB = ['one', for (var i = 0; i < 6; i++) 'd$i'];
          final wantD = [for (var i = 0; i < 6; i++) 'b$i'];
          if (!well ||
              '${[...b.got]..sort()}' != '${wantB..sort()}' ||
              '${[...d.got]..sort()}' != '${wantD..sort()}' ||
              rows(d, c) ||
              rows(b, c) ||
              '${said(d, c)}' != '${said(b, c)}') {
            bad.add(
              '$kind: well $well, he ${b.got} rows ${b.told}, she ${d.got} '
              'rows ${d.told}, unsent ${d.client!.unsent(c.id).length} '
              '${b.client!.unsent(c.id).length}, ${said(d, c)} ${said(b, c)}\n'
              ' ${told(d)}\n ${told(b)}',
            );
          }
          await end([d, b]);
          await s.stop();
          servers.remove(s);
        }

        await Future.wait([
          for (var w = 0; w < 4; w++)
            () async {
              while (next < kinds.length) {
                await one(next++);
              }
            }(),
        ]);
        // ignore: avoid_print
        print('F1 $status: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    for (final status in [401, 403, 500]) {
      test('F2 she taps Start chat and the server answers $status to taking a '
          'key package. She is told of that, not that Bob has none, with five '
          'there (the brief: "what the person is told")', () async {
        final d = phone('dana-phone')
          ..reply = (r) => r.method == 'DELETE' ? (status, _outcome) : null;
        final b = phone('bob-phone');
        await d.start();
        await b.start();
        final o = await outcome(() => d.client!.open(b.name));
        final there = await b.client!.mailbox.keyPackagesHeld();
        // ignore: avoid_print
        print('F2 $status: $o; $there there');
        expect(there, 5);
        expect('$o', isNot(contains('no key packages left')));
      });
    }
  });

  group('real accounts (fhirant db333da, account_handler.dart)', () {
    const password = 'a-long-enough-password-123';
    for (final what in ['deactivated', 'made read-only', 'token revoked']) {
      test('R1 Bob is $what while both write and listen, and is put right '
          'after. Each reads all, once, no row', () async {
        final s = await TestServer.start(devMode: false);
        servers.add(s);
        await register(base: s.base, username: 'root', password: password);
        final root = await login(
          base: s.base,
          username: 'root',
          password: password,
        );
        Future<http.Response> ask(
          String method,
          String path, [
          Map<String, Object>? body,
          String? token,
        ]) async {
          final r = http.Request(method, s.base.resolve(path))
            ..headers.addAll({
              'content-type': 'application/json',
              'authorization': 'Bearer ${token ?? root}',
            })
            ..body = jsonEncode(body ?? {});
          return http.Response.fromStream(await r.send());
        }

        final ids = <String, Object?>{};
        for (final name in ['dana', 'bob']) {
          final made = await ask('POST', '/auth/register', {
            'username': name,
            'role': 'admin',
          });
          expect(made.statusCode, inInclusiveRange(200, 202));
          final id = ids[name] = (jsonDecode(made.body) as Map)['id'];
          final claim = await ask('POST', '/auth/claim', {
            'username': name,
            'new_password': password,
          });
          final ok = await ask('POST', '/admin/users/$id/approve', {
            'code': (jsonDecode(claim.body) as Map)['code'] as String,
          });
          expect(ok.statusCode, inInclusiveRange(200, 202), reason: ok.body);
        }
        final kept = <String, String>{};
        TokenSource source(String who) => ({required fresh}) async {
          if (!fresh && kept[who] != null) {
            return kept[who];
          }
          try {
            return kept[who] = await login(
              base: s.base,
              username: who,
              password: password,
            );
          } on MailboxError catch (e) {
            throw e.message.contains('401') ? TokenRefused(e.message) : e;
          }
        };
        final (d, b, c) = await pair(
          base: s.base,
          retry: quick,
          peerRetry: quick,
          setUp: (d, b) {
            d.tokens = source('dana');
            b.tokens = source('bob');
          },
        );
        await d.client!.listen();
        await b.client!.listen();
        final gave = <Object>[];
        Future<void> both(String t) async {
          gave
            ..add(await outcome(() => d.client!.send(c, 'd$t')))
            ..add(await outcome(() => b.client!.send(its(b, c), 'b$t')));
          await Future<void>.delayed(const Duration(milliseconds: 700));
        }

        await both('0');
        final id = ids['bob'];
        final http.Response done;
        switch (what) {
          case 'deactivated':
            done = await ask('POST', '/admin/users/$id/deactivate');
          case 'made read-only':
            done = await ask('PUT', '/admin/users/$id/scopes', {
              'scopes': ['user/*.rs'],
            });
          default:
            done = await ask('POST', '/auth/logout', {}, kept['bob']);
        }
        expect(
          done.statusCode,
          inInclusiveRange(200, 204),
          reason: 'the harness ${done.body}',
        );
        await both('1');
        await both('2');
        await Future<void>.delayed(const Duration(seconds: 3));
        final refused = b.client!.signInRefused;
        if (what == 'deactivated') {
          final up = await ask('POST', '/admin/users/$id/activate');
          expect(up.statusCode, 200, reason: 'the harness ${up.body}');
        }
        if (what == 'made read-only') {
          final up = await ask('PUT', '/admin/users/$id/scopes', {
            'scopes': ['user/*.cruds'],
          });
          expect(up.statusCode, 200, reason: 'the harness ${up.body}');
        }
        await b.client!.resume();
        await Future<void>.delayed(const Duration(seconds: 4));
        await both('3');
        final well = await until(
          () => b.got.length >= 5 && d.got.length >= 4,
          most: const Duration(seconds: 60),
        );
        // ignore: avoid_print
        print('R1 $what: refused $refused, he ${b.got}, she ${d.got}, $gave');
        expect(well, isTrue, reason: '${told(d)}\n${told(b)}');
        expect(b.got, ['one', 'd0', 'd1', 'd2', 'd3']);
        expect(d.got, ['b0', 'b1', 'b2', 'b3']);
        expect([...b.told, ...d.told], isEmpty);
      });
    }
  });

  group('sizes', () {
    test(
      'Z1 forty-five chats, a message waiting in each, and one whose '
      'commits the server does not give: the app starts, all the others '
      'are read once by the first collect, and the last once it does',
      () async {
        final d = phone('dana-phone');
        await d.start();
        final cs = <Conversation>[];
        final ps = <QPhone>[];
        for (var i = 0; i < 45; i++) {
          final p = phone('p$i-phone');
          await p.start();
          final c = await p.client!.open(d.name);
          cs.add(c);
          await p.client!.send(c, 'a$i');
          await finish(d.client!, times: 1);
          ps.add(p);
        }
        expect(d.got, hasLength(45), reason: 'the harness');
        for (var i = 0; i < 45; i++) {
          await ps[i].client!.refreshKeys(cs[i]);
          await ps[i].client!.send(cs[i], 'b$i');
          await end([ps[i]]);
        }
        final k = conversationKey(cs[7].id);
        d.reply = (r) => (r.url.queryParameters['identifier'] ?? '').contains(k)
            ? (500, _outcome)
            : null;
        await d.restart();
        await d.client!.collect().timeout(const Duration(seconds: 90));
        final first = [...d.got];
        final cost = d.wire.requests;
        d.reply = null;
        await finish(d.client!);
        // ignore: avoid_print
        print('Z1 $cost requests, first ${first.length}, then ${d.got.length}');
        expect(first.toSet(), {
          for (var i = 0; i < 45; i++) ...['a$i', if (i != 7) 'b$i'],
        });
        expect(d.got.toSet(), {
          for (var i = 0; i < 45; i++) ...['a$i', 'b$i'],
        });
        expect(d.got, hasLength(90));
        expect(d.told, isEmpty);
      },
      timeout: long,
    );

    test('Z2 she is away while he changes his key 40 times and writes in '
        'each epoch, 200 messages in all: she reads each once, in order, no '
        'row', () async {
      final (d, b, c) = await pair(setUp: (d, _) => d.drainPage = 30);
      final want = <String>[];
      for (var e = 0; e < 40; e++) {
        for (var i = 0; i < 5; i++) {
          await b.client!.send(its(b, c), 'm$e.$i');
          want.add('m$e.$i');
        }
        await b.client!.refreshKeys(its(b, c));
      }
      d.wire.requests = 0;
      await d.client!.collect().timeout(const Duration(minutes: 3));
      // ignore: avoid_print
      print('Z2 ${d.wire.requests} requests, ${d.got.length} read');
      await finish(d.client!);
      expect(d.got, want);
      expect(d.told, isEmpty);
      expect(said(d, c).reversed.skip(1), want);
    }, timeout: long);

    test('Z3 paging through a chat a few at a time gives what one long page '
        'gives, messages sent to everyone and not yet filed among them '
        '(Client.messages: "newest first: at most limit, all after '
        'olderThan")', () async {
      final (d, b, c) = await pair();
      final rnd = Random(593);
      for (var i = 0; i < 40; i++) {
        if (rnd.nextBool()) {
          await b.client!.send(its(b, c), 'b$i');
          await d.client!.collect();
        } else {
          final fail = rnd.nextInt(3) == 0;
          if (fail) {
            // The server takes it, her history cannot file it.
            d.faults.on = (call, _) {
              if (call == 'h:finishSend' || call == 'h:sentQueued') {
                throw const KeysError('full');
              }
            };
          }
          await outcome(() => d.client!.send(c, 'd$i'));
          if (rnd.nextBool()) {
            d.faults.on = null;
          }
        }
      }
      final whole = [
        for (final m in d.client!.messages(c.id, limit: 1000)) m.text,
      ];
      final bad = <String>[];
      for (var size = 1; size < 9; size++) {
        final paged = <String>[];
        Place? after;
        while (paged.length < 200) {
          final page = d.client!.messages(c.id, olderThan: after, limit: size);
          paged.addAll([for (final m in page) m.text]);
          if (page.length < size) {
            break;
          }
          after = page.last.place;
        }
        if ('$paged' != '$whole') {
          bad.add('$size: $paged');
        }
      }
      // ignore: avoid_print
      print('Z3 ${whole.length} shown, ${d.count('sent-unfiled')} unfiled');
      expect(d.count('sent-unfiled'), isPositive, reason: 'the harness');
      expect(bad, isEmpty, reason: '$whole\n${bad.join('\n')}');
      expect(whole.toSet(), hasLength(whole.length));
      expect(whole, hasLength(41));
      d.faults.on = null;
    });
  });
}
