// Thirty-ninth fresh review of F01 step 3 (2026-12-30, against c852a1bc):
// new tests against review 38's fix (a welcome into a conversation this
// phone lists and does not hold is refused; the open's wait for an
// invitation races its collect against the time left; a sender whose key
// is unreadable or whose Device is gone; the welcome handler's wait on a
// copy in hand) and what review 38 did not reach. The harness classes
// (Faults, FaultyHistory, FaultyKeys, TestWire, Phone, the injects) are
// review 37's own, imported; only the helpers its main() keeps to itself
// are repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
// A destroy is cut between its two steps through the key store's engine,
// which nothing public reaches.
// ignore: deprecated_member_use
import 'dart:mirrors';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'review37_test.dart' hide main;

/// The first step of [Conversation.destroy] alone: openmls's group under
/// [id] is deleted and the key store still lists the id, as after a
/// destroy cut between its two steps.
Future<void> deleteGroupOnly(KeyStore real, Uint8List id) async {
  final m = reflect(real);
  final lib = m.type.owner! as LibraryMirror;
  final engine = m.getField(MirrorSystem.getSymbol('_engine', lib));
  await (engine.invoke(#deleteGroup, const [], {#groupIdBytes: id}).reflectee
      as Future<Object?>);
}

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review39');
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

  Phone phone(String name, {Uri? base, String tag = ''}) {
    final p = Phone(
      name,
      Directory('${tmp.path}/$tag$name')..createSync(),
      base ?? server.base,
    );
    phones.add(p);
    return p;
  }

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

  int shown(Phone p, String t) {
    var n = 0;
    for (final c in p.realKeys.conversations()) {
      for (final m in p.client!.messages(c.id, limit: 100000)) {
        if (!m.outgoing && m.text == t) {
          n++;
        }
      }
    }
    return n;
  }

  /// What is wrong, after anything, with the one chat of [a] and [b]: each
  /// person taps Start chat up to four times, and then each must hold
  /// [aHolds] and [bHolds] conversations, the two must have the same one,
  /// a message must go each way, and [aMustHave] and [bMustHave] must
  /// have been handed on, each once. (Review 37's, unchanged.)
  Future<List<String>> oneChat(
    Phone a,
    Phone b, {
    List<String> aMustHave = const [],
    List<String> bMustHave = const [],
    int aHolds = 1,
    int bHolds = 1,
    String ping = 'ping',
  }) async {
    final problems = <String>[];
    final alice = a.client!;
    final bob = b.client!;
    Conversation? ca;
    Conversation? cb;
    Object? ea;
    Object? eb;
    for (var i = 0; i < 4 && (ca == null || cb == null); i++) {
      try {
        ca = await alice.open(b.name).timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        ea = e;
      }
      try {
        cb = await bob.open(a.name).timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        eb = e;
      }
      await finish(alice, times: 1);
      await finish(bob, times: 1);
    }
    if (ca == null) {
      problems.add('${a.name} cannot open the chat after 4 tries: $ea');
    }
    if (cb == null) {
      problems.add('${b.name} cannot open the chat after 4 tries: $eb');
    }
    final na = a.realKeys.conversations().length;
    final nb = b.realKeys.conversations().length;
    if (na != aHolds || nb != bHolds) {
      problems.add('${a.name} holds $na conversations, ${b.name} $nb');
    }
    if (ca != null && cb != null) {
      if (conversationKey(ca.id) != conversationKey(cb.id)) {
        problems.add('the two opened different conversations');
      }
      try {
        await alice.send(ca, '$ping-a').timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        problems.add('${a.name} cannot send: $e');
      }
      try {
        await bob.send(cb, '$ping-b').timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        problems.add('${b.name} cannot send: $e');
      }
      await finish(alice, times: 2);
      await finish(bob, times: 2);
      for (final t in [...aMustHave, '$ping-b']) {
        if (shown(a, t) != 1 || a.got.where((x) => x == t).length > 1) {
          problems.add(
            '${a.name} shows $t ${shown(a, t)} times, was handed ${a.got}',
          );
        }
      }
      for (final t in [...bMustHave, '$ping-a']) {
        if (shown(b, t) != 1 || b.got.where((x) => x == t).length > 1) {
          problems.add(
            '${b.name} shows $t ${shown(b, t)} times, was handed ${b.got}',
          );
        }
      }
    }
    for (final p in [a, b]) {
      if (p.events.contains('undecryptable')) {
        problems.add('${p.name} reported a blob undecryptable');
      }
      if (p.told.isNotEmpty) {
        problems.add('${p.name} shows a row for unreadable messages');
      }
    }
    return problems;
  }

  Future<List<String>> memberNames(Phone p) async => [
    for (final c in p.realKeys.conversations())
      for (final x in await c.members()) x.name,
  ];

  /// The events of [p] with their errors, for a failure's reason.
  String told(Phone p) => [
    for (final e in p.log)
      [
        '${e['event']}',
        if (e['label'] != null) ' [label ${e['label']}]',
        if (e['error'] != null) ' (${e['error']})',
      ].join(),
  ].join(', ');

  const long = Timeout(Duration(minutes: 40));
  const veryLong = Timeout(Duration(hours: 5));

  group('Start chat tapped again while the invitation is collected, after '
      'a first Start chat whose answer was lost', () {
    /// Both tap Start chat. Bob's commit is kept first; Alice's offer then
    /// reaches the server, which refuses it, and its answer is lost (with
    /// [kill], her app dies there and is started again). Her phone keeps
    /// its own copy to finish later (`open-unfinished`); Bob's invitation
    /// and his first message wait for her.
    Future<(Client, Client)> unfinished(
      Phone a,
      Phone b, {
      bool kill = false,
    }) async {
      var alice = await a.start();
      final bob = await b.start();
      final held = Completer<void>();
      final release = Completer<void>();
      a.wire.gate = (what, code) async {
        if (code == Label.commit.code && !held.isCompleted) {
          held.complete();
          await release.future;
          a.wire
            ..failRequestAt = a.wire.requests
            ..loseAnswer = true
            ..killThere = kill;
        }
      };
      final fa = alice
          .open(b.name)
          .then<Object>((c) => c, onError: (Object e) => e);
      await held.future.timeout(const Duration(seconds: 20));
      final cb = await bob.open(a.name);
      await bob.send(cb, 'first');
      release.complete();
      final res = await fa.timeout(const Duration(seconds: 30));
      a.wire
        ..gate = null
        ..failRequestAt = null
        ..killThere = false;
      expect(
        res,
        isA<MailboxError>(),
        reason: 'the harness: the first open gave $res: ${told(a)}',
      );
      if (kill) {
        alice = await a.restart();
      } else {
        expect(
          a.count('open-unfinished'),
          1,
          reason: 'the harness: ${told(a)}',
        );
      }
      expect(
        await a.realKeys.holds(
          pairChatId(
            alice.keys.identity.publicKey,
            bob.keys.identity.publicKey,
            0,
          ),
        ),
        isTrue,
        reason: "the harness: Alice's own copy is not held",
      );
      return (alice, bob);
    }

    test('U0 (the harness) nothing at once: her next collect joins the '
        'chat Bob made and his message is read', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final (alice, _) = await unfinished(a, b);
      await finish(alice, times: 2);
      final problems = await oneChat(a, b, aMustHave: ['first']);
      expect(
        problems,
        isEmpty,
        reason: '${problems.join('\n')}\nalice: ${told(a)}\nbob: ${told(b)}',
      );
    });

    /// One round for each step of [op] (counted first in a round where
    /// [inject] does nothing): the two must end in one chat, Bob's first
    /// message read once.
    Future<void> againSweep(
      String name,
      Inject inject,
      Future<void> Function(Client alice, Phone b) op, {
      bool kill = false,
    }) async {
      final bad = <String>[];
      var n = -1;
      var round = 0;
      for (int? at; n < 0 || at! < n; at = (at ?? -1) + 1) {
        final s = await TestServer.start();
        servers.add(s);
        final tag = 'u${round++}-';
        final a = phone('alice-phone', base: s.base, tag: tag);
        final b = phone('bob-phone', base: s.base, tag: tag);
        final (alice, _) = await unfinished(a, b, kill: kill);
        final f = await inject(a, at, () => op(alice, b));
        if (at == null) {
          n = f.seen;
        }
        final problems = await finish(alice);
        // ignore: avoid_print
        print('$name at $at (${f.hit}): it threw ${f.threw}');
        problems.addAll(await oneChat(a, b, aMustHave: ['first']));
        if (problems.isNotEmpty) {
          bad.add(
            '$name at $at (${f.hit}; it threw ${f.threw}): '
            '${problems.join('; ')}\n    alice: ${told(a)}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
        }
        for (final p in [a, b]) {
          await p.kill();
          p.client = null;
        }
        await s.stop();
        servers.remove(s);
      }
      // ignore: avoid_print
      print('$name: $n steps, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }

    test('U1 Alice taps Start chat again, and a wake-up collect runs as '
        'each request of that open in turn leaves. The plan: an invitation '
        "that arrives while this phone's own copy is unsettled \"is left "
        'on the server until it is settled", and a catch-up that fails '
        '"leaves the welcome on the server": the two end in one chat with '
        "Bob's message read", () {
      return againSweep(
        'U1',
        collectAtRequest(),
        (alice, b) => alice.open(b.name),
      );
    }, timeout: long);

    test('U2 a wake-up collect runs on Alice, and she taps Start chat '
        'again as each request of that collect in turn leaves: the two '
        "end in one chat with Bob's message read", () {
      return againSweep(
        'U2',
        alsoAtRequest(() async {
          final a = phones.lastWhere((p) => p.name == 'alice-phone');
          final b = phones.lastWhere((p) => p.name == 'bob-phone');
          await a.client!.open(b.name);
        }),
        (alice, b) => alice.collect(),
      );
    }, timeout: long);

    test('U3 her app was killed as the offer left and is started again; '
        'a wake-up collect runs as each request of her next Start chat in '
        "turn leaves: the two end in one chat with Bob's message read", () {
      return againSweep(
        'U3',
        collectAtRequest(),
        (alice, b) => alice.open(b.name),
        kill: true,
      );
    }, timeout: long);

    test('U4 nothing held back: Alice taps Start chat again in the same '
        'moment a wake-up collect starts, ten times over. Each time the '
        "two end in one chat with Bob's message read", () async {
      final bad = <String>[];
      const rounds = 10;
      for (var round = 0; round < rounds; round++) {
        final s = await TestServer.start();
        servers.add(s);
        final a = phone('alice-phone', base: s.base, tag: 'n$round-');
        final b = phone('bob-phone', base: s.base, tag: 'n$round-');
        final (alice, _) = await unfinished(a, b);
        final both = await Future.wait([
          alice
              .open(b.name)
              .then<Object>((c) => 'the chat', onError: (Object e) => e),
          alice.collect().then<Object>((n) => n, onError: (Object e) => e),
        ]);
        final problems = await finish(alice);
        problems.addAll(await oneChat(a, b, aMustHave: ['first']));
        if (problems.isNotEmpty) {
          bad.add(
            'U4 round $round (open and collect gave $both): '
            '${problems.join('; ')}\n    alice: ${told(a)}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
        }
        for (final p in [a, b]) {
          await p.kill();
          p.client = null;
        }
        await s.stop();
        servers.remove(s);
      }
      // ignore: avoid_print
      print('U4: $rounds rounds, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);

    /// A wake-up collect starts on Alice and she taps Start chat again
    /// each of [waits] milliseconds later, nothing held back. Each time
    /// the two must end in one chat with Bob's message read, and her
    /// Start chat must not hand the person a key store error.
    Future<void> tapAfter(
      String name,
      List<int> waits, {
      bool kill = false,
    }) async {
      final bad = <String>[];
      var rounds = 0;
      for (final ms in waits) {
        final s = await TestServer.start();
        servers.add(s);
        final a = phone('alice-phone', base: s.base, tag: 'd$ms-');
        final b = phone('bob-phone', base: s.base, tag: 'd$ms-');
        final (alice, _) = await unfinished(a, b, kill: kill);
        final collected = alice.collect().then<Object>(
          (n) => n,
          onError: (Object e) => e,
        );
        await Future<void>.delayed(Duration(milliseconds: ms));
        final opened = await alice
            .open(b.name)
            .then<Object>((c) => 'the chat', onError: (Object e) => e);
        final both = [opened, await collected];
        final problems = await finish(alice);
        if (opened is KeysError) {
          problems.add('Start chat threw a key store error: $opened');
        }
        problems.addAll(await oneChat(a, b, aMustHave: ['first']));
        rounds++;
        // ignore: avoid_print
        print('$name $ms ms: open and collect gave $both');
        if (problems.isNotEmpty) {
          bad.add(
            '$name tapped $ms ms after the collect began (open and collect '
            'gave $both): ${problems.join('; ')}\n    alice: ${told(a)}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
        }
        for (final p in [a, b]) {
          await p.kill();
          p.client = null;
        }
        await s.stop();
        servers.remove(s);
      }
      // ignore: avoid_print
      print('$name: $rounds rounds, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }

    test('U5 nothing held back: a wake-up collect starts on Alice and she '
        'taps Start chat again a moment later (twelve waits from 0 to '
        "600 ms). Each time the two end in one chat with Bob's message "
        'read', () {
      return tapAfter('U5', [
        0,
        4,
        8,
        16,
        32,
        64,
        100,
        150,
        200,
        300,
        400,
        600,
      ]);
    }, timeout: long);

    test('U6 nothing held back: her app was killed as the offer left. It '
        'is started again, collects as an app does at start, and she '
        'taps Start chat a moment later (0, 20, 60, 150 and 400 ms). '
        "Each time the two end in one chat with Bob's message read", () {
      return tapAfter('U6', [0, 20, 60, 150, 400], kill: true);
    }, timeout: long);
  });

  group('an invitation that waits for an open of this phone (the welcome '
      "handler's wait on a copy in hand)", () {
    /// Review 38's waitSweep, unchanged but for the events printed: both
    /// tap Start chat. Alice's offer is held on its way while Bob's commit
    /// is kept and his invitation and first message arrive; a wake-up
    /// collect on Alice then meets the invitation and waits for her open.
    /// [inject] makes one thing fail on Alice in that round. However it
    /// ends, the two must end in one chat with Bob's message read once.
    Future<void> waitSweep(String name, Inject inject) async {
      final bad = <String>[];
      var n = -1;
      var round = 0;
      for (int? at; n < 0 || at! < n + 2; at = (at ?? -1) + 1) {
        final s = await TestServer.start();
        servers.add(s);
        final tag = 'w${round++}-';
        final a = phone('alice-phone', base: s.base, tag: tag);
        final b = phone('bob-phone', base: s.base, tag: tag);
        var alice = await a.start();
        final bob = await b.start();
        final held = Completer<void>();
        final release = Completer<void>();
        a.wire.gate = (what, code) async {
          if (code == Label.commit.code && !held.isCompleted) {
            held.complete();
            await release.future;
          }
        };
        Object? resA;
        final problems = <String>[];
        var waited = false;
        final f = await inject(a, at, () async {
          final fa = alice
              .open(b.name)
              .then<Object>((c) => c, onError: (Object e) => e);
          await Future.any([
            held.future,
            fa,
          ]).timeout(const Duration(seconds: 20));
          waited = held.isCompleted;
          try {
            final cb = await bob.open(a.name);
            await bob.send(cb, 'first');
          } on Object catch (e) {
            problems.add(
              'nothing failed on Bob and his open or send threw: $e',
            );
          }
          final collected = alice.collect().then<void>(
            (_) {},
            onError: (Object _) {},
          );
          await Future<void>.delayed(const Duration(milliseconds: 300));
          if (!release.isCompleted) {
            release.complete();
          }
          resA = await fa.timeout(const Duration(seconds: 40));
          await collected.timeout(const Duration(seconds: 40));
        });
        a.wire.gate = null;
        if (!release.isCompleted) {
          release.complete();
        }
        if (at == null) {
          n = f.seen;
          if (!waited || f.threw != null) {
            problems.add('the harness: the clean round: $waited ${f.threw}');
          }
        }
        if (f.threw is TimeoutException) {
          problems.add('something never ended: ${f.threw}');
        }
        final bMust = <String>[];
        if (a.faults.dead) {
          alice = await a.restart();
        } else if (resA is Conversation) {
          try {
            await alice
                .send(resA! as Conversation, 'early-a')
                .timeout(const Duration(seconds: 30));
            bMust.add('early-a');
          } on Object catch (e) {
            problems.add('alice, given the chat, cannot send: $e');
          }
        }
        problems.addAll(
          await oneChat(a, b, aMustHave: ['first'], bMustHave: bMust),
        );
        if (problems.isNotEmpty) {
          bad.add(
            '$name at $at (${f.hit}; alice.open gave '
            '${resA is Conversation ? 'the chat' : resA}): '
            '${problems.join('; ')}\n'
            '    alice: ${told(a)}\n    bob: ${told(b)}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
        }
        await a.kill();
        a.client = null;
        await b.kill();
        b.client = null;
        await s.stop();
        servers.remove(s);
      }
      // ignore: avoid_print
      print('$name: $n steps, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }

    test('W13 each history call in turn does its work and her app is then '
        'killed', () {
      return waitSweep('W13', historyDiesAfterWriting());
    }, timeout: veryLong);
    test('W14 each of her requests in turn fails before it reaches the '
        'server', () {
      return waitSweep('W14', wireFault(loseAnswer: false));
    }, timeout: long);

    test('W12 both tap Start chat; Bob wins, and a wake-up collect on '
        "Alice waits, with his invitation, for her open. Her offer's "
        'answer is lost, her Start chat fails, and she taps it again at '
        'once (five times over). The second Start chat gives the chat or '
        'says the link failed, never a key store error, and the two end '
        "in one chat with Bob's message read", () async {
      final bad = <String>[];
      const rounds = 5;
      for (var round = 0; round < rounds; round++) {
        final s = await TestServer.start();
        servers.add(s);
        final a = phone('alice-phone', base: s.base, tag: 'r$round-');
        final b = phone('bob-phone', base: s.base, tag: 'r$round-');
        final alice = await a.start();
        final bob = await b.start();
        final held = Completer<void>();
        final release = Completer<void>();
        a.wire.gate = (what, code) async {
          if (code == Label.commit.code && !held.isCompleted) {
            held.complete();
            await release.future;
            a.wire
              ..failRequestAt = a.wire.requests
              ..loseAnswer = true
              ..killThere = false;
          }
        };
        final fa = alice
            .open(b.name)
            .then<Object>((c) => c, onError: (Object e) => e);
        await held.future.timeout(const Duration(seconds: 20));
        final cb = await bob.open(a.name);
        await bob.send(cb, 'first');
        final collected = alice.collect().then<Object>(
          (n) => n,
          onError: (Object e) => e,
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
        release.complete();
        final first = await fa.timeout(const Duration(seconds: 30));
        a.wire
          ..gate = null
          ..failRequestAt = null;
        final second = await alice
            .open(b.name)
            .then<Object>((c) => 'the chat', onError: (Object e) => e)
            .timeout(const Duration(seconds: 30), onTimeout: () => 'never');
        final got = await collected.timeout(
          const Duration(seconds: 30),
          onTimeout: () => 'never',
        );
        final problems = <String>[
          if (first is! MailboxError)
            'the harness: the first Start chat gave $first',
          if (second is KeysError)
            'the second Start chat threw a key store error: $second',
          if (second == 'never' || got == 'never') 'something never ended',
        ];
        // ignore: avoid_print
        print('W12 round $round: $first; then $second; the collect $got');
        problems
          ..addAll(await finish(alice))
          ..addAll(await oneChat(a, b, aMustHave: ['first']));
        if (problems.isNotEmpty) {
          bad.add(
            'W12 round $round (the second Start chat gave $second, the '
            'collect $got): ${problems.join('; ')}\n    alice: ${told(a)}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
        }
        for (final p in [a, b]) {
          await p.kill();
          p.client = null;
        }
        await s.stop();
        servers.remove(s);
      }
      // ignore: avoid_print
      print('W12: $rounds rounds, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);
  });

  group('the wait for an invitation, and the collect it leaves running', () {
    /// Bob made the chat; his invitation and first message wait for Alice.
    Future<(Client, Client)> invited(Phone a, Phone b) async {
      final alice = await a.start();
      final bob = await b.start();
      final cb = await bob.open(a.name);
      await bob.send(cb, 'first');
      return (alice, bob);
    }

    /// Holds Alice's next read of what waits for her until the returned
    /// completer is done (or fails it, if the completer is failed).
    Completer<void> holdCollectRead(Phone a, Completer<void> reached) {
      final release = Completer<void>();
      a.wire.gate = (what, code) async {
        if (what.contains('by recipient') && !reached.isCompleted) {
          reached.complete();
          await release.future;
        }
      };
      return release;
    }

    test('L2 Alice is on a link so slow that the read of what waits for '
        'her takes 6 s, and taps Start chat (the wait for an invitation '
        'is 3 s). The plan: the open "throws, and the next open looks '
        'again". Her open ends within 5 s; the read then comes back, and '
        'her next Start chat gives the chat at once, the message read '
        'once', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final (alice, _) = await invited(a, b);
      final reached = Completer<void>();
      final release = holdCollectRead(a, reached);
      final clock = Stopwatch()..start();
      Object? first;
      try {
        first = await alice.open(b.name).timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        first = e;
      }
      final firstTook = clock.elapsed;
      expect(reached.isCompleted, isTrue, reason: 'the harness: no read');
      await Future<void>.delayed(const Duration(seconds: 2));
      release.complete();
      a.wire.gate = null;
      // The read left behind comes back and its collect goes on.
      await Future<void>.delayed(const Duration(seconds: 2));
      clock.reset();
      Object? second;
      try {
        second = await alice.open(b.name).timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        second = e;
      }
      final secondTook = clock.elapsed;
      final problems = await oneChat(a, b, aMustHave: ['first']);
      expect(
        [
          firstTook < const Duration(seconds: 5),
          second is Conversation,
          secondTook < const Duration(seconds: 2),
          problems,
        ],
        [true, true, true, isEmpty],
        reason:
            'the first open gave $first after $firstTook, the second '
            '$second after $secondTook\n${problems.join('\n')}\n'
            'alice: ${told(a)}',
      );
    });

    test('L3 the same slow read, and the link then fails under it after '
        'her open has ended: nothing is thrown at nobody (the test fails '
        'on any error no one awaits), and once the link is back her next '
        'Start chat gives the chat', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final (alice, _) = await invited(a, b);
      final reached = Completer<void>();
      final release = holdCollectRead(a, reached);
      Object? first;
      try {
        first = await alice.open(b.name).timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        first = e;
      }
      a.wire.failAll = true;
      release.complete();
      await Future<void>.delayed(const Duration(seconds: 1));
      a.wire
        ..failAll = false
        ..gate = null;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final problems = await oneChat(a, b, aMustHave: ['first']);
      expect(
        [first is MailboxError, problems],
        [true, isEmpty],
        reason:
            'the first open gave $first\n${problems.join('\n')}\n'
            'alice: ${told(a)}',
      );
    });

    test('L4 the same slow read; her open has ended and she closes the '
        'app while that read is still out. The read comes back 1 s later: '
        'the close ends, and after the next start the two are in one '
        'chat with the message read once', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final (alice, _) = await invited(a, b);
      final reached = Completer<void>();
      final release = holdCollectRead(a, reached);
      Object? first;
      try {
        first = await alice.open(b.name).timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        first = e;
      }
      final closed = alice.close().then<Object>(
        (_) => 'closed',
        onError: (Object e) => e,
      );
      await Future<void>.delayed(const Duration(seconds: 1));
      release.complete();
      final ended = await closed.timeout(
        const Duration(seconds: 30),
        onTimeout: () => 'never',
      );
      a.wire.gate = null;
      await a.restart();
      final problems = await oneChat(a, b, aMustHave: ['first']);
      expect(
        first,
        isA<MailboxError>(),
        reason: 'the harness: the first open did not give up',
      );
      expect(
        [ended, problems],
        ['closed', isEmpty],
        reason:
            'the first open gave $first, the close $ended\n'
            '${problems.join('\n')}\nalice: ${told(a)}',
      );
    });

    test('L5 the same slow read; her open has ended and she taps Start '
        'chat again while that read is still out. It comes back 1 s '
        'later, inside the 3 s the second open waits: the second open '
        'gives the chat', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final (alice, _) = await invited(a, b);
      final reached = Completer<void>();
      final release = holdCollectRead(a, reached);
      Object? first;
      try {
        first = await alice.open(b.name).timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        first = e;
      }
      expect(
        first,
        isA<MailboxError>(),
        reason: 'the harness: the first open did not give up',
      );
      final second = alice
          .open(b.name)
          .then<Object>((c) => c, onError: (Object e) => e);
      await Future<void>.delayed(const Duration(seconds: 1));
      release.complete();
      a.wire.gate = null;
      final res = await second.timeout(
        const Duration(seconds: 30),
        onTimeout: () => 'never',
      );
      final problems = await oneChat(a, b, aMustHave: ['first']);
      expect(
        [res is Conversation, problems],
        [true, isEmpty],
        reason:
            'the first open gave $first, the second $res\n'
            '${problems.join('\n')}\nalice: ${told(a)}',
      );
    });

    // Changed 2026-12-31. It said "Her open throws". With review 39's
    // own V2 to V4 fixed, an open whose wait has ended, and whose collect
    // read all that waited and found no invitation, joins from the
    // server's snapshot: her first open now gives the chat. The rest
    // stands: one chat, and a message each way.
    test("L6 Bob's commit is kept and his invitation is still on its way "
        'when Alice taps Start chat; it reaches the server just after her '
        "3 s wait has ended. Her open joins from the server's snapshot; "
        'her next Start chat gives the chat, and a message goes each '
        'way', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final held = Completer<void>();
      final release = Completer<void>();
      b.wire.gate = (what, code) async {
        if (code == Label.welcome.code && !held.isCompleted) {
          held.complete();
          await release.future;
        }
      };
      final fb = bob
          .open(a.name)
          .then<Object>((c) => c, onError: (Object e) => e);
      await held.future.timeout(const Duration(seconds: 20));
      Object? first;
      try {
        first = await alice.open(b.name).timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        first = e;
      }
      release.complete();
      b.wire.gate = null;
      final resB = await fb.timeout(const Duration(seconds: 30));
      Object? second;
      try {
        second = await alice.open(b.name).timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        second = e;
      }
      final problems = await oneChat(a, b);
      expect(
        [first is Conversation, second is Conversation, problems],
        [true, true, isEmpty],
        reason:
            "the first open gave $first, the second $second, Bob's $resB\n"
            '${problems.join('\n')}\nalice: ${told(a)}\nbob: ${told(b)}',
      );
    });
  });

  group('a destroy cut between its two steps (the group gone, the id '
      'still listed by the key store)', () {
    test('A1 both tap Start chat and Bob wins; Alice drops her own copy '
        "and the destroy is cut half way. Bob's invitation then comes. "
        'The plan: "The other drops its own copy, collects, and joins by '
        'the invitation": the two end in one chat, his message read', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final held = Completer<void>();
      final release = Completer<void>();
      a.wire.gate = (what, code) async {
        if (code == Label.commit.code && !held.isCompleted) {
          held.complete();
          await release.future;
        }
      };
      var cut = 0;
      a.faults.on = (call, inv) {
        if (call == 'c:destroy' && cut++ == 0) {
          throw const KeysError('the destroy was cut half way');
        }
      };
      final fa = alice
          .open(b.name)
          .then<Object>((c) => c, onError: (Object e) => e);
      await held.future.timeout(const Duration(seconds: 20));
      // Bob's commit is kept; his invitation is held back until Alice's
      // drop has been cut.
      final heldB = Completer<void>();
      final releaseB = Completer<void>();
      b.wire.gate = (what, code) async {
        if (code == Label.welcome.code && !heldB.isCompleted) {
          heldB.complete();
          await releaseB.future;
        }
      };
      final fb = bob
          .open(a.name)
          .then<Object>((c) => c, onError: (Object e) => e);
      await heldB.future.timeout(const Duration(seconds: 20));
      release.complete();
      final resA = await fa.timeout(const Duration(seconds: 30));
      a.faults.on = null;
      a.wire.gate = null;
      final id = pairChatId(
        alice.keys.identity.publicKey,
        bob.keys.identity.publicKey,
        0,
      );
      expect(cut, 1, reason: 'the harness: no destroy: $resA: ${told(a)}');
      await deleteGroupOnly(a.realKeys, id);
      expect(
        [
          await a.realKeys.holds(id),
          a.realKeys.conversations().any(
            (c) => conversationKey(c.id) == conversationKey(id),
          ),
        ],
        [false, true],
        reason: 'the harness: not listed and gone',
      );
      releaseB.complete();
      b.wire.gate = null;
      final resB = await fb.timeout(const Duration(seconds: 30));
      await bob.send(resB as Conversation, 'first');
      final problems = await finish(alice, times: 2);
      problems.addAll(await oneChat(a, b, aMustHave: ['first']));
      expect(
        problems,
        isEmpty,
        reason:
            'alice.open gave $resA\n${problems.join('\n')}\n'
            'alice: ${told(a)}\nbob: ${told(b)}',
      );
    });

    test('A2 Dana must rejoin her chat with Bob, and the destroy of her '
        'stale copy is cut half way. The plan (review 32): the rejoin is '
        '"finished at the next catch-up": a message then goes each '
        'way', () async {
      final d = phone('dana-phone');
      final b = phone('bob-phone');
      d.retry = const Duration(hours: 6);
      b.retry = const Duration(hours: 6);
      final dana = await d.start();
      final bob = await b.start();
      final c = await dana.open(b.name);
      await bob.collect();
      await dana.send(c, 'one');
      await bob.collect();
      await settle(dana);
      await settle(bob);
      await dana.collect();
      await settle(dana);
      d.wire.loseNextPostAnswer = true;
      try {
        await dana.refreshKeys(dana.keys.conversation(c.id));
      } on MailboxError {
        // The answer was lost.
      }
      await d.realKeys.conversation(c.id).discard();
      await bob.collect();
      await settle(bob);
      await bob.refreshKeys(bob.keys.conversation(c.id));
      var cut = 0;
      d.faults.on = (call, inv) {
        if (call == 'c:destroy' && cut++ == 0) {
          throw const KeysError('the destroy was cut half way');
        }
      };
      try {
        await dana.collect();
      } on Object {
        // The failure.
      }
      d.faults.on = null;
      expect(cut, 1, reason: 'the harness: no destroy: ${told(d)}');
      await deleteGroupOnly(d.realKeys, c.id);
      expect(await d.realKeys.holds(c.id), isFalse);
      final problems = <String>[];
      for (var i = 0; i < 3; i++) {
        problems
          ..addAll(await finish(dana, times: 1))
          ..addAll(await finish(bob, times: 1));
      }
      try {
        await dana
            .send(dana.keys.conversation(c.id), 'two')
            .timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        problems.add('Dana cannot send: $e');
      }
      await finish(bob, times: 2);
      try {
        await bob
            .send(bob.keys.conversation(c.id), 'reply')
            .timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        problems.add('Bob cannot send: $e');
      }
      await finish(dana, times: 2);
      expect(
        [b.got, d.got, problems],
        [
          ['one', 'two'],
          ['reply'],
          isEmpty,
        ],
        reason: '${problems.join('\n')}\ndana: ${told(d)}\nbob: ${told(b)}',
      );
    });
  });

  group('a welcome posted raw under the right id, naming the other phone '
      'as its sender', () {
    /// Mallory's own group under the id of Alice's and Bob's chat with Bob
    /// added, its welcome posted to Bob as if from Alice's Device.
    Future<void> forgeAs(
      Phone m,
      Client mallory,
      Client alice,
      Client bob,
    ) async {
      final kp = await mallory.mailbox.takeKeyPackage(bob.device);
      final fake = await m.realKeys.start(
        id: pairChatId(
          alice.keys.identity.publicKey,
          bob.keys.identity.publicKey,
          0,
        ),
      );
      final change = await fake.add([kp!]);
      await fake.confirm();
      m.wire.rewrite = (body) =>
          body.replaceAll('Device/${mallory.device}', 'Device/${alice.device}');
      await mallory.mailbox.send(
        to: bob.device,
        label: Label.welcome,
        bytes: change.welcome!,
      );
      m.wire.rewrite = null;
    }

    for (final how in [
      'nothing fails',
      'the key store fails once at the destroy',
      'the app is killed just after the join',
    ]) {
      test(
        'F5 ($how) a third phone sends Bob an invitation under the id '
        'of his chat with Alice, named as from Alice, before Alice has '
        'started the chat. Alice then starts it. The two end in one '
        "chat, the third phone is in none of Bob's and reads nothing",
        () async {
          final a = phone('alice-phone');
          final b = phone('bob-phone');
          final m = phone('mallory-phone');
          final alice = await a.start();
          var bob = await b.start();
          final mallory = await m.start();
          await forgeAs(m, mallory, alice, bob);
          var joined = false;
          var failed = 0;
          b.faults.on = (call, inv) {
            if (call == 'k:join:after') {
              joined = true;
              if (how.startsWith('the app')) {
                failed++;
                b.faults.die(call);
              }
              return;
            }
            if (joined &&
                how.startsWith('the key store') &&
                call == 'c:destroy' &&
                failed++ == 0) {
              throw const KeysError('the key store failed at the destroy');
            }
          };
          try {
            await bob.collect();
          } on Object {
            // The failure, or the death.
          }
          b.faults.on = null;
          expect(
            [joined, failed],
            [true, if (how.startsWith('nothing')) 0 else 1],
            reason: 'the harness: the forged invitation was not joined',
          );
          if (b.faults.dead) {
            bob = await b.restart();
          }
          final c = await alice.open(b.name);
          await alice.send(c, 'secret');
          final problems = await finish(bob);
          problems.addAll(await oneChat(a, b, bMustHave: ['secret']));
          if ((await memberNames(b)).contains('mallory-phone')) {
            problems.add('Bob ends in a conversation with the third phone');
          }
          await finish(mallory, times: 2);
          if (m.got.isNotEmpty) {
            problems.add('the third phone read ${m.got}');
          }
          expect(
            problems,
            isEmpty,
            reason:
                'the join was ${joined ? '' : 'not '}reached, $failed '
                'failures\n${problems.join('\n')}\n'
                'bob: ${told(b)}\nalice: ${told(a)}',
          );
        },
      );
    }
  });

  group('an invitation joined and not yet checked when the server loses '
      'the first commit', () {
    test("S3 Bob's app is killed just after it joins Alice's invitation; "
        'the server then loses the commit that made the chat. Bob starts '
        'again: review 36, a copy left unchecked "is checked or dropped '
        'before the next collect or open", and nothing on the server now '
        'differs from it. The two end in one chat, her message read', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final alice = await a.start();
      var bob = await b.start();
      final c = await alice.open(b.name);
      await alice.send(c, 'one');
      var died = false;
      b.faults.on = (call, inv) {
        if (call == 'k:join:after') {
          died = true;
          b.faults.die(call);
        }
      };
      try {
        await bob.collect();
      } on Object {
        // Killed.
      }
      expect(died, isTrue, reason: 'the harness: no join was reached');
      final found = await http.get(
        server.base.replace(
          path: '/Communication',
          queryParameters: {
            'identifier': '$commitSystem|${conversationKey(c.id)}:1',
          },
        ),
      );
      final entries =
          (jsonDecode(found.body) as Map<String, dynamic>)['entry']
              as List<dynamic>? ??
          const [];
      expect(entries, hasLength(1), reason: 'the harness: ${found.body}');
      final commitId =
          ((entries.single as Map<String, dynamic>)['resource']
                  as Map<String, dynamic>)['id']
              as String;
      final gone = await http.delete(
        server.base.resolve('Communication/$commitId'),
      );
      expect(gone.statusCode, anyOf(200, 204), reason: 'the harness');
      bob = await b.restart();
      final problems = await finish(bob);
      problems.addAll(await oneChat(a, b, bMustHave: ['one']));
      expect(
        problems,
        isEmpty,
        reason: '${problems.join('\n')}\nbob: ${told(b)}\nalice: ${told(a)}',
      );
    });

    test('E3 Alice starts the chat and changes her key twice before Bob '
        'first collects, so his invitation is two epochs old when he '
        'joins by it (RFC 9420 section 12.4.3.1: a welcome is into the '
        'epoch its commit made; the later commits follow). Bob joins and '
        'a message goes each way', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final alice = await a.start();
      await b.start();
      final c = await alice.open(b.name);
      await alice.send(c, 'one');
      await alice.refreshKeys(c);
      await alice.send(c, 'two');
      await alice.refreshKeys(c);
      await alice.send(c, 'three');
      final problems = await oneChat(
        a,
        b,
        bMustHave: ['one', 'two', 'three'],
      );
      expect(
        problems,
        isEmpty,
        reason: '${problems.join('\n')}\nbob: ${told(b)}\nalice: ${told(a)}',
      );
    });
  });

  group('a phone whose Device the server no longer holds registers again, '
      'with the same keys, under a new Device id', () {
    /// Bob's Device is removed from the server and his app started again:
    /// it registers again. His keys and his chats are untouched.
    Future<Client> again(Phone b) async {
      final was = b.client!.device;
      final gone = await http.delete(server.base.resolve('Device/$was'));
      expect(gone.statusCode, anyOf(200, 204), reason: 'the harness');
      final bob = await b.restart();
      expect(bob.device, isNot(was), reason: 'the harness: the same Device');
      return bob;
    }

    for (final restartAlice in [false, true]) {
      test(
        'V1 (${restartAlice ? 'Alice restarts her app too' : 'Alice '
                  'keeps her app running'}) Alice and Bob have a chat in use. '
        "Bob's Device is removed from the server and his phone registers "
        'again. Each taps Start chat: they are given the chat they had, '
        'and a message goes each way',
        () async {
          final a = phone('alice-phone');
          final b = phone('bob-phone');
          final alice = await a.start();
          var bob = await b.start();
          final c = await alice.open(b.name);
          await alice.send(c, 'one');
          await finish(bob, times: 1);
          await bob.send(bob.keys.conversations().single, 'two');
          await finish(alice, times: 1);
          expect(
            [a.got, b.got],
            [
              ['two'],
              ['one'],
            ],
            reason: 'the harness',
          );
          bob = await again(b);
          if (restartAlice) {
            await a.restart();
          }
          final problems = await oneChat(a, b);
          expect(
            problems,
            isEmpty,
            reason:
                '${problems.join('\n')}\nalice: ${told(a)}\nbob: ${told(b)}',
          );
        },
      );
    }

    test('V2 Alice starts a chat with Bob. Before Bob collects her '
        'invitation his Device is removed from the server and his phone '
        'registers again. Each taps Start chat: they end in one chat and '
        'a message goes each way', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final alice = await a.start();
      await b.start();
      await alice.open(b.name);
      await again(b);
      final problems = await oneChat(a, b);
      expect(
        problems,
        isEmpty,
        reason: '${problems.join('\n')}\nalice: ${told(a)}\nbob: ${told(b)}',
      );
    });

    test('V3 Alice starts a chat with Bob and her invitation waits for '
        "him. Alice's Device is then removed from the server and her "
        'phone registers again; Bob collects. Each taps Start chat: they '
        'end in one chat and a message goes each way', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      await alice.open(b.name);
      await again(a);
      await finish(bob, times: 2);
      final problems = await oneChat(a, b);
      expect(
        problems,
        isEmpty,
        reason: '${problems.join('\n')}\nalice: ${told(a)}\nbob: ${told(b)}',
      );
    });

    test("V4 Bob's app is killed just after it joins Alice's invitation. "
        "Alice's Device is then removed from the server and her phone "
        'registers again; Bob starts his app. Each taps Start chat: they '
        'end in one chat and a message goes each way', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      await alice.open(b.name);
      var died = false;
      b.faults.on = (call, inv) {
        if (call == 'k:join:after') {
          died = true;
          b.faults.die(call);
        }
      };
      try {
        await bob.collect();
      } on Object {
        // Killed.
      }
      expect(died, isTrue, reason: 'the harness: no join was reached');
      await again(a);
      await b.restart();
      final problems = await oneChat(a, b);
      expect(
        problems,
        isEmpty,
        reason: '${problems.join('\n')}\nalice: ${told(a)}\nbob: ${told(b)}',
      );
    });
  });

  group('faults at different steps on the two phones in one round, pairs '
      'review 38 did not take', () {
    /// Review 38's table (B4, B5, B6), with other pairs: for each of
    /// Alice's steps i, Bob's steps i + 2, i + 5, i + a third, i + two
    /// thirds, i + an eighth and i + seven eighths of the way round
    /// (review 38 took i + 1, 3, a quarter, a half, three quarters and all
    /// but one). REVIEW39_SLICE ("2/6": every sixth of Alice's steps from
    /// the third) splits the rows over several runs.
    Future<void> matrix(
      String name, {
      required bool killA,
      required bool killB,
    }) async {
      final bad = <String>[];
      var rounds = 0;
      var round = 0;

      Future<(int, int)> one(int? i, int? j) async {
        final s = await TestServer.start();
        servers.add(s);
        final tag = 'm${round++}-';
        final a = phone('alice-phone', base: s.base, tag: tag);
        final b = phone('bob-phone', base: s.base, tag: tag);
        var alice = await a.start();
        var bob = await b.start();
        var seenA = 0;
        var seenB = 0;
        String? hitA;
        String? hitB;
        a.faults.on = (call, inv) {
          if (isStoreCall(call) && seenA++ == i) {
            hitA = call;
            if (killA) {
              a.faults.die(call);
            }
            throw KeysError('the store failed once at $call');
          }
        };
        b.faults.on = (call, inv) {
          if (isStoreCall(call) && seenB++ == j) {
            hitB = call;
            if (killB) {
              b.faults.die(call);
            }
            throw KeysError('the store failed once at $call');
          }
        };
        final fb = bob
            .open(a.name)
            .then<Object>((c) => c, onError: (Object e) => e)
            .timeout(const Duration(seconds: 60), onTimeout: () => 'never');
        final resA = await alice
            .open(b.name)
            .then<Object>((c) => c, onError: (Object e) => e)
            .timeout(const Duration(seconds: 60), onTimeout: () => 'never');
        final resB = await fb;
        a.faults.on = null;
        b.faults.on = null;
        final problems = <String>[];
        final aMust = <String>[];
        final bMust = <String>[];
        if (resA == 'never' || resB == 'never') {
          problems.add('an open never ended');
        }
        if (a.faults.dead) {
          alice = await a.restart();
        } else if (resA is Conversation) {
          try {
            await alice.send(resA, 'early-a');
            bMust.add('early-a');
          } on Object catch (e) {
            problems.add('alice, given the chat, cannot send: $e');
          }
        }
        if (b.faults.dead) {
          bob = await b.restart();
        } else if (resB is Conversation) {
          try {
            await bob.send(resB, 'early-b');
            aMust.add('early-b');
          } on Object catch (e) {
            problems.add('bob, given the chat, cannot send: $e');
          }
        }
        problems.addAll(
          await oneChat(a, b, aMustHave: aMust, bMustHave: bMust),
        );
        if (problems.isNotEmpty) {
          bad.add(
            '$name at $i, $j ($hitA; $hitB; alice.open gave '
            '${resA is Conversation ? 'the chat' : resA}, bob.open '
            '${resB is Conversation ? 'the chat' : resB}): '
            '${problems.join('; ')}\n'
            '    alice: ${told(a)}\n    bob: ${told(b)}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
        }
        await a.kill();
        a.client = null;
        await b.kill();
        b.client = null;
        await s.stop();
        servers.remove(s);
        phones
          ..remove(a)
          ..remove(b);
        a.dir.deleteSync(recursive: true);
        b.dir.deleteSync(recursive: true);
        rounds++;
        return (seenA, seenB);
      }

      final (nA, nB) = await one(null, null);
      // ignore: avoid_print
      print('$name: clean round, $nA calls on Alice, $nB on Bob');
      final slice = (Platform.environment['REVIEW39_SLICE'] ?? '0/1')
          .split('/')
          .map(int.parse)
          .toList();
      final span = nB + 1;
      for (var i = slice[0]; i < nA + 1; i += slice[1]) {
        final js = {
          for (final d in [
            2,
            5,
            span ~/ 3,
            2 * span ~/ 3,
            span ~/ 8,
            7 * span ~/ 8,
          ])
            (i + d) % span,
        }..remove(i);
        for (final j in js) {
          await one(i, j);
        }
        // ignore: avoid_print
        print('$name: row $i of $nA done, ${bad.length} bad so far');
      }
      // ignore: avoid_print
      print('$name: $nA by $nB steps, $rounds rounds, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }

    test('B7 a store call fails once on Alice and Bob is killed at '
        'another', () {
      return matrix('B7', killA: false, killB: true);
    }, timeout: veryLong);
    test('B8 both apps are killed, each at a different store call', () {
      return matrix('B8', killA: true, killB: true);
    }, timeout: veryLong);
    test('B9 a store call fails once on each phone, a different one', () {
      return matrix('B9', killA: false, killB: false);
    }, timeout: veryLong);
  });
}
