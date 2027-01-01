// Fifty-fourth fresh review of F01 step 3 (2027-01-01, against r53-fixes): new
// tests against the fifty-third's fixes (ticks queued again, who was heard from
// in an epoch, commits kept over a rejoin, whose a key package is) and chats of
// three. The harness classes are
// review 37's and 51's, imported; the helpers other reviews' main() keep to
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
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'review37_test.dart' hide main;
import 'review51_test.dart' show QPhone;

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

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review54');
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

  /// Dana's key change is taken by the server and she no longer holds it: her
  /// next look finds she must rejoin (review 41's).
  Future<void> breakStep(QPhone d, Conversation c) async {
    d.wire.loseNextPostAnswer = true;
    final gave = await outcome(
      () => d.client!.refreshKeys(d.realKeys.conversation(c.id)),
    );
    expect(gave, isA<MailboxError>(), reason: 'the harness');
    await d.realKeys.conversation(c.id).discard();
  }

  Conversation its(Phone p, Conversation c) => p.realKeys.conversation(c.id);

  /// The ticks Dana's app was told for the message [id], in order.
  List<int> ticksOf(Phone p, Uint8List id) => [
    for (final (m, s) in (p as QPhone).ticked)
      if (m == conversationKey(id)) s,
  ];

  ChatMessage named(Phone p, Conversation c, String text) =>
      p.client!.messages(c.id, limit: 500).firstWhere((m) => m.text == text);

  /// What a phone with [retry] does by itself, given time.
  Future<void> bothFinish(Phone p, Phone q, {int rounds = 3}) async {
    for (var i = 0; i < rounds; i++) {
      await finish(p.client!, times: 1);
      await finish(q.client!, times: 1);
    }
  }

  group('ticks queued again', () {
    for (final (what, inject) in [
      ('at each call on his stores', alsoAtStoreCall),
      ('at each request', alsoAtRequest),
    ]) {
      test('T1 his ticks for three messages were lost with her rejoin, and he '
          'reads a fourth $what of the collect that follows it. In the end '
          'her app shows all four truthfully (the plan, fifty-second, '
          '5: "sends '
          'those again when the other joins again")', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          // Four before she must rejoin; his ticks for the first three go in
          // the epoch she never was in.
          for (final t in ['two', 'three', 'four', 'five']) {
            await d.client!.send(c, t);
          }
          await breakStep(d, c);
          await finish(b.client!, times: 1);
          await b.client!.markSeen(its(b, c), [named(b, c, 'two').id]);
          await finish(d.client!, times: 1);
          expect(d.count('rejoined'), 1, reason: 'the harness');
          final f =
              await inject(
                () => b.client!.markSeen(its(b, c), [named(b, c, 'five').id]),
              )(b, at, () async {
                await outcome(b.client!.collect);
                await settle(b.client!);
              });
          await bothFinish(b, d);
          final shows = {
            for (final t in ['two', 'three', 'four', 'five'])
              t: named(d, c, t).ticks['bob-phone'],
          };
          final want = {
            'two': 2,
            'three': 1,
            'four': 1,
            'five': at == null ? 1 : 2,
          };
          if ('$shows' != '$want') {
            bad.add('at $at (${f.hit}): $shows\n  ${told(d)}\n  ${told(b)}');
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('T1 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    for (final together in [false, true]) {
      test('T2 the same phone rejoins twice in a row, he following '
          '${together ? 'both together' : 'each at once'}, some ticks sent '
          'between. Her app shows all (the plan, fifty-second, 5)', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await d.client!.send(c, 'two');
        await breakStep(d, c);
        await finish(b.client!, times: 1);
        await finish(d.client!, times: 1);
        if (!together) {
          await finish(b.client!, times: 1);
        }
        await d.client!.send(its(d, c), 'three');
        await breakStep(d, c);
        await finish(b.client!, times: 1);
        await b.client!.markSeen(its(b, c), [named(b, c, 'three').id]);
        await finish(d.client!, times: 1);
        expect(d.count('rejoined'), 2, reason: 'the harness');
        await bothFinish(b, d);
        expect(
          [
            for (final t in ['one', 'two', 'three'])
              named(d, c, t).ticks['bob-phone'],
          ],
          [1, 1, 2],
          reason: 'together $together\n${told(d)}\n${told(b)}',
        );
      });
    }

    test('T3 his store fails every save for a while as he follows her rejoin, '
        'and 120 ticks are to go again. All come, none goes back, and once '
        'they have, nothing more is sent for them', () async {
      final d = phone('dana-phone', retry: quick)..keyMessages = 100000;
      final b = phone('bob-phone', retry: quick);
      await d.start();
      await b.start();
      final c = await d.client!.open(b.name);
      for (var i = 0; i < 120; i++) {
        await d.client!.send(c, 'm$i');
      }
      await breakStep(d, c);
      await finish(b.client!, times: 1);
      await b.client!.markSeen(its(b, c), [
        for (var i = 0; i < 60; i++) named(b, c, 'm$i').id,
      ]);
      await finish(d.client!, times: 1);
      b.faults.on = (call, _) {
        if (call == 'h:setState' || call == 'h:setOutboxState') {
          throw const KeysError('the disk is full');
        }
      };
      await outcome(b.client!.collect);
      await settle(b.client!);
      await until(() => false, most: const Duration(seconds: 2));
      b.faults.on = null;
      await bothFinish(b, d);
      final wrong = [
        for (var i = 0; i < 120; i++)
          if (named(d, c, 'm$i').ticks['bob-phone'] != (i < 60 ? 2 : 1)) i,
      ];
      expect(wrong, isEmpty, reason: '${told(d)}\n${told(b)}');
      final sent = b.count('ticks-sent');
      await bothFinish(b, d);
      expect(b.count('ticks-sent'), sent, reason: told(b));
    }, timeout: long);
  });

  test('T4 as T1 with nothing arranged: he opens the chat at some moment of '
      'the first 60 ms of the collect that follows her rejoin, 50 times. '
      'Her app shows every tick each time (the plan, fifty-second, '
      '5)', () async {
    final r = Random(1);
    var lost = 0;
    var n = 0;
    Future<void> one() async {
      final delay = Duration(microseconds: r.nextInt(60000));
      final s = await TestServer.start();
      servers.add(s);
      final (d, b, c) = await pair(
        base: s.base,
        retry: quick,
        peerRetry: quick,
      );
      for (final t in ['two', 'three', 'four', 'five']) {
        await d.client!.send(c, t);
      }
      await breakStep(d, c);
      await finish(b.client!, times: 1);
      await finish(d.client!, times: 1);
      final going = outcome(b.client!.collect);
      await Future<void>.delayed(delay);
      await b.client!.markSeen(its(b, c), [named(b, c, 'five').id]);
      await going;
      await bothFinish(b, d);
      n++;
      if (['two', 'three', 'four'].any((t) => named(d, c, t).ticks.isEmpty)) {
        lost++;
      }
      await end([d, b]);
      await s.stop();
      servers.remove(s);
    }

    await (await keyStore('first')).close();
    for (var i = 0; i < 50; i++) {
      await one();
    }
    // ignore: avoid_print
    print('T4: a tick lost in $lost of $n');
    expect(lost, 0);
  }, timeout: long);

  group('the server put back, and a rejoin', () {
    for (final changes in [1, 2, 3]) {
      test('H1 she changed her key $changes times and then had to rejoin while '
          'Bob was away; the server is then put back to before all of it. '
          'Both come back, write, start again and write. What is written is '
          'read, or stands as not sent (the plan, fiftieth, 10: "Each phone '
          'keeps its last 16 commits (ours) and puts back those the server '
          'has lost"; fifty-third, 6)', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final backup = await held(server.base, 'Communication');
        for (var i = 0; i < changes; i++) {
          await d.client!.refreshKeys(its(d, c));
        }
        await breakStep(d, c);
        await finish(d.client!);
        expect(d.count('rejoined'), 1, reason: 'the harness');
        await putBack(server.base, backup);
        for (var i = 0; i < 2; i++) {
          await outcome(() => d.client!.send(its(d, c), 'hers $i'));
          await finish(b.client!);
          await outcome(() => b.client!.send(its(b, c), 'his $i'));
          await finish(d.client!);
          await d.restart();
          await b.restart();
          await finish(d.client!);
          await finish(b.client!);
        }
        final lost = [
          for (final (p, q) in [(d, b), (b, d)])
            for (final m in p.client!.messages(c.id, limit: 500))
              if (m.outgoing && !q.got.contains(m.text)) m.text,
        ];
        final put = [
          for (final e in d.log)
            if (e['event'] == 'commit-put-back') e['epoch'],
        ];
        // ignore: avoid_print
        print(
          'H1 $changes: put back $put; he read ${b.got}, rows '
          '${rows(b.client!, c).length}; she read ${d.got}, rows '
          '${rows(d.client!, c).length}; shown as sent and not read $lost; '
          'epochs ${await its(d, c).epoch()} ${await its(b, c).epoch()}',
        );
        expect(lost, isEmpty, reason: '${told(d)}\n${told(b)}');
      });
    }

    for (final MapEntry(key: how, value: inject) in {
      'killed at each store call': storeFault(isStoreCall, kill: true),
      'each store call fails': storeFault(isStoreCall),
      'killed, each answer lost': wireFault(loseAnswer: true, kill: true),
    }.entries) {
      test('H2 she must rejoin, and $how as she does. Then the server is put '
          'back to before the change she lost, Bob having followed nothing. '
          'Once both have come back and started again, each reads what the '
          'other writes then', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          final backup = await held(s.base, 'Communication');
          await breakStep(d, c);
          final f = await inject(d, at, () async {
            await outcome(d.client!.collect);
            await settle(d.client!);
          });
          if (d.faults.dead) {
            await d.restart();
          }
          await finish(d.client!, times: 2);
          await putBack(s.base, backup);
          await bothFinish(d, b, rounds: 2);
          await d.restart();
          await b.restart();
          await bothFinish(d, b, rounds: 2);
          final a1 = await outcome(() => d.client!.send(its(d, c), 'hers'));
          final a2 = await outcome(() => b.client!.send(its(b, c), 'his'));
          await bothFinish(d, b);
          if (!b.got.contains('hers') || !d.got.contains('his')) {
            bad.add(
              'at $at (${f.hit}): he ${b.got}, she ${d.got}; gave $a1, $a2'
              '\n  ${told(d)}\n  ${told(b)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('H2 $how: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    for (final (who, what) in [
      ('Bob', 'he joined by her invitation, and nobody has written'),
      ('Bob', 'he followed her rejoin, and nobody has written since'),
    ]) {
      test('P1 $what; the server is put back to before that commit and '
          'takes none back (403). Both hold it, so each can read the other: '
          '$who writes, and it goes (the plan, fifty-third, 5: "goes on in '
          'such an epoch only if the other was heard from in it"; '
          'Client._peerIn: "it made the change into it, or wrote something '
          'in it"; she made the change into this one)', () async {
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone', retry: quick);
        await d.start();
        await b.start();
        var backup = await held(server.base, 'Communication');
        final c = await d.client!.open(b.name);
        await finish(b.client!);
        if (what.contains('rejoin')) {
          // To before her rejoin's commit.
          await breakStep(d, c);
          await finish(b.client!, times: 1);
          backup = await held(server.base, 'Communication');
          await finish(d.client!, times: 1);
          expect(d.count('rejoined'), 1, reason: 'the harness');
          await finish(b.client!, times: 1);
        }
        expect(
          await its(d, c).epoch(),
          await its(b, c).epoch(),
          reason: 'the harness',
        );
        await putBack(server.base, backup);
        for (final p in [d, b]) {
          p.reply = (r) =>
              _labelOf(r) == Label.commit.code ? (403, _outcome) : null;
        }
        final his = await outcome(() => b.client!.send(its(b, c), 'his'));
        await bothFinish(d, b);
        final hers = await outcome(() => d.client!.send(its(d, c), 'hers'));
        await bothFinish(d, b);
        // ignore: avoid_print
        print('P1 $what: $his, $hers; he ${b.got}, she ${d.got}');
        expect(
          [d.got, b.got],
          [
            ['his'],
            ['hers'],
          ],
          reason: '$his\n$hers\n${told(d)}\n${told(b)}',
        );
      });
    }

    test('H3 random: both write, collect, change keys, start again, and must '
        'rejoin; the server is put back once to what it held some steps '
        'before. Once both have come back and started again, each reads what '
        'the other writes then, and nothing is ever shown twice', () async {
      final bad = <String>[];
      var next = 0;
      Future<void> round(int seed) async {
        final r = Random(54300 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final (d, b, c) = await pair(
          base: s.base,
          retry: quick,
          peerRetry: quick,
        );
        final ps = [d, b];
        final steps = <String>[];
        final saveAt = r.nextInt(6);
        final backAt = saveAt + 2 + r.nextInt(8);
        var backup = <Map<String, Object?>>[];
        for (var i = 0; i <= backAt; i++) {
          if (i == saveAt) {
            steps.add('BACKUP');
            backup = await held(s.base, 'Communication');
          }
          final p = ps[r.nextInt(2)];
          switch (r.nextInt(10)) {
            case < 3:
              steps.add('${p.name} m$i');
              await outcome(() => p.client!.send(its(p, c), 'm$i'));
            case < 5:
              steps.add('${p.name} collects');
              await finish(p.client!, times: 1);
            case < 7:
              steps.add('${p.name} new key');
              await outcome(() => p.client!.refreshKeys(its(p, c)));
            case 7:
              steps.add('${p.name} starts again');
              await p.restart();
            case _:
              await finish(p.client!, times: 1);
              p.wire.loseNextPostAnswer = true;
              final gave = await outcome(
                () => p.client!.refreshKeys(its(p, c)),
              );
              p.wire.loseNextPostAnswer = false;
              if (gave is MailboxError) {
                try {
                  await its(p, c).discard();
                  steps.add('${p.name} must rejoin');
                } on KeysError {
                  // None held.
                }
              }
          }
        }
        steps.add('PUT BACK');
        await putBack(s.base, backup);
        final order = r.nextBool() ? [d, b] : [b, d];
        for (var i = 0; i < 2; i++) {
          await bothFinish(order[0], order[1], rounds: 2);
          for (final p in order) {
            await p.restart();
          }
        }
        await bothFinish(order[0], order[1], rounds: 2);
        final gave = [
          await outcome(() => d.client!.send(its(d, c), 'hers')),
          await outcome(() => b.client!.send(its(b, c), 'his')),
        ];
        await bothFinish(d, b);
        final twice = [
          for (final p in ps)
            if (said(p, c).toSet().length != said(p, c).length) p.name,
        ];
        if (!b.got.contains('hers') ||
            !d.got.contains('his') ||
            twice.isNotEmpty) {
          bad.add(
            'seed $seed: twice $twice; he ${b.got}, she ${d.got}; gave $gave; '
            'epochs ${await its(d, c).epoch()} ${await its(b, c).epoch()}\n'
            '  ${steps.join('; ')}\n  ${told(d)}\n  ${told(b)}',
          );
        }
        // ignore: avoid_print
        print('H3 seed $seed, ${bad.length} bad so far');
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
  });

  group('whose a key package is', () {
    Future<void> post(String device, List<int> data) async {
      final r = await http.post(
        server.base.resolve('Communication'),
        headers: {'content-type': 'application/fhir+json'},
        body: jsonEncode({
          'resourceType': 'Communication',
          'status': 'in-progress',
          'category': [
            {
              'coding': [
                {'system': labelSystem, 'code': Label.keyPackage.code},
              ],
            },
          ],
          'sender': {'reference': 'Device/$device'},
          'payload': [
            {
              'contentAttachment': {
                'contentType': 'message/mls',
                'data': base64.encode(data),
              },
            },
          ],
        }),
      );
      expect(r.statusCode, 201, reason: 'the harness: ${r.body}');
    }

    test('K1 three copies of a package of his with a byte of the signature '
        'changed stand in front of his good ones. She taps Start chat once '
        'and it opens (RFC 9420 section 10.1: a key package is verified '
        'before it is used, its signature among the rest; the plan, '
        'fifty-third, 7: "others are looked past")', () async {
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone', retry: quick);
      await d.start();
      await b.start();
      final good = (await b.client!.mailbox.ownKeyPackages()).first.bytes;
      for (var i = 0; i < 3; i++) {
        final bytes = Uint8List.fromList(good);
        bytes[bytes.length - 1 - i] ^= 1;
        await post(b.client!.device, bytes);
      }
      final gave = [
        for (var i = 0; i < 5; i++) await outcome(() => d.client!.open(b.name)),
      ];
      final failed = gave.takeWhile((g) => g is! Conversation).length;
      // ignore: avoid_print
      print('K1: $failed taps failed first: ${gave.first}');
      expect(failed, 0, reason: '$gave');
    });

    test('K2 a hundred and five packages that are not his, damaged and '
        'cut ones among them, stand in front of his. Dana, Carol and '
        'three others '
        'open a chat with him at once; each reaches him (the plan, '
        'fifty-third, 7: "others are looked past, up to 1,000")', () async {
      final b = phone('bob-phone', retry: quick);
      await b.start();
      final m = await keyStore('bob-phone');
      final r = Random(54);
      for (var i = 0; i < 105; i++) {
        final k = await m.makeKeyPackage();
        final bytes = Uint8List.fromList(k);
        if (i.isOdd) {
          // Past the MLSMessage header, which the server looks at.
          for (var j = 0; j < 3; j++) {
            bytes[8 + r.nextInt(k.length - 8)] = r.nextInt(256);
          }
        }
        await post(
          b.client!.device,
          i % 4 == 3 ? bytes.sublist(0, 8 + r.nextInt(k.length - 8)) : bytes,
        );
      }
      await m.close();
      final others = [
        for (final n in ['dana', 'carol', 'eve', 'finn', 'gus'])
          phone('$n-phone', retry: quick),
      ];
      for (final p in others) {
        await p.start();
      }
      final gave = await Future.wait([
        for (final p in others)
          () async {
            final c = await outcome(() => p.client!.open(b.name));
            if (c is Conversation) {
              await outcome(() => p.client!.send(c, p.name));
            }
            return c;
          }(),
      ]);
      await finish(b.client!);
      expect(
        b.got.toSet(),
        {for (final p in others) p.name},
        reason: '$gave\n${told(b)}',
      );
    });
  });

  group('three in the chat', () {
    /// Dana, Bob and Carol in one chat, Carol having joined it from the
    /// snapshot (RFC 9420 section 12.4.3.2): how a third comes to be in one
    /// until adding is built (F26).
    Future<(QPhone, QPhone, QPhone, Conversation)> trio({Uri? base}) async {
      final (d, b, c) = await pair(
        base: base,
        retry: quick,
        peerRetry: quick,
      );
      final a = phone('carol-phone', base: base, retry: quick);
      await a.start();
      final first = await a.client!.mailbox.commitAfter(c.id, BigInt.zero);
      final joined = await a.realKeys.rejoin(
        Snapshot(groupInfo: first!.extra[0]),
        id: c.id,
        trusted: [(await d.identity).publicKey],
      );
      final took = await a.client!.mailbox.sendCommit(
        to: [d.client!.device, b.client!.device],
        conversation: c.id,
        epoch: BigInt.two,
        commit: joined.commit,
        groupInfo: (await joined.conversation.snapshot()).groupInfo,
      );
      expect(took, isTrue, reason: 'the harness');
      await a.restart();
      for (var i = 0; i < 2; i++) {
        for (final p in [d, b, a]) {
          await finish(p.client!, times: 1);
        }
      }
      await d.client!.send(its(d, c), 'to both');
      for (final p in [b, a, d]) {
        await finish(p.client!);
      }
      expect(
        [b.got.last, a.got.last],
        ['to both', 'to both'],
        reason: 'the harness: ${told(d)}\n${told(b)}\n${told(a)}',
      );
      return (d, b, a, c);
    }

    test('G1 her phone must rejoin. Bob has read what she wrote, his tick '
        'sent where she never was; then Carol changes her key, and he follows '
        'that before she is back. Her app shows he read it (the plan, '
        'fifty-second, 5: "the last status it sent for each message since '
        'the other last changed its own key ... and sends those again when '
        'the other joins again")', () async {
      final (d, b, a, c) = await trio();
      await d.client!.send(its(d, c), 'two');
      await breakStep(d, c);
      await finish(b.client!, times: 1);
      await b.client!.markSeen(its(b, c), [named(b, c, 'two').id]);
      await finish(a.client!, times: 1);
      await a.client!.refreshKeys(its(a, c));
      await finish(b.client!, times: 1);
      await finish(d.client!, times: 1);
      expect(d.count('rejoined'), 1, reason: 'the harness');
      for (var i = 0; i < 3; i++) {
        for (final p in [b, a, d]) {
          await finish(p.client!, times: 1);
        }
      }
      expect(
        named(d, c, 'two').ticks,
        {'bob-phone': 2, 'carol-phone': 1},
        reason: '${told(d)}\n${told(b)}\n${told(a)}',
      );
    });

    for (final who in ['dana', 'carol']) {
      test('G2 Dana changed her key twice with Bob away; the server is put '
          'back to before that. $who is back first and writes, then all do. '
          'All is read by both others, or stands as not sent (the plan, '
          'fiftieth, 10)', () async {
        final (d, b, a, c) = await trio();
        final backup = await held(server.base, 'Communication');
        for (var i = 0; i < 2; i++) {
          await d.client!.refreshKeys(its(d, c));
          await finish(a.client!, times: 1);
        }
        await putBack(server.base, backup);
        final ps = who == 'dana' ? [d, a, b] : [a, d, b];
        for (var i = 0; i < 2; i++) {
          for (final p in ps) {
            await outcome(() => p.client!.send(its(p, c), '${p.name} $i'));
            for (final q in ps) {
              await finish(q.client!, times: 2);
            }
          }
          for (final p in ps) {
            await p.restart();
            await finish(p.client!, times: 1);
          }
        }
        final lost = [
          for (final p in ps)
            for (final m in p.client!.messages(c.id, limit: 500))
              if (m.outgoing)
                for (final q in ps)
                  if (q != p && !q.got.contains(m.text))
                    if (m.text != 'one') '${m.text}, not read by ${q.name}',
        ];
        // ignore: avoid_print
        print('G2 $who: ${[for (final p in ps) p.got]}; lost $lost');
        expect(
          lost,
          isEmpty,
          reason: '${told(d)}\n${told(b)}\n${told(a)}',
        );
      });
    }

    test('G3 the server is put back to before her last key change, which Bob, '
        'away, never had and Carol has; it takes the change back from nobody '
        '(403). Carol has written since, so Dana has heard from one of them. '
        'Dana writes: Bob reads it, or it does not stand as sent (the plan, '
        'fifty-third, 5)', () async {
      final (d, b, a, c) = await trio();
      final backup = await held(server.base, 'Communication');
      await d.client!.refreshKeys(its(d, c));
      await finish(a.client!, times: 1);
      await a.client!.send(its(a, c), 'hi');
      await finish(d.client!, times: 1);
      expect(d.got, ['hi'], reason: 'the harness');
      await putBack(server.base, backup);
      for (final p in [d, a, b]) {
        p.reply = (r) =>
            _labelOf(r) == Label.commit.code ? (403, _outcome) : null;
      }
      final gave = await outcome(() => d.client!.send(its(d, c), 'hers'));
      for (final p in [b, a, d, b]) {
        await finish(p.client!);
      }
      final unsent = [for (final u in d.client!.unsent(c.id)) u.text];
      // ignore: avoid_print
      print('G3: gave $gave, unsent $unsent, he read ${b.got}');
      expect(
        b.got.contains('hers') || unsent.contains('hers'),
        isTrue,
        reason: '${told(d)}\n${told(b)}',
      );
    });

    test('G4 random: three write, read, change keys, start again and must '
        'rejoin. Nothing is shown twice, each message is read or counted by '
        'a row, and in the end all three read each other', () async {
      final bad = <String>[];
      var next = 0;
      Future<void> round(int seed) async {
        final r = Random(54700 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final (d, b, a, c) = await trio(base: s.base);
        final ps = [d, b, a];
        final steps = <String>[];
        for (var i = 0; i < 20; i++) {
          final p = ps[r.nextInt(3)];
          switch (r.nextInt(10)) {
            case < 4:
              steps.add('${p.name} m$i');
              await outcome(() => p.client!.send(its(p, c), 'm$i'));
            case < 7:
              steps.add('${p.name} collects');
              await finish(p.client!, times: 1);
            case 7:
              steps.add('${p.name} starts again');
              await p.restart();
            case 8:
              steps.add('${p.name} new key');
              await outcome(() => p.client!.refreshKeys(its(p, c)));
            case _:
              await finish(p.client!, times: 1);
              p.wire.loseNextPostAnswer = true;
              final gave = await outcome(
                () => p.client!.refreshKeys(its(p, c)),
              );
              p.wire.loseNextPostAnswer = false;
              if (gave is MailboxError) {
                try {
                  await its(p, c).discard();
                  steps.add('${p.name} must rejoin');
                } on KeysError {
                  // None held.
                }
              }
          }
        }
        for (var i = 0; i < 3; i++) {
          for (final p in ps) {
            await finish(p.client!, times: 1);
          }
        }
        for (final p in ps) {
          await outcome(() => p.client!.send(its(p, c), 'end ${p.name}'));
          for (final q in ps) {
            await finish(q.client!, times: 1);
          }
        }
        for (final p in ps) {
          await finish(p.client!, times: 1);
        }
        for (final q in ps) {
          final sent = [
            for (final p in ps)
              if (p != q)
                for (final m in p.client!.messages(c.id, limit: 500))
                  if (m.outgoing && m.text != 'one') m.text,
          ];
          final missing = sent.where((t) => !q.got.contains(t)).toList();
          final counted = rows(
            q.client!,
            c,
          ).fold(0, (n, m) => n + m.unreadable);
          if (missing.length > counted ||
              missing.any((t) => t.startsWith('end')) ||
              q.got.toSet().length != q.got.length) {
            bad.add(
              'seed $seed: ${q.name} got ${q.got}, missing $missing, counted '
              '$counted\n  ${steps.join('; ')}\n  '
              '${[for (final p in ps) told(p)].join('\n  ')}',
            );
          }
        }
        // ignore: avoid_print
        print('G4 seed $seed, ${bad.length} bad so far');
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
  });

  group('what no recent review touched', () {
    for (final MapEntry(key: how, value: inject) in {
      'each store call fails': storeFault(isStoreCall),
      'each write is made and then fails': historyFailsAfterWriting(),
      'killed at each store call': storeFault(isStoreCall, kill: true),
      'each answer lost': wireFault(loseAnswer: true),
    }.entries) {
      test('M1 ($how) he reads two messages. Unless his app was told that '
          'failed, she sees both read, and none goes back (Client.markSeen: '
          '"false if some wait for the link, and will go on their '
          'own")', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          await d.client!.send(c, 'two');
          await finish(b.client!, times: 1);
          final ids = [
            for (final t in ['one', 'two']) named(b, c, t).id,
          ];
          final f = await inject(b, at, () async {
            await b.client!.markSeen(its(b, c), ids);
            await settle(b.client!);
          });
          if (b.faults.dead) {
            await b.restart();
          }
          // Nobody touches his phone: what waits goes on its own.
          await until(() => b.client!.ticksWaiting == 0);
          await finish(d.client!, times: 2);
          final shows = [
            for (final t in ['one', 'two']) named(d, c, t).ticks['bob-phone'],
          ];
          final back = ids.any((id) {
            final t = ticksOf(d, id);
            return [
              for (var i = 1; i < t.length; i++)
                if (t[i] < t[i - 1]) i,
            ].isNotEmpty;
          });
          if (back || (f.threw == null && '$shows' != '[2, 2]')) {
            bad.add(
              'at $at (${f.hit}), threw ${f.threw}: $shows\n  ${told(b)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('M1 $how: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    test('O1 she opens a chat and writes; the server is put back to before '
        'it, Bob having seen nothing. She writes again, he taps Start chat, '
        'and they have one chat in which both are read', () async {
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone', retry: quick);
      await d.start();
      await b.start();
      final backup = await held(server.base, 'Communication');
      final c = await d.client!.open(b.name);
      await d.client!.send(c, 'one');
      await putBack(server.base, backup);
      await outcome(() => d.client!.send(c, 'two'));
      await finish(b.client!);
      final his = await outcome(() => b.client!.open(d.name));
      expect(his, isA<Conversation>(), reason: '${told(d)}\n${told(b)}');
      final shownLost = rows(
        b.client!,
        c,
      ).fold(0, (n, m) => n + m.unreadable);
      await bothFinish(d, b);
      await d.client!.send(c, 'three');
      await b.client!.send(his as Conversation, 'his');
      await bothFinish(b, d);
      // ignore: avoid_print
      print('O1: he ${b.got}, $shownLost counted; she ${d.got}');
      expect(conversationKey(his.id), conversationKey(c.id));
      expect(b.got.last, 'three');
      expect(d.got, ['his']);
      expect(b.got.contains('two') || shownLost == 1, isTrue);
    });

    test('S1 thirty chats, each with sixteen key changes kept: a start and '
        'its first collect write none of them again (Client._keepCommit: '
        '"Kept already")', () async {
      final b = phone('bob-phone');
      await b.start();
      for (var i = 0; i < 30; i++) {
        final p = phone('p$i-phone');
        await p.start();
        final c = await p.client!.open(b.name);
        for (var j = 0; j < 16; j++) {
          await p.client!.refreshKeys(c);
        }
        await end([p]);
        await b.client!.collect();
        await settle(b.client!);
        await b.client!.lookSettled;
      }
      await b.restart();
      var written = 0;
      b.faults.on = (call, inv) {
        if (call == 'h:setState' &&
            '${inv.positionalArguments.first}'.startsWith('commits-')) {
          written++;
        }
      };
      final w = Stopwatch()..start();
      await b.client!.collect();
      final took = w.elapsedMilliseconds;
      w.reset();
      await b.client!.collect();
      b.faults.on = null;
      // ignore: avoid_print
      print(
        'S1: $written written, $took ms, the next ${w.elapsedMilliseconds}',
      );
      expect(written, 0);
    }, timeout: long);
  });

  group('everything at once', () {
    for (final faulty in [false, true]) {
      test('${faulty ? 'X2' : 'X1'} random: on each phone writing, reading, '
          'collecting and key changes run beside each other, and either must '
          'rejoin now and then'
          '${faulty ? '; one request in fifteen fails, or its answer '
                    'is lost' : ''}. '
          'No message is shown twice, each is read or a row counts it, no '
          'status goes back, and in the end each message that was read shows '
          'read', () async {
        final bad = <String>[];
        var next = 0;
        Future<void> round(int seed) async {
          final r = Random((faulty ? 54000 : 54900) + seed);
          final s = await TestServer.start();
          servers.add(s);
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          final ps = [d, b];
          final steps = <String>[];
          final seen = <String>{};
          for (var i = 0; i < 14; i++) {
            final running = <Future<Object?>>[];
            if (faulty) {
              for (final p in ps) {
                p.reply = null;
              }
            }
            for (final p in ps) {
              if (r.nextInt(5) == 0) {
                p.wire.loseNextPostAnswer = true;
                final gave = await outcome(
                  () => p.client!.refreshKeys(its(p, c)),
                );
                p.wire.loseNextPostAnswer = false;
                if (gave is MailboxError) {
                  try {
                    await its(p, c).discard();
                    steps.add('${p.name} must rejoin');
                  } on KeysError {
                    // None held.
                  }
                }
              }
            }
            if (faulty) {
              for (final p in ps) {
                p.reply = (q) {
                  switch (r.nextInt(30)) {
                    case 0:
                      throw const SocketException('link down');
                    case 1 when q.method == 'POST':
                      p.wire.loseNextPostAnswer = true;
                  }
                  return null;
                };
              }
            }
            for (final p in ps) {
              for (var j = r.nextInt(4); j > 0; j--) {
                switch (r.nextInt(8)) {
                  case < 3:
                    steps.add('${p.name} m$i.$j');
                    running.add(
                      outcome(
                        () => p.client!.send(its(p, c), 'm$i.$j${p.name}'),
                      ),
                    );
                  case < 5:
                    steps.add('${p.name} collects');
                    running.add(outcome(p.client!.collect));
                  case < 7:
                    final ms = [
                      for (final m in p.client!.messages(c.id, limit: 500))
                        if (!m.outgoing && m.unreadable == 0 && r.nextBool()) m,
                    ];
                    steps.add(
                      '${p.name} reads ${[for (final m in ms) m.text]}',
                    );
                    seen.addAll([for (final m in ms) m.text]);
                    running.add(
                      outcome(
                        () => p.client!.markSeen(its(p, c), [
                          for (final m in ms) m.id,
                        ]),
                      ),
                    );
                  case _:
                    steps.add('${p.name} new key');
                    running.add(
                      outcome(() => p.client!.refreshKeys(its(p, c))),
                    );
                }
                await Future<void>.delayed(
                  Duration(milliseconds: r.nextInt(12)),
                );
              }
            }
            final ended = await Future.wait(
              running,
            ).timeout(const Duration(seconds: 60), onTimeout: () => ['hung']);
            if (ended.contains('hung')) {
              bad.add('seed $seed: hung at $i: ${steps.join('; ')}');
              break;
            }
            steps.add('|');
          }
          for (final p in ps) {
            p
              ..reply = null
              ..wire.loseNextPostAnswer = false;
          }
          await bothFinish(d, b, rounds: 4);
          await until(
            () => ps.every((p) => p.client!.unsent(c.id).isEmpty),
            most: const Duration(seconds: 20),
          );
          await bothFinish(d, b);
          for (final (p, q) in [(d, b), (b, d)]) {
            final has = [
              for (final m in q.client!.messages(c.id, limit: 500))
                if (!m.outgoing && m.unreadable == 0) m.text,
            ];
            final mine = [
              for (final m in p.client!.messages(c.id, limit: 500))
                if (m.outgoing) m,
            ];
            final missing = [
              for (final m in mine)
                if (!has.contains(m.text)) m.text,
            ];
            final counted = rows(
              q.client!,
              c,
            ).fold(0, (n, m) => n + m.unreadable);
            final wrong = <String>[];
            for (final m in mine.where((m) => has.contains(m.text))) {
              final t = ticksOf(p, m.id);
              final want = seen.contains(m.text) ? 2 : 1;
              if (m.ticks[q.name] != want ||
                  [
                    for (var i = 1; i < t.length; i++)
                      if (t[i] < t[i - 1]) i,
                  ].isNotEmpty) {
                wrong.add('${m.text} shows ${m.ticks}, want $want, told $t');
              }
            }
            if (wrong.isNotEmpty ||
                missing.length > counted ||
                q.got.toSet().length != q.got.length ||
                has.toSet().length != has.length) {
              bad.add(
                'seed $seed: ${p.name} to ${q.name}: ticks $wrong, missing '
                '$missing with $counted counted, told ${q.got}\n'
                '  ${steps.join('; ')}\n  ${told(p)}\n  ${told(q)}',
              );
            }
          }
          // ignore: avoid_print
          print('${faulty ? 'X2' : 'X1'} seed $seed, ${bad.length} bad so far');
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
    }
  });
}
