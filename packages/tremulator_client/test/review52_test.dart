// Fifty-second fresh review of F01 step 3 (2027-01-01, against r51-fixes): new
// tests against the fifty-first's fixes and what 46 to 51 did not reach: a
// rejoin with a message on its way, a rejoin's own commit refused or lost.
// The harness classes are review 37's and 51's, imported; the helpers other
// reviews' main() keep to themselves are repeated here.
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

/// The epoch a posted commit leads to, or null for anything else.
int? _leadsTo(http.BaseRequest r) {
  if (_labelOf(r) != Label.commit.code) {
    return null;
  }
  final to = (r.headers['If-None-Exist'] ?? '').split(':').last;
  return int.parse(to);
}

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review52');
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

  /// A blob like a message of [c], of [epoch], put on the server for [to] by
  /// somebody outside the chat.
  Future<void> forge(
    Phone from,
    Phone to,
    Conversation c,
    int epoch,
    int n,
  ) async {
    final real = await its(from, c).encrypt(bytesOf('x$n'));
    // RFC 9420 section 6: version, wire format, then PrivateMessage's
    // group_id<V> (16 octets here) and its uint64 epoch.
    ByteData.sublistView(real).setUint64(21, epoch);
    expect(peekEpoch(real), BigInt.from(epoch), reason: 'the harness');
    final m = Mailbox(base: to.base);
    await m.register(deviceName: 'mallory', publicKey: randomKey());
    await m.send(to: to.client!.device, label: Label.message, bytes: real);
    m.close();
  }

  group('a rejoin', () {
    for (final (how, at) in [
      ('the link fails', 3),
      ('503', 3),
      ('413', 3),
      // Her lost key change, which goes again first.
      ('the link fails', 2),
    ]) {
      test(
        'R1 ($how, the commit into epoch $at) her collect finds she must '
        'rejoin, and that offer fails once. Nobody touches anything. Her '
        'phone tries again on its own (Client.collectRetry; the plan, '
        'forty-second, C1: "again on the timer"), so that what Bob writes '
        'some seconds later is read',
        () async {
          final (d, b, c) = await pair(retry: quick, peerRetry: quick);
          await breakStep(d, c);
          await finish(b.client!, times: 1);
          var offers = 0;
          d.reply = (r) {
            if (_leadsTo(r) != at || offers++ > 0) {
              return null;
            }
            if (how == 'the link fails') {
              throw const SocketException('link down');
            }
            return (int.parse(how), _outcome);
          };
          await outcome(d.client!.collect);
          expect(offers, 1, reason: 'the harness');
          final took = await until(() => offers > 1);
          // ignore: avoid_print
          print('R1 $how: offered again after $took');
          await until(() => false, most: const Duration(seconds: 1));
          await b.client!.send(its(b, c), 'his');
          await finish(d.client!);
          await finish(b.client!);
          await finish(d.client!);
          expect(
            [d.got, rows(d.client!, c).length],
            [
              ['his'],
              0,
            ],
            reason: 'offered again after $took\n${told(d)}\n${told(b)}',
          );
        },
      );
    }

    for (final what in [403, 413]) {
      test('R2 ($what) the server takes no commit of hers for three seconds, '
          'her rejoin among them, and Carol writes meanwhile. Carol is read; '
          'once the server takes it, what Dana and Bob write is read '
          'too', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final a = phone('carol-phone', retry: quick);
        await a.start();
        final ac = await a.client!.open(d.name);
        await finish(d.client!);
        await breakStep(d, c);
        await finish(b.client!, times: 1);
        d.reply = (r) =>
            _labelOf(r) == Label.commit.code ? (what, _outcome) : null;
        await outcome(d.client!.collect);
        final hers = await outcome(() => d.client!.send(its(d, c), 'hers'));
        expect(hers, isA<MailboxError>(), reason: 'the harness');
        await a.client!.send(ac, 'from carol');
        await finish(d.client!);
        expect(d.got, ['from carol'], reason: told(d));
        await until(() => false, most: const Duration(seconds: 3));
        d.reply = null;
        await until(
          () => d.client!.unsent(c.id).isEmpty,
          most: const Duration(seconds: 15),
        );
        await finish(b.client!);
        await outcome(() => b.client!.send(its(b, c), 'his'));
        await finish(d.client!);
        await finish(b.client!);
        expect(
          [b.got, d.got],
          [
            ['one', 'hers'],
            ['from carol', 'his'],
          ],
          reason: '${told(d)}\n${told(b)}',
        );
      });
    }

    for (final what in [403, 413]) {
      test('R3 ($what) the server never takes her rejoin. Bob changes his key '
          'and writes. He is not stopped, and what she writes stands as not '
          'sent (the plan: "stays there, shown as not sent")', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await breakStep(d, c);
        await finish(b.client!, times: 1);
        d.reply = (r) =>
            _labelOf(r) == Label.commit.code ? (what, _outcome) : null;
        await outcome(d.client!.collect);
        for (var i = 0; i < 3; i++) {
          expect(
            await outcome(() => b.client!.refreshKeys(its(b, c))),
            'done',
          );
          expect(
            await outcome(() => b.client!.send(its(b, c), 'his $i')),
            isA<Uint8List>(),
          );
          await outcome(() => d.client!.send(its(d, c), 'hers $i'));
          await finish(d.client!);
        }
        await finish(b.client!);
        // ignore: avoid_print
        print('R3 $what: hers ${d.got}, rows ${rows(d.client!, c).length}');
        final unsent = [for (final u in d.client!.unsent(c.id)) u.text];
        expect(
          [b.got, unsent],
          [
            ['one'],
            ['hers 0', 'hers 1', 'hers 2'],
          ],
          reason: told(d),
        );
        // None of his is gone with nothing shown.
        final lost = rows(
          d.client!,
          c,
        ).fold(0, (n, m) => n + m.unreadable);
        expect(d.got.length + lost, 3, reason: told(d));
        d.reply = null;
        await until(
          () => d.client!.unsent(c.id).isEmpty,
          most: const Duration(seconds: 20),
        );
        await finish(b.client!);
        expect(b.got, ['one', 'hers 0', 'hers 1', 'hers 2'], reason: told(d));
      });
    }

    for (final lost in [false, true]) {
      test('R4 (${lost ? "the offer's answer was lost" : 'the offer taken'}) '
          'she rejoined while Bob was away; the server is then put back to '
          'before that. Both come back and write, and both are read (the '
          'plan, fiftieth, 10: "Each phone keeps its last 16 commits and '
          'puts back those the server has lost")', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await breakStep(d, c);
        await finish(b.client!);
        final backup = await held(server.base, 'Communication');
        if (lost) {
          // Her rejoin's, into epoch 3: her lost key change goes first.
          d.reply = (r) {
            if (_leadsTo(r) == 3) {
              d.reply = null;
              d.wire.loseNextPostAnswer = true;
            }
            return null;
          };
        }
        await outcome(d.client!.collect);
        await finish(d.client!);
        expect(await its(d, c).epoch(), BigInt.from(3), reason: 'the harness');
        expect(
          await d.client!.mailbox.commitAfter(c.id, BigInt.two),
          isNotNull,
          reason: 'the harness',
        );
        await putBack(server.base, backup);
        final gave = await outcome(
          () => d.client!.send(its(d, c), 'hers'),
        );
        await until(() => d.client!.unsent(c.id).isEmpty);
        await finish(b.client!);
        await outcome(() => b.client!.send(its(b, c), 'his'));
        await finish(d.client!);
        await finish(b.client!);
        expect(
          [b.got, d.got],
          [
            ['one', 'hers'],
            ['his'],
          ],
          reason: 'her send gave $gave\n${told(d)}\n${told(b)}',
        );
      });
    }

    for (final MapEntry(key: how, value: inject) in {
      'nothing fails': null,
      'killed at each request': wireFault(loseAnswer: false, kill: true),
      'killed, each answer lost': wireFault(loseAnswer: true, kill: true),
      'each request fails': wireFault(loseAnswer: false),
      'each answer lost': wireFault(loseAnswer: true),
      'killed at each store call': storeFault(isStoreCall, kill: true),
      'each store call fails': storeFault(isStoreCall),
    }.entries) {
      test('R5 ($how) she rejoins as she collects while a message of each is '
          'on its way, held until a moment of the rejoin. Each is read once, '
          'or a row stands for it (RFC 9750 section 6.6: what came in the '
          'state loss window is not read), and it is never both; what both '
          'write after is read', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          await breakStep(d, c);
          await finish(b.client!, times: 1);
          // His message leaves as the rejoin runs.
          final go = Completer<void>();
          b.wire.gate = (_, code) async {
            if (code == Label.message.code && !go.isCompleted) {
              await go.future;
            }
          };
          final his = outcome(() => b.client!.send(its(b, c), 'his'));
          await until(() => false, most: const Duration(milliseconds: 150));
          Future<void> op() async {
            await Future.wait([
              outcome(d.client!.collect),
              outcome(() => d.client!.send(its(d, c), 'hers')),
            ]);
          }

          final Faulted f;
          if (inject == null) {
            var seen = 0;
            String? hit;
            d.wire.gate = (what, _) async {
              if (seen++ == at) {
                hit = what;
                go.complete();
                await his;
              }
            };
            await op();
            d.wire.gate = null;
            f = (seen: seen, hit: hit, threw: null);
          } else {
            // Halfway: as the rejoin is offered, after her lost key change.
            var commits = 0;
            d.wire.gate = (_, code) async {
              if (code == Label.commit.code &&
                  ++commits == 2 &&
                  !go.isCompleted) {
                go.complete();
                await his;
              }
            };
            f = await inject(d, at, op);
            d.wire.gate = null;
          }
          if (!go.isCompleted) {
            go.complete();
          }
          await his;
          b.wire.gate = null;
          if (d.faults.dead) {
            await d.restart();
          }
          for (var i = 0; i < 2; i++) {
            await finish(d.client!, times: 2);
            await finish(b.client!, times: 2);
          }
          await until(
            () =>
                d.client!.unsent(c.id).isEmpty &&
                b.client!.unsent(c.id).isEmpty,
          );
          final gone = rows(d.client!, c).fold(0, (n, m) => n + m.unreadable);
          final ends = [
            await outcome(() => d.client!.send(its(d, c), 'her end')),
            await outcome(() => b.client!.send(its(b, c), 'his end')),
          ];
          await finish(d.client!, times: 2);
          await finish(b.client!, times: 2);
          await finish(d.client!, times: 1);
          final hersShown = said(d, c).where((t) => t == 'hers').length;
          final ok =
              d.got.where((t) => t == 'his').length + gone == 1 &&
              b.got.where((t) => t == 'hers').length == hersShown &&
              hersShown <= 1 &&
              // Stopped before it was kept, she never wrote it.
              (how.contains('store call') || hersShown == 1) &&
              d.got.where((t) => t == 'his end').length == 1 &&
              b.got.where((t) => t == 'her end').length == 1 &&
              rows(b.client!, c).isEmpty &&
              (await its(d, c).members()).length == 2;
          if (!ok) {
            bad.add(
              'at $at (${f.hit}): hers ${said(d, c)} got ${d.got} lost $gone; '
              'his ${said(b, c)} rows ${rows(b.client!, c).length}; $ends\n'
              '  ${told(d)}\n  ${told(b)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('R5 $how: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    for (final read in [false, true]) {
      test('T1 her message is at Bob, who has ${read ? 'read' : 'received'} '
          'it, and his tick waits on the server when her phone must rejoin. '
          'Her app shows it ${read ? 'read' : 'delivered'}, in the end '
          '(the brief of this review: "ticks truthful"; a message a rejoin '
          'cannot read has a row, by RFC 9750 section 6.6, and the plan '
          'names no such limit for a tick)', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await d.client!.send(c, 'two');
        // Taken, its answer lost, and no longer held: she must rejoin.
        await breakStep(d, c);
        await outcome(b.client!.collect);
        await settle(b.client!);
        if (read) {
          await b.client!.markSeen(its(b, c), [
            for (final m in b.client!.messages(c.id)) m.id,
          ]);
        }
        expect(b.got, ['one', 'two'], reason: 'the harness');
        expect(b.client!.ticksWaiting, 0, reason: 'the harness');
        await finish(d.client!);
        // Both go on: he opens the chat again, each writes, a day passes.
        for (var i = 0; i < 2; i++) {
          await outcome(() => d.client!.send(its(d, c), 'hers $i'));
          await finish(b.client!);
          await outcome(() => b.client!.send(its(b, c), 'his $i'));
          await finish(d.client!);
          await d.restart();
          await b.restart();
        }
        await finish(b.client!);
        await finish(d.client!);
        final two = d.client!.messages(c.id).firstWhere((m) => m.text == 'two');
        // ignore: avoid_print
        print(
          'T1 $read: ${[
            for (final m in d.client!.messages(c.id)) '${m.text} ${m.ticks}',
          ]}',
        );
        expect(two.ticks, {'bob-phone': read ? 2 : 1}, reason: told(d));
      });
    }

    test('R6 random: two people write, collect, change keys and start again; '
        'either must rejoin now and then, and one request in fifteen or its '
        'answer is lost. No message is shown twice; each is read or a row '
        'counts it; in the end both read each other', () async {
      final bad = <String>[];
      var next = 0;
      var noTick = 0;
      Future<void> round(int seed) async {
        final r = Random(52100 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final (d, b, c) = await pair(
          base: s.base,
          retry: quick,
          peerRetry: quick,
        );
        final ps = [d, b];
        var calm = true;
        void arm(QPhone p) => p.reply = (q) {
          if (calm || r.nextInt(15) != 0) {
            return null;
          }
          if (q.method == 'POST' && r.nextBool()) {
            p.wire.loseNextPostAnswer = true;
            return null;
          }
          throw const SocketException('link down');
        };
        ps.forEach(arm);
        final steps = <String>[];
        final running = <Future<Object>>[];
        Future<void> still() async {
          await Future.wait(running).timeout(
            const Duration(seconds: 60),
            onTimeout: () {
              bad.add('seed $seed: hung after ${steps.last}');
              return [];
            },
          );
          running.clear();
        }

        for (var i = 0; i < 30; i++) {
          final p = ps[r.nextInt(2)];
          calm = false;
          await Future<void>.delayed(Duration(milliseconds: r.nextInt(50)));
          switch (r.nextInt(10)) {
            case < 5:
              steps.add('${p.name} m$i');
              running.add(outcome(() => p.client!.send(its(p, c), 'm$i')));
            case < 7:
              running.add(outcome(p.client!.collect));
            case 7:
              steps.add('${p.name} changes');
              running.add(outcome(() => p.client!.refreshKeys(its(p, c))));
            case 8:
              steps.add('${p.name} starts again');
              calm = true;
              await still();
              await p.restart();
            case _:
              // Its key store is put back a step: what a rejoin is for.
              calm = true;
              await still();
              await finish(p.client!, times: 1);
              p.wire.loseNextPostAnswer = false;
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
        calm = true;
        await still();
        for (final p in ps) {
          p.wire.loseNextPostAnswer = false;
        }
        for (var i = 0; i < 3; i++) {
          for (final p in ps) {
            await finish(p.client!, times: 2);
          }
          await until(() => ps.every((p) => p.client!.unsent(c.id).isEmpty));
        }
        for (final p in ps) {
          await outcome(() => p.client!.send(its(p, c), 'end'));
        }
        for (var i = 0; i < 2; i++) {
          for (final p in ps) {
            await finish(p.client!, times: 1);
          }
        }
        for (final (p, q) in [(d, b), (b, d)]) {
          final sent = [
            for (final m in p.client!.messages(c.id, limit: 500))
              if (m.outgoing) m.text,
          ];
          final read = [
            for (final m in q.client!.messages(c.id, limit: 500))
              if (!m.outgoing && m.unreadable == 0) m.text,
          ];
          final lost = rows(q.client!, c).fold(0, (n, m) => n + m.unreadable);
          final missing = sent.where((t) => !read.contains(t)).toList();
          final unticked = [
            for (final m in p.client!.messages(c.id, limit: 500))
              if (m.outgoing && m.ticks.isEmpty && read.contains(m.text))
                m.text,
          ];
          // A tick that came before a rejoin is T1's.
          noTick += unticked.length;
          if (missing.length != lost ||
              read.toSet().length != read.length ||
              q.got.toSet().length != q.got.length ||
              !read.contains('end') ||
              p.client!.unsent(c.id).isNotEmpty ||
              read.any((t) => !sent.contains(t)) ||
              (await its(p, c).members()).length != 2) {
            bad.add(
              'seed $seed: ${p.name} sent $sent, ${q.name} read $read, told '
              '${q.got}, rows count $lost, missing $missing, '
              'unticked $unticked, unsent '
              '${p.client!.unsent(c.id).length}\n  ${steps.join('; ')}\n'
              '  ${told(p)}\n  ${told(q)}',
            );
          }
        }
        // ignore: avoid_print
        print('R6 seed $seed, ${bad.length} bad so far, $noTick unticked');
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
    }, timeout: long);
  });

  group('epochs not reached', () {
    for (final many in [1, 10]) {
      test('A1 somebody outside the chat puts $many blob(s) of epochs far '
          'ahead on the server for her; then Bob writes. Client._ahead: "what '
          'comes after it waits behind it, so not for long"; the plan '
          '(fifty-first, 3): "left for three more collects". She reads him '
          'after about that, however many there are', () async {
        final (d, b, c) = await pair(retry: quick);
        for (var i = 0; i < many; i++) {
          await forge(b, d, c, 1000 + i, i);
        }
        await b.client!.send(its(b, c), 'his');
        final reads = d.wire.collectReads;
        final w = Stopwatch()..start();
        unawaited(outcome(d.client!.collect));
        await until(
          () => d.got.isNotEmpty,
          most: const Duration(seconds: 60),
        );
        final took = w.elapsed;
        final n = d.wire.collectReads - reads;
        // ignore: avoid_print
        print('A1 $many: read after $took, $n collects, at $quick a retry');
        expect(d.got, ['his'], reason: told(d));
        expect(n, lessThan(10));
      });
    }

    test('A2 as A1 with three, and her app is started again every second '
        'collect, as a phone that kills it does. She still reads '
        'him', () async {
      final (d, b, c) = await pair(retry: quick);
      for (var i = 0; i < 3; i++) {
        await forge(b, d, c, 1000 + i, i);
      }
      await b.client!.send(its(b, c), 'his');
      for (var i = 0; i < 12 && d.got.isEmpty; i++) {
        await outcome(d.client!.collect);
        await until(() => false, most: const Duration(milliseconds: 250));
        await d.restart();
      }
      await finish(d.client!, times: 1);
      expect(d.got, ['his'], reason: told(d));
    });
  });

  group('an invitation that fails', () {
    test('I1 the server answers 500 each time his phone reads the Device of '
        'Mallory, who sent him an invitation. What that costs in ten '
        'seconds: each wait twice the last, as the plan rules for what may '
        'go on failing (forty-seventh, 9; forty-eighth, 13; '
        'Client._backOff)', () async {
      final (_, b, _) = await pair(peerRetry: quick);
      final m = phone('mallory-phone', retry: quick);
      await m.start();
      b.reply = (r) =>
          r.method == 'GET' && r.url.path.endsWith('Device/${m.client!.device}')
          ? (500, _outcome)
          : null;
      await m.client!.open(b.name);
      await outcome(b.client!.collect);
      final reads = b.wire.collectReads;
      final all = b.wire.requests;
      await until(() => false);
      final n = b.wire.collectReads - reads;
      // ignore: avoid_print
      print('I1: $n collects, ${b.wire.requests - all} requests in 10 s');
      expect(n, lessThan(12));
    });
  });

  group('invitations', () {
    test('I2 five phones each sent him an invitation that fails every time. '
        'Alice then opens a chat with him and writes, before his phone has '
        'seen any of it, and Dana writes in theirs. He reads both (the plan, '
        'fifty-first, 6: "the other chats are read")', () async {
      final (d, b, c) = await pair(peerRetry: quick);
      final bad = <String>{};
      for (var i = 0; i < 5; i++) {
        final m = phone('mallory-$i', retry: quick);
        await m.start();
        bad.add('Device/${m.client!.device}');
        expect(
          await outcome(() => m.client!.open(b.name)),
          isA<Conversation>(),
          reason: 'the harness',
        );
      }
      await b.client!.mailbox.publishKeyPackages([
        await b.realKeys.makeKeyPackage(),
      ]);
      b.reply = (r) => r.method == 'GET' && bad.any(r.url.path.endsWith)
          ? (500, _outcome)
          : null;
      final a = phone('alice-phone', retry: quick);
      await a.start();
      final ac = await a.client!.open(b.name);
      await a.client!.send(ac, 'from alice');
      await d.client!.send(c, 'two');
      await outcome(b.client!.collect);
      await until(() => b.got.length == 3);
      expect(b.got, ['one', 'from alice', 'two'], reason: told(b));
      // The five are joined once the server answers.
      b.reply = null;
      await until(() => b.count('joined') == 7);
      expect(b.count('joined'), 7, reason: told(b));
    });
  });

  group('the server put back from a backup', () {
    for (final what in [403, 413]) {
      test('B1 ($what) to before their last key change, and it will not take '
          'that change again. Both hold it, so each can read the other: what '
          'they write goes', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final backup = await held(server.base, 'Communication');
        await d.client!.refreshKeys(c);
        await finish(b.client!);
        await finish(d.client!);
        await putBack(server.base, backup);
        for (final p in [d, b]) {
          p.reply = (r) =>
              _labelOf(r) == Label.commit.code ? (what, _outcome) : null;
        }
        final hers = await outcome(() => d.client!.send(c, 'hers'));
        final his = await outcome(() => b.client!.send(its(b, c), 'his'));
        await finish(d.client!);
        await finish(b.client!);
        expect(
          [b.got, d.got],
          [
            ['one', 'hers'],
            ['his'],
          ],
          reason: '$hers; $his\n${told(d)}',
        );
      });
    }

    for (final MapEntry(key: how, value: inject) in {
      'killed at each store call': storeFault(isStoreCall, kill: true),
      'each store call fails': storeFault(isStoreCall),
    }.entries) {
      test('B2 ($how) to before three key changes, as her phone gives them '
          'back. Bob was away for the last two. What both write after is read '
          'once (the plan, fiftieth, 10)', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          final backup = await held(s.base, 'Communication');
          await d.client!.refreshKeys(its(d, c));
          await finish(b.client!, times: 1);
          await d.client!.refreshKeys(its(d, c));
          await d.client!.refreshKeys(its(d, c));
          await putBack(s.base, backup);
          final f = await inject(d, at, () async {
            await outcome(() => d.client!.send(its(d, c), 'hers'));
          });
          if (d.faults.dead) {
            await d.restart();
          }
          await finish(d.client!, times: 2);
          await until(() => d.client!.unsent(c.id).isEmpty);
          await finish(b.client!, times: 2);
          await outcome(() => b.client!.send(its(b, c), 'his'));
          await outcome(() => d.client!.send(its(d, c), 'her end'));
          await finish(d.client!, times: 2);
          await finish(b.client!, times: 2);
          final shown = said(d, c).where((t) => t == 'hers').length;
          if ('${d.got}' != '[his]' ||
              b.got.where((t) => t == 'hers').length != shown ||
              !b.got.contains('her end') ||
              b.got.toSet().length != b.got.length ||
              rows(d.client!, c).isNotEmpty ||
              rows(b.client!, c).isNotEmpty) {
            bad.add(
              'at $at (${f.hit}): hers ${said(d, c)}, his ${said(b, c)}, '
              'rows ${rows(d.client!, c).length} '
              '${rows(b.client!, c).length}\n  ${told(d)}\n  ${told(b)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('B2 $how: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    test('B3 to before her last key change, Bob away, and a commit nobody can '
        'follow is posted in its place before she is back. What each then '
        'writes the other cannot read, but a row says so (Client.unreadable), '
        'and after a key change by each both are read again', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      final backup = await held(server.base, 'Communication');
      await d.client!.refreshKeys(c);
      await putBack(server.base, backup);
      final m = Mailbox(base: server.base);
      await m.register(deviceName: 'mallory', publicKey: randomKey());
      final keys = await keyStore('mallory');
      final own = await (await keys.start()).refreshKeys();
      expect(
        await m.sendCommit(
          to: const [],
          conversation: c.id,
          epoch: BigInt.two,
          commit: own.commit,
          groupInfo: own.snapshot.groupInfo,
        ),
        isTrue,
        reason: 'the harness',
      );
      await keys.close();
      m.close();
      final gave = await outcome(() => d.client!.send(c, 'hers'));
      await finish(b.client!);
      await finish(d.client!);
      await finish(b.client!);
      await outcome(() => b.client!.send(its(b, c), 'his'));
      await finish(d.client!);
      final sent = [
        for (final m in d.client!.messages(c.id))
          if (m.outgoing) m.text,
      ];
      // ignore: avoid_print
      print(
        'B3: $gave; she shows $sent sent, he read ${b.got}, rows '
        '${rows(b.client!, c).length}; he wrote, she read ${d.got}, rows '
        '${rows(d.client!, c).length}',
      );
      // A day on: both apps started again, and a key change by each.
      for (final p in [d, b]) {
        await p.restart();
        await finish(p.client!, times: 1);
        await outcome(() => p.client!.refreshKeys(its(p, c)));
        await finish(p.client!, times: 1);
      }
      for (final p in [d, b]) {
        await outcome(() => p.client!.send(its(p, c), 'later ${p.name}'));
      }
      await finish(d.client!);
      await finish(b.client!);
      // ignore: avoid_print
      print(
        'B3 later: epochs ${await its(d, c).epoch()} ${await its(b, c).epoch()}'
        ', she read ${d.got}, he read ${b.got}; unsent '
        '${d.client!.unsent(c.id).length} ${b.client!.unsent(c.id).length}',
      );
      // Hers and his of before are lost, each with a row in its place.
      expect(
        [
          b.got,
          d.got,
          rows(b.client!, c).length,
          rows(d.client!, c).length,
        ],
        [
          ['one', 'later dana-phone'],
          ['later bob-phone'],
          1,
          1,
        ],
        reason: '${told(d)}\n${told(b)}',
      );
    });
  });

  group('commits nobody can follow', () {
    /// A commit of [c] into [epoch] posted by somebody else, with no
    /// condition: as many as they like.
    Future<void> post(Conversation c, int epoch) async {
      final m = Mailbox(base: server.base);
      await m.register(deviceName: 'mallory', publicKey: randomKey());
      final r = await http.post(
        server.base.resolve('Communication'),
        headers: {'content-type': 'application/fhir+json'},
        body: jsonEncode({
          'resourceType': 'Communication',
          'status': 'in-progress',
          'category': [
            {
              'coding': [
                {'system': labelSystem, 'code': Label.commit.code},
              ],
            },
          ],
          'identifier': [
            {
              'system': commitSystem,
              'value': '${conversationKey(c.id)}:$epoch',
            },
          ],
          'sender': {'reference': 'Device/${m.device}'},
          'payload': [
            {
              'contentAttachment': {
                'contentType': 'message/mls',
                'data': base64.encode([0, 1, 0, 1, 9, 9]),
              },
            },
          ],
        }),
      );
      expect(r.statusCode, 201, reason: 'the harness: ${r.body}');
      m.close();
    }

    for (final at in ["the phones' own epoch", 'the next']) {
      test('J1 fourteen of them under $at. Both write, twice, and start '
          'again: each message is read once, no row (the plan, '
          'forty-seventh: a junk commit, "which anyone can post and nobody '
          'can follow, gets in front of nothing")', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await d.client!.refreshKeys(c);
        await finish(b.client!);
        for (var i = 0; i < 14; i++) {
          await post(c, at == 'the next' ? 3 : 2);
        }
        final costs = <int>[];
        for (var i = 0; i < 2; i++) {
          d.wire.requests = 0;
          await outcome(() => d.client!.send(its(d, c), 'hers $i'));
          costs.add(d.wire.requests);
          await outcome(() => b.client!.send(its(b, c), 'his $i'));
          await finish(d.client!);
          await finish(b.client!);
          await d.restart();
          await b.restart();
          await finish(d.client!, times: 1);
        }
        // ignore: avoid_print
        print('J1 $at: a send makes $costs requests');
        expect(
          [b.got, d.got, rows(d.client!, c).length, rows(b.client!, c).length],
          [
            ['one', 'hers 0', 'hers 1'],
            ['his 0', 'his 1'],
            0,
            0,
          ],
          reason: '${told(d)}\n${told(b)}',
        );
      });
    }
  });

  group('a key change refused', () {
    test('K1 her change is refused (403) while she writes, then allowed. The '
        'next one she asks for is taken, both read each other after it, and '
        'she has a new key (the plan, fifty-first, 5: one refused for good '
        '"is dropped")', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      d.reply = (r) =>
          _labelOf(r) == Label.commit.code ? (403, _outcome) : null;
      await outcome(() => d.client!.refreshKeys(c));
      await outcome(() => d.client!.send(c, 'a'));
      await outcome(() => d.client!.refreshKeys(c));
      await d.restart();
      await outcome(() => d.client!.send(its(d, c), 'b'));
      d.reply = null;
      final gave = await outcome(() => d.client!.refreshKeys(its(d, c)));
      await outcome(() => d.client!.send(its(d, c), 'c'));
      await finish(b.client!);
      await outcome(() => b.client!.send(its(b, c), 'his'));
      await finish(d.client!);
      expect(
        [b.got, d.got, '${await its(d, c).epoch()}', gave],
        [
          ['one', 'a', 'b', 'c'],
          ['his'],
          '2',
          'done',
        ],
        reason: told(d),
      );
    });
  });

  group('what people write', () {
    test('M1 an empty message, a null character, an emoji, 300,000 letters '
        'and right-to-left text: each is read as it was written, in order, '
        'and shown so on both', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      final texts = [
        '',
        'a\u0000b',
        '\u{1F469}\u200D\u2695\uFE0F',
        'x' * 300000,
        '\u0645\u0631\u062D\u0628\u0627\n\r\t"\\',
        ' ',
      ];
      for (final t in texts) {
        await d.client!.send(c, t);
      }
      await finish(b.client!);
      expect(b.got.skip(1), texts, reason: told(b));
      expect(said(b, c).reversed.skip(1), texts);
      expect(said(d, c).reversed.skip(1), texts);
    });
  });

  group('what a send costs', () {
    test('C1 on a quiet chat, and after a key change. Mailbox.commitIds: "one '
        'small answer"; Client._changeAfter: "One read for both". The second '
        'send after a change costs what one on a quiet chat does', () async {
      final (d, b, c) = await pair();
      Future<int> cost(String t) async {
        d.wire.requests = 0;
        await d.client!.send(c, t);
        return d.wire.requests;
      }

      await cost('a');
      final calm = [await cost('b'), await cost('c')];
      await d.client!.refreshKeys(c);
      final after = [await cost('d'), await cost('e'), await cost('f')];
      await finish(b.client!);
      await b.client!.refreshKeys(its(b, c));
      final his = [await cost('g'), await cost('h')];
      // ignore: avoid_print
      print('C1: quiet $calm, after hers $after, after his $his');
      expect([after[1], after[2], his[1]], everyElement(calm[1]));
    });
  });

  group('names', () {
    for (final name in [
      'a+b',
      'a%20b',
      'a&b=c',
      'a;b',
      'a*',
      'a:exact',
      'a/b',
      'a"b',
      "O'Brien",
      'tag|x',
      r'a\b',
      '\u{1F469} ward',
      'x\ty',
      'n' * 100,
    ]) {
      test(
        'N2 his phone is named ${jsonEncode(name)}'
        ': it keeps its Device over a start, she finds it, and each reads '
        'the other (Mailbox._nameValue)',
        () async {
          final x = phone(name, retry: quick);
          await x.start();
          final was = x.client!.device;
          await x.restart();
          expect(x.client!.device, was);
          final a = phone('alice-phone', retry: quick);
          await a.start();
          final c = await a.client!.open(name);
          await a.client!.send(c, 'hers');
          await finish(x.client!);
          await outcome(() => x.client!.send(its(x, c), 'his'));
          await finish(a.client!);
          expect(
            [x.got, a.got, a.client!.messages(c.id).last.ticks],
            [
              ['hers'],
              ['his'],
              {name: 1},
            ],
            reason: '${told(a)}\n${told(x)}',
          );
        },
      );
    }

    for (final (one, two) in [
      ('Ward-3', 'ward-3'),
      ('josé', 'jose'),
      ('straße', 'strasse'),
      ('ward 3', 'ward  3'),
      ('ward3', 'ward3-b'),
    ]) {
      test('N1 two phones named "$one" and "$two" register: each has a Device '
          'of its own, and a message to one goes to that one (the plan, '
          'forty-third, H1: a phone "was given the Device of another whose '
          'name differed by a comma or a blank")', () async {
        final x = phone(one, retry: quick);
        final y = phone(two, retry: quick);
        await x.start();
        await y.start();
        expect(x.client!.device, isNot(y.client!.device));
        final a = phone('alice-phone', retry: quick);
        await a.start();
        final cx = await a.client!.open(one);
        final cy = await a.client!.open(two);
        await a.client!.send(cx, 'for one');
        await a.client!.send(cy, 'for two');
        await finish(x.client!);
        await finish(y.client!);
        expect(
          [x.got, y.got],
          [
            ['for one'],
            ['for two'],
          ],
        );
      });
    }
  });
}
