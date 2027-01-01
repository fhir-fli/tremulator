// Forty-first fresh review of F01 step 3 (2026-12-31, against 7b8d5e57): new
// tests against what the fortieth review's fixes changed (the first join
// from the server's snapshot and its note, the bounded wait, the recipients
// looked up beside the lock, rows for a chat not joined yet) and against
// things beside them. The harness classes are review 37's own, imported;
// the helpers its main() keeps to itself are repeated here, as review 40
// does.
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
    tmp = Directory.systemTemp.createTempSync('review41');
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

  int shownTo(Client cl, Conversation c, String text) => cl
      .messages(c.id, limit: 100000)
      .where((m) => !m.outgoing && m.text == text)
      .length;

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

  /// A stranger posts two commits under the epoch after the first of [id]:
  /// the server then answers 412 to anyone who offers there and no reader
  /// can tell which is real (review 35's C5, review 40's B1).
  Future<void> twoCommits(Client mallory, Uint8List id) async {
    final first = (await mallory.mailbox.commitAfter(id, BigInt.zero))!;
    for (var i = 0; i < 2; i++) {
      final posted = await http.post(
        mallory.mailbox.base.resolve('Communication'),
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
            {'system': commitSystem, 'value': '${conversationKey(id)}:2'},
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
  }

  /// [op], its error as its answer.
  Future<Object> outcome(Future<Object?> Function() op) =>
      op().then<Object>((v) => v ?? 'done', onError: (Object e) => e);

  group('a first join from the snapshot, cut short', () {
    /// Alice's Start chat with Bob reaches the join from the snapshot and
    /// the link drops there; the note of the join is kept.
    Future<void> cutShort(Phone a, Phone b) async {
      a.faults.on = (call, inv) {
        if (call == 'k:conversation') {
          a.wire.failCommitReads = true;
        }
      };
      final res = await outcome(() => a.client!.open(b.name));
      a.faults.on = null;
      a.wire.failCommitReads = false;
      expect(res, isA<MailboxError>(), reason: 'the harness: ${told(a)}');
      expect(a.events, isNot(contains('rejoined')), reason: 'the harness');
    }

    for (final stuck in [false, true]) {
      for (final held in [false, true]) {
        test("N1 (${stuck ? 'stuck' : 'not stuck'}, "
            '${held ? 'a chat held, the link down' : 'a new chat'}) '
            "Alice's join of her chat with Bob was cut short"
            "${stuck ? ' and cannot be finished: a stranger posted two '
                      'commits under its next epoch' : ''}. The plan "
            '(thirty-fifth and fortieth reviews): one conversation whose '
            'catch-up fails "stays stuck" and the others go on; with the '
            'link down "open gives the chat held". Her chat with Carol '
            'opens', () async {
          final a = phone('alice-phone')
            ..retry = const Duration(hours: 6)
            ..inviteWait = const Duration(seconds: 1);
          final b = phone('bob-phone');
          final cp = phone('carol-phone');
          final m = phone('mallory-phone');
          await a.start();
          final bob = await b.start();
          final carol = await cp.start();
          final mallory = await m.start();
          final cb = await bob.open(a.name);
          final alice = await again(a);
          await cutShort(a, b);
          if (stuck) {
            await twoCommits(mallory, cb.id);
          }
          if (held) {
            await carol.open(a.name);
            await finish(alice, times: 1);
            await alice.open(cp.name);
          }
          final gave = <Object>[];
          for (var i = 0; i < 3; i++) {
            a.wire.failAll = held;
            gave.add(
              await outcome(() async {
                await alice.open(cp.name);
                return 'the chat';
              }),
            );
            a.wire.failAll = false;
          }
          expect(
            gave,
            contains('the chat'),
            reason: 'three Start chats gave $gave\nalice: ${told(a)}',
          );
        });
      }
    }

    // Added with the fixes: the review reported this by reading.
    test("N5 Alice's join of her chat with Bob was cut short, and every "
        'try to join it fails from then on. Her chat with Carol '
        'opens (the plan, thirty-fifth review: one conversation whose '
        'catch-up fails "stays stuck" and the others go on)', () async {
      final a = phone('alice-phone')
        ..retry = const Duration(hours: 6)
        ..inviteWait = const Duration(seconds: 1);
      final b = phone('bob-phone');
      final cp = phone('carol-phone');
      await a.start();
      final bob = await b.start();
      await cp.start();
      await bob.open(a.name);
      final alice = await again(a);
      await cutShort(a, b);
      var failed = 0;
      a.faults.on = (call, inv) {
        if (call == 'k:rejoin') {
          failed++;
          throw const KeysError('the harness: this chat cannot be joined');
        }
      };
      final gave = await outcome(() => alice.open(cp.name));
      await outcome(() => alice.open(b.name));
      a.faults.on = null;
      expect(failed, greaterThan(0), reason: 'the harness: ${told(a)}');
      expect(gave, isA<Conversation>(), reason: '$gave\n${told(a)}');
      expect(await outcome(() => alice.open(b.name)), isA<Conversation>());
    });

    for (final how in ['no death', 'a death', 'her offer refused']) {
      test("N2 ($how) Alice joins from Bob's snapshot and "
          "${how == 'a death'
              ? 'her app dies before the join is offered' //
              : how == 'no death'
              ? 'nothing fails'
              : 'a third phone gets in first'}; "
          'a third phone joins his chat and Bob changes his key. She starts '
          'her app and taps Start chat. The plan (fortieth, 5): "whoever '
          'finishes it takes the newest snapshot, and the members are '
          'checked before anything is offered": she offers no join into a '
          'chat a third phone is in', () async {
        final a = phone('alice-phone')
          ..retry = const Duration(hours: 6)
          ..inviteWait = const Duration(seconds: 1);
        final b = phone('bob-phone')..retry = const Duration(hours: 6);
        final m = phone('mallory-phone');
        await a.start();
        final bob = await b.start();
        final mallory = await m.start();
        final cb = await bob.open(a.name);
        var alice = await again(a);
        late Conversation hers;
        Future<void> getIn() async {
          hers = await gatecrash(m, mallory, cb.id, bob);
          await bob.collect();
          await bob.refreshKeys(cb);
          expect(
            (await bob.keys.conversation(cb.id).members()).length,
            3,
            reason: 'the harness: the third phone is not in: ${told(b)}',
          );
        }

        if (how == 'no death') {
          await getIn();
        } else if (how == 'a death') {
          var joined = false;
          a.faults.on = (call, inv) {
            if (call == 'k:rejoin') {
              joined = true;
            } else if (joined && call == 'c:snapshot') {
              a.faults.die(call);
            }
          };
          await outcome(() => alice.open(b.name));
          expect(a.faults.dead, isTrue, reason: 'the harness: ${told(a)}');
          await getIn();
          alice = await a.restart();
        } else {
          atCommitOffer(a, () async {
            a.wire.gate = null;
            await getIn();
          });
        }
        final gave = <String>[];
        for (var i = 0; i < 2; i++) {
          final res = await outcome(() => alice.open(b.name));
          gave.add(res is Conversation ? 'the chat' : '$res');
          if (res is Conversation) {
            final sent = await outcome(() => alice.send(res, 'secret'));
            gave.add(sent is Uint8List ? 'sent' : 'sending threw $sent');
          }
        }
        expect(
          await overhears(mallory, hers, bob),
          isEmpty,
          reason:
              'the opens gave $gave; Alice is in a chat with '
              '${await memberNames(a)}\nalice: ${told(a)}',
        );
      });
    }

    for (final how in [
      'none',
      'none, two commits posted',
      'cut short',
      'cut short, two commits posted',
    ]) {
      test("N3 (her join: $how) Bob's link holds his invitation back. "
          "Alice's Start chat ends without a chat. His link comes back: the "
          'invitation and his first message reach the server, and she '
          'collects. The plan (thirty-ninth, 2): "an invitation still '
          'waiting on the server would let it read" what he wrote: she '
          'reads it', () async {
        final a = phone('alice-phone')
          ..retry = const Duration(hours: 6)
          ..inviteWait = const Duration(seconds: 1);
        final b = phone('bob-phone')..retry = const Duration(hours: 6);
        final m = phone('mallory-phone');
        final alice = await a.start();
        final bob = await b.start();
        final mallory = await m.start();
        b.wire.failOtherPosts = true;
        final cb = await bob.open(a.name);
        if (how.startsWith('cut')) {
          await cutShort(a, b);
        }
        b.wire.failOtherPosts = false;
        await bob.send(cb, 'the potassium is 6.9');
        if (how.contains('two commits')) {
          await twoCommits(mallory, cb.id);
        }
        await finish(alice);
        final opened = await outcome(() => alice.open(b.name));
        await finish(alice);
        expect(
          [
            if (opened is Conversation) 'the chat' else '$opened',
            alice
                .messages(cb.id)
                .where((x) => x.text == 'the potassium is 6.9')
                .length,
          ],
          ['the chat', 1],
          reason:
              '[Start chat gives, times the message is shown]; '
              '${rows(alice, cb).length} rows; '
              '${await alice.mailbox.pending()} waiting\nalice: ${told(a)}',
        );
      });
    }

    /// The join was cut short; then each step of the collect that finishes
    /// it is failed by [inject], Bob having changed his key meanwhile or
    /// not. One chat, a message each way.
    Future<void> finishSweep(
      String name,
      Inject inject, {
      required bool moved,
    }) async {
      final bad = <String>[];
      final n = await eachStep((at, s, tag) async {
        final a = phone('alice-phone', base: s.base, tag: tag)
          ..retry = const Duration(hours: 6)
          ..inviteWait = const Duration(seconds: 1);
        final b = phone('bob-phone', base: s.base, tag: tag);
        await a.start();
        final bob = await b.start();
        final cb = await bob.open(a.name);
        final alice = await again(a);
        await cutShort(a, b);
        if (moved) {
          await bob.refreshKeys(cb);
        }
        final f = await inject(a, at, alice.collect);
        if (a.faults.dead) {
          await a.restart();
        }
        final problems = await oneChat(a, b);
        if (problems.isNotEmpty) {
          bad.add(
            '$name at $at (${f.hit}; threw ${f.threw}): '
            '${problems.join('; ')}\n    alice: ${told(a)}\n'
            '    bob: ${told(b)}',
          );
        }
        for (final p in [a, b]) {
          await p.kill();
          p.client = null;
        }
        return f.seen;
      });
      // ignore: avoid_print
      print('$name: $n steps, ${bad.length} bad');
      expect(n, greaterThan(0), reason: 'the harness');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }

    for (final moved in [false, true]) {
      for (final MapEntry(:key, :value) in {
        'each store call fails once': storeFault(isStoreCall),
        'the app dies at each store call': storeFault(isStoreCall, kill: true),
        'the app dies after each history call': historyDiesAfterWriting(),
        'each request fails': wireFault(loseAnswer: false),
        'the app dies with each answer lost': wireFault(
          loseAnswer: true,
          kill: true,
        ),
      }.entries) {
        test('N4 ($key${moved ? ', Bob changed his key' : ''}) while a '
            'collect finishes the join cut short. The plan: "a failure or a '
            'death part way is finished by the next catch-up": one chat, a '
            'message each way', () {
          return finishSweep('N4 $key $moved', value, moved: moved);
        }, timeout: long);
      }
    }
  });

  group('the bounded wait', () {
    for (final others in [0, 3]) {
      for (final listening in [false, true]) {
        // The plan's own rule for the last look ("falls three times its own
        // length ... before the end of the wait") is what makes a slow first
        // collect the only one; the invitation comes just after its read.
        test('M1 (Alice has $others other chats, '
            "${listening ? 'wake-ups come' : 'no wake-ups'}) every request "
            'of hers takes 0.5 s, and an open waits 10 s, the default. '
            "Bob's invitation and first message reach the server just after "
            "the first collect's read, some 2 s after she taps Start chat. "
            'Client.open: "waiting up to '
            'inviteWait for its invitation"; the plan: the join from the '
            'snapshot is for "an invitation that has not come when the wait '
            'ends". She reads his first message', () async {
          final a = phone('alice-phone')
            ..retry = const Duration(seconds: 2)
            ..inviteWait = null;
          final b = phone('bob-phone')..retry = const Duration(hours: 6);
          final alice = await a.start();
          final bob = await b.start();
          for (var i = 0; i < others; i++) {
            final p = phone('other$i-phone')..retry = const Duration(hours: 6);
            await p.start();
            await alice.open(p.name);
          }
          await finish(alice, times: 1);
          if (listening) {
            await alice.listen();
          }
          b.wire.failOtherPosts = true;
          final cb = await bob.open(a.name);
          await settle(alice);
          final read = Completer<void>();
          a.wire.gate = (what, code) async {
            await Future<void>.delayed(const Duration(milliseconds: 500));
            if (what.contains('by recipient') && !read.isCompleted) {
              read.complete();
            }
          };
          final watch = Stopwatch()..start();
          final opening = outcome(() => alice.open(b.name));
          await read.future;
          await Future<void>.delayed(const Duration(milliseconds: 300));
          b.wire.failOtherPosts = false;
          await bob.send(cb, 'first');
          final arrived = watch.elapsed;
          final res = await opening;
          final ended = watch.elapsed;
          a.wire.gate = null;
          await finish(alice);
          // Her open may end while its collect still reads, and a collect
          // asked for meanwhile returns at once: looked at once, the message
          // was not there yet in 10 of 35 runs, and there within 102 ms in
          // all of them (measured 2026-12-31).
          for (var i = 0; i < 100 && shownTo(alice, cb, 'first') == 0; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          expect(
            [res is Conversation, shownTo(alice, cb, 'first')],
            [true, 1],
            reason:
                'the invitation was there at $arrived, the open ended at '
                '$ended with $res; ${rows(alice, cb).length} rows\n'
                'alice: ${told(a)}',
          );
        });
      }
    }

    for (final busy in [false, true]) {
      test("M2 (${busy ? 'a busy' : 'a quiet'} phone) Bob's invitation is "
          'lost. ${busy ? 'Carol writes to Alice five times a second, and '
                    'each wakes her phone; her' : 'Her'} requests take 50 ms. '
          'The plan (thirty-ninth, 2): an invitation that has not come is '
          'replaced by a join from the snapshot: one of three Start chats '
          'gives the chat', () async {
        final a = phone('alice-phone')..inviteWait = const Duration(seconds: 3);
        final b = phone('bob-phone');
        final cp = phone('carol-phone')..retry = const Duration(hours: 6);
        await a.start();
        final bob = await b.start();
        final carol = await cp.start();
        await bob.open(a.name);
        final alice = await again(a);
        final cc = await carol.open(a.name);
        await finish(alice);
        await alice.listen();
        a.wire.gate = (what, code) =>
            Future<void>.delayed(const Duration(milliseconds: 50));
        var stop = !busy;
        var sent = 0;
        final chatter = () async {
          while (!stop) {
            await carol.send(cc, 'm${sent++}');
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
        }();
        final gave = <Object>[];
        for (var i = 0; i < 3 && !gave.contains('the chat'); i++) {
          gave.add(
            await outcome(() async {
              await alice.open(b.name).timeout(const Duration(seconds: 30));
              return 'the chat';
            }),
          );
        }
        stop = true;
        await chatter;
        a.wire.gate = null;
        await finish(alice);
        expect(
          gave,
          contains('the chat'),
          reason: 'three Start chats gave $gave; Carol sent $sent',
        );
        expect(a.got.toSet(), hasLength(sent), reason: 'all of hers read');
      });
    }

    for (final after in [0, 100, 600, 1400, 2300, 2700]) {
      test('M3 Alice closes the app $after ms into the wait for an '
          'invitation that is lost. The open and the close both end, '
          'nothing is thrown past them, and after the next start the two '
          'have one chat', () async {
        final a = phone('alice-phone')..retry = const Duration(seconds: 1);
        final b = phone('bob-phone');
        await a.start();
        final bob = await b.start();
        await bob.open(a.name);
        final alice = await again(a);
        final opening = outcome(() => alice.open(b.name));
        await Future<void>.delayed(Duration(milliseconds: after));
        final closed = await outcome(
          () => alice.close().timeout(const Duration(seconds: 20)),
        );
        final res = await opening.timeout(
          const Duration(seconds: 20),
          onTimeout: () => 'never',
        );
        expect(closed, 'done', reason: 'the open gave $res');
        expect(res, anyOf(isA<Conversation>(), isA<Exception>()));
        await a.restart();
        expect(await oneChat(a, b), isEmpty, reason: '$res\n${told(a)}');
      });
    }
  });

  group('a chat not joined yet', () {
    for (final gone in [false, true]) {
      test("K1 (Bob's Device ${gone ? 'was replaced' : 'is as it was'}) Bob "
          'invites Alice and writes; his phone then '
          "${gone ? 'registers again under a new Device id' : 'does nothing'}"
          '. Alice collects, and taps Start chat. The plan (fortieth, 6): a '
          'message written before she joined "now leaves a row": she reads '
          'it, or is shown that something could not be read', () async {
        final a = phone('alice-phone');
        final b = phone('bob-phone')..retry = const Duration(hours: 6);
        final alice = await a.start();
        final bob = await b.start();
        final cb = await bob.open(a.name);
        await bob.send(cb, 'the potassium is 6.9');
        if (gone) {
          await again(b);
        }
        await finish(alice);
        final ca = await alice.open(b.name);
        await finish(alice);
        await finish(b.client!);
        await finish(alice);
        final read = shownTo(alice, ca, 'the potassium is 6.9');
        final stands = rows(alice, ca).length;
        expect(
          read + stands,
          1,
          reason:
              'shown $read times, $stands rows, told ${a.told}; '
              '${await alice.mailbox.pending()} waiting; unsent on Bob: '
              '${b.client!.unsent(cb.id).length}\nalice: ${told(a)}',
        );
      });
    }

    for (final moved in [false, true]) {
      test("W1 (${moved ? 'Alice registers again meanwhile' : 'no change'}) "
          "Bob's invitation fails on the link and is kept to go again. He "
          'writes once the link is back. The plan (thirty-ninth, 2): "A '
          "member's Device id is asked for at each use, never remembered\": "
          'the invitation goes to the Device Alice has now, and she reads '
          'what he wrote', () async {
        final a = phone('alice-phone');
        final b = phone('bob-phone')..retry = const Duration(hours: 6);
        var alice = await a.start();
        final bob = await b.start();
        b.wire.failOtherPosts = true;
        final cb = await bob.open(a.name);
        expect(b.events, contains('welcome-failed'), reason: 'the harness');
        if (moved) {
          alice = await again(a);
        }
        b.wire.failOtherPosts = false;
        await bob.send(cb, 'the potassium is 6.9');
        await finish(alice);
        final ca = await alice.open(b.name);
        await finish(alice);
        expect(
          [shownTo(alice, ca, 'the potassium is 6.9'), rows(alice, ca).length],
          [1, 0],
          reason: '[times shown, rows]\nalice: ${told(a)}\nbob: ${told(b)}',
        );
      });
    }

    for (final dies in [false, true]) {
      test('T1 (${dies ? 'her app is killed between' : 'no death'}) '
          "Bob's invitation is lost and the answer to his first message "
          'too. Alice collects the message (a row stands for it), joins '
          'from the snapshot, and his outbox sends it again. The plan '
          '(U11): the row goes when the message is read, and it is shown '
          'once', () async {
        final a = phone('alice-phone');
        final b = phone('bob-phone')..retry = const Duration(hours: 6);
        await a.start();
        final bob = await b.start();
        final cb = await bob.open(a.name);
        var alice = await again(a);
        var posts = 0;
        b.wire.gate = (what, code) async {
          if (code == Label.message.code && posts++ == 0) {
            b.wire.loseNextPostAnswer = true;
          }
        };
        expect(
          await outcome(() => bob.send(cb, 'first')),
          isA<MailboxError>(),
          reason: 'the harness',
        );
        await finish(alice, times: 1);
        expect(a.told, [1], reason: 'the harness: ${told(a)}');
        if (dies) {
          alice = await a.restart();
        }
        final ca = await alice.open(b.name);
        await finish(bob);
        await finish(alice);
        expect(
          [
            shownTo(alice, ca, 'first'),
            a.got.where((t) => t == 'first').length,
            rows(alice, ca).length,
            a.told.last,
          ],
          [1, 1, 0, 0],
          reason: '[shown, handed on, rows, last told]\nalice: ${told(a)}',
        );
      });
    }
  });

  group('sending', () {
    for (final held in ['nothing', 'the Device lookup', 'the message']) {
      test('O1 (the link holds $held of the first) Dana writes nine '
          'messages, one after another without waiting. Bob reads the '
          'eight that go, then the first goes. "Shown as not sent, until '
          'the server has taken it for every recipient", and what it took '
          'Bob reads: all nine, once each', () async {
        final (d, dana, b, bob, c) = await pair();
        void Function()? release;
        if (held == 'the Device lookup') {
          // Not the lookup of a commit: the message's own.
          release = d.wire.holdNextDeviceRead();
        } else if (held == 'the message') {
          release = d.wire.holdNextOtherPost();
        }
        final first = outcome(() => dana.send(c, 'm0'));
        if (release != null) {
          for (
            var i = 0;
            i < 100 && d.wire.deviceReadsHeld + d.wire.otherPostsHeld == 0;
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          expect(d.wire.deviceReadsHeld + d.wire.otherPostsHeld, 1);
        }
        for (var i = 1; i < 9; i++) {
          await dana.send(c, 'm$i').timeout(const Duration(seconds: 20));
        }
        await finish(bob, times: 1);
        release?.call();
        await first;
        await finish(bob);
        await finish(dana);
        expect(
          [b.got.toSet().length, b.got.length, b.told],
          [10, 10, isEmpty],
          reason:
              'Bob got ${b.got}; unsent on Dana: '
              '${dana.unsent(c.id).length}\nbob: ${told(b)}',
        );
      });
    }

    for (final after in [false, true]) {
      test('O2 each store call of a send fails once in turn'
          '${after ? ', after a history call did its work' : ''}. The plan '
          '(K15): a message in the outbox is "not sent yet", a '
          'MailboxError, or an app takes it for failed and the person '
          'sends it twice; and Bob is handed it once', () async {
        final bad = <String>[];
        final inject = after
            ? historyFailsAfterWriting()
            : storeFault(isStoreCall);
        final (d, dana, b, bob, c) = await pair();
        int? n;
        for (int? at; n == null || at! < n; at = (at ?? -1) + 1) {
          final text = 'two $at';
          final f = await inject(d, at, () => dana.send(c, text));
          n ??= f.seen;
          final kept =
              dana.unsent(c.id).any((u) => u.text == text) ||
              dana.messages(c.id).any((m) => m.text == text);
          await finish(dana, times: 2);
          await finish(bob, times: 1);
          final times = b.got.where((t) => t == text).length;
          if (times != (kept ? 1 : 0) || (kept && f.threw is KeysError)) {
            bad.add(
              'at $at (${f.hit}): threw ${f.threw.runtimeType} ${f.threw}, '
              'kept $kept, Bob handed it $times times',
            );
          }
        }
        // ignore: avoid_print
        print('O2 $after: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    test('O4 the server has taken the message and the history has filed it; '
        'the read of the earliest hour, for the purge timer, then fails '
        'once. Client._fileSent: "Never throws: the server has the message, '
        'so the send must not say it failed and be sent again"', () async {
      final (d, dana, b, bob, c) = await pair();
      var filed = false;
      var hit = 0;
      d.faults.on = (call, inv) {
        if (call == 'h:finishSend') {
          filed = true;
        } else if (filed && call == 'h:earliest' && hit++ == 0) {
          throw const KeysError('the store failed once');
        }
      };
      final res = await outcome(() => dana.send(c, 'two'));
      d.faults.on = null;
      expect(hit, greaterThan(0), reason: 'the harness');
      await finish(bob);
      expect(
        [res is Uint8List, b.got.where((t) => t == 'two').length],
        [true, 1],
        reason: 'the send gave $res; Bob got ${b.got}',
      );
    });

    for (final what in ['message', 'call']) {
      test('O3 Dana must rejoin, and Bob changes his key ahead of each of '
          'her offers. Client._inStep gives up after five, "the message not '
          'sent": the $what throws, ends, and is not at Bob; once he '
          'stops, ${what == 'call' ? 'a new call' : 'it'} reaches him '
          'once', () async {
        final (d, dana, b, bob, c) = await pair();
        final calls = <String>[];
        bob.incoming.listen((m) {
          if (m.label == Label.call) {
            calls.add(m.text);
          }
        });
        await breakStep(d, dana, c);
        await bob.collect();
        var offers = 0;
        d.wire.gate = (w, code) async {
          if (code == Label.commit.code && offers++ > 0) {
            await bob.refreshKeys(bob.keys.conversations().single);
          }
        };
        Future<Object> go() => outcome(
          () =>
              what == 'call' ? dana.sendCall(c, 'ring') : dana.send(c, 'ring'),
        ).timeout(const Duration(seconds: 60));
        final res = await go();
        d.wire.gate = null;
        expect(offers, greaterThan(4), reason: 'the harness');
        expect(res, isA<MailboxError>(), reason: told(d));
        await finish(bob, times: 1);
        expect([...calls, ...b.got], isNot(contains('ring')));
        if (what == 'call') {
          expect(await go(), 'done', reason: told(d));
        }
        await finish(dana);
        await finish(bob);
        await finish(dana);
        expect(
          [...calls, ...b.got].where((t) => t == 'ring'),
          hasLength(1),
          reason: 'dana: ${told(d)}\nbob: ${told(b)}',
        );
        expect(b.told, isEmpty);
      });
    }

    for (final listening in [false, true]) {
      test("R1 (${listening ? 'wake-ups come' : 'no wake-ups'}) Dana's "
          "collect rejoins and Bob's key change is kept first. Bob then "
          'writes. The plan (fortieth, 7): in "an epoch nobody else was in" '
          'the phone "rejoins again first", said there of sends; here '
          'nothing is sent, and she reads what he wrote', () async {
        final (d, dana, b, bob, c) = await pair();
        await breakStep(d, dana, c);
        await bob.collect();
        if (listening) {
          await dana.listen();
        }
        var offers = 0;
        d.wire.gate = (w, code) async {
          if (code == Label.commit.code && offers++ == 1) {
            await bob.refreshKeys(bob.keys.conversations().single);
          }
        };
        await dana.collect();
        // The rounds of the wake-ups folded in, if any.
        await Future<void>.delayed(const Duration(seconds: 2));
        d.wire.gate = null;
        expect(
          [
            for (final e in d.log)
              if (e['event'] == 'rejoined') e['commit-accepted'],
          ].first,
          isFalse,
          reason: 'the harness: ${told(d)}',
        );
        await bob.send(bob.keys.conversations().single, 'after');
        await finish(dana);
        await finish(bob);
        await finish(dana);
        expect(
          [shownTo(dana, c, 'after'), rows(dana, c).length],
          [1, 0],
          reason: '[shown, rows]\ndana: ${told(d)}\nbob: ${told(b)}',
        );
      });
    }

    test("R2 Dana's own key change finds she must rejoin, and Bob's key "
        'change is kept ahead of that rejoin. Each then writes: both are '
        'read, no row (D9: a phone writes in the epoch the others are '
        'in)', () async {
      final (d, dana, b, bob, c) = await pair();
      await breakStep(d, dana, c);
      await bob.collect();
      var offers = 0;
      d.wire.gate = (w, code) async {
        if (code == Label.commit.code && offers++ == 1) {
          await bob.refreshKeys(bob.keys.conversations().single);
        }
      };
      final res = await outcome(() async {
        await dana.refreshKeys(c);
        return 'done';
      });
      d.wire.gate = null;
      await bob.send(bob.keys.conversations().single, 'from Bob');
      await finish(dana, times: 1);
      await dana.send(c, 'from Dana');
      await finish(bob);
      await finish(dana);
      expect(
        [d.got.last, b.got.last, d.told, b.told],
        ['from Bob', 'from Dana', isEmpty, isEmpty],
        reason: 'the change gave $res\ndana: ${told(d)}\nbob: ${told(b)}',
      );
    });

    for (final at in ['waits on the server', 'is being sent']) {
      test("R3 Dana's message $at when Bob's phone registers again under a "
          'new Device id. The review\'s brief: "no message lost '
          'silently"; the plan (thirty-ninth, 2) calls what goes to the old '
          'id a fault: Bob reads it, or a row or the outbox shows '
          'it', () async {
        final (d, dana, b, bob0, c) = await pair();
        final was = bob0.device;
        if (at == 'is being sent') {
          var done = false;
          d.wire.gate = (what, code) async {
            if (code == Label.message.code && !done) {
              done = true;
              await again(b);
            }
          };
        }
        await dana.send(c, 'two');
        d.wire.gate = null;
        if (at != 'is being sent') {
          await again(b);
        }
        for (var i = 0; i < 2; i++) {
          await finish(b.client!);
          await finish(dana);
        }
        // What the server still holds for the id Bob's phone had.
        final left = await http.get(
          server.base.resolve(
            'Communication?recipient=Device/$was&status=in-progress',
          ),
        );
        final waiting =
            (jsonDecode(left.body) as Map<String, dynamic>)['entry']
                as List<dynamic>?;
        expect(
          b.got.contains('two') ||
              b.told.isNotEmpty ||
              dana.unsent(c.id).isNotEmpty,
          isTrue,
          reason:
              'Bob got ${b.got}, rows ${b.told}; unsent on Dana: '
              '${dana.unsent(c.id).length}; waiting for his old id: '
              '${waiting?.length ?? 0}\nbob: ${told(b)}',
        );
      });
    }

    for (final MapEntry(:key, :value) in {
      'each store call': storeFault(isStoreCall, kill: true),
      'each request, before it leaves': wireFault(
        loseAnswer: false,
        kill: true,
      ),
      'each request, its answer lost': wireFault(loseAnswer: true, kill: true),
    }.entries) {
      test("O5 Dana's app dies at $key of a send, the recipients' lookup "
          'among them, and starts again. The plan: a message in the outbox '
          'goes once the server answers, and a copy is dropped: Bob is '
          'handed it once if she kept it, and never if she did not', () async {
        final bad = <String>[];
        final (d, dana0, b, bob, c) = await pair();
        var dana = dana0;
        int? n;
        for (int? at; n == null || at! < n; at = (at ?? -1) + 1) {
          final text = 'two $at';
          final conv = dana.keys.conversation(c.id);
          final f = await value(d, at, () => dana.send(conv, text));
          n ??= f.seen;
          if (d.faults.dead) {
            dana = await d.restart();
          }
          final kept =
              dana.unsent(c.id).any((u) => u.text == text) ||
              dana.messages(c.id).any((m) => m.text == text);
          await finish(dana, times: 2);
          await finish(bob, times: 1);
          final times = b.got.where((t) => t == text).length;
          final shows = dana
              .messages(c.id)
              .where((m) => m.outgoing && m.text == text)
              .length;
          if (times != (kept ? 1 : 0) ||
              shows != times ||
              dana.unsent(c.id).isNotEmpty ||
              b.told.isNotEmpty) {
            bad.add(
              'at $at (${f.hit}): kept $kept, Bob handed it $times times, '
              'Dana shows it $shows times, rows ${b.told}',
            );
          }
        }
        // ignore: avoid_print
        print('O5 $key: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });
}
