// Fifty-fifth fresh review of F01 step 3 (2027-01-01, against r54-fixes): new
// tests against the lifetime a member's key carries inside a chat (RFC 9420
// section 7.3), commits kept over many changes and two restores, ticks sent
// in halves after a rejoin, and three people's chats in one random run. The
// harness classes are review 37's, 46's and 51's, imported; the helpers other
// reviews' main() keep to themselves are repeated here.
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
import 'package:tremulator_mailbox/src/connect_io.dart' show connectSocket;
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'review37_test.dart' hide main;
import 'review46_test.dart' show WrongClockKeys;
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

/// The wire of an [LPhone]: what [QPhone.reply] gives stands in for the
/// server's answer.
class _Replies extends http.BaseClient {
  _Replies(this._inner, this._p);
  final http.Client _inner;
  final LPhone _p;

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

/// A [QPhone] whose key packages are good for [packagesLast] only, so that
/// 90 days need not pass. They count as its own, as those of the app do.
class LPhone extends QPhone {
  LPhone(super.name, super.dir, super.base);

  Duration? packagesLast;

  /// How far this phone's own clock is off.
  Duration off = Duration.zero;
  DateTime _now() => DateTime.now().toUtc().add(off);

  @override
  Future<Client> start({Duration limit = const Duration(days: 10)}) async {
    faults = Faults();
    wire = TestWire(faults, posted);
    realKeys = await KeyStore.open(
      dbPath: '${dir.path}/keys.db',
      storageKey: storageKey,
      identity: await identity,
      now: _now,
    );
    realHistory = await openHistory(
      dbPath: '${dir.path}/history.db',
      storageKey: storageKey,
      account: name,
      vault: vault,
    );
    final c = client = await Client.start(
      keys: WrongClockKeys(realKeys, faults, () => packagesLast),
      history: FaultyHistory(realHistory, faults),
      mailbox: Mailbox(
        base: base,
        client: _Replies(wire, this),
        uptime: uptime,
        phoneClock: _now,
        connectSocket: connectSocket,
      ),
      report: log.add,
      collectRetry: retry,
      inviteWait: inviteWait ?? const Duration(seconds: 10),
      bootCount: () => 3,
      limit: limit,
      deviceCheck: deviceCheck,
      keyChangeAfterMessages: keyMessages,
      keyChangeAfter: keyAge,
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
    tmp = Directory.systemTemp.createTempSync('review55');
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

  /// The ticks Dana's app was told for the message [id], in order.
  List<int> ticksOf(Phone p, Uint8List id) => [
    for (final (m, s) in (p as LPhone).ticked)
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

  /// Every chat [p] holds.
  List<String> chats(Phone p) => [
    for (final c in p.realKeys.conversations()) conversationKey(c.id),
  ];

  int counted(Phone p, Conversation c) =>
      rows(p.client!, c).fold(0, (n, m) => n + m.unreadable);

  group("the lifetime of a member's first key. rfc9420.txt section 7.3, read: "
      'of a LeafNode received in "a ratchet tree of the group the client is '
      'joining" the check "is not mandatory because the LeafNode might have '
      'expired in the time between when the message was sent and when it was '
      'received"', () {
    const lasts = Duration(seconds: 6);

    /// Dana starts a chat with Bob and writes, his key package taken in
    /// time; he is back [late] or not.
    Future<(LPhone, LPhone, Conversation)> invited({
      required bool late,
    }) async {
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone', retry: quick)..packagesLast = lasts;
      final w = Stopwatch()..start();
      await b.start();
      await b.client!.lookSettled;
      await d.start();
      final c = await d.client!.open(b.name);
      await d.client!.send(c, 'one');
      expect(w.elapsed, lessThan(lasts), reason: 'the harness');
      b.packagesLast = null;
      if (late) {
        await Future<void>.delayed(
          lasts + const Duration(seconds: 2) - w.elapsed,
        );
      }
      return (d, b, c);
    }

    for (final late in [false, true]) {
      test('L1 Dana starts a chat with Bob and writes; his phone is back '
          '${late ? 'after' : 'before (the control)'} the key package she '
          'took has passed its lifetime. He reads it', () async {
        final (d, b, c) = await invited(late: late);
        await finish(b.client!, times: 6);
        // ignore: avoid_print
        print(
          'L1 $late: got ${b.got}, counted ${counted(b, c)} ${b.told}, she '
          'shows ${said(d, c)}, unsent ${d.client!.unsent(c.id).length}\n'
          '  ${told(b)}',
        );
        expect(
          b.got,
          ['one'],
          reason: told(b),
        );
      });

      test('L2 as L1 (${late ? 'after' : 'before, the control'}), then each '
          'taps Start chat and writes: one chat, and each reads the other '
          '(the plan, "One chat for two phones")', () async {
        final (d, b, c) = await invited(late: late);
        await finish(b.client!);
        final his = await outcome(() => b.client!.open(d.name));
        await bothFinish(d, b);
        final hers = await outcome(() => d.client!.open(b.name));
        for (final (p, g, t) in [(b, his, 'his'), (d, hers, 'hers')]) {
          if (g is Conversation) {
            await outcome(() => p.client!.send(g, t));
          }
        }
        await bothFinish(d, b);
        // ignore: avoid_print
        print(
          'L2 $late: his $his, hers $hers; she holds ${chats(d)}, he '
          '${chats(b)}; he read ${b.got}, she ${d.got}\n'
          '  ${told(d)}\n  ${told(b)}',
        );
        expect(his, isA<Conversation>(), reason: told(b));
        expect(chats(d), [conversationKey(c.id)], reason: told(d));
        expect(chats(b), chats(d), reason: told(b));
        expect([b.got.last, d.got.last], ['hers', 'his']);
      });

      for (final who in ['Dana', 'Bob']) {
        test('L3 Bob joined and has only read since; the key he joined with '
            '${late ? 'has passed its lifetime' : 'is good (the control)'}. '
            '$who must rejoin. Dana writes and he reads it; then he writes, '
            'his key change due by then, and she reads it (RFC 9420 section '
            '12.4.3.2; Client._rejoin)', () async {
          final d = phone('dana-phone', retry: quick);
          final b = phone('bob-phone', retry: quick)..packagesLast = lasts;
          final w = Stopwatch()..start();
          await b.start();
          await d.start();
          final c = await d.client!.open(b.name);
          await d.client!.send(c, 'one');
          await finish(b.client!, times: 1);
          expect(b.got, ['one'], reason: 'the harness');
          b.packagesLast = null;
          if (late) {
            await Future<void>.delayed(
              lasts + const Duration(seconds: 2) - w.elapsed,
            );
          }
          await (who == 'Dana' ? breakStep(d, c) : breakStep(b, its(b, c)));
          await bothFinish(d, b);
          final gave = await outcome(() => d.client!.send(its(d, c), 'hers'));
          await bothFinish(d, b);
          final first = [...b.got];
          // His key change falls due at seven days (Client.keyChangeAfter).
          b.keyAge = const Duration(seconds: 1);
          await b.restart();
          final his = await outcome(() => b.client!.send(its(b, c), 'his'));
          await bothFinish(d, b);
          // ignore: avoid_print
          print(
            'L3 $who $late: ${gave is List}, ${his is List}; he read '
            '$first before he wrote, she ${d.got}; her unsent '
            '${d.client!.unsent(c.id).length}, rows ${counted(d, c)} '
            '${counted(b, c)}; refused ${d.count('rejoin-refused')} '
            '${b.count('rejoin-refused')}, rejoined ${d.count('rejoined')} '
            '${b.count('rejoined')}',
          );
          expect(
            [first, d.got],
            [
              ['one', 'hers'],
              ['his'],
            ],
            reason: '$gave\n${told(d)}\n${told(b)}',
          );
        });
      }
    }

    test('L4 sixty key packages of his past their lifetime stand in front of '
        'one good one. She taps Start chat once and has the chat (the plan, '
        'fifty-third, 7: "others are looked past, up to 1,000")', () async {
      final b = phone('bob-phone', retry: quick);
      await b.start();
      for (final e in (await b.client!.mailbox.ownKeyPackages()).skip(1)) {
        await b.client!.mailbox.acknowledge(e.id);
      }
      b.packagesLast = const Duration(seconds: 1);
      final keys = WrongClockKeys(b.realKeys, b.faults, () => b.packagesLast);
      await b.client!.mailbox.publishKeyPackages([
        for (var i = 0; i < 60; i++) await keys.makeKeyPackage(),
      ]);
      await Future<void>.delayed(const Duration(seconds: 3));
      final d = phone('dana-phone', retry: quick);
      await d.start();
      expect(
        await outcome(() => d.client!.open(b.name)),
        isA<Conversation>(),
      );
    });
  });

  // openmls reads the system clock, which nothing in Dart can move. These
  // are run as `LD_PRELOAD=<path>/clock.so dart test ...` and skipped
  // otherwise. clock.so: gcc -shared -fPIC -O1 -o clock.so clock.c -ldl
  //
  //   #define _GNU_SOURCE
  //   #include <dlfcn.h>
  //   #include <string.h>
  //   #include <sys/syscall.h>
  //   #include <time.h>
  //   #include <unistd.h>
  //   static volatile long offset_s, hits;
  //   void r55_set(long s) { offset_s = s; }
  //   long r55_hits(void) { return hits; }
  //   int clock_gettime(clockid_t id, struct timespec *t) {
  //     int r = syscall(SYS_clock_gettime, id, t);
  //     Dl_info i;
  //     if (id == CLOCK_REALTIME && offset_s != 0 &&
  //         dladdr(__builtin_return_address(0), &i) && i.dli_fname &&
  //         strstr(i.dli_fname, "openmls")) { t->tv_sec += offset_s; hits++; }
  //     return r;
  //   }
  final shim = DynamicLibrary.process();
  final moves = shim.providesSymbol('r55_set');
  group("a phone's clock is wrong (the plan, \"Purge time follows the "
      "server's clock, not the phone's\")", () {
    void clock(Duration off) =>
        shim.lookupFunction<Void Function(Long), void Function(int)>('r55_set')(
          off.inSeconds,
        );
    int hits() =>
        shim.lookupFunction<Long Function(), int Function()>('r55_hits')();

    for (final (who, off) in [
      ('nobody', Duration.zero),
      ('Bob', const Duration(minutes: -50)),
      ('Bob', const Duration(hours: -2)),
      ('Bob', const Duration(hours: 2)),
      ('Dana', const Duration(hours: 2)),
      ('Dana', const Duration(hours: -2)),
    ]) {
      test(
        'C1 the clock of $who is $off off. Dana taps Start chat and '
        'writes; Bob reads it. Then '
        'he taps Start chat and writes: one chat, and she reads it',
        () async {
          addTearDown(() => clock(Duration.zero));
          final d = phone('dana-phone');
          final b = phone('bob-phone');
          final at = hits();
          Future<T> by<T>(LPhone p, Future<T> Function() op) async {
            final name = p == d ? 'Dana' : 'Bob';
            final wrong = name == who ? off : Duration.zero;
            p.off = wrong;
            clock(wrong);
            try {
              return await op();
            } finally {
              await p.client!.lookSettled;
              clock(Duration.zero);
            }
          }

          await by(b, b.start);
          await by(d, d.start);
          final c = await by(d, () => outcome(() => d.client!.open(b.name)));
          if (c is Conversation) {
            await by(d, () => outcome(() => d.client!.send(c, 'one')));
          }
          await by(b, () => finish(b.client!, times: 6));
          final first = [...b.got];
          final row = '${c is Conversation ? counted(b, c) : 0} ${b.told}';
          final his = await by(b, () => outcome(() => b.client!.open(d.name)));
          if (his is Conversation) {
            await by(b, () => outcome(() => b.client!.send(his, 'his')));
          }
          await by(d, () => finish(d.client!));
          await by(b, () => finish(b.client!));
          // ignore: avoid_print
          print(
            'C1 $who $off: moved ${hits() - at} readings; hers $c, he read '
            '$first, counted $row; his $his, she read ${d.got}; she holds '
            '${chats(d)}, he ${chats(b)}\n  ${told(d)}\n  ${told(b)}',
          );
          // Started with no valid package she is told so: section 7.3, "the
          // client MUST verify that the current time is within the range".
          if (c is Conversation) {
            expect(first, ['one'], reason: told(b));
          }
          expect(his, isA<Conversation>(), reason: told(b));
          expect([chats(d).length, chats(b).length], [1, 1]);
          expect(d.got, ['his']);
        },
      );
    }

    test("C2 Bob's clock is two hours slow when Dana starts a chat and "
        'writes, and right again after; he taps nothing. He reads what she '
        'writes then', () async {
      addTearDown(() => clock(Duration.zero));
      final d = phone('dana-phone');
      final b = phone('bob-phone');
      const slow = Duration(hours: -2);
      b.off = slow;
      clock(slow);
      await b.start();
      await b.client!.lookSettled;
      clock(Duration.zero);
      await d.start();
      final c = await d.client!.open(b.name);
      await d.client!.send(c, 'one');
      clock(slow);
      await finish(b.client!, times: 6);
      clock(Duration.zero);
      b.off = Duration.zero;
      await b.restart();
      final early = [...b.got];
      await d.client!.send(c, 'two');
      await finish(b.client!);
      // ignore: avoid_print
      print('C2 he read $early, then ${b.got}, rows ${b.told}');
      expect(b.got, contains('two'), reason: told(b));
    });
  }, skip: moves ? false : 'needs a clock the test can move');

  group('commits kept', () {
    for (final changes in [3, 14, 15]) {
      test('K1 she changed her key $changes times and had to rejoin while Bob '
          'was away; the server is put back to before all of it. '
          '${changes + 2} changes in all '
          '${changes + 2 > 16 ? ': more than are kept, so the limit the plan '
                    'names (fiftieth, 10); what is written stands as not sent '
                    'or is read' : ': each reads the other'}', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final backup = await held(server.base, 'Communication');
        for (var i = 0; i < changes; i++) {
          await d.client!.refreshKeys(its(d, c));
        }
        await breakStep(d, c);
        await finish(d.client!);
        expect(d.count('rejoined'), 1, reason: 'the harness');
        await putBack(server.base, backup);
        await outcome(() => d.client!.send(its(d, c), 'hers'));
        await bothFinish(b, d);
        await outcome(() => b.client!.send(its(b, c), 'his'));
        await bothFinish(d, b);
        // ignore: avoid_print
        print(
          'K1 $changes: he ${b.got}, rows ${counted(b, c)}, she ${d.got}; '
          'epochs ${await its(d, c).epoch()} ${await its(b, c).epoch()}',
        );
        if (changes + 2 <= 16) {
          expect([b.got.last, d.got.last], ['hers', 'his'], reason: told(b));
        } else {
          expect(
            b.got.contains('hers') ||
                d.client!.unsent(c.id).isNotEmpty ||
                counted(b, c) > 0,
            isTrue,
            reason: '${told(d)}\n${told(b)}',
          );
        }
      });
    }

    for (final restart in [false, true]) {
      test('K2 her phone cannot keep a commit for the whole of a key change '
          'and a rejoin, Bob away; the server is then put back to before '
          'both. ${restart ? 'Her store works again and the app is started '
                    'again first. ' : ''}Each reads what the other then '
          'writes (the plan, fifty-third, 5: "A change the store would not '
          'keep is held in memory and written with the next")', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final backup = await held(server.base, 'Communication');
        var failed = 0;
        d.faults.on = (call, inv) {
          if (call == 'h:setState' &&
              '${inv.positionalArguments.first}'.startsWith('commits-')) {
            failed++;
            throw const KeysError('the disk is full');
          }
        };
        await d.client!.refreshKeys(its(d, c));
        await d.client!.refreshKeys(its(d, c));
        await breakStep(d, c);
        await finish(d.client!);
        expect(d.count('rejoined'), 1, reason: 'the harness');
        expect(failed, greaterThan(2), reason: 'the harness');
        if (restart) {
          d.faults.on = null;
          // One more, which keeps those before it.
          await d.client!.refreshKeys(its(d, c));
          await d.restart();
        }
        await putBack(server.base, backup);
        await outcome(() => d.client!.send(its(d, c), 'hers'));
        await bothFinish(b, d);
        await outcome(() => b.client!.send(its(b, c), 'his'));
        await bothFinish(d, b);
        expect(
          [b.got.last, d.got.last],
          ['hers', 'his'],
          reason: '${told(d)}\n${told(b)}',
        );
      });
    }

    for (final (hers, his) in [(1, 1), (1, 3), (2, 2), (3, 1), (3, 2)]) {
      test('K3 the server is put back; before she is back he changes his key '
          '$his times where she had changed hers $hers times. Both settle, '
          'and it is put back to the same backup again. Each reads what the '
          'other then writes', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final backup = await held(server.base, 'Communication');
        for (var i = 0; i < hers; i++) {
          await d.client!.refreshKeys(its(d, c));
        }
        await putBack(server.base, backup);
        for (var i = 0; i < his; i++) {
          await b.client!.refreshKeys(its(b, c));
        }
        await bothFinish(d, b);
        await outcome(() => d.client!.send(its(d, c), 'between'));
        await bothFinish(b, d);
        final middle = b.got.last;
        await putBack(server.base, backup);
        await d.restart();
        await b.restart();
        await bothFinish(d, b);
        await outcome(() => d.client!.send(its(d, c), 'hers'));
        await bothFinish(b, d);
        await outcome(() => b.client!.send(its(b, c), 'his'));
        await bothFinish(d, b);
        expect(
          [middle, b.got.last, d.got.last],
          ['between', 'hers', 'his'],
          reason: '${told(d)}\n${told(b)}',
        );
      });
    }

    for (final taps in [false, true]) {
      test('K5 she starts a chat and writes; before he has collected, the '
          'server is put back to before the chat, and she writes again. '
          '${taps ? 'He taps Start chat with her. ' : 'He taps nothing. '}'
          'What she writes next he reads (the plan, fiftieth, 10: "Messages '
          'the backup lacks are gone", those after it are not)', () async {
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone', retry: quick);
        await d.start();
        await b.start();
        final backup = await held(server.base, 'Communication');
        final c = await d.client!.open(b.name);
        await d.client!.send(c, 'one');
        await putBack(server.base, backup);
        await outcome(() => d.client!.send(its(d, c), 'two'));
        await bothFinish(b, d);
        if (taps) {
          await outcome(() => b.client!.open(d.name));
        }
        await outcome(() => d.client!.send(its(d, c), 'three'));
        await bothFinish(b, d);
        await outcome(() => d.client!.send(its(d, c), 'four'));
        await bothFinish(b, d);
        // ignore: avoid_print
        print(
          'K5 taps $taps: he read ${b.got}, rows told ${b.told}, his '
          'chats ${chats(b)}; she shows ${said(d, c)}, unsent '
          '${d.client!.unsent(c.id).length}\n  ${told(d)}\n  ${told(b)}',
        );
        expect(b.got, contains('four'), reason: told(b));
      });
    }

    for (final changes in [0, 1, 2]) {
      test('K4 she starts a chat and changes her key $changes times; the '
          'server is put back to before the chat, Bob having seen nothing, '
          'and he taps Start chat first. One chat of the two, and each '
          'reads the other', () async {
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone', retry: quick);
        await d.start();
        await b.start();
        final backup = await held(server.base, 'Communication');
        final c = await d.client!.open(b.name);
        for (var i = 0; i < changes; i++) {
          await d.client!.refreshKeys(its(d, c));
        }
        await putBack(server.base, backup);
        final his = await outcome(() => b.client!.open(d.name));
        expect(his, isA<Conversation>(), reason: told(b));
        await bothFinish(d, b);
        await outcome(() => b.client!.send(its(b, c), 'his'));
        await bothFinish(d, b);
        await outcome(() => d.client!.send(its(d, c), 'hers'));
        await bothFinish(b, d);
        expect(
          [chats(d), chats(b)],
          [
            [conversationKey(c.id)],
            [conversationKey(c.id)],
          ],
        );
        expect(
          [b.got, d.got],
          [
            ['hers'],
            ['his'],
          ],
          reason: '${told(d)}\n${told(b)}',
        );
      });
    }
  });

  group('calls', () {
    for (final who in ['she', 'he']) {
      for (final away in [false, true]) {
        test('R1 the server is put back to before her last key change, Bob '
            '${away ? 'away since before it' : 'in step'}; $who calls. The '
            'other phone is handed the call, once', () async {
          final (d, b, c) = await pair(retry: quick, peerRetry: quick);
          final backup = await held(server.base, 'Communication');
          await d.client!.refreshKeys(its(d, c));
          if (!away) {
            await finish(b.client!, times: 1);
          }
          await putBack(server.base, backup);
          if (who == 'he' && away) {
            // Her phone gives the change back before he calls.
            await finish(d.client!, times: 1);
          }
          final (p, q) = who == 'she' ? (d, b) : (b, d);
          final gave = await outcome(
            () => p.client!.sendCall(its(p, c), 'ring'),
          );
          await finish(q.client!);
          await bothFinish(p, q);
          expect(gave, 'done');
          expect(q.calls, ['ring'], reason: '${told(d)}\n${told(b)}');
        });
      }
    }

    for (final (what, inject) in [
      ('store call', alsoAtStoreCall),
      ('request', alsoAtRequest),
    ]) {
      test('R2 he calls her at each $what of the collect in which she '
          'rejoins. She is handed the call once wherever her change was on '
          'the server before he called, and never twice', () async {
        final twice = <String>[];
        final early = <String>[];
        var rang = 0;
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          await breakStep(d, c);
          Future<int> commits() async => (await held(s.base, 'Communication'))
              .where((r) => jsonEncode(r).contains('"${Label.commit.code}"'))
              .length;
          final had = await commits();
          var landed = false;
          Object? gave;
          final f =
              await inject(() async {
                landed = await commits() > had;
                gave = await outcome(
                  () => b.client!.sendCall(its(b, c), 'ring'),
                );
              })(d, at, () async {
                await outcome(d.client!.collect);
                await settle(d.client!);
              });
          await bothFinish(d, b);
          if (gave == 'done') {
            rang += d.calls.length;
            if (d.calls.isEmpty) {
              (landed ? twice : early).add('at $at: missed, landed $landed');
            }
            if (d.calls.length > 1) {
              twice.add('at $at: ${d.calls}');
            }
          }
          // And the next one reaches her whatever became of it.
          final before = d.calls.length;
          final next = await outcome(
            () => b.client!.sendCall(its(b, c), 'again'),
          );
          await bothFinish(d, b);
          if (next != 'done' || d.calls.skip(before).join() != 'again') {
            twice.add('at $at: the next, $next, gave ${d.calls}\n  ${told(d)}');
          }
          await end([d, b]);
          return f.seen;
        });
        // Those before it are written for the epoch she lost the keys of
        // (RFC 9420 section 12.4.3.2), and call setup makes no row.
        // ignore: avoid_print
        print(
          'R2 $what: $n steps, $rang handed over, ${early.length} before '
          'her commit was there and not',
        );
        expect(twice, isEmpty, reason: twice.join('\n'));
        expect(rang, greaterThan(0));
      }, timeout: long);
    }
  });

  group('ticks in halves after a rejoin', () {
    for (final (what, inject) in [
      ('at each call on his stores', alsoAtStoreCall),
      ('at each request', alsoAtRequest),
    ]) {
      test('T1 the server takes reports of three ticks and no more. Eight of '
          'his were lost with her rejoin, and he reads a ninth message $what '
          'of the collect that follows it. Her app shows all truthfully, and '
          'none goes back (the plan, fiftieth, 6 and fifty-second, '
          '5)', () async {
        final bad = <String>[];
        var split = 0;
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          final texts = [for (var i = 0; i < 9; i++) 'm$i'];
          for (final t in texts) {
            await d.client!.send(c, t);
          }
          await breakStep(d, c);
          await finish(b.client!, times: 1);
          await b.client!.markSeen(its(b, c), [
            for (final t in texts.take(4)) named(b, c, t).id,
          ]);
          await finish(d.client!, times: 1);
          expect(d.count('rejoined'), 1, reason: 'the harness');
          b.reply = (r) =>
              _labelOf(r) == Label.status.code &&
                  (r as http.Request).body.length > 1400
              ? (413, _outcome)
              : null;
          final f =
              await inject(
                () => b.client!.markSeen(its(b, c), [named(b, c, 'm8').id]),
              )(b, at, () async {
                await outcome(b.client!.collect);
                await settle(b.client!);
              });
          await bothFinish(b, d);
          split += b.count('ticks-split');
          final shows = [
            for (final t in texts) named(d, c, t).ticks['bob-phone'],
          ];
          final want = [2, 2, 2, 2, 1, 1, 1, 1, if (at == null) 1 else 2];
          final back = texts.any((t) {
            final l = ticksOf(d, named(d, c, t).id);
            return [
              for (var i = 1; i < l.length; i++)
                if (l[i] <= l[i - 1]) i,
            ].isNotEmpty;
          });
          if ('$shows' != '$want' || back) {
            bad.add('at $at (${f.hit}): $shows, back $back\n  ${told(b)}');
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('T1 $what: $n steps, $split splits, ${bad.length} bad');
        expect(split, greaterThan(0), reason: 'the harness');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('how often a phone collects', () {
    for (final turns in [false, true]) {
      test('W1 two chats cannot be caught up, '
          '${turns ? 'by turns' : 'both each time (the control)'}, for 12 s '
          'at a retry of 200 ms. The plan (fifty-second, 6): "each wait now '
          'twice the last"', () async {
        final b = phone('bob-phone', retry: quick);
        await b.start();
        final ids = <String>[];
        for (final n in ['dana', 'carol']) {
          final p = phone('$n-phone', retry: quick);
          await p.start();
          final c = await p.client!.open(b.name);
          await finish(b.client!, times: 1);
          ids.add(conversationKey(c.id));
          await end([p]);
        }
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
          return of >= 0 && (!turns || collects.isEven == (of == 0))
              ? (500, _outcome)
              : null;
        };
        await outcome(b.client!.collect);
        await Future<void>.delayed(const Duration(seconds: 12));
        // ignore: avoid_print
        print('W1 by turns $turns: $collects collects');
        expect(collects, lessThan(12), reason: told(b));
      });
    }
  });

  test(
    'M1 random: three people, a chat for each two. They write, read, '
    'call, collect, change keys, give up, start again and must rejoin, one '
    'request in twenty fails or its answer is lost, and the server is put '
    'back once. Nothing is shown twice, each two end in one chat, and once '
    'all are back and have tapped Start chat each reads the others',
    () async {
      final bad = <String>[];
      var next = 0;
      Future<void> round(int seed) async {
        final r = Random(55000 + seed);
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

        final saveAt = 3 + r.nextInt(8);
        final backAt = saveAt + 1 + r.nextInt(10);
        var backup = <Map<String, Object?>>[];
        faulty(on: true);
        for (var i = 0; i < 24; i++) {
          if (i == saveAt) {
            steps.add('BACKUP');
            backup = await held(s.base, 'Communication');
          }
          if (i == backAt) {
            steps.add('PUT BACK');
            await putBack(s.base, backup);
          }
          final running = <Future<Object?>>[];
          for (var j = 1 + r.nextInt(3); j > 0; j--) {
            final p = ps[r.nextInt(3)];
            final q = ps[(ps.indexOf(p) + 1 + r.nextInt(2)) % 3];
            final mine = p.realKeys.conversations();
            final c = mine.isEmpty ? null : mine[r.nextInt(mine.length)];
            switch (r.nextInt(12)) {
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
              case 9 when c != null:
                final u = p.client!.unsent(c.id);
                if (u.isNotEmpty) {
                  steps.add('${p.name} gives up ${u.first.text}');
                  running.add(outcome(() => p.client!.discard(u.first)));
                }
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
                  steps.add('${p.name} starts again');
                  await p.restart();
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
        // Twice: an invitation the server lost with the backup is made good
        // when the one invited taps Start chat (K5), which each does here.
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
