// Fortieth fresh review of F01 step 3 (2026-12-31, against e2532631): new
// tests against the join from the server's snapshot, the bounded wait for
// an invitation, the member's Device looked up at each use, the franking
// tag (U11) and a welcome left on the server. The harness classes are
// review 37's own, imported; the helpers its main() keeps to itself are
// repeated here, as review 39 does.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/src/content.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'review37_test.dart' hide main;

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review40');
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

  /// The phone's Device is removed from the server and its app started
  /// again: it registers under a new id, its keys and chats untouched.
  /// (Review 39's.)
  Future<Client> again(Phone p) async {
    final was = p.client!.device;
    // An invitation waiting for it is lost: taken off the server here.
    // It used to be lost by being addressed to an id its phone had left;
    // since the forty-first review a phone collects for those ids too
    // (R3), and would join by it.
    final waiting = await http.get(
      p.base.resolve('Communication?recipient=Device/$was&_count=100'),
    );
    final found = jsonDecode(waiting.body) as Map<String, dynamic>;
    for (final e in found['entry'] as List<dynamic>? ?? const <dynamic>[]) {
      final r = (e as Map<String, dynamic>)['resource'] as Map<String, dynamic>;
      if (jsonEncode(r['category']).contains('"${Label.welcome.code}"')) {
        final id = r['id'] as String;
        final d = await http.delete(p.base.resolve('Communication/$id'));
        expect(d.statusCode, anyOf(200, 204), reason: 'the harness');
      }
    }
    final gone = await http.delete(p.base.resolve('Device/$was'));
    expect(gone.statusCode, anyOf(200, 204), reason: 'the harness');
    final c = await p.restart();
    expect(c.device, isNot(was), reason: 'the harness: the same Device');
    return c;
  }

  /// Dana and Bob in one chat, a message each way read. No timer collects
  /// on its own.
  Future<(Phone, Client, Phone, Client, Conversation)> pair({
    Uri? base,
    String tag = '',
  }) async {
    final d = phone('dana-phone', base: base, tag: tag)
      ..retry = const Duration(hours: 6);
    final b = phone('bob-phone', base: base, tag: tag)
      ..retry = const Duration(hours: 6);
    final dana = await d.start();
    final bob = await b.start();
    final c = await dana.open(b.name);
    await bob.collect();
    await dana.send(c, 'one');
    await bob.collect();
    await bob.send(bob.keys.conversations().single, 'zero');
    await dana.collect();
    for (var i = 0; i < 2; i++) {
      await settle(dana);
      await settle(bob);
      await bob.collect();
      await dana.collect();
    }
    await settle(dana);
    await settle(bob);
    expect(
      [b.got, d.got],
      [
        ['one'],
        ['zero'],
      ],
      reason: 'the harness',
    );
    return (d, dana, b, bob, c);
  }

  /// Runs [one] with nothing failing (null), which says how many steps
  /// there are, then once for each step, ten at a time, each on a server
  /// and phones of its own. Returns the number of steps.
  Future<int> eachStep(
    Future<int> Function(int? at, TestServer s, String tag) one,
  ) async {
    // Two starting together can be given one free port: tried again.
    Future<TestServer> serve() async {
      for (var tries = 0; ; tries++) {
        try {
          return await TestServer.start();
        } on SocketException {
          if (tries == 9) {
            rethrow;
          }
          await Future<void>.delayed(Duration(milliseconds: 50 * tries + 50));
        }
      }
    }

    Future<int> round(int? at) async {
      final s = await serve();
      servers.add(s);
      final n = await one(at, s, 'r${at ?? 'clean'}-');
      await s.stop();
      servers.remove(s);
      return n;
    }

    final n = await round(null);
    var next = 0;
    await Future.wait([
      for (var w = 0; w < 10; w++)
        () async {
          while (next < n) {
            await round(next++);
            // ignore: avoid_print
            print('  $next of $n steps begun');
          }
        }(),
    ]);
    return n;
  }

  /// Dana's key change reaches the server and her phone loses it: she must
  /// rejoin. (Review 34's.)
  Future<void> breakStep(Phone d, Client dana, Conversation c) async {
    d.wire.loseNextPostAnswer = true;
    await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
    await d.realKeys.conversation(c.id).discard();
  }

  /// U11's start: Dana must rejoin, and Bob's 'meanwhile', written in the
  /// epoch she will never be in, is on the server with its answer lost, so
  /// his outbox will send it again.
  Future<void> loseAndKeep(
    Phone d,
    Client dana,
    Phone b,
    Client bob,
    Conversation c, {
    String text = 'meanwhile',
  }) async {
    await bob.collect();
    await breakStep(d, dana, c);
    await bob.collect();
    b.wire.loseNextPostAnswer = true;
    await expectLater(
      bob.send(bob.keys.conversations().single, text),
      throwsA(isA<MailboxError>()),
    );
  }

  int shownTo(Client cl, Conversation c, String text) => cl
      .messages(c.id, limit: 100000)
      .where((m) => !m.outgoing && m.text == text)
      .length;

  bool marks(String call, Invocation inv, MarkKind kind) =>
      call == 'h:mark' && inv.positionalArguments.first == kind;

  /// A third phone joins [id] as RFC 9420 section 12.4.3.2 lets anyone
  /// holding the snapshot do, from what anyone can read on the server, and
  /// posts its commit as the next one.
  Future<Conversation> gatecrash(
    Phone m,
    Client mallory,
    Uint8List id,
    Client peer,
  ) async {
    Envelope? newest;
    var epoch = BigInt.zero;
    while (true) {
      final next = await mallory.mailbox.commitAfter(id, epoch);
      if (next == null) {
        break;
      }
      newest = next;
      epoch += BigInt.one;
    }
    final snapshot = Snapshot(groupInfo: newest!.extra[0]);
    final r = await m.realKeys.rejoin(
      snapshot,
      id: id,
      trusted: [peer.keys.identity.publicKey],
    );
    expect(
      await mallory.mailbox.sendCommit(
        to: [peer.device],
        conversation: id,
        epoch: epoch + BigInt.one,
        commit: r.commit,
        groupInfo: (await r.conversation.snapshot()).groupInfo,
      ),
      isTrue,
      reason: 'the harness',
    );
    return r.conversation;
  }

  /// The third phone follows the commits, then tries to read what waits
  /// on the server for [reader].
  Future<List<String>> overhears(
    Client mallory,
    Conversation hers,
    Client reader,
  ) async {
    while (true) {
      final next = await mallory.mailbox.commitAfter(
        hers.id,
        await hers.epoch(),
      );
      if (next == null) {
        break;
      }
      await hers.receive(next.bytes);
    }
    final read = <String>[];
    for (final e in await reader.mailbox.collect()) {
      if (e.label != Label.message) {
        continue;
      }
      try {
        final r = await hers.receive(e.bytes);
        if (r is ReceivedMessage) {
          read.add(utf8.decode(Content.decode(r.bytes).content));
        }
      } on KeysError {
        // Not readable to the third phone.
      }
    }
    return read;
  }

  /// Does [then] as [p]'s next commit offer leaves, or the one after
  /// [skip] more.
  void atCommitOffer(Phone p, Future<void> Function() then, {int skip = 0}) {
    var seen = 0;
    p.wire.gate = (what, code) async {
      if (code == Label.commit.code && seen++ == skip) {
        await then();
      }
    };
  }

  group("the join from the server's snapshot", () {
    for (final how in [
      'nothing fails',
      "the answer to Alice's join is lost",
      "Alice's join does not reach the server",
      "Alice's app dies as the join is offered",
    ]) {
      test('J1 ($how) Bob made the chat, his invitation went to a Device '
          'Alice no longer has, a third phone has joined his chat and Bob '
          'has changed his key since. Alice taps Start chat, twice, and '
          'writes if she is given a chat. The plan: "the conversation '
          'joined must hold the two and nobody else, or it is dropped": '
          'the third phone reads nothing of hers', () async {
        final a = phone('alice-phone');
        final b = phone('bob-phone')..retry = const Duration(hours: 6);
        final m = phone('mallory-phone');
        await a.start();
        final bob = await b.start();
        final mallory = await m.start();
        final cb = await bob.open(a.name);
        var alice = await again(a);
        final hers = await gatecrash(m, mallory, cb.id, bob);
        await bob.collect();
        await bob.refreshKeys(cb);
        expect(
          (await bob.keys.conversation(cb.id).members()).length,
          3,
          reason: 'the harness: the third phone is not in: ${told(b)}',
        );
        if (!how.startsWith('nothing')) {
          atCommitOffer(a, () async {
            a.wire
              ..failRequestAt = a.wire.requests
              ..loseAnswer = how.contains('answer')
              ..killThere = how.contains('dies');
          });
        }
        final gave = <String>[];
        for (var i = 0; i < 2; i++) {
          Object? res;
          try {
            res = await alice.open(b.name);
          } on Object catch (e) {
            res = e;
          }
          a.wire
            ..gate = null
            ..failRequestAt = null;
          gave.add(res is Conversation ? 'the chat' : '$res');
          if (a.faults.dead) {
            alice = await a.restart();
            await finish(alice, times: 1);
          } else if (res is Conversation) {
            try {
              await alice.send(res, 'secret');
            } on Object catch (e) {
              gave.add('sending threw $e');
            }
          }
        }
        final read = await overhears(mallory, hers, bob);
        expect(
          read,
          isEmpty,
          reason:
              'the opens gave $gave; Alice is in a chat with '
              '${await memberNames(a)}\nalice: ${told(a)}',
        );
      });
    }

    test('J0 the same third phone, the chat joined by its invitation in '
        "the ordinary way: what the signed roster's absence (F26) already "
        'lets it read, pinned so J1 can be weighed', () async {
      final a = phone('alice-phone')..retry = const Duration(hours: 6);
      final b = phone('bob-phone')..retry = const Duration(hours: 6);
      final m = phone('mallory-phone');
      final alice = await a.start();
      final bob = await b.start();
      final mallory = await m.start();
      final cb = await bob.open(a.name);
      await alice.collect();
      final hers = await gatecrash(m, mallory, cb.id, bob);
      await bob.collect();
      await alice.collect();
      await alice.send(alice.keys.conversation(cb.id), 'secret');
      final read = await overhears(mallory, hers, bob);
      // ignore: avoid_print
      print('J0: the third phone read $read');
      expect(read, ['secret']);
    });

    test("J2 Bob's invitation is lost and the newest commit under the id is "
        "a third phone's. One request of Alice's Start chat fails, each in "
        'turn. The plan: a snapshot signed by neither "is not joined from, '
        'and the open fails as before"; and a message "stays there, shown '
        'as not sent, until the server has taken it for every recipient". '
        'If she is given a chat, what she writes there reaches Bob or is '
        'shown as not sent', () async {
      final bad = <String>[];
      int? n;
      for (int? at; n == null || at! < n; at = (at ?? -1) + 1) {
        final s = await TestServer.start();
        servers.add(s);
        final tag = 'j2-$at-';
        final a = phone('alice-phone', base: s.base, tag: tag)
          ..inviteWait = const Duration(seconds: 1);
        final b = phone('bob-phone', base: s.base, tag: tag);
        final m = phone('mallory-phone', base: s.base, tag: tag);
        await a.start();
        final bob = await b.start();
        final mallory = await m.start();
        final cb = await bob.open(a.name);
        final alice = await again(a);
        final kp = await mallory.mailbox.takeKeyPackage(bob.device);
        final fake = await m.realKeys.start(id: cb.id);
        final change = await fake.add([kp!]);
        expect(
          await mallory.mailbox.sendCommit(
            to: [bob.device],
            conversation: cb.id,
            epoch: BigInt.two,
            commit: change.commit,
            groupInfo: change.snapshot.groupInfo,
          ),
          isTrue,
          reason: 'the harness',
        );
        final f = await wireFault(loseAnswer: false)(
          a,
          at,
          () => alice.open(b.name),
        );
        if (at == null) {
          n = f.seen;
        }
        Object? res;
        for (var i = 0; i < 2 && res is! Conversation; i++) {
          await finish(alice, times: 1);
          try {
            res = await alice.open(b.name);
          } on Object catch (e) {
            res = e;
          }
        }
        if (res is Conversation) {
          var threw = '';
          try {
            await alice.send(res, 'are you there');
          } on Object catch (e) {
            threw = '$e';
          }
          await finish(bob, times: 2);
          final unsent = alice.unsent(res.id).length;
          if (!b.got.contains('are you there') && unsent == 0) {
            bad.add(
              'request $at (${f.hit}) failed: Alice was given a chat, her '
              'message is shown as sent${threw.isEmpty ? '' : ' ($threw)'} '
              'and Bob never reads it (rows told ${b.told})\n'
              '   alice: ${told(a)}\n   bob: ${told(b)}',
            );
          }
        }
        for (final p in [a, b, m]) {
          await p.kill();
          p.client = null;
        }
        await s.stop();
        servers.remove(s);
      }
      // ignore: avoid_print
      print('J2: $n steps, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);

    for (final when in ['before', 'after']) {
      test("J3 Bob's invitation went to a Device Alice no longer has. Bob "
          'writes to her $when she taps Start chat and joins from the '
          'snapshot. The plan: a message that cannot be read leaves "a row '
          'in the message\'s place": Alice reads it, or is shown that '
          'something could not be read', () async {
        final a = phone('alice-phone');
        final b = phone('bob-phone');
        await a.start();
        final bob = await b.start();
        final cb = await bob.open(a.name);
        final alice = await again(a);
        if (when == 'before') {
          await bob.send(cb, 'the potassium is 6.9');
        }
        final ca = await alice.open(b.name);
        if (when == 'after') {
          await finish(bob, times: 1);
          await bob.send(cb, 'the potassium is 6.9');
        }
        await finish(alice);
        await finish(bob);
        await finish(alice);
        final read = shownTo(alice, ca, 'the potassium is 6.9');
        final unreadable = rows(alice, ca).length;
        expect(
          read + unreadable,
          1,
          reason:
              'Alice is shown it $read times and $unreadable rows; it is '
              'on the server no longer (${await alice.mailbox.pending()} '
              'waiting); unsent on Bob: ${bob.unsent(cb.id).length}\n'
              'alice: ${told(a)}',
        );
      });
    }

    test('J4 both phones lost their stores and kept their keys; the server '
        'still holds the first commit of the chat. Both tap Start chat at '
        'once, five times over: one chat, a message each way', () async {
      final bad = <String>[];
      for (var i = 0; i < 5; i++) {
        final s = await TestServer.start();
        servers.add(s);
        final a = phone('alice-phone', base: s.base, tag: 'w$i-')
          ..inviteWait = const Duration(seconds: 1);
        final b = phone('bob-phone', base: s.base, tag: 'w$i-')
          ..inviteWait = const Duration(seconds: 1);
        final alice0 = await a.start();
        final bob0 = await b.start();
        await alice0.open(b.name);
        await finish(bob0, times: 1);
        for (final p in [a, b]) {
          await p.kill();
          p.dir
            ..deleteSync(recursive: true)
            ..createSync();
          Directory('${p.dir.path}/vault').createSync();
        }
        final alice = await a.start();
        final bob = await b.start();
        final res = await Future.wait([
          alice
              .open(b.name)
              .then<Object>((_) => 'the chat', onError: (Object e) => e),
          bob
              .open(a.name)
              .then<Object>((_) => 'the chat', onError: (Object e) => e),
        ]);
        final problems = await oneChat(a, b);
        if (problems.isNotEmpty) {
          bad.add('round $i gave $res: ${problems.join('; ')}\n${told(a)}');
        }
        expect(
          a.count('joined-from-snapshot') + b.count('joined-from-snapshot'),
          greaterThan(0),
          reason: 'the harness: no join from the snapshot',
        );
      }
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);

    /// Bob made the chat and his invitation went to a Device Alice no
    /// longer has. For each step [inject] can act at in her next Start
    /// chat, the two must end in one chat, a message each way.
    Future<void> joinSweep(
      String name,
      Inject Function(Phone a, Phone b) inject,
    ) async {
      final bad = <String>[];
      final other = <String>[];
      final n = await eachStep((at, s, tag) async {
        final a = phone('alice-phone', base: s.base, tag: tag)
          ..inviteWait = const Duration(seconds: 1);
        final b = phone('bob-phone', base: s.base, tag: tag);
        await a.start();
        final bob = await b.start();
        await bob.open(a.name);
        final alice = await again(a);
        Object? res;
        final f = await inject(a, b)(a, at, () async {
          res = await alice.open(b.name);
        });
        final problems = <String>[];
        final must = <String>[];
        if (a.faults.dead) {
          await a.restart();
        } else if (res is Conversation) {
          try {
            await alice.send(res! as Conversation, 'early-a');
            must.add('early-a');
          } on Object catch (e) {
            problems.add('alice, given the chat, cannot send: $e');
          }
        }
        problems.addAll(await oneChat(a, b, bMustHave: must));
        // Which rounds did not end in a join from the snapshot; a death
        // after the join is finished by offering its commit again.
        if (a.events.contains('joined') ||
            ![
              'joined-from-snapshot',
              'rejoined',
              'commit-reoffered',
            ].any(a.events.contains)) {
          other.add('$at (${f.hit}): ${a.events}');
        }
        if (problems.isNotEmpty) {
          bad.add(
            '$name at $at (${f.hit}; threw ${f.threw}): '
            '${problems.join('; ')}\n    alice: ${told(a)}\n'
            '    bob: ${told(b)}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
        }
        for (final p in [a, b]) {
          await p.kill();
          p.client = null;
        }
        return f.seen;
      });
      // ignore: avoid_print
      print('$name: $n steps, ${bad.length} bad; not by the snapshot: $other');
      expect(bad, isEmpty, reason: bad.join('\n'));
      expect(
        other.where((o) => o.startsWith('null ')),
        isEmpty,
        reason: 'the harness: with no failure she joins from the snapshot',
      );
      expect(other.length, lessThan(n / 2), reason: 'the harness: $other');
    }

    final injects = <String, Inject Function(Phone a, Phone b)>{
      'each store call fails once': (a, b) => storeFault(isStoreCall),
      'the app dies at each store call': (a, b) =>
          storeFault(isStoreCall, kill: true),
      'each history call works and then fails': (a, b) =>
          historyFailsAfterWriting(),
      'each request fails': (a, b) => wireFault(loseAnswer: false),
      'each answer is lost': (a, b) => wireFault(loseAnswer: true),
      'the app dies with each answer lost': (a, b) =>
          wireFault(loseAnswer: true, kill: true),
      'a collect starts at each store call': (a, b) => collectAtStoreCall(),
      'Bob changes his key as each request leaves': (a, b) =>
          alsoAtRequest(() async {
            final bob = b.client!;
            await bob.refreshKeys(bob.keys.conversations().single);
          }),
    };
    for (final MapEntry(:key, :value) in injects.entries) {
      test('J5 ($key) while Alice joins from the snapshot: the two end in '
          'one chat, a message each way', () {
        return joinSweep('J5 $key', value);
      }, timeout: long);
    }

    test("J6 Bob's invitation and first message arrive as each request of "
        "Alice's Start chat in turn leaves: one chat, a message each way, "
        'and the first message is read or a row stands for it', () async {
      final bad = <String>[];
      var byRow = 0;
      int? n;
      for (int? at; n == null || at! < n; at = (at ?? -1) + 1) {
        final s = await TestServer.start();
        servers.add(s);
        final tag = 'i$at-';
        final a = phone('alice-phone', base: s.base, tag: tag)
          ..inviteWait = const Duration(seconds: 1);
        final b = phone('bob-phone', base: s.base, tag: tag);
        final alice = await a.start();
        final bob = await b.start();
        b.wire.failOtherPosts = true;
        final cb = await bob.open(a.name);
        Future<void>? sent;
        Future<void> arrive() => sent ??= () async {
          b.wire.failOtherPosts = false;
          await bob.send(cb, 'first');
        }();
        final f = await alsoAtRequest(arrive)(
          a,
          at,
          () => alice.open(b.name),
        );
        n ??= f.seen;
        await arrive();
        await finish(alice);
        await finish(bob);
        await finish(alice);
        final ca = await alice.open(b.name);
        await alice.send(ca, 'ping-a');
        await bob.send(cb, 'ping-b');
        await finish(alice);
        await finish(bob);
        final read = shownTo(alice, ca, 'first');
        final stands = rows(
          alice,
          ca,
        ).fold(0, (t, r) => t + r.unreadable);
        byRow += stands;
        if (read + stands != 1 ||
            shownTo(alice, ca, 'ping-b') != 1 ||
            shownTo(bob, cb, 'ping-a') != 1 ||
            a.realKeys.conversations().length != 1) {
          bad.add(
            'J6 at $at (${f.hit}): first read $read, rows $stands, '
            'got ${a.got} and ${b.got}\n   alice: ${told(a)}',
          );
        }
        for (final p in [a, b]) {
          await p.kill();
          p.client = null;
        }
        await s.stop();
        servers.remove(s);
      }
      // ignore: avoid_print
      print('J6: $n steps, $byRow by a row, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);

    test('J7 Alice closes the app as the join is offered: the close ends, '
        'and after the next start the two are in one chat', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      await a.start();
      final bob = await b.start();
      await bob.open(a.name);
      final alice = await again(a);
      Future<Object>? closing;
      atCommitOffer(a, () async {
        closing = alice.close().then<Object>(
          (_) => 'closed',
          onError: (Object e) => e,
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      Object? res;
      try {
        res = await alice.open(b.name).timeout(const Duration(seconds: 40));
      } on Object catch (e) {
        res = e;
      }
      expect(closing, isNotNull, reason: 'the harness: ${told(a)}');
      expect(
        await closing!.timeout(
          const Duration(seconds: 30),
          onTimeout: () => 'never',
        ),
        'closed',
        reason: 'the open gave $res',
      );
      await a.restart();
      final problems = await oneChat(a, b);
      expect(
        problems,
        isEmpty,
        reason: 'the open gave $res\n${problems.join('\n')}\n${told(a)}',
      );
    });
  });

  group('the bounded wait', () {
    for (final stuck in [false, true]) {
      test("B1 (${stuck ? 'stuck' : 'not stuck'}) Bob's invitation to Dana "
          'is lost. Her chat with Carol ${stuck ? 'is stuck: a stranger '
                    'posted two commits under its next epoch, and a blob '
                    'naming it' : 'is well'}. The plan: '
          'one conversation whose catch-up fails "stays stuck", and a '
          'collect "reads the others": Dana can still start the chat with '
          'Bob', () async {
        final d = phone('dana-phone');
        final b = phone('bob-phone');
        final cp = phone('carol-phone');
        final m = phone('mallory-phone');
        await d.start();
        final bob = await b.start();
        final carol = await cp.start();
        final mallory = await m.start();
        await bob.open(d.name);
        final dana = await again(d);
        final y = await dana.open(cp.name);
        await finish(carol, times: 1);
        if (stuck) {
          final first = (await mallory.mailbox.commitAfter(
            y.id,
            BigInt.zero,
          ))!;
          for (var i = 0; i < 2; i++) {
            final posted = await http.post(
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
                    'value': '${conversationKey(y.id)}:2',
                  },
                ],
                'payload': [
                  for (final part in [first.bytes, first.extra[0]])
                    {
                      'contentAttachment': {
                        'contentType': mlsMediaType,
                        'data': base64.encode(part),
                      },
                    },
                ],
              }),
            );
            expect(posted.statusCode, 201, reason: posted.body);
          }
          try {
            await dana.refreshKeys(y);
          } on MailboxError {
            // 412: two under one identifier.
          }
          final fake = await m.realKeys.start(id: y.id);
          for (var i = 0; i < 2; i++) {
            await fake.refreshKeys();
            await fake.confirm();
          }
          await mallory.mailbox.send(
            to: dana.device,
            label: Label.message,
            bytes: await fake.encrypt(bytesOf('from nowhere')),
          );
          await finish(dana, times: 1);
          expect(
            d.events,
            contains('collect-interrupted'),
            reason: 'the harness: not stuck: ${told(d)}',
          );
        }
        final gave = <Object>[];
        for (var i = 0; i < 3 && !gave.contains('the chat'); i++) {
          gave.add(
            await dana
                .open(b.name)
                .then<Object>((_) => 'the chat', onError: (Object e) => e),
          );
        }
        expect(
          gave.last,
          'the chat',
          reason: 'three Start chats gave $gave\ndana: ${told(d)}',
        );
      });
    }

    for (final slow in [false, true]) {
      test('B2 (${slow ? 'her second read is slow' : 'no read is slow'}) '
          "Bob's commit is kept, and his invitation and first message "
          "reach the server 1 s into Alice's 3 s wait. The plan: a join "
          'from the snapshot comes only "when a collect begun since the '
          'open began has read all that waits for the phone and found '
          'none", since "an invitation still waiting on the server would '
          'let it read" what came before: she reads the first message, now '
          'or at a later Start chat', () async {
        final a = phone('alice-phone')..retry = const Duration(seconds: 2);
        final b = phone('bob-phone');
        final alice = await a.start();
        final bob = await b.start();
        b.wire.failOtherPosts = true;
        final cb = await bob.open(a.name);
        final release = Completer<void>();
        var reads = 0;
        a.wire.gate = (what, code) async {
          if (slow && what.contains('by recipient') && ++reads == 2) {
            await release.future;
          }
        };
        final opening = alice
            .open(b.name)
            .then<Object>((c) => c, onError: (Object e) => e);
        await Future<void>.delayed(const Duration(seconds: 1));
        b.wire.failOtherPosts = false;
        await bob.send(cb, 'first');
        final res = await opening;
        release.complete();
        a.wire.gate = null;
        await finish(alice);
        final ca = await alice.open(b.name);
        await finish(alice);
        expect(
          [reads >= 2 || !slow, shownTo(alice, ca, 'first')],
          [true, 1],
          reason:
              'the open gave ${res is Conversation ? 'the chat' : res}; '
              '${rows(alice, ca).length} rows\nalice: ${told(a)}',
        );
      });
    }
  });

  group("a member's Device, looked up at every use", () {
    for (final fails in [false, true]) {
      test("C1 (${fails ? 'one Device lookup fails' : 'no lookup fails'}) "
          "Bob's key change lands as Dana's message is on its way, and "
          "the message's answer is lost. She tries again (with the failure: "
          'the lookup of his Device fails, and she tries once more). '
          'Client.deliver: "Safe to call again after a failure", and a '
          'message is encrypted again if the epoch moved: Bob reads it, or '
          'it is shown as not sent', () async {
        final (d, dana, b, bob, c) = await pair();
        final o = await dana.prepare(c, 'two');
        var done = false;
        d.wire.gate = (what, code) async {
          if (code == Label.message.code && !done) {
            done = true;
            await bob.refreshKeys(bob.keys.conversations().single);
            d.wire.loseNextPostAnswer = true;
          }
        };
        await expectLater(dana.deliver(o), throwsA(isA<MailboxError>()));
        d.wire.gate = null;
        if (fails) {
          d.wire.failDeviceReads = true;
          await expectLater(dana.deliver(o), throwsA(isA<MailboxError>()));
          d.wire.failDeviceReads = false;
        }
        await dana.deliver(o);
        expect(dana.unsent(c.id), isEmpty, reason: 'shown as sent');
        await finish(bob);
        await finish(dana);
        await finish(bob);
        expect(
          b.got,
          ['one', 'two'],
          reason: 'rows told ${b.told}\ndana: ${told(d)}\nbob: ${told(b)}',
        );
      });
    }

    for (final what in ['a message', 'a read tick']) {
      for (final moved in [false, true]) {
        test('C2 ($what, Bob ${moved ? 'registers again meanwhile' : 'stays '
                      'registered'}) $what from Dana fails on a dead link, '
            'and is tried again once the link is back. The plan: "A '
            "member's Device id is asked for at each use, never "
            'remembered": it reaches Bob', () async {
          final (d, dana, b, bob0, c) = await pair();
          var bob = bob0;
          final ticks = <int>[];
          Outgoing? o;
          if (what == 'a message') {
            o = await dana.prepare(c, 'two');
            d.wire.failPosts = true;
            await expectLater(dana.deliver(o), throwsA(isA<MailboxError>()));
          } else {
            final zero = dana
                .messages(c.id)
                .singleWhere((x) => x.text == 'zero');
            d.wire.failPosts = true;
            expect(await dana.markSeen(c, [zero.id]), isFalse);
          }
          if (moved) {
            bob = await again(b);
          }
          bob.ticks.listen((t) => ticks.add(t.status));
          d.wire.failPosts = false;
          if (o != null) {
            await dana.deliver(o);
            expect(dana.unsent(c.id), isEmpty, reason: 'shown as sent');
          } else {
            expect(await dana.flushTicks(), isTrue, reason: 'said to be sent');
          }
          await finish(bob);
          await finish(dana);
          await finish(bob);
          expect(
            o != null ? b.got : ticks,
            o != null ? ['one', 'two'] : [Status.read.code],
            reason: 'dana: ${told(d)}\nbob: ${told(b)}',
          );
        });
      }
    }

    for (final race in [false, true]) {
      test('C3 (${race ? "Bob's key change is kept first" : 'no race'}) Dana '
          'must rejoin, and writes. Her rejoin is offered inside that '
          'send, and the server says whether it kept it. A message is '
          'written in the epoch the others are in, or they cannot read it '
          '(D9): Bob reads it, or it is shown as not sent', () async {
        final (d, dana, b, bob, c) = await pair();
        await breakStep(d, dana, c);
        await bob.collect();
        if (race) {
          // The first offer is the lost key change, offered again.
          atCommitOffer(d, () async {
            await bob.refreshKeys(bob.keys.conversations().single);
          }, skip: 1);
        }
        Object? threw;
        try {
          await dana.send(dana.keys.conversation(c.id), 'two');
        } on MailboxError catch (e) {
          threw = e;
        }
        d.wire.gate = null;
        // The first rejoin's answer: fixed 2026-12-31, a refused one is
        // followed by another before the message is written.
        expect(
          [
            for (final e in d.log)
              if (e['event'] == 'rejoined') e['commit-accepted'],
          ].first,
          !race,
          reason: 'the harness: ${told(d)}',
        );
        for (var i = 0; i < 3; i++) {
          await finish(bob, times: 1);
          await finish(dana, times: 1);
        }
        expect(
          b.got.contains('two') || dana.unsent(c.id).isNotEmpty,
          isTrue,
          reason:
              'the send threw $threw; Bob got ${b.got}, rows ${b.told}\n'
              'dana: ${told(d)}\nbob: ${told(b)}',
        );
      });
    }
  });

  group("a member's Device, the lookup failing or answering nothing", () {
    for (final lost in [false, true]) {
      test(
        'C4 each request of a key change, a read tick, a message and a '
        "call of Dana's in turn "
        "${lost ? 'reaches the server and its answer is lost' : 'fails'}: "
        'the message and the tick reach Bob once, and he can answer',
        () async {
          final (d, dana, b, bob, c) = await pair();
          final ticks = <String>[];
          bob.ticks.listen(
            (t) => ticks.add('${hexOf(t.messageId)}:${t.status}'),
          );
          final bad = <String>[];
          var steps = 0;
          for (final what in ['key change', 'tick', 'message', 'call']) {
            int? n;
            for (int? at; n == null || at! < n; at = (at ?? -1) + 1) {
              final tag = '$what $at';
              final asked = await bob.send(
                bob.keys.conversations().single,
                'ask $tag',
              );
              await dana.collect();
              await settle(dana);
              final f = await wireFault(loseAnswer: lost)(d, at, () async {
                final conv = dana.keys.conversation(c.id);
                switch (what) {
                  case 'key change':
                    await dana.refreshKeys(conv);
                  case 'tick':
                    await dana.markSeen(conv, [asked]);
                  case 'message':
                    await dana.send(conv, tag);
                  default:
                    await dana.sendCall(conv, tag);
                }
              });
              n ??= f.seen;
              steps++;
              if (what != 'tick') {
                await dana.markSeen(dana.keys.conversation(c.id), [asked]);
              }
              final problems = <String>[];
              for (var i = 0; i < 2; i++) {
                problems.addAll(await finish(dana, times: 1));
                await dana.resendOutbox();
                await dana.flushTicks();
                problems.addAll(await finish(bob, times: 1));
              }
              final read = ticks.where(
                (t) => t == '${hexOf(asked)}:${Status.read.code}',
              );
              if (read.length != 1) {
                problems.add('the read tick came ${read.length} times');
              }
              if (d.got.where((t) => t == 'ask $tag').length != 1) {
                problems.add('Dana was not handed ask $tag once');
              }
              if (what == 'message' &&
                  b.got.where((t) => t == tag).length != 1) {
                problems.add('Bob was not handed $tag once');
              }
              if (problems.isNotEmpty ||
                  d.told.isNotEmpty ||
                  b.told.isNotEmpty) {
                bad.add(
                  '$tag (${f.hit}; ${f.threw}): ${problems.join('; ')}, rows '
                  '${d.told} ${b.told}',
                );
              }
            }
          }
          // ignore: avoid_print
          print(
            'C4 ${lost ? 'lost' : 'fails'}: $steps steps, ${bad.length} bad',
          );
          expect(bad, isEmpty, reason: '${bad.join('\n')}\n${told(d)}');
        },
        timeout: long,
      );
    }

    test("C5 Bob's Device is gone from the server. Dana writes, marks his "
        'message read and changes her key. The plan: a message "stays '
        'there, shown as not sent, until the server has taken it for every '
        'recipient". Bob registers again: he gets the message and the tick '
        'once each', () async {
      final (d, dana, b, bob0, c) = await pair();
      final gone = await http.delete(
        server.base.resolve('Device/${bob0.device}'),
      );
      expect(gone.statusCode, anyOf(200, 204), reason: 'the harness');
      await expectLater(dana.send(c, 'two'), throwsA(isA<MailboxError>()));
      expect(dana.unsent(c.id), hasLength(1));
      final zero = dana.messages(c.id).singleWhere((x) => x.text == 'zero');
      expect(await dana.markSeen(c, [zero.id]), isFalse);
      await dana.refreshKeys(c);
      expect(d.events, contains('member-not-registered'));
      final bob = await b.restart();
      final ticks = <int>[];
      bob.ticks.listen((t) => ticks.add(t.status));
      await finish(dana);
      await dana.resendOutbox();
      await dana.flushTicks();
      await finish(bob);
      expect(
        [b.got, ticks, dana.unsent(c.id).length, b.told],
        [
          ['one', 'two'],
          [Status.read.code],
          0,
          isEmpty,
        ],
        reason: 'dana: ${told(d)}\nbob: ${told(b)}',
      );
    });
  });

  group('the franking tag', () {
    /// Dana's rows, her messages and what her app was last told, once Bob's
    /// 'meanwhile' was lost and has been sent again and read.
    void settledRow(Phone d, Client dana, Conversation c, {bool app = true}) {
      expect(
        [
          shownTo(dana, c, 'meanwhile'),
          rows(dana, c).length,
          if (app) d.told.lastOrNull ?? 0,
        ],
        [1, 0, if (app) 0],
        reason:
            '[times shown, rows left, count last told]; told ${d.told}\n'
            '${told(d)}',
      );
    }

    // The tag mark came just after the row; since the fix (2026-12-31) it
    // comes before it and the blob's mark just after. Both places fail here.
    for (final (fails, at) in [
      ('nothing', MarkKind.blob),
      ('the mark', MarkKind.blob),
      ('the app', MarkKind.blob),
      ('the mark', MarkKind.frank),
      ('the app', MarkKind.frank),
    ]) {
      test('F1 ($fails fails just '
          '${at == MarkKind.blob ? 'after' : 'before'} the row is written) '
          'a message is '
          'lost to a rejoin; Bob sends it again, and Dana reads the new '
          'copy inside a key change, before the lost blob is handled '
          'again. The plan: "every blob in the conversation\'s rows that '
          'carried it is taken out of its row"', () async {
        final (d, dana0, b, bob, c) = await pair();
        var dana = dana0;
        await loseAndKeep(d, dana, b, bob, c);
        var hit = 0;
        if (fails != 'nothing') {
          d.faults.on = (call, inv) {
            if (marks(call, inv, at) && hit++ == 0) {
              if (fails == 'the app') {
                d.faults.die(call);
              }
              throw const KeysError('the store failed at the tag mark');
            }
          };
        }
        try {
          await dana.collect();
        } on Object {
          // The failure.
        }
        d.faults.on = null;
        expect(hit, fails == 'nothing' ? 0 : 1, reason: 'the harness');
        if (d.faults.dead) {
          dana = await d.restart();
        }
        expect(
          rows(dana, c),
          hasLength(at == MarkKind.blob ? 1 : 0),
          reason: 'the harness',
        );
        await bob.collect();
        await bob.resendOutbox();
        await dana.refreshKeys(dana.keys.conversation(c.id));
        await finish(dana);
        settledRow(d, dana, c, app: fails != 'the app');
      });
    }

    test('F2 the history takes the lost blob out of its row and then fails, '
        'once: the app is told the row counts nothing. The plan: a row '
        'left counting none is "told to the app once with the count '
        'zero"', () async {
      final (d, dana, b, bob, c) = await pair();
      await loseAndKeep(d, dana, b, bob, c);
      await dana.collect();
      await dana.collect();
      expect(d.told, [1], reason: 'the harness');
      await bob.collect();
      await bob.resendOutbox();
      var hit = 0;
      d.faults.after = (call) {
        if (call == 'h:update' && hit++ == 0) {
          throw const KeysError('the store failed after the write');
        }
      };
      try {
        await dana.collect();
      } on Object {
        // The failure.
      }
      d.faults.after = null;
      expect(hit, greaterThan(0), reason: 'the harness');
      await finish(dana);
      settledRow(d, dana, c);
    });

    for (final written in [false, true]) {
      test('F8 (the history ${written ? 'keeps the message and then fails' : //
                'fails before it keeps the message'}, once) an ordinary '
          'message is handed to the app when the collect is tried again, '
          'and is shown once', () async {
        final (d, dana, _, bob, c) = await pair();
        await bob.send(bob.keys.conversations().single, 'plain');
        var hit = 0;
        void fail(String call) {
          if (call == 'h:keep' && hit++ == 0) {
            throw const KeysError('the store failed once');
          }
        }

        if (written) {
          d.faults.after = fail;
        } else {
          d.faults.on = (call, _) => fail(call);
        }
        try {
          await dana.collect();
        } on Object {
          // The failure.
        }
        d.faults
          ..after = null
          ..on = null;
        expect(hit, greaterThan(0), reason: 'the harness');
        await finish(dana);
        expect(
          [
            shownTo(dana, c, 'plain'),
            d.got.where((t) => t == 'plain').length,
          ],
          [1, 1],
          reason: '[times shown, times handed on]\n${told(d)}',
        );
      });
    }

    /// For each step of the collect ([which]: the one that counts the lost
    /// blob, or the one that reads the copy sent again) [inject] acts at.
    Future<void> tagSweep(String name, String which, Inject inject) async {
      final bad = <String>[];
      final n = await eachStep((at, s, tag) async {
        final (d, dana0, b, bob, c) = await pair(base: s.base, tag: tag);
        var dana = dana0;
        await loseAndKeep(d, dana, b, bob, c);
        Faulted? f;
        if (which == 'counting') {
          f = await inject(d, at, () => dana.collect());
        } else {
          await dana.collect();
          await dana.collect();
        }
        if (d.faults.dead) {
          dana = await d.restart();
        }
        await finish(dana, times: 1);
        await bob.collect();
        await bob.resendOutbox();
        if (which == 'reading') {
          f = await inject(d, at, () => dana.collect());
        }
        final died = d.faults.dead;
        if (died) {
          dana = await d.restart();
        }
        await finish(dana);
        final shown = shownTo(dana, c, 'meanwhile');
        final left = rows(dana, c).length;
        final lastTold = d.told.lastOrNull ?? 0;
        if (shown != 1 ||
            left != 0 ||
            (!d.events.contains('taken-before') &&
                f!.hit != null &&
                !f.hit!.contains('killed') &&
                !died &&
                (lastTold != 0 ||
                    d.got.where((t) => t == 'meanwhile').length != 1))) {
          bad.add(
            '$name at $at (${f!.hit}): shown $shown, rows $left, told '
            '${d.told}, handed ${d.got}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
        }
        for (final p in [d, b]) {
          await p.kill();
          p.client = null;
        }
        return f!.seen;
      });
      // ignore: avoid_print
      print('$name: $n steps, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }

    for (final which in ['counting', 'reading']) {
      for (final MapEntry(:key, :value) in {
        'a store call fails': storeFault(isStoreCall),
        'the app dies at a store call': storeFault(isStoreCall, kill: true),
        'a history call works and then fails': historyFailsAfterWriting(),
      }.entries) {
        test('F3 ($which: $key, each in turn) the message is shown once and '
            'no row is left, nor told to an app that lived on', () {
          return tagSweep('F3 $which: $key', which, value);
        }, timeout: long);
      }
    }

    test('F4 the row stands 450 messages back, with 250 emptied rows '
        'between: the copy sent again takes it down, the page of 50 the '
        'app shows is full, and an older copy of a message 450 back makes '
        'no row', () async {
      final (d, dana, b, bob, c) = await pair();
      await loseAndKeep(d, dana, b, bob, c);
      await dana.collect();
      await dana.collect();
      final row = rows(dana, c).single;
      Future<void> fill(int count, String tag, {required bool hidden}) async {
        for (var i = 0; i < count; i++) {
          final time = row.time.add(Duration(milliseconds: i + 1));
          final m = ChatMessage(
            conversation: c.id,
            id: bytesOf('$tag-$i'.padRight(32)),
            time: time,
            due: row.due.add(Duration(milliseconds: i + 1)),
            outgoing: false,
            senderName: hidden ? '' : 'bob-phone',
            contentType: hidden ? '' : textType,
            text: hidden ? '' : '$tag-$i',
            emptied: hidden,
          );
          await d.realHistory.keep(
            conversation: c.id,
            id: m.id,
            time: m.time,
            due: m.due,
            record: m.record,
          );
        }
      }

      await fill(200, 'old', hidden: false);
      await fill(250, 'gone', hidden: true);
      expect(dana.messages(c.id), hasLength(50), reason: 'a full page');
      final all = <String>{};
      Place? after;
      while (true) {
        final page = dana.messages(c.id, olderThan: after, limit: 7);
        for (final m in page) {
          expect(all.add(hexOf(m.id)), isTrue, reason: 'shown twice');
        }
        if (page.length < 7) {
          break;
        }
        after = page.last.place;
      }
      // zero, one, the row, and the 200.
      expect(all, hasLength(203));
      await bob.collect();
      await bob.resendOutbox();
      await finish(dana);
      settledRow(d, dana, c);
    });

    test('F5 blobs with no tag, a tag of 31 and of 33 bytes, two tags, a '
        'tag under another component, and authenticated data that is no Safe '
        'AAD: each is counted. One cut short (no MLS message) and one with '
        'the tag of a message read are not. Nothing throws, and what is '
        'behind them is read', () async {
      final (d, dana, _, bob, c) = await pair();
      final epoch = await c.epoch();
      final real = await bob.send(bob.keys.conversations().single, 'real');
      await finish(dana, times: 1);
      final kept = dana
          .messages(c.id)
          .singleWhere((m) => hexOf(m.id) == hexOf(real));
      Uint8List tag(int n) => Uint8List.fromList(List.filled(n, 7));
      List<int> vec(List<int> x) => x.length < 64
          ? [x.length, ...x]
          : [0x40 | x.length >> 8, x.length & 0xFF, ...x];
      var salt = 0;
      Uint8List blob(List<int> aad, {bool raw = false}) => Uint8List.fromList([
        0, 1, 0, 2, // mls10, private message
        ...vec(c.id),
        ...(ByteData(8)..setUint64(0, epoch.toInt())).buffer.asUint8List(),
        1, // application
        if (raw) ...aad else ...vec(aad),
        ...vec(List.filled(28, salt++)),
        ...vec(List.filled(80, 9)),
      ]);
      final item = [0x80, 0, 0, 1, ...vec(tag(32))];
      final blobs = [
        blob(const []),
        blob(safeAad({frankAadComponent: tag(31)})),
        blob(safeAad({frankAadComponent: tag(33)})),
        blob(vec([...item, ...item])),
        blob(safeAad({7: tag(32)})),
        blob(tag(32)),
        blob([0x40]),
        blob(const [0xC0], raw: true),
        blob(const [0xBF, 0xFF, 0xFF, 0xFF], raw: true),
        blob(safeAad({frankAadComponent: bytesOfHex(kept.frank!)})),
      ];
      for (final x in blobs) {
        await bob.mailbox.send(
          to: dana.device,
          label: Label.message,
          bytes: x,
        );
      }
      await bob.send(bob.keys.conversations().single, 'behind');
      final problems = await finish(dana);
      final counted = rows(dana, c).fold(0, (t, r) => t + r.unreadable);
      // ignore: avoid_print
      print('F5: $counted of ${blobs.length} counted');
      expect(
        [problems, d.got.last, await dana.mailbox.pending()],
        [isEmpty, 'behind', 0],
        reason: told(d),
      );
      expect(counted, 7, reason: told(d));
    });

    test('F6 one message lost in four copies, in two epochs, then read: it '
        'is counted once, the row goes and the app is told it counts '
        'nothing; a loss since, in one of the epochs, is counted '
        '1', () async {
      // It expected a count for each copy, [1, 2] in two rows, until
      // 2027-01-01: a message is counted once (the plan, forty-seventh,
      // 10).
      final (d, dana, b, bob, c) = await pair();
      await loseAndKeep(d, dana, b, bob, c);
      // The bytes of the first copy, for its tag; a forged blob in another
      // epoch carries the same tag, as a copy lost there would.
      final first = (await dana.mailbox.collect()).singleWhere(
        (e) => e.label == Label.message,
      );
      final aad = peekAuthenticatedData(first.bytes);
      Uint8List copyIn(int epoch, int fill, Uint8List aad) =>
          Uint8List.fromList([
            0,
            1,
            0,
            2,
            c.id.length,
            ...c.id,
            ...(ByteData(8)..setUint64(0, epoch)).buffer.asUint8List(),
            1,
            aad.length,
            ...aad,
            28,
            ...List.filled(28, fill),
            0x40,
            80,
            ...List.filled(80, 9),
          ]);
      Future<void> put(Uint8List x) => bob.mailbox.send(
        to: dana.device,
        label: Label.message,
        bytes: x,
      );
      await put(copyIn(1, 1, aad));
      await put(copyIn(1, 2, aad));
      await finish(dana, times: 2);
      expect(
        [for (final r in rows(dana, c)) r.unreadable]..sort(),
        [1],
        reason: 'the harness: ${told(d)}',
      );
      await bob.collect();
      await bob.resendOutbox();
      await finish(dana);
      settledRow(d, dana, c);
      expect(d.told.where((t) => t == 0), hasLength(1), reason: '${d.told}');
      await put(
        copyIn(
          1,
          3,
          safeAad({frankAadComponent: Uint8List.fromList(List.filled(32, 5))}),
        ),
      );
      await finish(dana, times: 2);
      expect(rows(dana, c).single.unreadable, 1, reason: '${d.told}');
      expect(d.told.last, 1);
    });

    test('F7 the row is purged before the copy sent again is read: the '
        'message is shown, no row, and nothing throws', () async {
      final (d, dana, b, bob, c) = await pair();
      await loseAndKeep(d, dana, b, bob, c);
      await dana.collect();
      await dana.collect();
      await bob.collect();
      await bob.resendOutbox();
      await d.realHistory.purge(
        rows(dana, c).single.due.add(const Duration(hours: 2)),
      );
      expect(rows(dana, c), isEmpty, reason: 'the harness');
      expect(await finish(dana), isEmpty);
      settledRow(d, dana, c, app: false);
    });
  });

  group('a welcome that cannot be handled', () {
    for (final sender in [
      'Device/',
      'Patient/1',
      'Device/a/b',
      'Device/no such id',
      'Device/?name=x',
      'Device/${'x' * 65}',
      'https://elsewhere.example/Device/1',
      'urn:uuid:4b1ef1b0-9f2f-4f3b-8a9d-2f0f3f1c9a11',
    ]) {
      test('E1 a welcome whose sender is written "$sender" arrives, then a '
          'message from Bob. Review 37: a welcome whose sender cannot be '
          'one is refused, and does not stop every collect: the message is '
          'read', () async {
        final (d, dana, _, bob, _) = await pair();
        final m = phone('mallory-phone');
        final mallory = await m.start();
        final kp = await mallory.mailbox.takeKeyPackage(dana.device);
        final fake = await m.realKeys.start();
        final change = await fake.add([kp!]);
        m.wire.rewrite = (body) =>
            body.replaceAll('Device/${mallory.device}', sender);
        Object? refused;
        try {
          await mallory.mailbox.send(
            to: dana.device,
            label: Label.welcome,
            bytes: change.welcome!,
          );
        } on MailboxError catch (e) {
          refused = e;
        }
        m.wire.rewrite = null;
        // ignore: avoid_print
        print('E1 $sender: the server ${refused ?? 'took it'}');
        await bob.send(bob.keys.conversations().single, 'behind');
        await finish(dana);
        expect(
          d.got,
          ['zero', 'behind'],
          reason: '${await dana.mailbox.pending()} waiting\n${told(d)}',
        );
      });
    }
  });
}
