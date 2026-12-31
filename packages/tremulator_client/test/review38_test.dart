// Thirty-eighth fresh review of F01 step 3 (2026-12-30, against d526b1a7):
// new tests against review 37's fix (a copy "in hand", 10acd794) and what
// review 37 did not reach. The harness classes (Faults, FaultyHistory,
// FaultyKeys, TestWire, Phone, the injects) are review 37's own, imported,
// not copied again; only the helpers its main() keeps to itself are
// repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'review37_test.dart' hide main;

const _fhirJson = {'content-type': 'application/fhir+json'};

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review38');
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

  const long = Timeout(Duration(minutes: 40));
  const veryLong = Timeout(Duration(hours: 4));

  group('an invitation into a chat whose rejoin is not finished', () {
    /// Dana and Bob in one chat. Dana's key change reached the server with
    /// its answer lost and her held copy gone, so she must rejoin; Bob has
    /// changed his key since, so the newest snapshot is his. Her collect
    /// rejoins and the key store fails once at the join back: her old copy
    /// is gone and the chat waits, written down, for the next catch-up.
    Future<(Client, Client, Conversation)> midRejoin(Phone d, Phone b) async {
      d.retry = const Duration(hours: 6);
      b.retry = const Duration(hours: 6);
      final dana = await d.start();
      final bob = await b.start();
      final c = await dana.open(b.name);
      await bob.collect();
      await dana.send(c, 'one');
      await bob.collect();
      final his = bob.keys.conversations().single;
      await bob.send(his, 'zero');
      for (var i = 0; i < 2; i++) {
        await dana.collect();
        await settle(dana);
        await settle(bob);
        await bob.collect();
      }
      await settle(dana);
      await settle(bob);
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
      var failed = 0;
      d.faults.on = (call, inv) {
        if (call == 'k:rejoin' && failed++ == 0) {
          throw const KeysError('the key store failed once at the rejoin');
        }
      };
      try {
        await dana.collect();
      } on Object {
        // The failure.
      }
      d.faults.on = null;
      await settle(dana);
      expect(failed, 1, reason: 'the harness: no rejoin: ${d.events}');
      expect(
        await d.realKeys.holds(c.id),
        isFalse,
        reason: 'the harness: the chat is still in the key store',
      );
      return (dana, bob, c);
    }

    /// Mallory's own group under [id] with [victim] added: the welcome,
    /// sent. Her group stays in her key store, so her app reads what is
    /// written to it.
    Future<void> forge(
      Phone m,
      Client mallory,
      Conversation c,
      String victim,
    ) async {
      final kp = await mallory.mailbox.takeKeyPackage(victim);
      final fake = await m.realKeys.start(id: c.id);
      final change = await fake.add([kp!]);
      await fake.confirm();
      await mallory.mailbox.send(
        to: victim,
        label: Label.welcome,
        bytes: change.welcome!,
      );
    }

    /// A message each way between Dana and Bob in [c], and nothing of it
    /// for Mallory.
    Future<List<String>> talk(
      Phone d,
      Phone b,
      Phone? m,
      Conversation c,
    ) async {
      final problems = <String>[];
      final dana = d.client!;
      final bob = b.client!;
      for (var i = 0; i < 3; i++) {
        problems
          ..addAll(await finish(dana, times: 1))
          ..addAll(await finish(bob, times: 1));
      }
      try {
        await dana
            .send(dana.keys.conversation(c.id), 'secret')
            .timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        problems.add('Dana cannot send: $e');
      }
      await finish(bob, times: 2);
      if (m != null) {
        await finish(m.client!, times: 2);
        if (m.got.contains('secret')) {
          problems.add("the third phone read Dana's message to Bob");
        }
      }
      try {
        await bob
            .send(bob.keys.conversation(c.id), 'reply')
            .timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        problems.add('Bob cannot send: $e');
      }
      await finish(dana, times: 2);
      await finish(bob, times: 1);
      if (b.got.where((t) => t == 'secret').length != 1) {
        problems.add('Bob was handed ${b.got}, not secret once');
      }
      if (d.got.where((t) => t == 'reply').length != 1) {
        problems.add('Dana was handed ${d.got}, not reply once');
      }
      final names = await memberNames(d);
      if (names.contains('mallory-phone')) {
        problems.add('Dana ends in a conversation with the third phone');
      }
      return problems;
    }

    test('M0 (the harness) nobody else involved: the next collect finishes '
        'the rejoin and a message goes each way', () async {
      final d = phone('dana-phone');
      final b = phone('bob-phone');
      final (_, _, c) = await midRejoin(d, b);
      final problems = await talk(d, b, null, c);
      expect(
        problems,
        isEmpty,
        reason: '${problems.join('\n')}\ndana: ${d.events}\nbob: ${b.events}',
      );
    });

    test('M1 a third phone sends Dana an invitation under the id of her '
        'chat with Bob while that chat waits to be rejoined. The plan '
        '(review 36): a welcome "that is not the id of this phone\'s chat '
        'with its sender is never joined". Dana never joins it', () async {
      final d = phone('dana-phone');
      final b = phone('bob-phone');
      final m = phone('mallory-phone');
      final (dana, _, c) = await midRejoin(d, b);
      final mallory = await m.start();
      await forge(m, mallory, c, dana.device);
      var joins = 0;
      d.faults.on = (call, inv) {
        if (call == 'k:join:after') {
          joins++;
        }
      };
      await finish(dana, times: 2);
      d.faults.on = null;
      final problems = await talk(d, b, m, c);
      expect(
        [joins, problems],
        [0, isEmpty],
        reason:
            'joined $joins times\n${problems.join('\n')}\n'
            'dana: ${d.events}\nbob: ${b.events}',
      );
    });

    for (final kill in [false, true]) {
      test(
        'M2 (${kill ? 'the app is killed' : 'the key store fails once'} '
        "just after) Dana's phone takes in a third phone's invitation "
        'under the id of her chat with Bob while that chat waits to be '
        'rejoined. Dana then writes to Bob: Bob reads it, the third phone '
        'does not, and Dana is in no conversation with the third phone',
        () async {
          final d = phone('dana-phone');
          final b = phone('bob-phone');
          final m = phone('mallory-phone');
          var (dana, _, c) = await midRejoin(d, b);
          final mallory = await m.start();
          await forge(m, mallory, c, dana.device);
          var joined = false;
          var failed = 0;
          d.faults.on = (call, inv) {
            if (call == 'k:join:after') {
              joined = true;
              if (kill) {
                failed++;
                d.faults.die(call);
              }
              return;
            }
            // The destroy of what was just joined.
            if (joined && !kill && call == 'c:destroy' && failed++ == 0) {
              throw const KeysError('the key store failed at the destroy');
            }
          };
          try {
            await dana.collect();
          } on Object {
            // The failure, or the death.
          }
          d.faults.on = null;
          if (kill) {
            dana = await d.restart();
          }
          final problems = await talk(d, b, m, c);
          expect(
            problems,
            isEmpty,
            reason:
                'the join was ${joined ? '' : 'not '}reached, $failed '
                'failures\n${problems.join('\n')}\n'
                'dana: ${d.events}\nbob: ${b.events}\nmallory: ${m.events}',
          );
        },
      );
    }
  });

  group('a second invitation into a healthy chat', () {
    /// Alice and Bob chat. A third phone sends Bob an invitation under
    /// that chat's id; Bob collects it with one fault from [inject]. Bob
    /// must keep the chat, and a message must go each way.
    Future<void> healthySweep(String name, Inject inject) async {
      final bad = <String>[];
      var n = -1;
      var round = 0;
      for (int? at; n < 0 || at! < n + 1; at = (at ?? -1) + 1) {
        final s = await TestServer.start();
        servers.add(s);
        final tag = 'h${round++}-';
        final a = phone('alice-phone', base: s.base, tag: tag);
        final b = phone('bob-phone', base: s.base, tag: tag);
        final m = phone('mallory-phone', base: s.base, tag: tag);
        final alice = await a.start();
        var bob = await b.start();
        final mallory = await m.start();
        final c = await alice.open(b.name);
        await alice.send(c, 'one');
        await finish(bob, times: 1);
        final kp = await mallory.mailbox.takeKeyPackage(bob.device);
        final fake = await m.realKeys.start(id: c.id);
        final change = await fake.add([kp!]);
        await fake.confirm();
        await mallory.mailbox.send(
          to: bob.device,
          label: Label.welcome,
          bytes: change.welcome!,
        );
        await alice.send(c, 'two');
        final f = await inject(b, at, () => bob.collect());
        if (at == null) {
          n = f.seen;
        }
        if (b.faults.dead) {
          bob = await b.restart();
        }
        final problems = await finish(bob);
        problems.addAll(
          await oneChat(a, b, bMustHave: ['one', 'two']),
        );
        if ((await memberNames(b)).contains('mallory-phone')) {
          problems.add('Bob ends in a conversation with the third phone');
        }
        await finish(mallory, times: 1);
        if (m.got.isNotEmpty) {
          problems.add('the third phone read ${m.got}');
        }
        if (problems.isNotEmpty) {
          bad.add(
            '$name at $at (${f.hit}): ${problems.join('; ')}\n'
            '    bob: ${b.events}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
        }
        for (final p in [a, b, m]) {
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

    test('E1 each call on the key store and history in turn fails once', () {
      return healthySweep('E1', storeFault(isStoreCall));
    }, timeout: long);
    test('E2 the app is killed at each call on its stores in turn', () {
      return healthySweep('E2', storeFault(isStoreCall, kill: true));
    }, timeout: long);
  });

  group('a welcome whose sender lists a key that cannot be read', () {
    /// A Device on the server whose signing key is not base64.
    Future<String> ghost(Uri base) async {
      final r = await http.post(
        base.resolve('Device'),
        headers: _fhirJson,
        body: jsonEncode({
          'resourceType': 'Device',
          'identifier': [
            {'system': deviceNameSystem, 'value': 'ghost-phone'},
            {'system': signingKeySystem, 'value': '*** not a key ***'},
          ],
          'status': 'active',
        }),
      );
      expect(r.statusCode, 201, reason: 'the harness: ${r.body}');
      return (jsonDecode(r.body) as Map<String, dynamic>)['id'] as String;
    }

    test(
      'N1 a third phone posts Bob a welcome naming as its sender a '
      'Device whose signing key cannot be read; Alice then writes to Bob '
      'in their chat: Bob reads her message (review 37, D1: a welcome '
      'whose sender cannot be looked up must not stop every collect)',
      () async {
        final a = phone('alice-phone');
        final b = phone('bob-phone');
        final m = phone('mallory-phone');
        final alice = await a.start();
        final bob = await b.start();
        final mallory = await m.start();
        final c = await alice.open(b.name);
        await finish(bob, times: 1);
        await alice.send(c, 'one');
        await finish(bob, times: 1);
        expect(b.got, ['one']);
        final id = await ghost(server.base);
        final kp = await mallory.mailbox.takeKeyPackage(bob.device);
        final fake = await m.realKeys.start();
        final change = await fake.add([kp!]);
        await fake.confirm();
        m.wire.rewrite = (body) =>
            body.replaceAll('Device/${mallory.device}', 'Device/$id');
        await mallory.mailbox.send(
          to: bob.device,
          label: Label.welcome,
          bytes: change.welcome!,
        );
        m.wire.rewrite = null;
        await alice.send(c, 'two');
        final problems = await finish(bob, times: 4);
        // Once more, a while later: the welcome must not still be there.
        await Future<void>.delayed(const Duration(milliseconds: 500));
        problems.addAll(await finish(bob, times: 2));
        expect(
          b.got,
          ['one', 'two'],
          reason: '${problems.join('\n')}\nbob: ${b.events}',
        );
      },
    );

    test(
      'N2 Bob joins the invitation of a third phone into their own '
      'chat and his app is killed just after the join; the third phone '
      'then makes the signing key its Device lists unreadable. Bob '
      'starts again and Alice writes to him in their chat: Bob reads '
      'her message, and can open his chat with Alice (review 37, D3)',
      () async {
        final a = phone('alice-phone');
        final b = phone('bob-phone');
        final m = phone('mallory-phone');
        final alice = await a.start();
        var bob = await b.start();
        final mallory = await m.start();
        final c = await alice.open(b.name);
        await finish(bob, times: 1);
        await alice.send(c, 'one');
        await finish(bob, times: 1);
        expect(b.got, ['one']);
        await mallory.open(b.name);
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
        final put = await http.put(
          server.base.resolve('Device/${mallory.device}'),
          headers: _fhirJson,
          body: jsonEncode({
            'resourceType': 'Device',
            'id': mallory.device,
            'identifier': [
              {'system': deviceNameSystem, 'value': 'mallory-phone'},
              {'system': signingKeySystem, 'value': '*** not a key ***'},
            ],
            'status': 'active',
          }),
        );
        expect(put.statusCode, 200, reason: 'the harness: ${put.body}');
        bob = await b.restart();
        await alice.send(c, 'two');
        final problems = await finish(bob, times: 4);
        Object? opened;
        try {
          opened = await bob.open(a.name);
        } on Object catch (e) {
          opened = e;
        }
        expect(
          [b.got, opened is Conversation],
          [
            ['one', 'two'],
            true,
          ],
          reason: 'open gave $opened\n${problems.join('\n')}\nbob: ${b.events}',
        );
      },
    );
  });

  group('an invitation that waits for an open of this phone', () {
    /// Both tap Start chat. Alice's offer is held on its way while Bob's
    /// commit is kept and his invitation and first message arrive; a
    /// wake-up collect on Alice then meets the invitation and waits for
    /// her open. [inject] makes one thing fail on Alice in that round.
    /// However it ends, the two must end in one chat with Bob's message
    /// read once.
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
            '    alice: ${a.events}\n    bob: ${b.events}',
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

    test('W7 each call on her stores in turn fails once', () {
      return waitSweep('W7', storeFault(isStoreCall));
    }, timeout: veryLong);
    test('W8 her app is killed at each call on its stores in turn', () {
      return waitSweep('W8', storeFault(isStoreCall, kill: true));
    }, timeout: veryLong);
    test('W9 each of her requests in turn reaches the server and its '
        'answer is lost', () {
      return waitSweep('W9', wireFault(loseAnswer: true));
    }, timeout: long);
    test('W10 her app is killed as each of her requests in turn leaves', () {
      return waitSweep('W10', wireFault(loseAnswer: false, kill: true));
    }, timeout: long);
    test('W11 each history call in turn does its work and then fails', () {
      return waitSweep('W11', historyFailsAfterWriting());
    }, timeout: long);

    test('C1 the app is closed while a collect waits, with an invitation, '
        "for an open whose offer is still on its way; the offer's answer "
        'then comes. The close ends, and after the next start the two end '
        "in one chat with Bob's message read", () async {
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
      final closed = alice.close().then<Object>(
        (_) => 'closed',
        onError: (Object e) => e,
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      release.complete();
      final ended = await Future.wait([
        fa.timeout(const Duration(seconds: 30), onTimeout: () => 'never'),
        collected.timeout(
          const Duration(seconds: 30),
          onTimeout: () => 'never',
        ),
        closed.timeout(const Duration(seconds: 30), onTimeout: () => 'never'),
      ]);
      a.wire.gate = null;
      await a.restart();
      final problems = [
        if (ended.contains('never')) 'something never ended: $ended',
        ...await oneChat(a, b, aMustHave: ['first']),
      ];
      expect(
        problems,
        isEmpty,
        reason:
            'open, collect, close ended as $ended\n${problems.join('\n')}\n'
            'alice: ${a.events}\nbob: ${b.events}',
      );
    });
  });

  group('Start chat while wake-ups keep coming', () {
    test('L1 Bob made the chat and his invitation waits. Alice is on a '
        'slow link (0.3 s a request) and taps Start chat; wake-ups reach '
        'her phone every 0.4 s for 14 s, each starting a collect as a '
        'ping does. The plan: open collects "again every collectRetry for '
        'inviteWait" (3 s here) "then throws": her open ends, with the '
        'chat or an error, within 9 s', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final cb = await bob.open(a.name);
      await bob.send(cb, 'first');
      a.wire.gate = (what, code) =>
          Future<void>.delayed(const Duration(milliseconds: 300));
      final clock = Stopwatch()..start();
      Duration? ended;
      Object? res;
      final fa = alice
          .open(b.name)
          .then<void>(
            (c) {
              res = c;
              ended = clock.elapsed;
            },
            onError: (Object e) {
              res = e;
              ended = clock.elapsed;
            },
          );
      // The open's own collect is running before the first ping.
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      var pings = 0;
      while (clock.elapsed < const Duration(seconds: 14)) {
        pings++;
        unawaited(
          alice.collect().then<void>((_) {}, onError: (Object _) {}),
        );
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
      await fa.timeout(const Duration(seconds: 60));
      a.wire.gate = null;
      // ignore: avoid_print
      print('L1: open ended after $ended with $res; $pings pings');
      expect(
        ended,
        lessThan(const Duration(seconds: 9)),
        reason:
            'open gave ${res is Conversation ? 'the chat' : res} after '
            '$ended, $pings pings\nalice: ${a.events}\n'
            'requests: ${a.wire.made.length}',
      );
    });
  });

  group('Start chat on a link slower than the wait', () {
    // Written 2026-12-30 as "her open gives the chat", with the open made
    // to wait for its collect past the wait. Review 39 (L2 to L5) showed
    // that a read the link holds then holds the open, against the plan
    // ("then throws, and the next open looks again"). Changed 2026-12-31
    // to what the plan says: an open may give up at the wait, a later one
    // gives the chat, and it is the chat joined by the invitation, so
    // what Bob wrote before is read.
    test('L2 Bob made the chat and his invitation and a message wait on '
        'the server. Alice is on a slow link (1 s a request) and taps '
        'Start chat, her wait for an invitation 3 s: within three taps '
        'she has the chat, joined by the invitation and not from the '
        "server's snapshot, and Bob's message is read", () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final cb = await bob.open(a.name);
      await bob.send(cb, 'first');
      a.wire.gate = (what, code) =>
          Future<void>.delayed(const Duration(seconds: 1));
      final results = <Object>[];
      for (var i = 0; i < 3 && results.whereType<Conversation>().isEmpty; i++) {
        try {
          results.add(await alice.open(b.name));
        } on MailboxError catch (e) {
          results.add(e);
        }
      }
      a.wire.gate = null;
      await finish(alice, times: 2);
      // Start chat gives the chat once the invitation is joined, with the
      // collect still reading; a collect asked for meanwhile is folded into
      // it and returns at once, so finish can end first. Measured
      // 2026-12-31 at twelve link speeds: read in all twelve, up to 2.2 s
      // after finish in six of them.
      final patience = Stopwatch()..start();
      while (a.got.isEmpty && patience.elapsed.inSeconds < 20) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final events = a.events;
      expect(
        [
          results.last is Conversation,
          events.contains('joined-from-snapshot'),
          a.got,
        ],
        [
          true,
          false,
          ['first'],
        ],
        reason: 'opens gave $results\nalice: ${a.events}',
      );
    });
  });

  group('a third phone takes the id with a commit that cannot be read', () {
    for (final what in [
      'no bytes',
      'a real snapshot, its second half random',
      'a real snapshot, its last byte changed',
      'a key package',
      'half a real snapshot',
      "the third phone's snapshot of another chat",
      "the third phone's snapshot under this id",
    ]) {
      test('G1 ($what beside it) Alice and Bob each tap Start chat: they '
          'end in one chat and a message goes each way (the plan: "A slot '
          'taken by anyone else is skipped and the next number tried, by '
          'both phones alike")', () async {
        final a = phone('alice-phone');
        final b = phone('bob-phone');
        final m = phone('mallory-phone');
        final alice = await a.start();
        final bob = await b.start();
        final mallory = await m.start();
        final id = pairChatId(
          alice.keys.identity.publicKey,
          bob.keys.identity.publicKey,
          0,
        );
        final kp = await mallory.mailbox.takeKeyPackage(bob.device);
        final other = await m.realKeys.start();
        final otherChange = await other.add([kp!]);
        final kp2 = await mallory.mailbox.takeKeyPackage(bob.device);
        final same = await m.realKeys.start(id: id);
        final sameChange = await same.add([kp2!]);
        final real = sameChange.snapshot.groupInfo;
        final beside = switch (what) {
          'no bytes' => Uint8List(0),
          'a real snapshot, its second half random' => Uint8List.fromList([
            ...real.sublist(0, real.length ~/ 2),
            ...randomKey(),
            ...randomKey(),
          ]),
          'a real snapshot, its last byte changed' => Uint8List.fromList([
            ...real.sublist(0, real.length - 1),
            real.last ^ 0x55,
          ]),
          'a key package' => await m.realKeys.makeKeyPackage(),
          'half a real snapshot' => Uint8List.sublistView(
            real,
            0,
            real.length ~/ 2,
          ),
          "the third phone's snapshot of another chat" =>
            otherChange.snapshot.groupInfo,
          _ => real,
        };
        expect(
          await mallory.mailbox.sendCommit(
            to: [bob.device, alice.device],
            conversation: id,
            epoch: BigInt.one,
            commit: sameChange.commit,
            groupInfo: beside,
          ),
          isTrue,
          reason: 'the harness: the commit was not taken',
        );
        await other.destroy();
        await same.destroy();
        final problems = await oneChat(a, b);
        expect(
          problems,
          isEmpty,
          reason:
              '${problems.join('\n')}\nalice: ${a.events}\nbob: ${b.events}',
        );
      });
    }
  });

  group('three phones', () {
    /// Alice, Bob and Carol each tap Start chat with the other two at the
    /// same moment; with [collects], each phone's wake-up collects run all
    /// the while. Nothing fails: each pair ends in one chat, and a message
    /// goes each way in each.
    Future<void> threeAtOnce(
      String name, {
      required bool collects,
      int rounds = 6,
    }) async {
      final bad = <String>[];
      for (var round = 0; round < rounds; round++) {
        final s = await TestServer.start();
        servers.add(s);
        final tag = 't$round-';
        final ps = [
          for (final who in ['alice', 'bob', 'carol'])
            phone('$who-phone', base: s.base, tag: tag),
        ];
        for (final p in ps) {
          await p.start();
        }
        // When each request left and each event was first seen (to 20 ms),
        // printed for a round that goes wrong.
        final clock = Stopwatch()..start();
        final line = <Phone, List<String>>{for (final p in ps) p: []};
        final seenEvents = <Phone, int>{for (final p in ps) p: 0};
        void noteEvents() {
          for (final p in ps) {
            for (var i = seenEvents[p]!; i < p.log.length; i++) {
              line[p]!.add(
                '${clock.elapsedMilliseconds} EVENT ${p.log[i]['event']} '
                '${p.log[i]['error'] ?? ''}',
              );
            }
            seenEvents[p] = p.log.length;
          }
        }

        final sampler = Timer.periodic(
          const Duration(milliseconds: 20),
          (_) => noteEvents(),
        );
        for (final p in ps) {
          p.wire.gate = (what, code) async {
            line[p]!.add('${clock.elapsedMilliseconds} $what ${code ?? ''}');
          };
        }
        var opening = true;
        final waking = <Future<void>>[];
        if (collects) {
          for (final p in ps) {
            waking.add(() async {
              while (opening) {
                await p.client!.collect().then<void>(
                  (_) {},
                  onError: (Object _) {},
                );
                // Not oftener: three phones collecting every 40 ms were
                // answered 429 by the test server (600 requests a minute).
                await Future<void>.delayed(const Duration(seconds: 2));
              }
            }());
          }
        }
        final problems = <String>[];
        final late = <String>[];
        final opens = <Future<void>>[];
        for (final p in ps) {
          for (final q in ps) {
            if (identical(p, q)) {
              continue;
            }
            opens.add(() async {
              final took = Stopwatch()..start();
              try {
                await p.client!
                    .open(q.name)
                    .timeout(const Duration(seconds: 40));
              } on Object catch (e) {
                final what =
                    'nothing failed and ${p.name}.open(${q.name}) threw '
                    'after ${took.elapsedMilliseconds} ms: $e';
                // The plan lets an open give up on an invitation that is
                // late ("then throws, and the next open looks again"), and
                // in this one process three phones and the server are
                // slow: noted, and the round judged by how it ends. L1 has
                // the case where the wait is held past its limit.
                if ('$e'.contains('its invitation has not arrived')) {
                  late.add(what);
                } else {
                  problems.add(what);
                }
              }
            }());
          }
        }
        await Future.wait(opens);
        opening = false;
        await Future.wait(waking);
        sampler.cancel();
        noteEvents();
        for (final p in ps) {
          p.wire.gate = null;
        }
        final threw = problems.isNotEmpty;
        for (final l in late) {
          // ignore: avoid_print
          print('LATE $name round $round: $l');
        }
        final pairs = [(ps[0], ps[1]), (ps[0], ps[2]), (ps[1], ps[2])];
        for (final (x, y) in pairs) {
          problems.addAll(
            await oneChat(
              x,
              y,
              aHolds: 2,
              bHolds: 2,
              ping: '${x.name[0]}${y.name[0]}',
            ),
          );
        }
        if (problems.isNotEmpty) {
          bad.add(
            '$name round $round: ${problems.join('; ')}\n'
            '${[for (final p in ps) '    ${p.name}: ${p.events}'].join('\n')}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
          if (threw) {
            for (final p in ps) {
              // ignore: avoid_print
              print('TIMELINE ${p.name}\n  ${line[p]!.join('\n  ')}');
            }
          }
        }
        for (final p in ps) {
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

    test('T1 each taps Start chat with the other two at once', () {
      return threeAtOnce('T1', collects: false);
    }, timeout: long);
    test('T2 the same while wake-up collects run on all three', () {
      return threeAtOnce('T2', collects: true);
    }, timeout: long);
  });

  group('faults at different steps on the two phones in one round', () {
    /// Both tap Start chat at once. On Alice the [i]th call on her stores
    /// fails once (or, with [killA], kills her app); on Bob the [j]th
    /// kills his app (or, without [killB], fails once). Six of Bob's steps
    /// for each of Alice's; each round must end in one chat.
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
            '    alice: ${a.events}\n    bob: ${b.events}',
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
      // Not every pair: a round takes about 15 s and the whole table is
      // some thousands of rounds. For each of Alice's steps, six of Bob's,
      // spread over his: the next, the third on, and a quarter, a half,
      // three quarters and all but one of the way round. REVIEW38_SLICE
      // ("2/6": every sixth of Alice's steps, starting at the third) splits
      // the rows over several runs.
      final slice = (Platform.environment['REVIEW38_SLICE'] ?? '0/1')
          .split('/')
          .map(int.parse)
          .toList();
      final span = nB + 1;
      for (var i = slice[0]; i < nA + 1; i += slice[1]) {
        final js = {
          for (final d in [
            1,
            3,
            span ~/ 4,
            span ~/ 2,
            3 * span ~/ 4,
            span - 1,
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

    test('B4 a store call fails once on Alice and Bob is killed at '
        'another', () {
      return matrix('B4', killA: false, killB: true);
    }, timeout: veryLong);
    test('B5 both apps are killed, each at a different store call', () {
      return matrix('B5', killA: true, killB: true);
    }, timeout: veryLong);
    test('B6 a store call fails once on each phone, a different one', () {
      return matrix('B6', killA: false, killB: false);
    }, timeout: veryLong);
  });

  group('a phone replaced under the same name', () {
    test('S1 Bob reinstalls the app (new keys, the same name) before he '
        'has any chat. He and Alice each tap Start chat: they end in one '
        'chat and a message goes each way', () async {
      final a = phone('alice-phone');
      final old = phone('bob-phone', tag: 'old-');
      await a.start();
      await old.start();
      await old.kill();
      old.client = null;
      final b = phone('bob-phone', tag: 'new-');
      await b.start();
      final problems = await oneChat(a, b);
      expect(
        problems,
        isEmpty,
        reason: '${problems.join('\n')}\nalice: ${a.events}\nbob: ${b.events}',
      );
    });

    test('S2 Alice started a chat with Bob. Bob gets a new phone: new '
        'keys, his Device on the server now lists the new signing key, '
        'and his old key packages are gone. Each taps Start chat: they '
        'end in one chat and a message goes each way', () async {
      final a = phone('alice-phone');
      final old = phone('bob-phone', tag: 'old-');
      final alice = await a.start();
      final was = await old.start();
      final c = await alice.open(old.name);
      await alice.send(c, 'one');
      await finish(was, times: 1);
      expect(old.got, ['one']);
      final device = was.device;
      await old.kill();
      old.client = null;
      // The old phone's key packages go with it.
      final sweeper = Mailbox(base: server.base);
      while (await sweeper.takeKeyPackage(device) != null) {}
      sweeper.close();
      final b = phone('bob-phone', tag: 'new-');
      final bob = await b.start();
      expect(bob.device, device, reason: 'the harness: another Device');
      final put = await http.put(
        server.base.resolve('Device/$device'),
        headers: _fhirJson,
        body: jsonEncode({
          'resourceType': 'Device',
          'id': device,
          'identifier': [
            {'system': deviceNameSystem, 'value': 'bob-phone'},
            {
              'system': signingKeySystem,
              'value': base64Url.encode((await b.identity).publicKey),
            },
          ],
          'status': 'active',
        }),
      );
      expect(put.statusCode, 200, reason: 'the harness: ${put.body}');
      expect(
        await alice.mailbox.signingKeyOf(device),
        (await b.identity).publicKey,
        reason: 'the harness: the new key is not listed',
      );
      // Alice still holds the old chat, with a phone that is gone.
      final problems = await oneChat(a, b, aHolds: 2);
      expect(
        problems,
        isEmpty,
        reason: '${problems.join('\n')}\nalice: ${a.events}\nbob: ${b.events}',
      );
    });
  });
}
