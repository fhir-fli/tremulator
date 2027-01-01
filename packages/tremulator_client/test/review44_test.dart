// Forty-fourth fresh review of F01 step 3 (2026-12-31, against e97c016c):
// new tests against what the forty-third review's fixes changed (sending the
// outbox again on a timer, the Device looked for at each collect, escaped
// names, the spaced tries) and against what no review had reached: three
// people at once, a purge and a new registration in random runs, and the
// browser's history. The harness classes are review 37's, imported; the
// helpers other reviews' main() keep to themselves are repeated here.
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
import 'package:tremulator_keys/memory_history.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'review37_test.dart' hide main;
import 'review42_test.dart' show OutboxFaulty;
import 'review43_test.dart' show TokenPhone;

/// A [TestWire] that can answer a read of one Device by its id with the
/// server's own 404, or hold it.
class DeviceWire extends TestWire {
  DeviceWire(super._f, super.posted);

  /// How many more such reads are answered 404.
  int missing = 0;

  /// Such reads wait for this.
  Future<void>? hold;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest original) async {
    final s = original.url.pathSegments;
    if (original.method == 'GET' &&
        s.length > 1 &&
        s[s.length - 2] == 'Device') {
      await hold;
      if (missing > 0) {
        missing--;
        requests++;
        return http.StreamedResponse(
          Stream.value(
            utf8.encode(
              '{"resourceType":"OperationOutcome","issue":[{"severity":"error",'
              '"code":"not-found"}]}',
            ),
          ),
          404,
          headers: {'content-type': 'application/fhir+json'},
          request: original,
        );
      }
    }
    return super.send(original);
  }
}

/// A [Phone] that can be restarted itself (another [boot]), start with no
/// link, and keep its history in memory as the browser does.
class RPhone extends Phone {
  RPhone(super.name, super.dir, super.base);

  int boot = 3;

  /// How often a listening phone asks for its own Device: an hour in the
  /// app, set short by the test of it.
  Duration deviceCheck = const Duration(hours: 1);
  bool startsOffline = false;
  bool inMemory = false;

  /// Reads of the outbox can fail too.
  bool outboxFails = false;
  Duration shift = Duration.zero;

  DeviceWire get w => wire as DeviceWire;

  @override
  Future<Client> start({Duration limit = const Duration(days: 10)}) async {
    faults = Faults();
    wire = DeviceWire(faults, posted)
      ..failAll = startsOffline
      ..dateShift = shift;
    realKeys = await KeyStore.open(
      dbPath: '${dir.path}/keys.db',
      storageKey: storageKey,
      identity: await identity,
    );
    realHistory = inMemory
        ? memoryHistory()
        : await openHistory(
            dbPath: '${dir.path}/history.db',
            storageKey: storageKey,
            account: name,
            vault: vault,
          );
    final c = client = await Client.start(
      keys: FaultyKeys(realKeys, faults),
      history: outboxFails
          ? OutboxFaulty(realHistory, faults)
          : FaultyHistory(realHistory, faults),
      mailbox: Mailbox(base: base, client: wire, uptime: uptime),
      report: log.add,
      collectRetry: retry,
      inviteWait: inviteWait ?? const Duration(seconds: 10),
      bootCount: () => boot,
      limit: limit,
      deviceCheck: deviceCheck,
    );
    c.incoming.listen((m) => (m.label == Label.call ? rang : got).add(m.text));
    c.unreadable.listen((m) => told.add(m.unreadable));
    return c;
  }

  /// Every call handed on.
  final List<String> rang = [];
}

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review44');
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

  const long = Timeout(Duration(minutes: 30));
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

  /// [op], its error as its answer.
  Future<Object> outcome(Future<Object?> Function() op) =>
      op().then<Object>((v) => v ?? 'done', onError: (Object e) => e);

  Future<Object> did(Future<void> Function() op) => outcome(() async {
    await op();
    return 'done';
  });

  Future<List<String>> finish(Client cl, {int times = 3}) async {
    final problems = <String>[];
    for (var i = 0; i < times; i++) {
      try {
        await cl.collect().timeout(const Duration(seconds: 60));
      } on Object catch (e) {
        problems.add('a later collect threw ${e.runtimeType}: $e');
      }
      await settle(cl);
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    return problems;
  }

  /// The events of [p] with their errors, for a failure's reason.
  String told(Phone p) => [
    for (final e in p.log)
      [
        '${e['event']}',
        if (e['label'] != null) ' [label ${e['label']}]',
        if (e['error'] != null) ' (${e['error']})',
      ].join(),
  ].join(', ');

  int shownTo(Client cl, Uint8List id, String text) => cl
      .messages(id, limit: 100000)
      .where((m) => !m.outgoing && m.text == text)
      .length;

  /// Waits up to [most] for [when]; how long it took, null if it never was.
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

  Future<void> removeDevice(Uri base, String id) async {
    final r = await http.delete(base.resolve('Device/$id'));
    expect(r.statusCode, anyOf(200, 204), reason: 'the harness');
  }

  /// Dana and Bob in one chat, a message each way read.
  Future<(RPhone, RPhone, Conversation)> pair({
    Uri? base,
    Duration retry = quiet,
    Duration peerRetry = quiet,
    bool outboxFails = false,
  }) async {
    final d = phone('dana-phone', base: base, retry: retry)
      ..outboxFails = outboxFails;
    final b = phone('bob-phone', base: base, retry: peerRetry);
    final dana = await d.start();
    final bob = await b.start();
    final c = await dana.open(b.name);
    await bob.collect();
    await dana.send(c, 'one');
    await bob.collect();
    await bob.send(bob.keys.conversations().single, 'zero');
    for (var i = 0; i < 3; i++) {
      await dana.collect();
      await settle(dana);
      await bob.collect();
      await settle(bob);
    }
    expect(
      [b.got, d.got],
      [
        ['one'],
        ['zero'],
      ],
      reason: 'the harness',
    );
    return (d, b, c);
  }

  /// [one] with nothing failing (null), which says how many steps there
  /// are, then once for each step, six at a time, each on its own server.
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

  /// Dana's key change reaches the server and her phone loses it: she must
  /// rejoin. (Review 34's.)
  Future<void> breakStep(Phone d, Conversation c) async {
    d.wire.loseNextPostAnswer = true;
    await expectLater(d.client!.refreshKeys(c), throwsA(isA<MailboxError>()));
    await d.realKeys.conversation(c.id).discard();
  }

  /// A third phone joins [id] from what anyone can read on the server (RFC
  /// 9420 section 12.4.3.2) and posts its commit. (Review 43's.)
  Future<void> gatecrash(Phone m, Uint8List id, Client peer) async {
    Envelope? newest;
    var epoch = BigInt.zero;
    while (true) {
      final next = await m.client!.mailbox.commitAfter(id, epoch);
      if (next == null) {
        break;
      }
      newest = next;
      epoch += BigInt.one;
    }
    final r = await m.realKeys.rejoin(
      Snapshot(groupInfo: newest!.extra[0]),
      id: id,
      trusted: [peer.keys.identity.publicKey],
    );
    expect(
      await m.client!.mailbox.sendCommit(
        to: [peer.device],
        conversation: id,
        epoch: epoch + BigInt.one,
        commit: r.commit,
        groupInfo: (await r.conversation.snapshot()).groupInfo,
      ),
      isTrue,
      reason: 'the harness',
    );
  }

  // The plan, forty-third fresh review, 3: "the phone sends what waits again
  // on its own, as it does a tick".
  group('what waits is sent again on its own', () {
    for (final boot in [3, 4]) {
      test('A1 (${boot == 3 ? 'only the app' : 'the phone itself'} was '
          'restarted) her app starts with no link and she writes; then the '
          'link is back and nobody touches anything: Bob has it within '
          '10 s', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await b.client!.listen();
        d
          ..boot = boot
          ..startsOffline = true;
        final dana = await d.restart();
        expect(
          await outcome(() => dana.send(dana.keys.conversation(c.id), 'two')),
          isA<MailboxError>(),
          reason: 'the harness',
        );
        await Future<void>.delayed(const Duration(seconds: 1));
        d.wire.failAll = false;
        final took = await until(() => b.got.contains('two'));
        expect(
          [took != null, dana.unsent(c.id).length],
          [true, 0],
          reason: 'dana: ${told(d)}',
        );
      });
    }

    for (final MapEntry(:key, :value) in {
      'each store call of the send fails once': storeFault(isStoreCall),
      'each history call of the send fails once after its work':
          historyFailsAfterWriting(),
      'each request of the send fails once': wireFault(loseAnswer: false),
      'each answer of the send is lost': wireFault(loseAnswer: true),
    }.entries) {
      for (final state in [
        'in step',
        "after Bob's key change",
        'when she must rejoin',
      ]) {
        test('A2 ($key; $state) and nobody touches her phone after: Bob has '
            'it within 8 s, once, unless the send said it was never '
            'kept', () async {
          final bad = <String>[];
          final n = await eachStep((at, s) async {
            final (d, b, c) = await pair(
              base: s.base,
              retry: quick,
              peerRetry: quick,
            );
            final bob = b.client!;
            if (state.startsWith('after')) {
              await bob.refreshKeys(bob.keys.conversation(c.id));
            } else if (state.startsWith('when')) {
              await breakStep(d, c);
            }
            await bob.listen();
            await bob.collect();
            d.log.clear();
            final f = await value(d, at, () => d.client!.send(c, 'two'));
            final kept =
                d.client!.unsent(c.id).isNotEmpty ||
                d.client!.messages(c.id).any((m) => m.text == 'two');
            final took = await until(
              () => b.got.contains('two'),
              most: Duration(seconds: kept ? 8 : 1),
            );
            final times = b.got.where((t) => t == 'two').length;
            if (kept ? took == null || times != 1 : f.threw is! KeysError) {
              bad.add(
                'at $at (${f.hit}; threw ${f.threw}): Bob has it $times '
                'times, unsent ${d.client!.unsent(c.id).length}\n'
                '    dana: ${told(d)}',
              );
            }
            await end([d, b]);
            return f.seen;
          });
          // ignore: avoid_print
          print('A2 $key, $state: $n steps, ${bad.length} bad');
          expect(bad, isEmpty, reason: bad.join('\n'));
        }, timeout: long);
      }
    }

    test('A3 the link fails one send, and her history fails once as the '
        'phone sends again on its own: Bob has it within 10 s', () async {
      final bad = <String>[];
      for (var at = 0; at < 12; at++) {
        final s = await TestServer.start();
        servers.add(s);
        final (d, b, c) = await pair(
          base: s.base,
          retry: quick,
          peerRetry: quick,
          outboxFails: true,
        );
        await b.client!.listen();
        d.wire.failOtherPosts = true;
        final gave = await outcome(() => d.client!.send(c, 'two'));
        expect(gave, isA<MailboxError>(), reason: 'the harness');
        d.wire.failOtherPosts = false;
        var seen = 0;
        String? hit;
        d.faults.on = (call, inv) {
          if (seen++ == at) {
            hit = call;
            throw KeysError('the store failed once at $call');
          }
        };
        if (await until(() => b.got.contains('two')) == null) {
          bad.add('at $at ($hit): ${told(d)}');
        }
        d.faults.on = null;
        await end([d, b]);
      }
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);

    test('A4 a message to Bob, whose Device the server no longer knows, has '
        'been tried for long; one to Carol then fails once. "each wait '
        'twice the last", from collectRetry: hers was tried once, so it is '
        "not held back by Bob's (within 2 s at a 200 ms retry)", () async {
      final (d, b, c) = await pair(retry: quick);
      final cp = phone('carol-phone', retry: quick);
      final carol = await cp.start();
      final cc = await d.client!.open(cp.name);
      await carol.collect();
      await carol.listen();
      await removeDevice(server.base, b.client!.device);
      await outcome(() => d.client!.send(c, 'to Bob'));
      await Future<void>.delayed(const Duration(seconds: 14));
      final tries = d.count('resend-failed');
      await until(() => d.count('resend-failed') > tries);
      d.wire.failOtherPosts = true;
      await outcome(() => d.client!.send(cc, 'to Carol'));
      d.wire.failOtherPosts = false;
      final took = await until(
        () => cp.got.contains('to Carol'),
        most: const Duration(seconds: 15),
      );
      // ignore: avoid_print
      print('A4: $tries tries for Bob in 14 s; Carol after $took');
      expect(took, isNotNull, reason: told(d));
      expect(took! < const Duration(seconds: 2), isTrue, reason: '$took');
    });

    test('A5 five messages written with no link go again over one that '
        'drops a third of its requests. The comment in Client._resendNow: '
        '"what was written after it waits behind it": Bob gets each once, '
        'in the order written', () async {
      final bad = <String>[];
      for (var seed = 0; seed < 8; seed++) {
        final s = await TestServer.start();
        servers.add(s);
        final (d, b, c) = await pair(
          base: s.base,
          retry: quick,
          peerRetry: quick,
        );
        await b.client!.listen();
        d.wire.failAll = true;
        for (var i = 0; i < 5; i++) {
          await outcome(() => d.client!.send(c, 'm$i'));
        }
        final rng = Random(seed);
        d.wire
          ..gate = (_, _) async {
            if (rng.nextInt(3) == 0) {
              throw http.ClientException('dropped');
            }
          }
          ..failAll = false;
        await until(
          () => b.got.length >= 6,
          most: const Duration(seconds: 20),
        );
        d.wire.gate = null;
        await finish(d.client!);
        await finish(b.client!);
        if (b.got.join(',') != 'one,m0,m1,m2,m3,m4') {
          bad.add('seed $seed: ${b.got}\n  ${told(d)}');
        }
        await end([d, b]);
      }
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);

    test('A6 the tries stop at close, and for a message given up on; a '
        'phone with nothing left to send asks for nothing', () async {
      final (d, b, c) = await pair(retry: quick);
      await removeDevice(server.base, b.client!.device);
      final dana = d.client!;
      await outcome(() => dana.send(c, 'two'));
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(d.count('resend-failed'), greaterThan(0), reason: told(d));
      await until(() => !dana.unsent(c.id).isNotEmpty, most: quick);
      for (var i = 0; i < 50; i++) {
        if (await dana.discard(dana.unsent(c.id).single)) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(dana.unsent(c.id), isEmpty, reason: 'the harness');
      await Future<void>.delayed(const Duration(seconds: 4));
      final at = d.wire.requests;
      await Future<void>.delayed(const Duration(seconds: 7));
      expect(d.wire.requests, at, reason: 'nothing waits: ${told(d)}');
      await outcome(() => dana.send(c, 'three'));
      await dana.close();
      final closed = d.wire.requests;
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(d.wire.requests, closed, reason: 'after close');
    });

    test('A7 her sign-in is refused as she sends, and as the phone sends '
        'again on its own. Client._refused: "no more retries ... until the '
        'person is let in again"; "cleared by resume": nothing is asked for '
        'meanwhile, and after resume Bob has both with nobody '
        'tapping', () async {
      final b = phone('bob-phone', retry: quick);
      await b.start();
      final d = TokenPhone(
        'dana-phone',
        Directory('${tmp.path}/token')..createSync(),
        server.base,
      )..retry = quick;
      phones.add(d);
      final dana = await d.start();
      final c = await dana.open(b.name);
      await finish(b.client!);
      await b.client!.listen();
      for (final t in ['two', 'three']) {
        if (t == 'two') {
          d.refused = true;
        } else {
          d.wire.failOtherPosts = true;
        }
        await outcome(() => dana.send(c, t));
        d.refused = true;
        d.wire.failOtherPosts = false;
        await until(() => dana.signInRefused);
        expect(dana.signInRefused, isTrue, reason: told(d));
        await Future<void>.delayed(const Duration(milliseconds: 300));
        final asked = d.asked;
        await Future<void>.delayed(const Duration(seconds: 2));
        expect(d.asked, asked, reason: 'asked while signed out');
        d.refused = false;
        await dana.resume();
        await until(() => b.got.contains(t));
      }
      expect(b.got, ['two', 'three'], reason: told(d));
    });

    test('A8 random: messages delivered by the app, by the timer, given up '
        'and delivered again at once over a link that drops: each is '
        "Bob's once, or was given up and is not", () async {
      final bad = <String>[];
      for (var seed = 0; seed < 10; seed++) {
        final s = await TestServer.start();
        servers.add(s);
        final (d, b, c) = await pair(
          base: s.base,
          retry: const Duration(milliseconds: 20),
          peerRetry: quick,
        );
        final dana = d.client!;
        final rng = Random(seed);
        final gone = <String>{};
        d.wire.gate = (what, code) async {
          await Future<void>.delayed(Duration(milliseconds: rng.nextInt(10)));
          if (code == Label.message.code && rng.nextInt(3) == 0) {
            throw http.ClientException('dropped before it left');
          }
        };
        await Future.wait([
          for (var i = 0; i < 25; i++)
            () async {
              await Future<void>.delayed(
                Duration(milliseconds: rng.nextInt(600)),
              );
              final o = await dana.prepare(c, 'm$i');
              for (var j = 0; j < 1 + rng.nextInt(4); j++) {
                await did(() => dana.deliver(o));
                await Future<void>.delayed(
                  Duration(milliseconds: rng.nextInt(40)),
                );
                if (rng.nextInt(4) == 0) {
                  for (final u in dana.unsent(c.id)) {
                    if (u.text == 'm$i' && await dana.discard(u)) {
                      gone.add(u.text);
                    }
                  }
                }
              }
            }(),
        ]);
        d.wire.gate = null;
        await finish(dana);
        await finish(b.client!);
        for (var i = 0; i < 25; i++) {
          final n = b.got.where((t) => t == 'm$i').length;
          final mine = dana
              .messages(c.id, limit: 1000)
              .where((m) => m.text == 'm$i')
              .length;
          final want = gone.contains('m$i') ? 0 : 1;
          if (n != want || mine != want) {
            bad.add('seed $seed m$i: Bob $n, hers $mine, wanted $want');
          }
        }
        // ignore: avoid_print
        print('A8 seed $seed: ${gone.length} given up');
        await end([d, b]);
      }
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);
  });

  group('giving up on a message Bob has', () {
    for (final ticked in [false, true]) {
      test('G2 (${ticked ? "Bob's delivered tick has come" : 'no tick yet'}) '
          "the send's answer was lost, so it is shown not sent, and the "
          'person gives up on it. Client.discard: "Removes an unsent '
          'message"; the plan (forty-second, 8): it must not answer '
          '"removed" for a message already sent', () async {
        final (d, b, c) = await pair();
        final dana = d.client!;
        d.wire
          ..loseNextPostAnswer = true
          ..failPostsAfterLoss = true;
        await outcome(() => dana.send(c, 'two'));
        await finish(b.client!);
        expect(b.got, ['one', 'two'], reason: 'the harness');
        if (ticked) {
          final ticks = <int>[];
          dana.ticks.listen((t) => ticks.add(t.status));
          await finish(dana, times: 1);
          expect(ticks, [1], reason: 'the harness: ${told(d)}');
        }
        final gave = await dana.discard(dana.unsent(c.id).single);
        d.wire.failPosts = false;
        await finish(dana);
        final hers = dana.messages(c.id).where((m) => m.text == 'two').length;
        expect([gave, hers], [false, 1], reason: told(d));
      });
    }
  });

  group('a collect that fails is tried again', () {
    test("B1 a wake-up comes while the app's own collect runs, and the "
        'round the collect then goes for it fails once. Client._collectNow: '
        '"a collect that throws ... goes again on the retry timer, as one '
        'that breaks off does" (seventeenth): Bob reads the message within '
        '5 s', () async {
      final (d, b, c) = await pair(peerRetry: quick);
      final bob = b.client!;
      await bob.listen();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final release = b.wire.holdNextCollectAnswer();
      final own = outcome(bob.collect);
      await until(() => b.wire.collectAnswersHeld == 1);
      await d.client!.send(c, 'two');
      // The ping comes and is folded into the collect.
      await Future<void>.delayed(const Duration(milliseconds: 700));
      b.wire.failCollectReads = 1;
      release();
      final gave = await own;
      expect(b.wire.failCollectReads, 0, reason: 'the harness: gave $gave');
      final took = await until(
        () => b.got.contains('two'),
        most: const Duration(seconds: 5),
      );
      expect(took, isNotNull, reason: 'collect gave $gave\n${told(b)}');
    });

    test("B2 Dana's chat with Bob can never be rejoined (a third phone's "
        'commit, as B2 of the forty-third), and has been tried for long. '
        'Carol writes and one read of the collect it wakes fails. '
        'Client.collectRetry, "How long after a failed collect a listening '
        'client tries again", 200 ms here: Dana reads Carol within '
        '2 s', () async {
      final (d, b, c) = await pair(retry: quick);
      final cp = phone('carol-phone');
      final carol = await cp.start();
      final cc = await carol.open(d.name);
      await finish(d.client!);
      final m = phone('mallory-phone');
      await m.start();
      await breakStep(d, c);
      await b.client!.collect();
      var offers = 0;
      d.wire.gate = (w, code) async {
        if (code == Label.commit.code && offers++ == 1) {
          await gatecrash(m, c.id, d.client!);
        }
      };
      await outcome(d.client!.collect);
      d.wire.gate = null;
      await d.client!.listen();
      await Future<void>.delayed(const Duration(seconds: 14));
      final before = d.count('rejoin-refused');
      expect(before, greaterThan(0), reason: 'the harness: ${told(d)}');
      // Just after one of the spaced tries.
      await until(() => d.count('rejoin-refused') > before);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      d.wire.failCollectReads = 1;
      await carol.send(cc, 'from Carol');
      final took = await until(
        () => d.got.contains('from Carol'),
        most: const Duration(seconds: 15),
      );
      // ignore: avoid_print
      print('B2: Dana read Carol after $took');
      expect(took, isNotNull, reason: told(d));
      expect(took! < const Duration(seconds: 2), isTrue, reason: '$took');
    });
  });

  group("this phone's Device", () {
    test('C1 the server answers 404 once for the Device it holds: the phone '
        'keeps its id, its chat and its wake-ups, and nothing is lost or '
        'shown twice', () async {
      final (d, b, c) = await pair(peerRetry: quick);
      final bob = b.client!;
      final was = bob.device;
      await bob.listen();
      b.w.missing = 1;
      await bob.collect();
      await d.client!.send(c, 'two');
      await until(() => b.got.contains('two'));
      await Future<void>.delayed(const Duration(seconds: 1));
      await d.client!.send(c, 'three');
      await until(() => b.got.contains('three'));
      expect(
        [bob.device, b.got, b.told],
        [
          was,
          ['one', 'two', 'three'],
          isEmpty,
        ],
        reason: told(b),
      );
    });

    test('C2 the server goes on answering 404 for a Device it finds by its '
        'name (a route or a right that is wrong). The plan (forty-third): '
        'tries that go on failing "are now spaced": the phone does not ask '
        'without a pause, nor publish key packages without '
        'end', () async {
      final (d, b, c) = await pair(peerRetry: quick);
      final bob = b.client!;
      b.w.missing = 1 << 30;
      b.wire.requests = 0;
      final running = outcome(bob.collect);
      await Future<void>.delayed(const Duration(seconds: 5));
      final asked = b.wire.requests;
      b.w.missing = 0;
      await running;
      final packages = b.count('key-packages-published');
      // ignore: avoid_print
      print('C2: $asked requests in 5 s, key packages published $packages x5');
      await d.client!.send(c, 'two');
      await finish(bob);
      expect(b.got, ['one', 'two'], reason: 'the harness');
      // Twenty-five rounds 200 ms apart, with room.
      expect(asked, lessThan(500));
      expect(packages, lessThan(30));
    });

    test('C3 the read of her own Device hangs (one lost request) while she '
        'listens. Client._collectNow has it "Beside the collect, not before '
        'it": what Bob writes meanwhile she reads within 5 s, not at the '
        "request's timeout (30 s)", () async {
      final (d, b, c) = await pair(retry: quick);
      await d.client!.listen();
      final hold = Completer<void>();
      d.w.hold = hold.future;
      unawaited(outcome(d.client!.collect));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      d.w.hold = null;
      await b.client!.send(b.client!.keys.conversation(c.id), 'two');
      final took = await until(
        () => d.got.contains('two'),
        most: const Duration(seconds: 5),
      );
      final after = took ?? 'not within 5 s';
      hold.complete();
      await until(() => d.got.contains('two'));
      expect(after, isA<Duration>(), reason: told(d));
    });

    for (final what in [
      'a collect',
      'a send',
      'a call',
      'a key change',
      'Start chat',
      'listen',
      'close',
    ]) {
      for (final who in ['hers', "Bob's"]) {
        test('C4 ($what; $who) at each request of it the Device is removed '
            'from the server and a collect begins beside it. The plan '
            '(thirty-ninth; forty-third, 7): registered again, one chat, '
            'each message once, woken under the new id', () async {
          final bad = <String>[];
          final n = await eachStep((at, s) async {
            final fresh = what == 'Start chat';
            final RPhone d;
            final RPhone b;
            if (fresh) {
              d = phone('dana-phone', base: s.base, retry: quick);
              b = phone('bob-phone', base: s.base, retry: quick);
              await d.start();
              await b.start();
            } else {
              final (d0, b0, _) = await pair(
                base: s.base,
                retry: quick,
                peerRetry: quick,
              );
              d = d0;
              b = b0;
            }
            final id = pairChatId(
              d.realKeys.identity.publicKey,
              b.realKeys.identity.publicKey,
              0,
            );
            if (what == 'a collect') {
              final bob = b.client!;
              await bob.send(bob.keys.conversation(id), 'waiting');
            }
            await b.client!.listen();
            if (what != 'listen') {
              await d.client!.listen();
            }
            await Future<void>.delayed(const Duration(milliseconds: 300));
            final x = who == 'hers' ? d : b;
            var seen = 0;
            String? hit;
            Future<Object>? beside;
            d.wire.gate = (w, _) async {
              if (hit == null && seen++ == at) {
                hit = w;
                await removeDevice(s.base, x.client!.device);
                beside = outcome(x.client!.collect);
                await beside!.timeout(
                  const Duration(seconds: 1),
                  onTimeout: () => 'running',
                );
              }
            };
            final dana = d.client!;
            final gave = await outcome(() async {
              final c = fresh ? null : dana.keys.conversation(id);
              switch (what) {
                case 'a collect':
                  await dana.collect();
                case 'a send':
                  await dana.send(c!, 'two');
                case 'a call':
                  await dana.sendCall(c!, 'ring');
                case 'a key change':
                  await dana.refreshKeys(c!);
                case 'Start chat':
                  await dana.open(b.name);
                case 'listen':
                  await dana.listen();
                case 'close':
                  await dana.collect();
                  await dana.close();
              }
              return 'done';
            }).timeout(const Duration(seconds: 40), onTimeout: () => 'hung');
            d.wire.gate = null;
            await beside;
            if (what == 'close') {
              await d.restart();
              await d.client!.listen();
            }
            final problems = <String>[if (gave == 'hung') 'hung'];
            await finish(d.client!, times: 2);
            await finish(b.client!, times: 2);
            for (final (p, q) in [(d, b), (b, d)]) {
              final r = await outcome(() => p.client!.open(q.name));
              if (r is! Conversation) {
                problems.add('${p.name} cannot open: $r');
              } else if (conversationKey(r.id) != conversationKey(id)) {
                problems.add('${p.name} has another chat');
              }
            }
            // Listening as it asked to: woken, nobody collects.
            await Future<void>.delayed(const Duration(milliseconds: 700));
            final later = {
              d: 'from Dana',
              b: 'from Bob',
            };
            for (final MapEntry(key: p, value: t) in later.entries) {
              final r = await outcome(
                () => p.client!.send(p.client!.keys.conversation(id), t),
              );
              if (r is! Uint8List) {
                problems.add('${p.name} cannot send: $r');
              }
            }
            final woken = await until(
              () => b.got.contains('from Dana') && d.got.contains('from Bob'),
              most: const Duration(seconds: 8),
            );
            if (woken == null) {
              problems.add('not woken');
            }
            await finish(d.client!, times: 1);
            await finish(b.client!, times: 1);
            final want = {
              d: [
                if (!fresh) 'zero',
                if (what == 'a collect') 'waiting',
                'from Bob',
              ],
              b: [
                if (!fresh) 'one',
                if (what == 'a send') 'two',
                'from Dana',
              ],
            };
            for (final MapEntry(key: p, value: w) in want.entries) {
              if (p.got.join(',') != w.join(',') || p.told.isNotEmpty) {
                problems.add('${p.name} got ${p.got}, rows ${p.told}');
              }
              if (p.client!.unsent(id).isNotEmpty) {
                problems.add('${p.name} has unsent messages');
              }
              if (p.realKeys.conversations().length != 1) {
                problems.add('${p.name} holds more than one chat');
              }
            }
            if (what == 'a call' && gave == 'done' && b.rang.length != 1) {
              problems.add('the call rang ${b.rang.length} times');
            }
            if (problems.isNotEmpty) {
              bad.add(
                'at $at ($hit; gave $gave): ${problems.join('; ')}\n'
                '    dana: ${told(d)}\n    bob: ${told(b)}',
              );
            }
            await end([d, b]);
            return seen;
          });
          // ignore: avoid_print
          print('C4 $what, $who: $n steps, ${bad.length} bad');
          expect(bad, isEmpty, reason: bad.join('\n'));
        }, timeout: long);
      }
    }

    test("C6 Bob's Device is removed while his app is open and listening and "
        'nobody touches it. Dana writes, and her phone goes on trying. The '
        'plan (forty-third, 7): "A Device removed while the app ran was not '
        'noticed"; every collect looks, and no wake-up can start one now: '
        'he reads it within 15 s', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      b.deviceCheck = const Duration(seconds: 2);
      await b.restart();
      await b.client!.listen();
      await removeDevice(server.base, b.client!.device);
      await outcome(() => d.client!.send(c, 'two'));
      final took = await until(
        () => b.got.contains('two'),
        most: const Duration(seconds: 15),
      );
      expect(
        took,
        isNotNull,
        reason:
            'unsent at Dana: ${d.client!.unsent(c.id).length}; '
            'bob: ${told(b)}',
      );
    });

    for (final MapEntry(:key, :value) in {
      'each request fails once': wireFault(loseAnswer: false),
      'each answer is lost': wireFault(loseAnswer: true),
      'each store call fails once': storeFault(isStoreCall),
      'the app dies at each store call': storeFault(isStoreCall, kill: true),
      'the app dies with each answer lost': wireFault(
        loseAnswer: true,
        kill: true,
      ),
    }.entries) {
      test("C5 ($key) in the collect that finds Bob's Device gone, a "
          'message waiting for the old id. "what waits for an id this phone '
          'had is looked for after a restart too": he reads it once, and '
          'what Dana writes next', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          await d.client!.send(c, 'two');
          await removeDevice(s.base, b.client!.device);
          final f = await value(b, at, b.client!.collect);
          if (b.faults.dead) {
            await b.restart();
          }
          final problems = await finish(b.client!);
          final sent = await outcome(() => d.client!.send(c, 'three'));
          await finish(d.client!);
          await finish(b.client!);
          for (final t in ['two', 'three']) {
            if (shownTo(b.client!, c.id, t) != 1 ||
                b.got.where((x) => x == t).length > 1) {
              problems.add('$t shown ${shownTo(b.client!, c.id, t)} times');
            }
          }
          if (!b.faults.dead && !key.contains('dies') && b.got.length != 3) {
            problems.add('handed on ${b.got}');
          }
          if (b.told.isNotEmpty || problems.isNotEmpty) {
            bad.add(
              'at $at (${f.hit}; ${f.threw}): $problems, rows ${b.told}, '
              'send gave $sent\n    bob: ${told(b)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('C5 $key: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('a row from a Device since removed', () {
    test("K1 a blob of Bob and Carol's chat is posted to Alice, in the name of "
        "Bob's Device since removed, twice. She is not in "
        'it. The plan (forty-first, 2; forty-second, 9): a row stands '
        'for the chat of this phone and the sender only: none', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final cp = phone('carol-phone');
      final alice = await a.start();
      final bob = await b.start();
      final carol = await cp.start();
      final c = await bob.open(cp.name);
      await finish(carol);
      await bob.send(c, 'to Carol');
      final was = bob.device;
      await removeDevice(server.base, was);
      await finish(bob);
      expect(bob.device, isNot(was), reason: 'the harness');
      final blob = (await carol.mailbox.collect()).singleWhere(
        (e) => e.label == Label.message,
      );
      for (final data in [blob.bytes, blob.bytes]) {
        final r = await http.post(
          server.base.resolve('Communication'),
          headers: {'content-type': 'application/fhir+json'},
          body: jsonEncode({
            'resourceType': 'Communication',
            'status': 'in-progress',
            'category': [
              {
                'coding': [
                  {'system': labelSystem, 'code': Label.message.code},
                ],
              },
            ],
            'sender': {'reference': 'Device/$was'},
            'recipient': [
              {'reference': 'Device/${alice.device}'},
            ],
            'payload': [
              {
                'contentAttachment': {
                  'contentType': mlsMediaType,
                  'data': base64.encode(data),
                },
              },
            ],
          }),
        );
        expect(r.statusCode, 201, reason: 'the harness: ${r.body}');
      }
      final problems = await finish(alice);
      await finish(carol);
      expect(
        [a.told, problems, cp.got],
        [
          isEmpty,
          isEmpty,
          ['to Carol'],
        ],
        reason: told(a),
      );
    });
  });

  // FHIR R4B search.html, "Escaping Search Parameters" (quoted at
  // Mailbox._token); and a name is whatever the person gives.
  group('names', () {
    for (final (what, name, near) in [
      ('a backslash', r'ward\3', 'ward3'),
      ('a backslash at the end', r'ward 3\', 'ward 3'),
      ('a backslash before a comma', r'a\,b', 'a,b'),
      ('a dollar', r'Grace$', 'Grace'),
      ('every one of them', r'\$,|\\||$$,,', r'\$'),
      ('an = and an &', 'a=b&_count=0', 'a'),
      ('a percent', 'Grace%2C', 'Grace,'),
      ('a plus', 'a+b', 'a b'),
      ('a quote and a hash', '"Grace"#1;', 'Grace'),
      ('emoji', '👩🏾‍⚕️ Grace', 'Grace'),
      ('a composed accent', 'Jos\u00e9', 'Jose\u0301'),
      ('a line break', 'Grace\nNambi', 'Grace Nambi'),
      ('a tab', 'Grace\tNambi', 'Grace Nambi'),
      ('two spaces', 'Grace  Nambi', 'Grace Nambi'),
      ('a blank first', ' Grace', 'Grace'),
      ('a blank last', 'Grace ', 'Grace'),
      ('the system before it', '$deviceNameSystem|Grace', 'Grace'),
      // The test's file vault puts the name in a file's name: no longer.
      ('150 letters', 'e' * 150, 'e' * 149),
    ]) {
      test('D1 ($what) a phone so named and one named nearly so: two '
          'Devices, each found by its name and sent its own '
          'message', () async {
        final n = phone(near);
        final g = phone(name);
        final b = phone('bob-phone');
        final nn = await n.start();
        final gn = await g.start();
        final bob = await b.start();
        expect([nn.registered, gn.registered], [true, true], reason: told(g));
        expect(gn.device, isNot(nn.device));
        await bob.send(await bob.open(name), 'for $what');
        await bob.send(await bob.open(near), 'for the near one');
        await finish(gn);
        await finish(nn);
        expect(
          [g.got, n.got],
          [
            ['for $what'],
            ['for the near one'],
          ],
          reason: 'bob: ${told(b)}',
        );
        // And finds itself again.
        final was = gn.device;
        expect((await g.restart()).device, was);
      });
    }

    test('D3 what the server answers for a name with a dollar or a '
        'backslash, escaped as search.html has it, and the Devices there '
        'are after three starts of one phone', () async {
      final bad = <String>[];
      for (final (name, escaped) in [
        (r'Grace$', r'Grace\$'),
        (r'ward\3', r'ward\\3'),
        ('a,b', r'a\,b'),
        ('a|b', r'a\|b'),
      ]) {
        final g = phone(name);
        final ids = {(await g.start()).device};
        for (var i = 0; i < 2; i++) {
          ids.add((await g.restart()).device);
        }
        Future<int> found(String v) async {
          final r = await http.get(
            server.base
                .resolve('Device')
                .replace(
                  queryParameters: {'identifier': '$deviceNameSystem|$v'},
                ),
          );
          final b = jsonDecode(r.body) as Map<String, dynamic>;
          return (b['entry'] as List<dynamic>? ?? const []).length;
        }

        final n = (await found(escaped), await found(name));
        // ignore: avoid_print
        print('D3 $name: escaped finds ${n.$1}, as it is ${n.$2}; $ids');
        if (n.$1 != 1 || ids.length != 1) {
          bad.add('$name: found ${n.$1} escaped, ${ids.length} Devices');
        }
      }
      expect(bad, isEmpty, reason: bad.join('\n'));
    });

    test('D4 a phone named "Grace " (a blank typed after it) registers after '
        'one named "Grace" who is in a chat with Bob. As H2 of the '
        'forty-third: Grace reads what Bob writes her', () async {
      final n = phone('Grace');
      final g = phone('Grace ');
      final b = phone('bob-phone');
      final grace = await n.start();
      final bob = await b.start();
      final c = await bob.open(n.name);
      await finish(grace);
      final other = await g.start();
      await bob.send(c, 'for you');
      await finish(other);
      await finish(grace);
      expect(
        shownTo(grace, c.id, 'for you') + rows(grace, c).length,
        1,
        reason:
            'Devices ${grace.device}, ${other.device}\nthe other: ${told(g)}',
      );
    });

    test('D2 an empty name, and one only of blanks: a Device of its own or '
        "refused, never another phone's", () async {
      final n = phone('Nambi');
      final nn = await n.start();
      for (final name in ['', ' ', '\n']) {
        final g = phone(name);
        final gave = await outcome(g.start);
        // ignore: avoid_print
        print('D2 "$name": $gave, ${told(g)}');
        if (gave is Client && gave.registered) {
          expect(gave.device, isNot(nn.device), reason: 'named "$name"');
        }
      }
    });
  });

  group('a chat given up for its invitation', () {
    for (final how in ['a call', 'a key change', 'a message']) {
      test("E1 ($how, tapped twice) Alice's first join was cut short and "
          "Bob's invitation waits. The plan (forty-third, 8): the app gets "
          '"not joined yet", not "a key store error": both times', () async {
        final a = phone('alice-phone')..inviteWait = const Duration(seconds: 1);
        final b = phone('bob-phone');
        await a.start();
        final bob = await b.start();
        b.wire.failOtherPosts = true;
        final cb = await bob.open(a.name);
        a.faults.on = (call, inv) {
          if (call == 'k:conversation') {
            a.wire.failCommitReads = true;
          }
        };
        final cut = await outcome(() => a.client!.open(b.name));
        a.faults.on = null;
        a.wire.failCommitReads = false;
        expect(cut, isA<MailboxError>(), reason: 'the harness');
        b.wire.failOtherPosts = false;
        await bob.send(cb, 'first');
        final alice = await a.restart();
        final c = alice.keys.conversation(cb.id);
        Future<Object> tap(String t) => did(() async {
          if (how == 'a call') {
            await alice.sendCall(c, t);
          } else if (how == 'a key change') {
            await alice.refreshKeys(c);
          } else {
            await alice.send(c, t);
          }
        });
        final one = await tap('1');
        final two = await tap('2');
        await finish(alice);
        await finish(bob);
        expect(a.got, ['first'], reason: told(a));
        if (how == 'a message') {
          expect(b.got, ['1', '2'], reason: told(a));
        }
        expect(
          [one, two],
          everyElement(anyOf('done', isA<MailboxError>())),
          reason: 'gave $one, then $two\n${told(a)}',
        );
      });
    }
  });

  group('a key change', () {
    for (final MapEntry(:key, :value) in {
      'each store call fails once': storeFault(isStoreCall),
      'each history call fails after its work': historyFailsAfterWriting(),
      'each request fails once': wireFault(loseAnswer: false),
      'each answer is lost': wireFault(loseAnswer: true),
    }.entries) {
      for (final behind in [false, true]) {
        test('F1 ($key${behind ? ", Bob's own change and message waiting" : ''}'
            ') in refreshKeys. Client.refreshKeys: "If the offer fails it is '
            'kept and offered again": the next one is made, and a message '
            'each way is read once, no row', () async {
          final bad = <String>[];
          final n = await eachStep((at, s) async {
            final (d, b, c) = await pair(base: s.base);
            final bob = b.client!;
            final bc = bob.keys.conversation(c.id);
            if (behind) {
              await bob.send(bc, 'early');
              await bob.refreshKeys(bc);
            }
            final f = await value(d, at, () => d.client!.refreshKeys(c));
            final again = await did(() => d.client!.refreshKeys(c));
            final s1 = await outcome(() => d.client!.send(c, 'two'));
            await finish(bob);
            final s2 = await outcome(() => bob.send(bc, 'back'));
            await finish(d.client!);
            await finish(bob);
            final ok =
                again == 'done' &&
                b.got.join(',') == 'one,two' &&
                d.got.join(',') == 'zero,${behind ? 'early,' : ''}back' &&
                b.told.isEmpty &&
                d.told.isEmpty;
            if (!ok) {
              bad.add(
                'at $at (${f.hit}; ${f.threw}): the next gave $again, sends '
                '$s1, $s2; Bob ${b.got} ${b.told}, Dana ${d.got} ${d.told}\n'
                '    dana: ${told(d)}\n    bob: ${told(b)}',
              );
            }
            await end([d, b]);
            return f.seen;
          });
          // ignore: avoid_print
          print('F1 $key $behind: $n steps, ${bad.length} bad');
          expect(bad, isEmpty, reason: bad.join('\n'));
        }, timeout: long);
      }
    }
  });

  group('a key change', () {
    test('F2 the key store fails once, just after it made the change and '
        'before the change is noted. DECISIONS.md D22 (a change each 7 days '
        'or 50 messages); Client._keyChangeIfDue: "a failure is reported, '
        'and the '
        'next send or collect tries again": after a collect the next change '
        'is made, in the same run', () async {
      final (d, b, c) = await pair();
      final dana = d.client!;
      var made = false;
      d.faults.on = (call, inv) {
        if (call == 'c:refreshKeys') {
          made = true;
        } else if (made && call == 'c:epoch') {
          made = false;
          throw const KeysError('the store failed once');
        }
      };
      expect(await did(() => dana.refreshKeys(c)), isA<KeysError>());
      d.faults.on = null;
      await finish(dana);
      final gave = [
        for (var i = 0; i < 2; i++)
          await did(
            () => dana.refreshKeys(c),
          ),
      ];
      await dana.send(c, 'two');
      await finish(b.client!);
      expect(b.got, ['one', 'two'], reason: 'the harness');
      expect(gave, ['done', 'done'], reason: told(d));
    });
  });

  group('closing', () {
    test('G1 each store call of close fails once. Client.close, "Closes '
        'everything": the key store and the history are both closed', () async {
      final bad = <String>[];
      final n = await eachStep((at, s) async {
        final (d, b, _) = await pair(base: s.base);
        final closed = <String>{};
        d.faults.after = closed.add;
        var seen = 0;
        String? hit;
        d.faults.on = (call, inv) {
          if (call == 'k:close') {
            closed.add('k:close asked');
          }
          if (seen++ == at) {
            hit = call;
            throw KeysError('the store failed once at $call');
          }
        };
        final gave = await did(d.client!.close);
        d.faults
          ..on = null
          ..after = null;
        if (hit != 'h:close' && !closed.contains('h:close')) {
          bad.add('at $at ($hit): gave $gave, history left open');
        }
        await end([d, b]);
        return seen;
      });
      // ignore: avoid_print
      print('G1: $n steps, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    });
  });

  group('the stock of key packages', () {
    test('H1 seven people tap Start chat with Bob, one after another, while '
        'his app is open and woken by each. DECISIONS.md: "each device\'s '
        'stock of key packages, so someone can be added"; SPEC.md, Start '
        'chat picks people from the staff list: each gets the chat and Bob '
        'their message', () async {
      final b = phone('bob-phone', retry: quick);
      final bob = await b.start();
      await bob.listen();
      final gave = <Object>[];
      for (var i = 0; i < 7; i++) {
        final p = phone('person-$i');
        final cl = await p.start();
        gave.add(
          await outcome(() async {
            final c = await cl.open(b.name);
            await cl.send(c, 'from $i');
            return 'sent';
          }),
        );
        await until(
          () => b.got.contains('from $i'),
          most: const Duration(seconds: 3),
        );
      }
      expect(
        [gave, b.got],
        [
          everyElement('sent'),
          [for (var i = 0; i < 7; i++) 'from $i'],
        ],
      );
    });
  });

  group('three people', () {
    test('I1 all three tap Start chat with both others at once, each link '
        'with its own delays, and write at once. The plan, "One chat for '
        'two phones": each two have one chat, of the two only, and each '
        'message is read once', () async {
      final bad = <String>[];
      Future<void> round(int seed) async {
        final s = await TestServer.start();
        servers.add(s);
        final rng = Random(seed);
        final three = [
          for (final n in ['alice-phone', 'bob-phone', 'carol-phone'])
            phone(n, base: s.base, retry: quick),
        ];
        for (final p in three) {
          await p.start();
          await p.client!.listen();
          p.wire.gate = (_, _) =>
              Future<void>.delayed(Duration(milliseconds: rng.nextInt(60)));
        }
        final gave = await Future.wait([
          for (final p in three)
            for (final q in three)
              if (p != q)
                outcome(() async {
                  final c = await p.client!.open(q.name);
                  await p.client!.send(c, '${p.name} to ${q.name}');
                  return c;
                }),
        ]);
        final problems = [
          for (final g in gave)
            if (g is! Conversation) '$g',
        ];
        await until(() => three.every((p) => p.got.length >= 2));
        for (final p in three) {
          await finish(p.client!, times: 1);
          final want = {
            for (final q in three)
              if (p != q) '${q.name} to ${p.name}',
          };
          if (p.got.length != 2 || p.got.toSet().length != 2) {
            problems.add('${p.name} got ${p.got}');
          }
          if (!p.got.every(want.contains) || p.told.isNotEmpty) {
            problems.add('${p.name} got ${p.got}, rows ${p.told}');
          }
          final held = p.realKeys.conversations();
          if (held.length != 2) {
            problems.add('${p.name} holds ${held.length}');
          }
          for (final c in held) {
            if ((await c.members()).length != 2) {
              problems.add('${p.name} is in a chat not of two');
            }
          }
        }
        if (problems.isNotEmpty) {
          bad.add(
            'seed $seed: $problems\n'
            '${[for (final p in three) told(p)].join('\n')}',
          );
        }
        await end(three);
        await s.stop();
        servers.remove(s);
      }

      var next = 0;
      // One alone first: openmls is not started twice at once.
      await round(next++);
      await Future.wait([
        for (var w = 0; w < 5; w++)
          () async {
            while (next < 40) {
              await round(next++);
            }
          }(),
      ]);
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);

    for (final kind in [
      'history on disk',
      'the apps killed too',
      "the browser's history (in memory)",
      'an hour ends and is purged',
      'far more failing',
    ]) {
      test('I2 random, $kind: three people open chats, write, call, read, '
          'give up, change keys and collect, woken by the server, while '
          'requests fail, answers are lost, the stores fail and Devices are '
          'removed from the server. Then the link holds. The plan '
          '("Proof"): within 25 s each message is there once or a row stands '
          'for it, nothing waits unsent, no row without a loss, one chat for '
          'each two with nobody else in it, no tick for what is not '
          'there', () async {
        final kills = kind.contains('killed');
        final hard = kind.startsWith('far');
        final purge = kind.contains('purged');
        final bad = <String>[];
        var purged = 0;
        final env = Platform.environment;
        final from = int.parse(env['R44_FROM'] ?? '0');
        final count = int.parse(env['R44_COUNT'] ?? '30');
        Future<void> round(int seed) async {
          final s = await TestServer.start();
          servers.add(s);
          final rng = Random(seed);
          // The phones are given a Date 32 s before an hour's end, and keep
          // messages 25 s: those of the first 7 s go in the purge at the
          // hour's end, in the middle of what follows.
          const limit = Duration(seconds: 25);
          final now = DateTime.now().toUtc();
          final hour = DateTime.utc(now.year, now.month, now.day, now.hour);
          final shift = purge
              ? hour.subtract(const Duration(seconds: 32)).difference(now)
              : Duration.zero;
          final all = [
            for (final n in ['alice-phone', 'bob-phone', 'carol-phone'])
              phone(n, base: s.base, retry: quick)
                ..inviteWait = const Duration(seconds: 1)
                ..shift = shift
                ..inMemory = kind.contains('memory'),
          ];
          final ran = Stopwatch()..start();
          // By sender and receiver.
          final sent = <String>{};
          final gaveUp = <String>{};
          final steps = <String>[];
          void hook(RPhone p) {
            p.wire.gate = (what, code) async {
              final r = rng.nextInt(100);
              if (r < (hard ? 16 : 6)) {
                throw http.ClientException('link down');
              }
              if (r < (hard ? 30 : 10) && what.startsWith('POST')) {
                p.wire.loseNextPostAnswer = true;
              }
              if (r < 50) {
                await Future<void>.delayed(
                  Duration(milliseconds: rng.nextInt(40)),
                );
              }
            };
            p.faults.on = (call, inv) {
              if (call != 'h:close' &&
                  call != 'k:close' &&
                  call != 'k:conversation' &&
                  // A field of the real store's, which cannot fail.
                  call != 'k:identity' &&
                  rng.nextInt(hard ? 120 : 400) == 0) {
                throw KeysError('the store failed at $call');
              }
            };
          }

          for (final p in all) {
            await (purge ? p.start(limit: limit) : p.start());
            await p.client!.listen();
            hook(p);
          }
          Uint8List idOf(Phone p, Phone q) => pairChatId(
            p.realKeys.identity.publicKey,
            q.realKeys.identity.publicKey,
            0,
          );
          Future<void> act(RPhone p, RPhone q, int i) async {
            final cl = p.client!;
            final id = idOf(p, q);
            final has = p.realKeys.conversations().any(
              (c) => conversationKey(c.id) == conversationKey(id),
            );
            final r = rng.nextInt(100);
            final who = '${p.name} ${q.name}';
            Future<Object> timed(Future<Object?> Function() op) =>
                outcome(() => op().timeout(const Duration(seconds: 25)));
            if (!has || r < 10) {
              steps.add('$who opens');
              if (await timed(() => cl.open(q.name)) is TimeoutException) {
                bad.add('seed $seed: an open hung');
              }
              return;
            }
            final c = cl.keys.conversation(id);
            if (r < 56) {
              final t = '$who $i';
              steps.add('$t sent');
              final gave = await timed(() => cl.send(c, t));
              if (gave is! KeysError) {
                sent.add(t);
              }
              if (gave is TimeoutException) {
                bad.add('seed $seed: a send hung');
              }
            } else if (r < 64) {
              steps.add('$who reads');
              await timed(
                () async => cl.markSeen(c, [
                  for (final m in cl.messages(id, limit: 1000))
                    if (!m.outgoing && m.unreadable == 0) m.id,
                ]),
              );
            } else if (r < 71) {
              steps.add('$who changes key');
              await timed(() async {
                await cl.refreshKeys(c);
                return 'ok';
              });
            } else if (r < 77) {
              steps.add('$who calls');
              await timed(() async {
                await cl.sendCall(c, 'ring');
                return 'ok';
              });
            } else if (r < 81) {
              for (final u in cl.unsent(id).take(1)) {
                if (await timed(() => cl.discard(u)) == true) {
                  steps.add('${u.text} given up');
                  gaveUp.add(u.text);
                }
              }
            } else if (r < 88) {
              steps.add('the Device of ${p.name} goes');
              await http.delete(s.base.resolve('Device/${cl.device}'));
            } else if (kills) {
              steps.add('${p.name} dies');
              var left = rng.nextInt(50);
              final failing = p.faults.on!;
              p.faults.on = (call, inv) {
                if (left-- == 0) {
                  p.faults.die(call);
                }
                failing(call, inv);
              };
              await timed(cl.collect);
              await p.restart();
              await timed(() async {
                await p.client!.listen();
                await p.client!.collect();
                return 'ok';
              });
              hook(p);
            } else {
              await timed(cl.collect);
            }
          }

          for (var i = 0; i < 24; i++) {
            final busy = <Future<void>>[];
            for (final p in all) {
              final others = [
                for (final q in all)
                  if (q != p) q,
              ];
              busy.add(act(p, others[rng.nextInt(2)], i));
              if (rng.nextInt(3) == 0) {
                await busy.last;
              }
            }
            await Future.wait(busy);
            if (purge) {
              await Future<void>.delayed(const Duration(milliseconds: 900));
            }
          }
          // The hour has ended, and the purge at it run.
          while (purge && ran.elapsed.inSeconds < 36) {
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
          for (final p in all) {
            p.wire
              ..gate = null
              ..loseNextPostAnswer = false;
            p.faults.on = null;
          }
          for (var n = 0; n < 2; n++) {
            for (final p in all) {
              await outcome(p.client!.collect);
            }
          }
          for (final p in all) {
            for (final q in all) {
              if (p != q) {
                await outcome(
                  () => p.client!
                      .open(q.name)
                      .timeout(const Duration(seconds: 30)),
                );
              }
            }
          }
          for (final p in all) {
            await outcome(p.client!.collect);
          }
          Future<List<String>> look() async {
            final out = <String>[];
            for (final p in all) {
              final held = p.realKeys.conversations();
              if (held.length != 2) {
                out.add('${p.name} holds ${held.length} chats');
              }
              for (final c in held) {
                final n = (await c.members()).length;
                if (n != 2) {
                  out.add('${p.name} is in a chat of $n');
                }
              }
              for (final q in all) {
                if (p == q) {
                  continue;
                }
                final id = idOf(p, q);
                final pre = '${p.name} ${q.name} ';
                final mine = sent.where((t) => t.startsWith(pre)).toList();
                final qr = q.client!
                    .messages(id, limit: 10000)
                    .where((m) => m.unreadable > 0)
                    .length;
                var lost = 0;
                for (final t in mine) {
                  final handed = q.got.where((x) => x == t).length;
                  final shown = shownTo(q.client!, id, t);
                  if (gaveUp.contains(t)) {
                    // One whose answer was lost can be there: G2's.
                    if (handed > 1 || shown > 1) {
                      out.add('$t was given up and is there twice');
                    }
                    continue;
                  }
                  if (handed > 1 || shown > 1) {
                    out.add('$t is there twice ($handed, $shown)');
                  }
                  // Handed on and since purged, or kept by an app that died.
                  if (purge ? handed == 0 : shown == 0) {
                    lost++;
                    if (purge &&
                        (p.client!.unsent(id).any((u) => u.text == t) ||
                            q.events.contains('past-due'))) {
                      // Older than it is kept: shown not sent, or missed.
                      continue;
                    }
                    if (qr == 0 && q.told.isEmpty) {
                      out.add('$t is missing with no row');
                    }
                  }
                }
                if (qr > 0 && lost == 0) {
                  out.add('${q.name} has a row and lost nothing of ${p.name}');
                }
                if (!purge && p.client!.unsent(id).isNotEmpty) {
                  out.add(
                    '${p.name} has unsent to ${q.name}: '
                    '${[for (final u in p.client!.unsent(id)) u.text]}',
                  );
                }
                for (final m in p.client!.messages(id, limit: 10000)) {
                  if (m.outgoing &&
                      m.ticks.isNotEmpty &&
                      shownTo(q.client!, id, m.text) == 0 &&
                      !q.got.contains(m.text)) {
                    out.add('${m.text} ticked and not there');
                  }
                }
              }
            }
            return out;
          }

          var problems = await look();
          final w = Stopwatch()..start();
          while (problems.isNotEmpty && w.elapsed.inSeconds < 25) {
            await Future<void>.delayed(const Duration(milliseconds: 250));
            problems = await look();
          }
          if (all.any((p) => p.events.contains('purged'))) {
            purged++;
          }
          if (problems.isNotEmpty) {
            bad.add(
              'seed $seed: ${problems.join('; ')}\n  steps: $steps\n'
              '${[for (final p in all) '  ${p.name}: ${told(p)}'].join('\n')}',
            );
          }
          // ignore: avoid_print
          print('I2 $kind seed $seed: ${problems.join('; ')}');
          await end(all);
          await s.stop();
          servers.remove(s);
        }

        var next = from;
        await round(next++);
        await Future.wait([
          for (var w = 0; w < 5; w++)
            () async {
              while (next < from + count) {
                await round(next++);
              }
            }(),
        ]);
        if (purge) {
          // A round whose first message came after 7 s has nothing to purge.
          expect(purged, greaterThan(count ~/ 2), reason: 'the harness');
        }
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });
}
