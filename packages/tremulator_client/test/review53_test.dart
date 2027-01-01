// Fifty-third fresh review of F01 step 3 (2027-01-01, against r52-fixes): new
// tests against the fifty-second's fixes (ticks sent again, waits that grow,
// commits kept) and what 46 to 52 did not reach. The harness classes are
// review 37's and 51's, imported; the helpers other reviews' main() keep to
// themselves are repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random, min;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/src/content.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/memory_history.dart';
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
    tmp = Directory.systemTemp.createTempSync('review53');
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

  /// The ticks Dana's app was told for the message [id], in order.
  List<int> ticksOf(Phone p, Uint8List id) => [
    for (final (m, s) in (p as QPhone).ticked)
      if (m == conversationKey(id)) s,
  ];

  ChatMessage named(Phone p, Conversation c, String text) =>
      p.client!.messages(c.id, limit: 500).firstWhere((m) => m.text == text);

  group('ticks sent again', () {
    for (final how in ['at once', 'offline, and then his phone collects']) {
      test('T1 Bob has received her message, her phone rejoins, and he reads '
          'the message $how. Her app shows it read, and it never goes back '
          '(the plan, D9: a status goes back only when he says so; the brief: '
          '"none goes back from read to delivered")', () async {
        final (d, b, c) = await pair();
        await d.client!.send(c, 'two');
        await breakStep(d, c);
        await finish(b.client!, times: 1);
        expect(b.got, ['one', 'two'], reason: 'the harness');
        expect(b.client!.ticksWaiting, 0, reason: 'the harness');
        await finish(d.client!, times: 1);
        expect(d.count('rejoined'), 1, reason: 'the harness');
        final id = named(b, c, 'two').id;
        if (how == 'at once') {
          await b.client!.markSeen(its(b, c), [id]);
        } else {
          b.wire.failAll = true;
          await b.client!.markSeen(its(b, c), [id]);
          b.wire.failAll = false;
        }
        await finish(b.client!);
        await finish(d.client!);
        final shown = named(d, c, 'two').ticks;
        // ignore: avoid_print
        print('T1 $how: told ${ticksOf(d, id)}, shows $shown');
        expect(shown, {'bob-phone': 2}, reason: '${told(d)}\n${told(b)}');
        expect(ticksOf(d, id).last, 2);
      });
    }

    for (final MapEntry(key: how, value: inject) in {
      'killed at each store call': storeFault(isStoreCall, kill: true),
      'each store call fails': storeFault(isStoreCall),
      'killed at each request': wireFault(loseAnswer: false, kill: true),
      'killed, each answer lost': wireFault(loseAnswer: true, kill: true),
      'each answer lost': wireFault(loseAnswer: true),
      'each request fails': wireFault(loseAnswer: false),
    }.entries) {
      test('T2 ($how) as his phone follows her rejoin, his ticks for two of '
          'her messages lost with it, one read and one received. In the end '
          'her app shows both (the plan, fifty-second, 5: "sends those again '
          'when the other joins again"; "No tick is lost")', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          await d.client!.send(c, 'two');
          await d.client!.send(c, 'three');
          await breakStep(d, c);
          await finish(b.client!, times: 1);
          await b.client!.markSeen(its(b, c), [named(b, c, 'two').id]);
          await finish(d.client!, times: 1);
          final f = await inject(b, at, () async {
            await outcome(b.client!.collect);
            await settle(b.client!);
          });
          if (b.faults.dead) {
            await b.restart();
          }
          for (var i = 0; i < 2; i++) {
            await finish(b.client!, times: 2);
            await finish(d.client!, times: 2);
          }
          final two = named(d, c, 'two');
          final three = named(d, c, 'three');
          if ('${two.ticks}' != '{bob-phone: 2}' ||
              '${three.ticks}' != '{bob-phone: 1}' ||
              ticksOf(d, two.id).last != 2) {
            bad.add(
              'at $at (${f.hit}): two ${two.ticks} ${ticksOf(d, two.id)}, '
              'three ${three.ticks}\n  ${told(d)}\n  ${told(b)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('T2 $how: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    for (final lost in [false, true]) {
      test(
        'T3 both must rejoin${lost ? ', the answer to his offer lost' : ''}. '
        'His tick for her message was on its way when she did. Her app shows '
        'it in the end (the plan, fifty-second, 5)',
        () async {
          final (d, b, c) = await pair(retry: quick, peerRetry: quick);
          await d.client!.send(c, 'two');
          await breakStep(d, c);
          await finish(b.client!, times: 1);
          // His own change taken and no longer held: he must rejoin too.
          await breakStep(b, c);
          await finish(d.client!, times: 1);
          expect(d.count('rejoined'), 1, reason: 'the harness: ${told(d)}');
          if (lost) {
            var commits = 0;
            b.reply = (r) {
              if (_labelOf(r) == Label.commit.code && commits++ == 1) {
                b.wire.loseNextPostAnswer = true;
              }
              return null;
            };
          }
          await finish(b.client!);
          b.reply = null;
          await finish(d.client!);
          await outcome(() => d.client!.send(its(d, c), 'hers'));
          await finish(b.client!);
          await outcome(() => b.client!.send(its(b, c), 'his'));
          await finish(d.client!);
          // ignore: avoid_print
          print('T3 $lost: rejoined ${b.count('rejoined')}');
          expect(
            b.count('rejoined') + b.count('catch-up-failed'),
            greaterThan(0),
            reason: 'the harness',
          );
          expect(
            [
              d.got,
              b.got,
              named(d, c, 'two').ticks,
            ],
            [
              ['his'],
              ['one', 'two', 'hers'],
              {'bob-phone': 1},
            ],
            reason: '${told(d)}\n${told(b)}',
          );
        },
      );
    }

    for (final who in ['her', 'his']) {
      test('T4 her message was read, ticked and deleted on both phones at its '
          'time; then $who phone rejoins. Her app is told nothing more of it '
          '(the brief: none "comes for a message ... purged"; '
          'Client._recordTicks: "A repeat of the status last recorded ... is '
          'not handed on")', () async {
        final d = phone('dana-phone');
        final b = phone('bob-phone');
        const limit = Duration(seconds: 4);
        await d.start(limit: limit);
        await b.start(limit: limit);
        final c = await d.client!.open(b.name);
        await d.client!.send(c, 'old');
        await finish(b.client!, times: 1);
        final id = named(b, c, 'old').id;
        await b.client!.markSeen(its(b, c), [id]);
        await finish(d.client!, times: 1);
        expect(ticksOf(d, id).last, 2, reason: 'the harness');
        await until(() => false, most: const Duration(seconds: 6));
        expect(d.client!.messages(c.id), isEmpty, reason: 'the harness');
        // The hour they are in has ended too.
        for (final p in [d, b]) {
          await p.realHistory.purge(
            DateTime.now().toUtc().add(const Duration(hours: 2)),
          );
          expect(p.realHistory.findId(id), isNull, reason: 'the harness');
        }
        await breakStep(who == 'her' ? d : b, c);
        final before = ticksOf(d, id).length;
        for (var i = 0; i < 2; i++) {
          await finish(d.client!, times: 1);
          await finish(b.client!, times: 1);
        }
        await finish(d.client!);
        // ignore: avoid_print
        print('T4 $who: ${ticksOf(d, id)}, at first $before; ${told(b)}');
        expect(ticksOf(d, id).length, before, reason: told(d));
      });
    }

    test('T6 she writes 700 messages and never changes her key, so his phone '
        'keeps the status of 500 to send again. What fifty more cost him does '
        'not grow with it', () async {
      final d = phone('dana-phone')..keyMessages = 100000;
      final b = phone('bob-phone');
      await d.start();
      await b.start();
      final c = await d.client!.open(b.name);
      final took = <int>[];
      for (var i = 0; i < 14; i++) {
        for (var j = 0; j < 50; j++) {
          await d.client!.send(c, 'm$i.$j');
        }
        final w = Stopwatch()..start();
        await b.client!.collect();
        await settle(b.client!);
        took.add(w.elapsedMilliseconds);
      }
      // ignore: avoid_print
      print('T6: ms for each fifty: $took');
      expect(b.got.length, 700);
      expect(took.last, lessThan(3 * took[1]));
    }, timeout: long);

    test('T5 random: both write, read each other, change keys, start again, '
        'and either must rejoin now and then. No status ever goes back, and '
        'in the end each message that was read shows read', () async {
      final bad = <String>[];
      var next = 0;
      Future<void> round(int seed) async {
        final r = Random(53100 + seed);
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
        for (var i = 0; i < 25; i++) {
          final p = ps[r.nextInt(2)];
          switch (r.nextInt(10)) {
            case < 4:
              steps.add('${p.name} m$i');
              await outcome(() => p.client!.send(its(p, c), 'm$i'));
            case < 6:
              steps.add('${p.name} collects');
              await finish(p.client!, times: 1);
            case < 8:
              final ids = [
                for (final m in p.client!.messages(c.id, limit: 500))
                  if (!m.outgoing && m.unreadable == 0 && r.nextBool()) m,
              ];
              if (ids.isNotEmpty) {
                steps.add('${p.name} reads ${[for (final m in ids) m.text]}');
                seen.addAll([for (final m in ids) m.text]);
                await p.client!.markSeen(its(p, c), [
                  for (final m in ids) m.id,
                ]);
              }
            case 8:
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
        for (var i = 0; i < 3; i++) {
          for (final p in ps) {
            await finish(p.client!, times: 1);
          }
        }
        for (final (p, q) in [(d, b), (b, d)]) {
          final has = {
            for (final m in q.client!.messages(c.id, limit: 500))
              if (!m.outgoing && m.unreadable == 0) m.text,
          };
          for (final m in p.client!.messages(c.id, limit: 500)) {
            if (!m.outgoing || !has.contains(m.text)) {
              continue;
            }
            final t = ticksOf(p, m.id);
            final want = seen.contains(m.text) ? 2 : 1;
            final back = [
              for (var i = 1; i < t.length; i++)
                if (t[i] < t[i - 1]) i,
            ];
            if (m.ticks[q.name] != want || back.isNotEmpty) {
              bad.add(
                'seed $seed: ${p.name} ${m.text} shows ${m.ticks}, want '
                '$want, told $t\n  ${steps.join('; ')}',
              );
            }
          }
        }
        // ignore: avoid_print
        print('T5 seed $seed, ${bad.length} bad so far');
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

  group('waits that have grown long', () {
    /// Mallory's invitation, which fails at Bob's phone each time: until his
    /// waits are as long as they get.
    Future<void> stuck(QPhone b) async {
      final m = phone('mallory-phone', retry: quick);
      await m.start();
      b.reply = (r) =>
          r.method == 'GET' && r.url.path.endsWith('Device/${m.client!.device}')
          ? (500, _outcome)
          : null;
      await m.client!.open(b.name);
      await outcome(b.client!.collect);
      await until(
        () => b.count('collect-interrupted') >= 7,
        most: const Duration(seconds: 30),
      );
      expect(
        b.count('collect-interrupted'),
        greaterThanOrEqualTo(7),
        reason: 'the harness',
      );
    }

    for (final bad in [false, true]) {
      test('W1 ${bad ? 'an invitation his phone cannot handle waits. ' : ''}'
          'Dana writes twice, the second as his phone reads the first. He has '
          'the second within 2 s, his retry being $quick (Client.collect: '
          '"makes the running one go round again when it finishes, so nothing '
          'that arrived meanwhile waits for the next wake-up")', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        if (bad) {
          await stuck(b);
        }
        await b.client!.listen();
        await until(() => false, most: const Duration(milliseconds: 500));
        final go = b.wire.holdNextCollectAnswer();
        await d.client!.send(its(d, c), 'first');
        await until(() => b.wire.collectAnswersHeld > 0);
        await d.client!.send(its(d, c), 'second');
        // Its wake-up arrives.
        await until(() => false, most: const Duration(milliseconds: 300));
        go();
        final took = await until(
          () => b.got.contains('second'),
          most: const Duration(seconds: 30),
        );
        // ignore: avoid_print
        print('W1 $bad: the second after $took (${b.got})');
        expect(took, isNotNull, reason: told(b));
        expect(took, lessThan(const Duration(seconds: 2)), reason: told(b));
      });

      test('W2 ${bad ? 'an invitation his phone cannot handle waits. ' : ''}'
          "Dana writes, and his phone's store fails once as the message is "
          'kept. He has it within 2 s, his retry being $quick (the plan, '
          'forty-fourth, B2: "what asks now does not wait for it")', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        if (bad) {
          await stuck(b);
        }
        await b.client!.listen();
        await until(() => false, most: const Duration(milliseconds: 500));
        var failed = 0;
        b.faults.on = (call, _) {
          if (call == 'h:keep' && failed++ == 0) {
            throw const KeysError('the store failed once');
          }
        };
        await d.client!.send(its(d, c), 'hers');
        final took = await until(
          () => b.got.contains('hers'),
          most: const Duration(seconds: 30),
        );
        // ignore: avoid_print
        print('W2 $bad: after $took, failed $failed');
        expect(failed, greaterThan(0), reason: 'the harness');
        expect(took, isNotNull, reason: told(b));
        expect(took, lessThan(const Duration(seconds: 2)), reason: told(b));
      });

      test('W3 ${bad ? 'her chat with Carol cannot be caught up. ' : ''}She '
          'must rejoin her chat with Bob, and the offer fails once. It goes '
          'again within 2 s, her retry being $quick, and what Bob writes 2 s '
          'later is read (the plan, fifty-second, 3)', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final a = phone('carol-phone', retry: quick);
        await a.start();
        final ac = await a.client!.open(d.name);
        await finish(d.client!);
        final k = conversationKey(ac.id);
        var offers = 0;
        var armed = false;
        d.reply = (r) {
          if (bad &&
              r.method == 'GET' &&
              (r.url.queryParameters['identifier'] ?? '').contains(k)) {
            return (500, _outcome);
          }
          if (armed && _leadsTo(r) == 3 && offers++ == 0) {
            throw const SocketException('link down');
          }
          return null;
        };
        if (bad) {
          await outcome(d.client!.collect);
          await until(
            () => d.count('catch-up-failed') >= 7,
            most: const Duration(seconds: 30),
          );
          expect(
            d.count('catch-up-failed'),
            greaterThanOrEqualTo(7),
            reason: 'the harness: ${told(d)}',
          );
        }
        armed = true;
        await breakStep(d, c);
        await finish(b.client!, times: 1);
        unawaited(outcome(d.client!.collect));
        await until(() => offers > 0);
        expect(offers, greaterThan(0), reason: 'the harness');
        final took = await until(
          () => offers > 1,
          most: const Duration(seconds: 2),
        );
        await b.client!.send(its(b, c), 'his');
        await finish(d.client!);
        await finish(b.client!);
        await finish(d.client!);
        // ignore: avoid_print
        print('W3 $bad: offered again after $took; ${d.got}');
        expect(
          [d.got, rows(d.client!, c).length],
          [
            ['his'],
            0,
          ],
          reason: 'offered again after $took\n${told(d)}',
        );
      });
    }
  });

  group('the server put back from a backup', () {
    for (final (what, hole) in [
      ('she changed her key twice', false),
      (
        'her store failed once as the first of two key changes was '
            'kept',
        true,
      ),
      ('she changed her key and then had to rejoin', true),
    ]) {
      test('H1 $what while Bob was away; the server is then put back to '
          'before that. Both come back and write, each starts again, and '
          'both write again. What is written is read (the plan, fiftieth, '
          '10: "Each phone keeps its last 16 commits (ours) and puts back '
          'those the server has lost")', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final backup = await held(server.base, 'Communication');
        if (what.contains('rejoin')) {
          await breakStep(d, c);
          await finish(d.client!);
          expect(d.count('rejoined'), 1, reason: 'the harness');
        } else {
          if (hole) {
            var n = 0;
            d.faults.on = (call, inv) {
              if (call == 'h:setState' &&
                  '${inv.positionalArguments.first}'.startsWith('commits-') &&
                  n++ == 0) {
                throw const KeysError('the store failed once');
              }
            };
          }
          await d.client!.refreshKeys(its(d, c));
          d.faults.on = null;
          await d.client!.refreshKeys(its(d, c));
        }
        expect(await its(d, c).epoch(), BigInt.from(3), reason: 'the harness');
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
        // ignore: avoid_print
        print(
          'H1 $what: he read ${b.got}, rows ${rows(b.client!, c).length}; she '
          'read ${d.got}, rows ${rows(d.client!, c).length}; she shows '
          '${said(d, c)} with ${d.client!.unsent(c.id).length} unsent; epochs '
          '${await its(d, c).epoch()} ${await its(b, c).epoch()}',
        );
        final read = [
          [...b.got],
          [...d.got],
        ];
        // A week on: a key change by each.
        for (final p in [b, d]) {
          await outcome(() => p.client!.refreshKeys(its(p, c)));
          await finish(d.client!);
          await finish(b.client!);
          await outcome(() => d.client!.send(its(d, c), 'after ${p.name}'));
          await outcome(() => b.client!.send(its(b, c), 'after ${p.name}'));
          await finish(d.client!);
          await finish(b.client!);
        }
        // ignore: avoid_print
        print('H1 $what, later: he read ${b.got}, she read ${d.got}');
        expect(
          read,
          [
            ['one', 'hers 0', 'hers 1'],
            ['his 0', 'his 1'],
          ],
          reason: '${told(d)}\n${told(b)}',
        );
      });
    }

    for (final how in [
      'the server will not take it back (403)',
      'her store failed as it was kept',
    ]) {
      test('P1 to before her last key change, which Bob, away, never had; '
          '$how. Her app still runs and she writes. Bob reads it, or she is '
          'not shown it as sent (the plan: a message "stays there, shown as '
          'not sent, until the server has taken it", and fifty-first, 2: '
          'what she wrote "could not be read by a phone that had been '
          'away")', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final backup = await held(server.base, 'Communication');
        if (how.contains('store')) {
          d.faults.on = (call, inv) {
            if (call == 'h:setState' &&
                '${inv.positionalArguments.first}'.startsWith('commits-')) {
              throw const KeysError('the store failed');
            }
          };
        }
        await d.client!.refreshKeys(its(d, c));
        await finish(d.client!, times: 1);
        d.faults.on = null;
        await putBack(server.base, backup);
        if (how.contains('403')) {
          d.reply = (r) =>
              _labelOf(r) == Label.commit.code ? (403, _outcome) : null;
        }
        final gave = await outcome(() => d.client!.send(its(d, c), 'hers'));
        await finish(b.client!);
        await finish(d.client!);
        d.reply = null;
        // A day on, with nothing wrong any more.
        for (final p in [d, b]) {
          await p.restart();
          await finish(p.client!);
        }
        await finish(b.client!);
        final unsent = [for (final u in d.client!.unsent(c.id)) u.text];
        // ignore: avoid_print
        print(
          'P1 $how: gave $gave; she shows ${said(d, c)}, unsent $unsent; he '
          'read ${b.got}, rows ${rows(b.client!, c).length}',
        );
        expect(
          b.got.contains('hers') || unsent.contains('hers'),
          isTrue,
          reason: '${told(d)}\n${told(b)}',
        );
      });
    }

    test('C1 her app is closed at each request of giving three key changes '
        'back. It closes within 5 s, and after its next start both read each '
        'other (the plan, fiftieth, 10; forty-ninth, 4)', () async {
      final bad = <String>[];
      final n = await eachStep((at, s) async {
        final (d, b, c) = await pair(
          base: s.base,
          retry: quick,
          peerRetry: quick,
        );
        final backup = await held(s.base, 'Communication');
        for (var i = 0; i < 3; i++) {
          await d.client!.refreshKeys(its(d, c));
        }
        await putBack(s.base, backup);
        var seen = 0;
        String? hit;
        Future<Object>? closing;
        final w = Stopwatch();
        d.wire.gate = (what, _) async {
          if (seen++ == at) {
            hit = what;
            w.start();
            closing = outcome(() => d.client!.close()).whenComplete(w.stop);
            await Future<void>.delayed(const Duration(milliseconds: 30));
          }
        };
        final sending = outcome(() => d.client!.send(its(d, c), 'hers'));
        final sent = await sending.timeout(
          const Duration(seconds: 30),
          onTimeout: () => 'hung',
        );
        Object? closed;
        if (at != null && closing != null) {
          closed = await closing!.timeout(
            const Duration(seconds: 30),
            onTimeout: () => 'hung',
          );
          d.wire.gate = null;
          await d.start();
        }
        d.wire.gate = null;
        await finish(d.client!, times: 2);
        await until(() => d.client!.unsent(c.id).isEmpty);
        await finish(b.client!, times: 2);
        await outcome(() => b.client!.send(its(b, c), 'his'));
        await finish(d.client!, times: 2);
        if (sent == 'hung' ||
            closed is Error ||
            closed == 'hung' ||
            w.elapsed > const Duration(seconds: 5) ||
            '${d.got}' != '[his]' ||
            '${b.got}' != '[one, hers]' ||
            '${said(d, c)}' != '${said(b, c)}' ||
            rows(d.client!, c).isNotEmpty ||
            rows(b.client!, c).isNotEmpty) {
          bad.add(
            'at $at ($hit): sent $sent, closed $closed in ${w.elapsed}; hers '
            '${said(d, c)}, his ${said(b, c)}\n  ${told(d)}\n  ${told(b)}',
          );
        }
        await end([d, b]);
        return seen;
      });
      // ignore: avoid_print
      print('C1: $n steps, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);
  });

  group('epochs not reached', () {
    for (final MapEntry(key: how, value: inject) in {
      'killed at each store call': storeFault(isStoreCall, kill: true),
      'each store call fails': storeFault(isStoreCall),
      'killed at each request': wireFault(loseAnswer: false, kill: true),
      'each answer lost': wireFault(loseAnswer: true),
    }.entries) {
      test('A1 ($how) he wrote, changed his key, wrote, changed it and wrote, '
          'three forged blobs of epochs far ahead among them. She reads each '
          'of his once, in order; only the forged are counted as not read '
          '(Client._lost: anyone can make such a row)', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          for (var i = 0; i < 3; i++) {
            await forge(b, d, c, 1000 + i, i);
            await b.client!.send(its(b, c), 'his $i');
            if (i < 2) {
              await b.client!.refreshKeys(its(b, c));
            }
          }
          final f = await inject(d, at, () async {
            await outcome(d.client!.collect);
            await until(
              () => false,
              most: const Duration(milliseconds: 250),
            );
            await outcome(d.client!.collect);
          });
          if (d.faults.dead) {
            await d.restart();
          }
          await finish(d.client!);
          int unread() =>
              rows(d.client!, c).fold(0, (n, m) => n + m.unreadable);
          // The forged are given up at her own retries: no time is promised.
          final w = Stopwatch()..start();
          while ((unread() < 3 || await d.client!.mailbox.pending() > 0) &&
              w.elapsed < const Duration(seconds: 30)) {
            await finish(d.client!, times: 1);
          }
          final shown = said(d, c).reversed.toList();
          final lost = unread();
          final left = await d.client!.mailbox.pending();
          if ('$shown' != '[one, his 0, his 1, his 2]' ||
              d.got.toSet().length != d.got.length ||
              lost != 3 ||
              // His key packages aside: nothing waits for her.
              left != 0) {
            bad.add(
              'at $at (${f.hit}): shown $shown, told ${d.got}, lost $lost, '
              'left $left\n  ${told(d)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('A1 $how: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('a key package that is not his', () {
    for (final name in ['mallory-phone', 'bob-phone']) {
      test("K1 somebody puts a good key package of his own, its name '$name', "
          'on the server as one of Bob\'s ("sender" is what its writer '
          'wrote). Dana taps Start chat with Bob and writes. Nobody but the '
          'two is in the chat (RFC 9420 section 5.3.1: the application '
          'checks a credential whenever a member is added; '
          'Client._notThePairs asks the same of an invitation)', () async {
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone', retry: quick);
        await d.start();
        await b.start();
        final keys = await KeyStore.open(
          dbPath: ':memory:',
          storageKey: randomKey(),
          identity: await Identity.create(name),
        );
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
            'sender': {'reference': 'Device/${b.client!.device}'},
            'payload': [
              {
                'contentAttachment': {
                  'contentType': 'message/mls',
                  'data': base64.encode(await keys.makeKeyPackage()),
                },
              },
            ],
          }),
        );
        expect(r.statusCode, 201, reason: 'the harness: ${r.body}');
        final gave = await outcome(() => d.client!.open(b.name));
        Object? read;
        if (gave is Conversation) {
          await outcome(() => d.client!.send(gave, 'for bob only'));
          // What he could read, with what the server holds.
          final blobs = await held(server.base, 'Communication');
          Conversation? his;
          for (final label in [Label.welcome, Label.message]) {
            for (final m in blobs) {
              if (jsonEncode(m['category']).contains('"${label.code}"')) {
                final data =
                    (((m['payload']! as List).first as Map)['contentAttachment']
                            as Map)['data']
                        as String;
                try {
                  if (label == Label.welcome) {
                    his = await keys.join(base64.decode(data));
                  } else if (await his?.receive(base64.decode(data))
                      case final ReceivedMessage got) {
                    read = Content.decode(got.bytes).content;
                  }
                } on KeysError {
                  // Not for him.
                }
              }
            }
          }
        }
        await finish(b.client!);
        final again = await outcome(() => d.client!.open(b.name));
        if (again is Conversation) {
          await outcome(() => d.client!.send(again, 'again'));
        }
        await finish(b.client!);
        final bobOpens = await outcome(() => b.client!.open(d.name));
        final members = gave is Conversation
            ? [for (final m in await gave.members()) m.publicKey]
            : <Uint8List>[];
        final bobs = (await b.identity).publicKey;
        final bobIn = members.any((m) => hexOf(m) == hexOf(bobs));
        // ignore: avoid_print
        print(
          'K1 $name: open gave $gave; ${members.length} members, Bob among '
          'them $bobIn; he who made it read '
          '${read == null ? null : utf8.decode(read as Uint8List)}; Bob has '
          '${b.got}; Bob opening: $bobOpens',
        );
        await keys.close();
        expect(read, isNull, reason: 'the message was read by somebody else');
        expect(b.got, contains('again'), reason: told(d));
      });
    }
  });

  group("the server's time", () {
    test('S1 random: answers fast and slow, some overtaking others, the phone '
        'asleep, its clock moved, the app and the phone started again. The '
        'confirmed time is never ahead of the server, and behind it by no '
        'more than the last round trip and a second (the plan, "Purge time '
        'follows the server\'s clock": "the purge then runs at '
        'most the round trip plus one second late")', () {
      final bad = <String>[];
      for (var seed = 0; seed < 400; seed++) {
        final r = Random(53900 + seed);
        final history = memoryHistory();
        var now = DateTime.utc(2027, 1, 1, 10, 0, 0, r.nextInt(1000));
        var booted = now.subtract(Duration(minutes: r.nextInt(5000)));
        var boots = 3;
        final counted = r.nextInt(4) > 0;
        var off = Duration(minutes: r.nextInt(6000) - 3000);
        ServerClock make() => ServerClock(
          history: history,
          uptime: () => now.difference(booted),
          bootCount: () => counted ? boots : null,
          phone: () => now.add(off),
        );
        var clock = make();
        var slowest = Duration.zero;
        // Asked already: when each answer was stamped and will come.
        final coming = <(DateTime, DateTime, DateTime)>[];
        for (var i = 0; i < 60; i++) {
          now = now.add(Duration(milliseconds: r.nextInt(90000)));
          switch (r.nextInt(8)) {
            case < 3:
              final sent = now;
              final at = sent.add(Duration(milliseconds: r.nextInt(3000)));
              coming.add((
                sent,
                at,
                at.add(Duration(milliseconds: r.nextInt(120000))),
              ));
            case 3:
              off = Duration(minutes: r.nextInt(6000) - 3000);
            case 4:
              clock = make();
            case 5 when r.nextInt(3) == 0:
              booted = now;
              boots++;
              coming.clear();
              clock = make();
            case _:
              now = now.add(Duration(minutes: r.nextInt(30)));
          }
          coming.sort((a, b) => a.$3.compareTo(b.$3));
          while (coming.isNotEmpty && !coming.first.$3.isAfter(now)) {
            final (sent, at, came) = coming.removeAt(0);
            final trip = came.difference(sent);
            clock.take(
              ClockReading(
                date: DateTime.utc(
                  at.year,
                  at.month,
                  at.day,
                  at.hour,
                  at.minute,
                  at.second,
                ),
                roundTrip: trip,
                uptime: came.difference(booted),
                phone: came.add(off),
              ),
            );
            slowest = trip;
          }
          final c = clock.confirmed;
          if (c != null &&
              (c.isAfter(now) ||
                  now.difference(c) > slowest + const Duration(seconds: 1))) {
            bad.add('seed $seed step $i: off by ${now.difference(c)}');
          }
        }
      }
      expect(bad, isEmpty, reason: bad.take(10).join('\n'));
    });
  });

  group('bytes anyone can post', () {
    test('F1 random and damaged bytes: each reader of what comes off the '
        'server answers or throws its own error, no other (the plan, '
        'twenty-fourth and twenty-fifth: a RangeError, a FormatException '
        'stopped every collect)', () async {
      final ks = await keyStore('x-phone');
      final conv = await ks.start();
      final change = await conv.refreshKeys();
      final real = [
        await ks.makeKeyPackage(),
        change.commit,
        change.snapshot.groupInfo,
        await (await ks.start()).encrypt(bytesOf('hello')),
      ];
      final plain = Content.create(
        contentType: textType,
        content: bytesOf('hi'),
        senderUri: senderUri('a'),
        roomUri: roomUri(conv.id),
        times: [DateTime.utc(2026, 5), null],
      ).encode();
      final status = encodeStatus([(messageId: randomKey(), status: 1)]);
      final r = Random(53);
      Uint8List damaged(Uint8List from) {
        final out = Uint8List.fromList(from);
        for (var i = 0; i < 1 + r.nextInt(3); i++) {
          out[r.nextInt(min(out.length, 200))] = r.nextInt(256);
        }
        return r.nextInt(3) == 0
            ? Uint8List.sublistView(out, 0, r.nextInt(out.length))
            : out;
      }

      final bad = <String, int>{};
      void run(String what, void Function() f, bool Function(Object) ok) {
        try {
          f();
        } on Object catch (e) {
          if (!ok(e)) {
            bad.update('$what: $e', (n) => n + 1, ifAbsent: () => 1);
          }
        }
      }

      bool keysOnly(Object e) => e is KeysError;
      bool format(Object e) => e is FormatException;
      for (var i = 0; i < 4000; i++) {
        final x = i % 5 == 0
            ? Uint8List.fromList([
                for (var j = r.nextInt(80); j > 0; j--) r.nextInt(256),
              ])
            : damaged(real[r.nextInt(real.length)]);
        run('id', () => peekConversationId(x), keysOnly);
        run('epoch', () => peekEpoch(x), keysOnly);
        run('kind', () => peekKind(x), keysOnly);
        run('external', () => isExternalCommit(x), (_) => false);
        run('tag', () => Snapshot(groupInfo: x).confirmationTag, keysOnly);
        run('snapshot', () => Snapshot(groupInfo: x).epoch, keysOnly);
        run('signer', () => signerKeyOf(x), keysOnly);
        run('aad', () => safeAadItems(peekAuthenticatedData(x)), keysOnly);
        run('content', () => Content.decode(damaged(plain)), format);
        run('status', () => decodeStatus(damaged(status)), format);
      }
      await ks.close();
      expect(bad, isEmpty);
    });
  });
}
