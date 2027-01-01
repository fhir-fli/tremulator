// Forty-eighth fresh review of F01 step 3 (2027-01-01, against 7f7c827b): new
// tests against what the forty-seventh review's fixes changed (the first
// copy's time, call setup sent again, requests that wait for silence, listen
// tried again, ticks spaced) and parts no recent review had reached. The
// harness classes are review 37's and 47's, imported; the helpers other
// reviews' main() keep to themselves are repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' show Random;

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/src/content.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'review37_test.dart' hide main;
import 'review47_test.dart' show RPhone;

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review48');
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
  RPhone phone(String name, {Uri? base, Duration retry = quiet}) {
    final p = RPhone(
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

  Future<(RPhone, RPhone, Conversation)> pair({
    Uri? base,
    Duration retry = quiet,
    Duration peerRetry = quiet,
    void Function(RPhone d, RPhone b)? setUp,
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

  /// Holds the first post of [label] on [p]'s link: [there] completes once it
  /// is held, [go] lets it leave.
  ({Future<void> there, void Function() go}) holdPost(Phone p, Label label) {
    final there = Completer<void>();
    final go = Completer<void>();
    p.wire.gate = (_, code) async {
      if (code == label.code && !there.isCompleted) {
        there.complete();
        await go.future;
      }
    };
    return (there: there.future, go: go.complete);
  }

  List<String> order(Phone p, Conversation c) => [
    for (final m in p.client!.messages(c.id, limit: 200)) m.text,
  ];

  String times(List<Phone> ps, Conversation c) => [
    for (final p in ps)
      for (final m in p.client!.messages(c.id)) '${p.name} ${m.text} ${m.time}',
  ].join('\n');

  /// A commit nobody can follow, posted by somebody outside the chat under
  /// the epoch after the one [p] is in.
  Future<void> junk(Phone p, Conversation c) async {
    final m = Mailbox(base: p.base);
    await m.register(deviceName: 'mallory', publicKey: randomKey());
    final at = await p.realKeys.conversation(c.id).epoch();
    // A change to a group of the poster's own: the server takes only MLS.
    final keys = await keyStore('mallory');
    final own = await (await keys.start()).refreshKeys();
    final taken = await m.sendCommit(
      to: const [],
      conversation: c.id,
      epoch: at + BigInt.one,
      commit: own.commit,
      groupInfo: own.snapshot.groupInfo,
    );
    await keys.close();
    m.close();
    expect(taken, isTrue, reason: 'the harness: the junk commit');
  }

  group('one order on both phones', () {
    const ruled =
        'The plan (forty-seventh, 3): "both phones show one order"; "When a '
        'message is due", Sent: "a resend ... keeps the first copy\'s time"';

    test('O1 Bob changes his key as her message is on its way; his phone reads '
        'it before it moves on (Client._drain). Her link goes before she can '
        'ask, and he answers meanwhile. $ruled', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      final bobs = b.realKeys.conversation(c.id);
      final held = holdPost(d, Label.message);
      final hers = outcome(() => d.client!.send(c, 'give it?'));
      await held.there;
      final reading = Completer<void>();
      final read = Completer<void>();
      var changed = false;
      b.wire.gate = (what, code) async {
        if (code == Label.commit.code) {
          changed = true;
        } else if (changed &&
            what == 'GET Communication by recipient' &&
            !reading.isCompleted) {
          reading.complete();
          await read.future;
        }
      };
      final change = outcome(() => b.client!.refreshKeys(bobs));
      await reading.future;
      d.wire.failCommitReads = true;
      held.go();
      await hers;
      read.complete();
      await change;
      expect(b.got, ['one', 'give it?'], reason: 'the harness: ${told(b)}');
      await b.client!.send(bobs, 'yes');
      await Future<void>.delayed(const Duration(seconds: 1));
      d.wire.failCommitReads = false;
      await until(() => d.client!.unsent(c.id).isEmpty);
      await finish(d.client!);
      await finish(b.client!);
      expect(order(b, c), ['yes', 'give it?', 'one']);
      expect(order(d, c), order(b, c), reason: times([d, b], c));
    });

    test('O2 somebody has posted a commit nobody can follow. Her message '
        'reaches him, and her link goes before she can ask about key changes; '
        'he answers meanwhile. $ruled', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      await junk(d, c);
      await d.client!.send(c, 'two');
      await finish(b.client!);
      expect(b.got, ['one', 'two'], reason: 'the harness');
      final held = holdPost(d, Label.message);
      final hers = outcome(() => d.client!.send(c, 'give it?'));
      await held.there;
      d.wire.failCommitReads = true;
      held.go();
      await hers;
      await finish(b.client!);
      expect(b.got.last, 'give it?', reason: 'the harness: ${told(b)}');
      await b.client!.send(b.realKeys.conversation(c.id), 'yes');
      await Future<void>.delayed(const Duration(seconds: 1));
      d.wire.failCommitReads = false;
      await until(() => d.client!.unsent(c.id).isEmpty);
      await finish(d.client!);
      await finish(b.client!);
      expect(order(b, c), ['yes', 'give it?', 'two', 'one']);
      expect(order(d, c), order(b, c), reason: times([d, b], c));
    });

    test(
      'O2b as O2 with no such commit and no key change (the control)',
      () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final held = holdPost(d, Label.message);
        final hers = outcome(() => d.client!.send(c, 'give it?'));
        await held.there;
        d.wire.failCommitReads = true;
        held.go();
        await hers;
        await finish(b.client!);
        await b.client!.send(b.realKeys.conversation(c.id), 'yes');
        await Future<void>.delayed(const Duration(seconds: 1));
        d.wire.failCommitReads = false;
        await until(() => d.client!.unsent(c.id).isEmpty);
        await finish(d.client!);
        await finish(b.client!);
        expect(order(b, c), ['yes', 'give it?', 'one']);
        expect(order(d, c), order(b, c), reason: times([d, b], c));
      },
    );

    test("O3 her message reaches him and the server's answer to her is lost; "
        'her link is back 2 s later, and he has answered meanwhile. No key '
        'change. $ruled', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      d.wire
        ..loseNextPostAnswer = true
        ..failPostsAfterLoss = true;
      await outcome(() => d.client!.send(c, 'give it?'));
      await finish(b.client!);
      expect(b.got, ['one', 'give it?'], reason: 'the harness');
      await b.client!.send(b.realKeys.conversation(c.id), 'yes');
      await Future<void>.delayed(const Duration(seconds: 2));
      d.wire.failPosts = false;
      await until(() => d.client!.unsent(c.id).isEmpty);
      await finish(d.client!);
      await finish(b.client!);
      expect(order(b, c), ['yes', 'give it?', 'one']);
      expect(order(d, c), order(b, c), reason: times([d, b], c));
    });

    test(
      'O4 a key change got in front of her message and the link went before '
      'she could ask; the app itself calls deliver() again. Client.deliver: '
      '"Safe to call again after a failure". He wrote in between. $ruled',
      () async {
        final (d, b, c) = await pair(peerRetry: quick);
        final bobs = b.realKeys.conversation(c.id);
        final o = await d.client!.prepare(c, 'mine');
        final held = holdPost(d, Label.message);
        final hers = outcome(() => d.client!.deliver(o));
        await held.there;
        await b.client!.refreshKeys(bobs);
        d.wire.failCommitReads = true;
        held.go();
        expect(await hers, isA<MailboxError>(), reason: 'the harness');
        await b.client!.send(bobs, 'his');
        await Future<void>.delayed(const Duration(seconds: 1));
        d.wire.failCommitReads = false;
        await d.client!.deliver(o);
        await finish(d.client!);
        await finish(b.client!);
        expect(order(b, c), ['mine', 'his', 'one']);
        expect(order(d, c), order(b, c), reason: times([d, b], c));
      },
    );

    // Added with the fixes: the tick that carries the time
    // (Content.times).
    for (final (what, shown, adopted) in <(String, Duration, bool)>[
      ('a second earlier', const Duration(seconds: -1), true),
      ('an hour after the report', const Duration(hours: 1), false),
      ('older than the limit', const Duration(days: -400), false),
    ]) {
      test('O5 a report names a time $what for her message: it is '
          '${adopted ? 'the one she shows, after a restart too' : 'left '
                    'alone'}, and the tick counts', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final id = await d.client!.send(c, 'mine');
        DateTime time() => d.client!
            .messages(c.id)
            .singleWhere((m) => hexOf(m.id) == hexOf(id))
            .time;
        final before = time();
        final report = Content.create(
          contentType: statusType,
          content: encodeStatus([(messageId: id, status: Status.read.code)]),
          senderUri: senderUri(b.name),
          roomUri: roomUri(c.id),
          times: [before.add(shown)],
        );
        await b.client!.mailbox.send(
          to: d.client!.device,
          label: Label.message,
          bytes: await b.realKeys.conversation(c.id).encrypt(report.encode()),
        );
        await finish(d.client!);
        expect(d.ticked, contains((conversationKey(id), 2)));
        final after = adopted ? before.add(shown) : before;
        expect(time(), after);
        await d.restart();
        expect(time(), after);
      });
    }
  });

  group('a commit nobody can follow', () {
    for (final restart in [false, true]) {
      test('J1 stands in the chat; she writes three messages and calls'
          '${restart ? ', her app started again since' : ''}. The plan '
          '(forty-seventh, whole suite): a change "looked at before it '
          'encrypted, and did not follow, no longer counts": each is posted '
          'once, and he gets each once', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await junk(d, c);
        if (restart) {
          await d.restart();
        } else {
          await d.client!.send(c, 'before');
          await finish(b.client!);
        }
        final chat = d.realKeys.conversation(c.id);
        d.posted.clear();
        final had = b.got.length;
        for (final t in ['a', 'b', 'c']) {
          await d.client!.send(chat, t);
        }
        await d.client!.sendCall(chat, 'offer');
        await finish(b.client!);
        expect(b.got.skip(had), ['a', 'b', 'c'], reason: told(b));
        expect(
          [b.calls, d.posted.where((p) => p == 'message').length],
          [
            ['offer'],
            3,
          ],
          reason: told(d),
        );
      });
    }

    for (final real in ['before', 'after', 'none']) {
      test('J2 is posted as her message is on its way; a real key change of '
          'his: $real. He has it once, with no row, and it is sent '
          '(Client._crossed)', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final bobs = b.realKeys.conversation(c.id);
        final held = holdPost(d, Label.message);
        final hers = outcome(() => d.client!.send(c, 'two'));
        await held.there;
        if (real == 'after') {
          // Its place in front of his: his change is refused.
          await junk(d, c);
          await outcome(() => b.client!.refreshKeys(bobs));
        } else {
          if (real == 'before') {
            await b.client!.refreshKeys(bobs);
          }
          await junk(b, c);
        }
        held.go();
        expect(await hers, isNot(isA<Exception>()), reason: told(d));
        await Future.wait([
          for (final t in ['x', 'y', 'z']) d.client!.send(c, t),
        ]);
        await finish(b.client!);
        await finish(d.client!);
        expect([...b.got]..sort(), ['one', 'two', 'x', 'y', 'z']);
        expect(d.client!.unsent(c.id), isEmpty);
        expect(rows(b.client!, c), isEmpty, reason: told(b));
        expect(order(d, c), order(b, c), reason: times([d, b], c));
      });
    }
  });

  group('call setup', () {
    test('C1 she hangs up one call and places another; the hang-up of the '
        'first is still on its way (calls.dart _deliverHangUp sends it again '
        'for a while) as the new offer is, and his key change gets in front '
        'of the offer. The plan (forty-seventh, 1) stops an offer that '
        '"could come after its own hang-up": this hang-up is not its own, so '
        'the offer goes again', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      final held = holdPost(d, Label.call);
      final offer = outcome(() => d.client!.sendCall(c, 'offer B'));
      await held.there;
      await b.client!.refreshKeys(b.realKeys.conversation(c.id));
      await d.client!.sendCall(c, 'hangup A');
      held.go();
      expect(await offer, 'done', reason: 'sendCall says it was sent');
      await finish(b.client!);
      expect(b.calls, containsAll(['offer B', 'hangup A']), reason: told(d));
    });

    test(
      'C2 her hang-up is on its way as he changes his key, and she calls '
      'again at once. As C1: he is told that the first call is over',
      () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final held = holdPost(d, Label.call);
        final hangup = outcome(() => d.client!.sendCall(c, 'hangup A'));
        await held.there;
        await b.client!.refreshKeys(b.realKeys.conversation(c.id));
        await d.client!.sendCall(c, 'offer B');
        held.go();
        expect(await hangup, 'done', reason: 'sendCall says it was sent');
        await finish(b.client!);
        expect(b.calls, containsAll(['offer B', 'hangup A']), reason: told(d));
      },
    );

    test(
      'C3 her offer is held by the link, and she hangs up before it gets '
      'there. No key change. As review 47 X2: calls.dart (_onSignal) rings '
      'for a fresh offer number 0 of a call it does not know and ignores a '
      'hang-up for one, so the offer must not come after the hang-up',
      () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final held = holdPost(d, Label.call);
        final offer = outcome(() => d.client!.sendCall(c, 'offer'));
        await held.there;
        final hangup = outcome(() => d.client!.sendCall(c, 'hangup'));
        await Future<void>.delayed(const Duration(seconds: 1));
        held.go();
        await Future.wait([offer, hangup]);
        await finish(b.client!);
        expect(
          b.calls,
          // The reviewer's wanted the offer first or not at all; calls.dart
          // now knows a call hung up before its offer came (the plan,
          // forty-eighth, 11; tested there): both, in either order.
          unorderedEquals(['offer', 'hangup']),
          reason: told(b),
        );
      },
    );

    test('C4 messages wait for him on a slow link, 375 kB of them, and an '
        'offer behind them: the answer takes some 8 s. Incoming.age: "how '
        "long before it was handed on the server stored it, by the server's "
        'time", which calls.dart judges a dead call by', () async {
      final (d, b, c) = await pair(
        retry: quick,
        setUp: (d, b) => b.requestTimeout = const Duration(seconds: 3),
      );
      for (var i = 0; i < 5; i++) {
        await d.client!.send(c, 'x' * 50000);
      }
      await d.client!.sendCall(c, 'offer');
      final w = Stopwatch()..start();
      Duration? age;
      Duration? real;
      b.client!.incoming.listen((m) {
        if (m.label == Label.call) {
          age = m.age;
          real = w.elapsed;
        }
      });
      b.link.bytesPerSecond = 62500;
      await b.client!.collect();
      // ignore: avoid_print
      print('C4: handed on after $real, age given $age');
      expect(real, greaterThan(const Duration(seconds: 4)));
      expect(
        age,
        greaterThan(real! - const Duration(seconds: 3)),
        reason: 'the age it was handed on with',
      );
    }, timeout: long);
  });

  group('what waits for what', () {
    test("U1 Bob's Device is gone for good and a tick for him cannot go; Carol "
        'then writes, and the one tick for her fails once. The plan '
        '(forty-fourth, 8): "One chat\'s long waits held another\'s message '
        '... Each has its own"; Client.flushTicks: "tries again after '
        '[collectRetry]" (200 ms): she has it within 2 s', () async {
      final (d, b, _) = await pair(retry: quick);
      final a = phone('carol-phone', retry: quick);
      await a.start();
      final ac = await a.client!.open(d.name);
      await finish(d.client!);
      await b.client!.send(b.realKeys.conversations().single, 'hi');
      await http.delete(server.base.resolve('Device/${b.client!.device}'));
      await d.client!.collect();
      expect(d.got, ['hi']);
      await Future<void>.delayed(const Duration(seconds: 14));
      final id = await a.client!.send(ac, 'hello');
      var failed = 0;
      d.wire.gate = (_, code) async {
        if (code == Label.status.code && failed == 0) {
          failed++;
          throw http.ClientException('link down');
        }
      };
      await d.client!.collect();
      await settle(d.client!);
      expect(failed, 1, reason: 'the harness');
      final w = Stopwatch()..start();
      while (a.ticked.isEmpty && w.elapsed < const Duration(seconds: 20)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await a.client!.collect();
      }
      // ignore: avoid_print
      print('U1: the tick for Carol took ${w.elapsed}');
      expect(a.ticked, [(conversationKey(id), 1)]);
      expect(w.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('P1 on a link that hangs large posts and lets small ones go (a path '
        'that drops full-sized packets) a long message to Bob and a '
        'short one to Carol wait in the outbox. The plan (forty-third, 3; '
        'forty-fourth, 8): what cannot go to one person does not hold what '
        'goes to another: she has hers within 10 s (a request may be silent '
        'for 1 s here)', () async {
      final (d, _, c) = await pair(
        retry: quick,
        setUp: (d, b) => d.requestTimeout = const Duration(seconds: 1),
      );
      final a = phone('carol-phone', retry: quick);
      await a.start();
      final ac = await d.client!.open(a.name);
      await finish(a.client!);
      d.wire.failPosts = true;
      await outcome(() => d.client!.send(c, 'x' * 200000));
      await outcome(() => d.client!.send(ac, 'short'));
      d.wire.failPosts = false;
      d.wire.gate = (_, code) async {
        if (code == Label.message.code && d.client!.unsent(c.id).isNotEmpty) {
          final first = !d.log.any((e) => e['event'] == 'let-go');
          if (first) {
            d.log.add({'event': 'let-go'});
            await Future<void>.delayed(const Duration(seconds: 150));
            throw http.ClientException('link down');
          }
        }
      };
      final w = Stopwatch()..start();
      while (!a.got.contains('short') &&
          w.elapsed < const Duration(seconds: 90)) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await a.client!.collect();
      }
      // ignore: avoid_print
      print('P1: Carol had it after ${w.elapsed}');
      expect(a.got, ['short'], reason: told(d));
      expect(w.elapsed, lessThan(const Duration(seconds: 10)));
    }, timeout: long);

    test('P2 a long answer comes slowly, some 90 s of it, never silent for the '
        'limit; she closes the app. Client.close ends within 20 s (a request '
        'may be silent for 1 s here)', () async {
      final (d, b, c) = await pair(
        retry: quick,
        setUp: (d, b) => b.requestTimeout = const Duration(seconds: 1),
      );
      await d.client!.send(c, 'x' * 100000);
      // 1,400 B every 0.9 s: some 90 s for the answer.
      b.link.bytesPerSecond = 1555;
      final hers = outcome(b.client!.collect);
      await Future<void>.delayed(const Duration(seconds: 2));
      final w = Stopwatch()..start();
      await b.client!.close();
      // ignore: avoid_print
      print('P2: close took ${w.elapsed}');
      b.client = null;
      await hers;
      expect(w.elapsed, lessThan(const Duration(seconds: 20)));
    }, timeout: long);
  });

  group('wake-ups', () {
    test('W1 a network lets requests through and no websocket (a proxy that '
        'refuses the upgrade), and his app listens. The plan (forty-third, '
        'B2; forty-seventh, 9): what may go on failing is tried with "each '
        'wait twice the last": from the tenth second to the twentieth at '
        'most 20 requests (200 ms retry)', () async {
      final b = phone('bob-phone', base: server.base, retry: quick);
      await b.start();
      final shut = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      shut.listen((s) => s.destroy());
      addTearDown(shut.close);
      final proxy = await _noSockets(server.base);
      addTearDown(() => proxy.close(force: true));
      final p = phone(
        'eve-phone',
        base: Uri.parse('http://127.0.0.1:${proxy.port}'),
        retry: quick,
      );
      await p.start();
      expect(await outcome(p.client!.listen), isA<MailboxError>());
      await Future<void>.delayed(const Duration(seconds: 10));
      p.wire.requests = 0;
      await Future<void>.delayed(const Duration(seconds: 10));
      // ignore: avoid_print
      print('W1: ${p.wire.requests} requests in 10 s');
      expect(p.wire.requests, lessThanOrEqualTo(20));
    });

    test(
      'W2 on that network a message waits for him. He asked to listen and '
      'was told it failed; "tries again" (Client.listen). Once the network '
      'lets sockets through he has it, with one Subscription on the server',
      () async {
        var open = false;
        final proxy = await _noSockets(server.base, open: () => open);
        addTearDown(() => proxy.close(force: true));
        final (d, b, c) = await pair(
          retry: quick,
          setUp: (d, b) => b.retry = quick,
        );
        final direct = b.client!.device;
        await b.kill();
        final p = RPhone(
          b.name,
          b.dir,
          Uri.parse('http://127.0.0.1:${proxy.port}'),
        )..retry = quick;
        phones.remove(b);
        final e = phone('erin-phone', base: p.base, retry: quick);
        await e.start();
        expect(direct, isNotEmpty);
        // Three at once, and again while it is being tried.
        await Future.wait([
          for (var i = 0; i < 3; i++) outcome(e.client!.listen),
        ]);
        final ec = await d.client!.open(e.name);
        await d.client!.send(ec, 'waiting');
        await Future<void>.delayed(const Duration(seconds: 1));
        unawaited(outcome(e.client!.listen));
        open = true;
        expect(
          await until(() => e.got.contains('waiting')),
          isNotNull,
          reason: told(e),
        );
        await Future<void>.delayed(const Duration(seconds: 1));
        final subs = await http.get(
          server.base.resolve('Subscription?_summary=count'),
        );
        expect(subs.body, contains('"total":1'), reason: told(e));
        await d.client!.send(ec, 'next');
        expect(await until(() => e.got.contains('next')), isNotNull);
        expect(c.id, isNotEmpty);
      },
    );

    for (final again in [false, true]) {
      test('W4 his connection drops, a message comes, and '
          '${again ? 'the app, back on the screen, asks to listen' : 'the '
                    'phone connects'} again. Client._listenNow: "reconnect, '
          'and collect what came meanwhile": he has it, with no other '
          'message to wake him', () async {
        final sockets = <WebSocket>[];
        final proxy = await _noSockets(
          server.base,
          open: () => true,
          sockets: sockets,
        );
        addTearDown(() => proxy.close(force: true));
        final d = phone('dana-phone', retry: quick);
        await d.start();
        final e = phone(
          'erin-phone',
          base: Uri.parse('http://127.0.0.1:${proxy.port}'),
          retry: const Duration(seconds: 1),
        );
        await e.start();
        await e.client!.listen();
        final ec = await d.client!.open(e.name);
        await d.client!.send(ec, 'one');
        expect(await until(() => e.got.contains('one')), isNotNull);
        await finish(e.client!);
        await sockets.single.close();
        expect(await until(() => e.count('wake-up-closed') > 0), isNotNull);
        await d.client!.send(ec, 'two');
        if (again) {
          await e.client!.listen();
        }
        expect(
          await until(() => e.got.contains('two')),
          isNotNull,
          reason: told(e),
        );
      });
    }

    test('W3 refused for the sign-in while three messages, a tick and a '
        'listen wait; let in again. Client.resume: "collects, and sends the '
        'ticks that waited": all go, once each, in order', () async {
      final (d, b, c) = await pair(
        retry: quick,
        peerRetry: quick,
        setUp: (d, b) => b.signIn = true,
      );
      final bobs = b.realKeys.conversation(c.id);
      await d.client!.send(c, 'two');
      await b.client!.collect();
      await settle(b.client!);
      b.refused = true;
      for (final t in ['a', 'b', 'c']) {
        await outcome(() => b.client!.send(bobs, t));
      }
      await outcome(
        () => b.client!.markSeen(bobs, [
          b.client!.messages(c.id).firstWhere((m) => m.text == 'two').id,
        ]),
      );
      await outcome(b.client!.listen);
      expect(b.client!.signInRefused, isTrue);
      b.refused = false;
      await b.client!.resume();
      await until(() => b.client!.unsent(c.id).isEmpty);
      await finish(d.client!);
      expect(d.got, ['a', 'b', 'c'], reason: told(b));
      expect(
        d.client!.messages(c.id).firstWhere((m) => m.text == 'two').ticks,
        {'bob-phone': 2},
      );
      await d.client!.send(c, 'three');
      expect(await until(() => b.got.contains('three')), isNotNull);
    });
  });

  group('given up', () {
    for (final MapEntry(:key, :value) in {
      'nothing fails': null,
      'each store call fails once': storeFault(isStoreCall),
      'killed at each store call': storeFault(isStoreCall, kill: true),
      'killed after each history call': historyDiesAfterWriting(),
    }.entries) {
      test('G1 ($key) two messages had arrived, their answers lost; she gives '
          'up on both, and one collect brings the ticks for both. The plan '
          '(forty-fifth, 7): "if a tick for it comes it is filed as sent": '
          'both are shown, once, delivered, in his order', () async {
        final bad = <String>[];
        Future<int> one(int? at, TestServer s) async {
          final (d, b, c) = await pair(base: s.base);
          for (final t in ['two', 'three']) {
            d.wire.loseNextPostAnswer = true;
            await outcome(() => d.client!.send(c, t));
          }
          b.wire.failOtherPosts = true;
          await b.client!.collect();
          await settle(b.client!);
          // Both at once: with one given up, the other is sent again.
          final gave = await Future.wait([
            for (final u in d.client!.unsent(c.id)) d.client!.discard(u),
          ]);
          expect(gave, [true, true], reason: 'the harness: ${told(d)}');
          b.wire.failOtherPosts = false;
          await finish(b.client!, times: 1);
          Faulted f = (seen: 0, hit: null, threw: null);
          Future<void> op() async {
            await d.client!.collect();
            await settle(d.client!);
          }

          if (value == null) {
            await op();
          } else {
            f = await value(d, at, op);
          }
          if (d.faults.dead) {
            await d.restart();
          }
          await finish(d.client!);
          await finish(b.client!);
          final hers = [
            for (final m in d.client!.messages(c.id)) '${m.text} ${m.ticks}',
          ];
          if ('$hers' !=
                  '[three {bob-phone: 1}, two {bob-phone: 1}, '
                      'one {bob-phone: 1}]' ||
              '${b.got}' != '[one, two, three]' ||
              d.client!.unsent(c.id).isNotEmpty) {
            bad.add('at $at (${f.hit}): $hers, his ${b.got}\n  ${told(d)}');
          }
          await end([d, b]);
          return f.seen;
        }

        final n = value == null ? await one(null, server) : await eachStep(one);
        // ignore: avoid_print
        print('G1 $key: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('a row for what could not be read', () {
    for (final MapEntry(:key, :value) in {
      'each store call fails once': storeFault(isStoreCall),
      'killed at each store call': storeFault(isStoreCall, kill: true),
      'each history call fails after its work': historyFailsAfterWriting(),
      'killed after each history call': historyDiesAfterWriting(),
    }.entries) {
      test('V1 ($key) two copies of her message reach him unreadable, a key '
          'change in front of each, and the third he reads. Client.unreadable: '
          'the row falls "when one of them turns out to be a message read '
          'since": none is left, and he has it once', () async {
        final bad = <String>[];
        var most = 0;
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          final bobs = b.realKeys.conversation(c.id);
          var copies = 0;
          d.wire.gate = (_, code) async {
            if (code == Label.message.code && ++copies <= 2) {
              await b.client!.refreshKeys(bobs);
            }
          };
          final sent = await outcome(() => d.client!.send(c, 'two'));
          d.wire.gate = null;
          expect(sent, isNot(isA<Exception>()), reason: told(d));
          final f = await value(b, at, () async {
            await b.client!.collect();
            await settle(b.client!);
          });
          // After a restart the app reads the history, and is told nothing of
          // what is there (Client._lostUntold).
          final restarted = b.faults.dead;
          if (restarted) {
            await b.restart();
          }
          await finish(b.client!);
          await finish(d.client!);
          for (final t in b.told) {
            most = t > most ? t : most;
          }
          final left = rows(b.client!, c);
          final shown = order(b, c).where((t) => t == 'two').length;
          if (left.isNotEmpty ||
              shown != 1 ||
              (!restarted && b.told.isNotEmpty && b.told.last != 0) ||
              copies != 3) {
            bad.add(
              'at $at (${f.hit}): rows ${[for (final r in left) r.unreadable]},'
              ' told ${b.told}, shown $shown, copies $copies\n  ${told(b)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('V1 $key: $n steps, most $most, ${bad.length} bad');
        expect(most, 1, reason: 'the harness, and one message counts once');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('names', () {
    for (final (one, other) in [
      ('bob', 'b64.Ym9i'),
      (r'a$b', 'b64.YSRi'),
      ('Dana, RN', 'Dana'),
      ('a\nb', 'a b'),
      ('\u{1F469}', '\u{1F468}'),
      ('x' * 110, '${'x' * 110}y'),
      ('a|b', 'a'),
    ]) {
      final shown = one.length > 20 ? '110 letters' : one.trim();
      test('N1 "$shown" and a name like it are two people. mailbox.dart, '
          '_nameValue: each has a Device of its own; Carol writes to each, '
          'and each answers', () async {
        final p = phone(one);
        final q = phone(other);
        await p.start();
        await q.start();
        expect(p.client!.device, isNot(q.client!.device));
        final a = phone('carol-phone');
        await a.start();
        for (final x in [p, q]) {
          final to = await a.client!.open(x.name);
          await a.client!.send(to, 'hello');
          await finish(x.client!);
          await x.client!.send(x.realKeys.conversations().single, 'back');
        }
        await finish(a.client!);
        expect(
          [p.got, q.got, a.got],
          [
            ['hello'],
            ['hello'],
            ['back', 'back'],
          ],
        );
      });
    }
  });

  test('R1 random: both write, call, change keys, give up, lose answers, lose '
      'the reads of commits for a while and restart; in half the rounds '
      'somebody posts a commit nobody can follow. In the end each has what '
      'the other shows as sent, once, delivered, nothing is unsent, and no '
      'row is left beyond what was given up', () async {
    final bad = <String>[];
    var next = 0;
    Future<void> round(int seed) async {
      final r = Random(4800 + seed);
      final s = await TestServer.start();
      servers.add(s);
      final (d, b, c) = await pair(
        base: s.base,
        retry: quick,
        peerRetry: quick,
      );
      final gaveUp = {d: 0, b: 0};
      final steps = <String>[];
      final running = <Future<Object>>[];
      void slow() {
        for (final p in [d, b]) {
          p.link.delay = () => Duration(milliseconds: r.nextInt(50));
        }
      }

      slow();
      final junkAt = seed.isEven ? 10 + r.nextInt(20) : -1;
      for (var i = 0; i < 40; i++) {
        final p = r.nextBool() ? d : b;
        final cl = p.client!;
        final chat = p.realKeys.conversation(c.id);
        await Future<void>.delayed(Duration(milliseconds: r.nextInt(50)));
        if (i == junkAt) {
          steps.add('junk');
          await outcome(() => junk(p, c));
        }
        switch (r.nextInt(12)) {
          case < 5:
            steps.add('${p.name} m$i');
            if (r.nextInt(4) == 0) {
              p.wire.loseNextPostAnswer = true;
            }
            running.add(outcome(() => cl.send(chat, 'm$i')));
          case 5:
            final u = cl.unsent(c.id);
            if (u.isNotEmpty) {
              final one = u[r.nextInt(u.length)];
              steps.add('${p.name} gives up ${one.text}');
              running.add(
                outcome(() => cl.discard(one)).then((g) {
                  if (g == true) {
                    gaveUp[p] = gaveUp[p]! + 1;
                  }
                  return g;
                }),
              );
            }
          case 6:
            steps.add('${p.name} collects');
            running.add(outcome(cl.collect));
          case 7 || 8:
            steps.add('${p.name} changes key');
            running.add(outcome(() => cl.refreshKeys(chat)));
          case 9:
            steps.add('${p.name} cannot read commits');
            p.wire.failCommitReads = !p.wire.failCommitReads;
          case 10:
            running.add(outcome(() => cl.sendCall(chat, 'c$i')));
          case _:
            if (r.nextInt(3) == 0) {
              steps.add('${p.name} restarts');
              await Future.wait(running).timeout(const Duration(seconds: 60));
              await p.restart();
              slow();
            }
        }
      }
      try {
        await Future.wait(running).timeout(const Duration(seconds: 60));
      } on TimeoutException {
        bad.add('seed $seed: hung');
      }
      for (final p in [d, b]) {
        p.wire
          ..loseNextPostAnswer = false
          ..failCommitReads = false;
      }
      for (var i = 0; i < 3; i++) {
        await finish(d.client!, times: 2);
        await finish(b.client!, times: 2);
      }
      await until(
        () => d.client!.unsent(c.id).isEmpty && b.client!.unsent(c.id).isEmpty,
        most: const Duration(seconds: 20),
      );
      for (var i = 0; i < 2; i++) {
        await finish(d.client!);
        await finish(b.client!);
      }
      for (final (p, q) in [(d, b), (b, d)]) {
        final all = p.client!.messages(c.id, limit: 200);
        final sent = [
          for (final m in all)
            if (m.outgoing) m.text,
        ]..sort();
        final had = [...q.got]..sort();
        final left = all.fold(0, (n, m) => n + m.unreadable);
        final unticked = all.any(
          (m) => m.outgoing && m.ticks[q.name] != 1,
        );
        if ('$sent' != '$had' ||
            p.client!.unsent(c.id).isNotEmpty ||
            left > gaveUp[q]! ||
            unticked) {
          bad.add(
            'seed $seed: ${p.name} sent $sent\n  the other has $had\n  unsent '
            '${p.client!.unsent(c.id).length}, rows $left, given up '
            '${gaveUp[q]}, calls ${p.calls}, unticked $unticked\n  '
            '${steps.join('; ')}\n  ${told(p)}\n  OTHER ${told(q)}',
          );
        }
      }
      // ignore: avoid_print
      print(
        'R1 seed $seed ended\n'
        '${bad.where((b) => b.startsWith('seed $seed:')).join('\n')}',
      );
      await end([d, b]);
      await s.stop();
      servers.remove(s);
    }

    // Alone first: two at once load the key library twice.
    await round(next++);
    await Future.wait([
      for (var w = 0; w < 4; w++)
        () async {
          while (next < 48) {
            await round(next++);
          }
        }(),
    ]);
    // ignore: avoid_print
    print('R1: 48 seeds, ${bad.length} bad');
    expect(bad, isEmpty, reason: bad.join('\n'));
  }, timeout: long);
}

/// A proxy in front of [to] that passes requests on and refuses a websocket
/// until [open] says otherwise; those it let through are added to [sockets].
Future<HttpServer> _noSockets(
  Uri to, {
  bool Function()? open,
  List<WebSocket>? sockets,
}) async {
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final client = HttpClient();
  Future<void> handle(HttpRequest q) async {
    if (WebSocketTransformer.isUpgradeRequest(q)) {
      if (!(open?.call() ?? false)) {
        q.response.statusCode = HttpStatus.forbidden;
        await q.response.close();
        return;
      }
      final near = await WebSocketTransformer.upgrade(q);
      final far = await WebSocket.connect('ws://${to.host}:${to.port}/ws');
      sockets?.add(near);
      near.listen(far.add, onDone: far.close, onError: (_) {});
      far.listen(near.add, onDone: near.close, onError: (_) {});
      return;
    }
    final out = await client.openUrl(
      q.method,
      to.replace(path: q.uri.path, query: q.uri.query),
    );
    q.headers.forEach((name, values) {
      if (name != 'host' && name != 'content-length') {
        out.headers.set(name, values);
      }
    });
    final body = await q.expand((x) => x).toList();
    out
      ..contentLength = body.length
      ..add(body);
    final r = await out.close();
    final back = await r.expand((x) => x).toList();
    q.response.statusCode = r.statusCode;
    for (final name in ['content-type', 'date', 'location', 'etag']) {
      final v = r.headers.value(name);
      if (v != null) {
        q.response.headers.set(name, v);
      }
    }
    q.response
      ..contentLength = back.length
      ..add(back);
    await q.response.close();
  }

  s.listen((q) => unawaited(handle(q).then((_) {}, onError: (_) {})));
  return s;
}
