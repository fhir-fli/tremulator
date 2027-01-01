// Forty-second fresh review of F01 step 3 (2026-12-31, against e581a733): new
// tests against what the forty-first review's fixes changed (the first join
// from the snapshot and its note, the invitation that meets it, the former
// Device ids, "not sent yet", the out-of-order limit, the collect that
// rejoins again). The harness classes are review 37's own, imported; the
// helpers its main() keeps to itself are repeated here, as review 41 does.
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

/// Review 37's history wrapper never fails a read of the outbox; this one
/// does, as 'h:outbox'.
class OutboxFaulty extends FaultyHistory {
  // The names are the parent's private ones, which no subclass can use.
  // ignore: matching_super_parameters
  OutboxFaulty(super.inner, super.f) : _faults = f;
  final Faults _faults;

  @override
  List<Queued> outbox() {
    if (!_faults.dead) {
      _faults.check('h:outbox', Invocation.method(#outbox, const <Object?>[]));
    }
    return super.outbox();
  }
}

/// A [Phone] whose reads of the outbox can fail too.
class OutboxPhone extends Phone {
  OutboxPhone(super.name, super.dir, super.base);

  /// What fails from the first call of the next start on.
  void Function(String call, Invocation inv)? atStart;

  @override
  Future<Client> start({Duration limit = const Duration(days: 10)}) async {
    faults = Faults()..on = atStart;
    wire = TestWire(faults, posted);
    realKeys = await KeyStore.open(
      dbPath: '${dir.path}/keys.db',
      storageKey: storageKey,
      identity: await identity,
    );
    realHistory = await openHistory(
      dbPath: '${dir.path}/history.db',
      storageKey: storageKey,
      account: name,
      vault: vault,
    );
    final c = client = await Client.start(
      keys: FaultyKeys(realKeys, faults),
      history: OutboxFaulty(realHistory, faults),
      mailbox: Mailbox(base: base, client: wire, uptime: uptime),
      report: log.add,
      collectRetry: retry,
      inviteWait: inviteWait ?? const Duration(seconds: 10),
      bootCount: () => 3,
      limit: limit,
    );
    c.incoming.listen((m) {
      if (m.label != Label.call) {
        got.add(m.text);
      }
    });
    c.unreadable.listen((m) => told.add(m.unreadable));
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
    tmp = Directory.systemTemp.createTempSync('review42');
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

  Phone phone(
    String name, {
    Uri? base,
    String tag = '',
    bool outboxFails = false,
  }) {
    final make = outboxFails ? OutboxPhone.new : Phone.new;
    final p = make(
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
    Duration retry = const Duration(hours: 6),
    bool outboxFails = false,
    bool peerOutboxFails = false,
  }) async {
    final d = phone(
      'dana-phone',
      base: base,
      tag: tag,
      outboxFails: outboxFails,
    )..retry = retry;
    final b = phone(
      'bob-phone',
      base: base,
      tag: tag,
      outboxFails: peerOutboxFails,
    )..retry = const Duration(hours: 6);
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

  /// [op], its error as its answer.
  Future<Object> outcome(Future<Object?> Function() op) =>
      op().then<Object>((v) => v ?? 'done', onError: (Object e) => e);

  /// Alice's Start chat with Bob reaches the join from the snapshot and the
  /// link drops there; the note of the join is kept, nothing joined.
  /// (Review 41's.)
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

  /// Alice and Bob started, his link holding back what is no commit: he has
  /// made the chat and his invitation waits on his phone.
  Future<(Phone, Phone, Conversation)> uninvited({
    Uri? base,
    String tag = '',
  }) async {
    final a = phone('alice-phone', base: base, tag: tag)
      ..retry = const Duration(hours: 6)
      ..inviteWait = const Duration(seconds: 1);
    final b = phone('bob-phone', base: base, tag: tag)
      ..retry = const Duration(hours: 6);
    await a.start();
    final bob = await b.start();
    b.wire.failOtherPosts = true;
    final cb = await bob.open(a.name);
    expect(b.events, contains('welcome-failed'), reason: 'the harness');
    return (a, b, cb);
  }

  /// Bob's link is back: his invitation and [text] reach the server.
  Future<void> linkBack(Phone b, Conversation cb, String text) async {
    b.wire.failOtherPosts = false;
    await b.client!.send(cb, text);
    expect(b.events, contains('welcome-sent'), reason: 'the harness');
  }

  /// [times shown, rows] of [text] on [p] in [c].
  List<int> seen(Phone p, Conversation c, String text) => [
    shownTo(p.client!, c, text),
    rows(p.client!, c).length,
  ];

  group('an invitation meets a first join', () {
    for (final how in ['taps', 'starts her app and taps', 'collects first']) {
      test("A1 Alice's join from the snapshot was cut short before anything "
          "was joined. Bob's link comes back: his invitation and first "
          'message reach the server. She $how Start chat. The plan '
          '(forty-first, 1): "The server is now asked just before the join '
          'whether an invitation into that chat waits", because a phone '
          'that joins from the snapshot "cannot read what the peer wrote '
          'before it joined, which an invitation still waiting on the '
          'server would let it read": she reads it, no row', () async {
        final (a, b, cb) = await uninvited();
        await cutShort(a, b);
        await linkBack(b, cb, 'the potassium is 6.9');
        if (how.startsWith('starts')) {
          await a.restart();
        } else if (how.startsWith('collects')) {
          await finish(a.client!, times: 1);
        }
        final res = await outcome(() => a.client!.open(b.name));
        await finish(a.client!);
        await finish(b.client!);
        await finish(a.client!);
        expect(
          [res is Conversation, ...seen(a, cb, 'the potassium is 6.9')],
          [true, 1, 0],
          reason:
              '[chat given, times shown, rows]; $res; app told ${a.told}\n'
              'alice: ${told(a)}\nbob: ${told(b)}',
        );
      });
    }

    test("A2 the same, and Alice collects: Bob's invitation and message reach "
        'the server just after the collect has read what waits. The plan, as '
        'A1: she reads it, no row', () async {
      final (a, b, cb) = await uninvited();
      await cutShort(a, b);
      // As the request after the collect's read leaves, whatever it asks.
      var read = false;
      var done = false;
      a.wire.gate = (what, code) async {
        if (read && !done) {
          done = true;
          await linkBack(b, cb, 'the potassium is 6.9');
        } else if (what.contains('by recipient')) {
          read = true;
        }
      };
      await a.client!.collect();
      a.wire.gate = null;
      expect(done, isTrue, reason: 'the harness');
      await finish(a.client!);
      await finish(b.client!);
      await finish(a.client!);
      expect(
        seen(a, cb, 'the potassium is 6.9'),
        [1, 0],
        reason:
            '[times shown, rows]; app told ${a.told}\nalice: ${told(a)}\n'
            'bob: ${told(b)}',
      );
    });

    for (final dies in [false, true]) {
      test("A3 (${dies ? 'her app is started again' : 'no death'}) Alice has "
          'joined from the snapshot and her commit never left her phone. '
          "Bob's invitation and first message reach the server, and she "
          'collects. The plan (forty-first, 4): an invitation that came '
          'while a first join was cut short "is now joined, and the '
          'unfinished join given up": she reads it, no row', () async {
        final (a, b, cb) = await uninvited();
        a.wire.failCommitPosts = true;
        final cut = await outcome(() => a.client!.open(b.name));
        a.wire.failCommitPosts = false;
        expect(cut, isA<MailboxError>(), reason: 'the harness: ${told(a)}');
        expect(
          await a.realKeys.holds(cb.id),
          isTrue,
          reason: 'the harness: not joined: ${told(a)}',
        );
        await linkBack(b, cb, 'the potassium is 6.9');
        if (dies) {
          await a.restart();
        }
        await finish(a.client!);
        final res = await outcome(() => a.client!.open(b.name));
        await finish(b.client!);
        await finish(a.client!);
        expect(
          [res is Conversation, ...seen(a, cb, 'the potassium is 6.9')],
          [true, 1, 0],
          reason:
              '[chat given, times shown, rows]; $res; app told ${a.told}\n'
              'alice: ${told(a)}\nbob: ${told(b)}',
        );
      });
    }

    for (final how in ['one request fails', 'her app is started again']) {
      test('A4 ($how) the server took the join Alice made and '
          'the answer was lost. She collects, and is told it is there. Bob '
          'follows, and writes; his late invitation is on the server too. '
          'Client._dropFirstJoin gives up only a join "not taken by the '
          'server"; the plan (one chat): "the late invitation to change '
          'nothing": she reads what he wrote, no row', () async {
        final (a, b, cb) = await uninvited();
        a.wire.gate = (what, code) async {
          if (code == Label.commit.code) {
            a.wire.loseNextPostAnswer = true;
          }
        };
        final cut = await outcome(() => a.client!.open(b.name));
        a.wire.gate = null;
        expect(cut, isA<MailboxError>(), reason: 'the harness: ${told(a)}');
        if (how.startsWith('one')) {
          // The request just after her commit was offered again.
          var offered = false;
          a.wire.gate = (what, code) async {
            if (code == Label.commit.code) {
              offered = true;
            } else if (offered && what.contains('by identifier')) {
              a.wire.failCommitReads = true;
            }
          };
          await finish(a.client!, times: 1);
          a.wire
            ..gate = null
            ..failCommitReads = false;
          expect(a.events, contains('catch-up-failed'), reason: 'the harness');
        } else {
          await a.client!.collect();
          await settle(a.client!);
          await a.restart();
        }
        expect(a.events, contains('commit-reoffered'), reason: 'the harness');
        b.wire.failOtherPosts = false;
        await finish(b.client!, times: 1);
        expect(
          await b.realKeys.conversation(cb.id).epoch(),
          BigInt.two,
          reason: 'the harness: ${told(b)}',
        );
        await b.client!.send(cb, 'the potassium is 6.9');
        await finish(a.client!);
        final res = await outcome(() => a.client!.open(b.name));
        await finish(b.client!);
        await finish(a.client!);
        expect(
          [res is Conversation, ...seen(a, cb, 'the potassium is 6.9')],
          [true, 1, 0],
          reason:
              '[chat given, times shown, rows]; $res; app told ${a.told}\n'
              'alice: ${told(a)}\nbob: ${told(b)}',
        );
      });
    }
  });

  group('the invitation that waits', () {
    for (final third in [false, true]) {
      test("B1 (${third ? 'a third phone has joined' : 'nobody else'}) the "
          "answer to Bob's first commit was lost and his invitation is not "
          "sent yet${third ? '; a third phone joins it (F26)' : ''}"
          '. He collects, and the plan '
          '(thirty-fifth review) has one conversation that cannot be caught '
          'up leave the others alone: nothing is thrown past the collect, '
          'and Carol gets the tick for what she wrote', () async {
        final a = phone('alice-phone')..retry = const Duration(hours: 6);
        final b = phone('bob-phone')..retry = const Duration(hours: 6);
        final cp = phone('carol-phone')..retry = const Duration(hours: 6);
        final m = phone('mallory-phone');
        await a.start();
        final bob = await b.start();
        final carol = await cp.start();
        final mallory = await m.start();
        final cc = await carol.open(b.name);
        await finish(bob, times: 1);
        b.wire.gate = (what, code) async {
          if (code == Label.commit.code) {
            b.wire
              ..loseNextPostAnswer = true
              ..failPostsAfterLoss = true;
          }
        };
        expect(
          await outcome(() => bob.open(a.name)),
          isA<MailboxError>(),
          reason: 'the harness',
        );
        b.wire
          ..gate = null
          ..failPostsAfterLoss = false
          ..failPosts = false;
        final id = b.realKeys
            .conversations()
            .map((c) => c.id)
            .firstWhere((i) => conversationKey(i) != conversationKey(cc.id));
        if (third) {
          await gatecrash(m, mallory, id, bob);
        }
        await carol.send(cc, 'from Carol');
        final ticks = <int>[];
        carol.ticks.listen((t) => ticks.add(t.status));
        final gave = <Object>[];
        for (var i = 0; i < 3; i++) {
          gave.add(await outcome(bob.collect));
          await settle(bob);
          await carol.collect();
        }
        expect(
          [
            for (final g in gave)
              if (g is! int && g is! MailboxError) '$g',
          ],
          isEmpty,
          reason: 'the collects gave $gave\nbob: ${told(b)}',
        );
        expect(ticks, [1], reason: 'the collects gave $gave\n${told(b)}');
      });
    }
  });

  group('a rejoin refused', () {
    for (final fails in [false, true]) {
      test("C1 (${fails ? 'the link drops just after' : 'the link holds'}) "
          "Dana's collect rejoins and Bob's key change is kept first. The "
          'link is back 0.3 s later; her app looks again every 0.2 s after a '
          'collect that failed. The plan (forty-first, 9): "It rejoins '
          'again, up to five times, then on the retry timer": 2 s later Bob '
          'writes, and she reads it, no row', () async {
        final (d, dana, b, bob, c) = await pair(
          retry: const Duration(milliseconds: 200),
        );
        await breakStep(d, dana, c);
        await bob.collect();
        var offers = 0;
        d.wire.gate = (w, code) async {
          if (code == Label.commit.code && offers++ == 1) {
            await bob.refreshKeys(bob.keys.conversations().single);
            if (fails) {
              // The offer itself goes, and is refused.
              unawaited(
                Future<void>.delayed(Duration.zero, () async {
                  while (!d.log.any(
                    (e) =>
                        e['event'] == 'rejoined' &&
                        e['commit-accepted'] == false,
                  )) {
                    await Future<void>.delayed(Duration.zero);
                  }
                  d.wire.failCommitReads = true;
                }),
              );
            }
          }
        };
        final first = await outcome(dana.collect);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        d.wire
          ..gate = null
          ..failCommitReads = false;
        expect(
          [
            for (final e in d.log)
              if (e['event'] == 'rejoined') e['commit-accepted'],
          ].first,
          isFalse,
          reason: 'the harness: ${told(d)}',
        );
        await Future<void>.delayed(const Duration(seconds: 2));
        await bob.collect();
        await bob.send(bob.keys.conversations().single, 'after');
        await finish(dana);
        await finish(bob);
        await finish(dana);
        expect(
          seen(d, c, 'after'),
          [1, 0],
          reason:
              '[shown, rows]; the collect gave $first\ndana: ${told(d)}\n'
              'bob: ${told(b)}',
        );
      });
    }
  });

  group('not sent yet', () {
    for (final call in ['send', 'prepare, then deliver']) {
      test('D1 ($call) each store call fails once in turn, reading the '
          'outbox among them (the harness of reviews 36 to 41 never failed '
          'that one). The plan (forty-first, 7): the app is told "not sent '
          'yet", or nothing if it went; and a message in the outbox goes '
          'once the server answers: Bob is handed it once if it was '
          'kept', () async {
        final bad = <String>[];
        final (d, dana, b, bob, c) = await pair(outboxFails: true);
        int? n;
        for (int? at; n == null || at! < n; at = (at ?? -1) + 1) {
          final text = 'two $at';
          final f = await storeFault(isStoreCall)(d, at, () async {
            if (call == 'send') {
              await dana.send(c, text);
            } else {
              await dana.deliver(await dana.prepare(c, text));
            }
          });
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
              'kept $kept, Bob handed it $times times, unsent now '
              '${dana.unsent(c.id).length}',
            );
          }
        }
        // ignore: avoid_print
        print('D1 $call: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('an invitation meets a first join, and something fails', () {
    /// How far the join had come: 'noted' (nothing joined), 'joined' (its
    /// commit never left), 'taken' (the server took it, the answer lost).
    Future<void> sweep(String name, String state, Inject inject) async {
      final bad = <String>[];
      final n = await eachStep((at, s, tag) async {
        final (a, b, cb) = await uninvited(base: s.base, tag: tag);
        if (state == 'noted') {
          await cutShort(a, b);
        } else {
          a.wire.gate = (what, code) async {
            if (code == Label.commit.code) {
              if (state == 'joined') {
                a.wire.failCommitPosts = true;
              } else {
                a.wire.loseNextPostAnswer = true;
              }
            }
          };
          await outcome(() => a.client!.open(b.name));
          a.wire
            ..gate = null
            ..failCommitPosts = false;
        }
        await linkBack(b, cb, 'first');
        final f = await inject(a, at, () => a.client!.collect());
        if (a.faults.dead) {
          await a.restart();
        }
        await finish(a.client!);
        final problems = await oneChat(a, b);
        final shownTimes = shown(a, 'first');
        final stands = rows(a.client!, cb).length;
        if (state == 'noted') {
          if (shownTimes != 1 || stands != 0) {
            problems.add('first shown $shownTimes times, $stands rows');
          }
        } else {
          // A row in place of it is A3's and A4's to judge.
          problems.removeWhere(
            (p) => p.contains('undecryptable') || p.contains('shows a row'),
          );
          if (shownTimes + stands != 1) {
            problems.add('first shown $shownTimes times, $stands rows');
          }
        }
        if (a.got.where((t) => t == 'first').length > 1) {
          problems.add('first handed on twice');
        }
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

    for (final state in ['noted', 'joined', 'taken']) {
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
        test('E1 (the join was $state; $key) the collect that finds the '
            'invitation. The plan (forty-first, 4): it is joined and the '
            'unfinished join given up: one chat, a message each way, and '
            "Bob's first message read once${state == 'noted' ? '' //
                  : ' or a row for it'}", () {
          return sweep('E1 $state $key', state, value);
        }, timeout: long);
      }
    }

    test('E2 the join was noted, and waiting beside the real invitation are '
        'the same invitation again and one a third phone made into the same '
        'id. The plan (one chat): with "those two and nobody else in it": '
        'the chat is of two, the first message read once', () async {
      final (a, b, cb) = await uninvited();
      final m = phone('mallory-phone');
      final mallory = await m.start();
      await cutShort(a, b);
      // The third phone's own group under the id, and its invitation first.
      final kp = (await mallory.mailbox.takeKeyPackage(a.client!.device))!;
      final forged = await m.realKeys.start(id: cb.id);
      final change = await forged.add([kp]);
      await mallory.mailbox.send(
        to: a.client!.device,
        label: Label.welcome,
        bytes: change.welcome!,
      );
      await linkBack(b, cb, 'first');
      final waiting = await a.client!.mailbox.collect();
      for (final e in waiting.where((e) => e.label == Label.welcome)) {
        await b.client!.mailbox.send(
          to: a.client!.device,
          label: Label.welcome,
          bytes: e.bytes,
        );
      }
      await finish(a.client!);
      expect(seen(a, cb, 'first'), [1, 0], reason: told(a));
      expect(
        [
          for (final x in await a.realKeys.conversation(cb.id).members())
            x.name,
        ],
        unorderedEquals([a.name, b.name]),
      );
      expect(await oneChat(a, b), isEmpty, reason: told(a));
    });
  });

  group('former Device ids', () {
    test("F1 Bob's phone registers under a new id twice, Dana writing 90 "
        'messages before, between and after, and he collects nothing till '
        'the end, his app started once more before that. The plan '
        '(forty-first, 3): "The phone keeps every id it has had and '
        'collects": all 270, '
        'in order, once, no row', () async {
      final (_, dana, b, _, c) = await pair();
      var n = 0;
      Future<void> write() async {
        for (var i = 0; i < 90; i++) {
          await dana.send(c, 'm${n++}');
        }
      }

      await write();
      await again(b);
      await write();
      await again(b);
      await write();
      await b.restart();
      await finish(b.client!);
      await finish(dana);
      expect(
        b.got.skip(1).toList(),
        [for (var i = 0; i < n; i++) 'm$i'],
        reason: told(b),
      );
      expect(b.told, isEmpty);
      expect(await b.client!.mailbox.pending(), 0);
    }, timeout: long);

    test("F2 Dana's message is on its way to the id Bob's phone had when it "
        'registers again and listens. The plan (forty-first, 3): it "is '
        'woken, for all of them": he is handed it with no collect of his '
        'own', () async {
      final (d, dana, b, _, c) = await pair();
      final release = d.wire.holdNextOtherPost();
      final sending = outcome(() => dana.send(c, 'two'));
      for (var i = 0; i < 200 && d.wire.otherPostsHeld == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(d.wire.otherPostsHeld, 1, reason: 'the harness');
      final bob = await again(b);
      await bob.collect();
      await bob.listen();
      expect(b.got, ['one'], reason: 'the harness');
      release();
      expect(await sending, isA<Uint8List>());
      for (var i = 0; i < 250 && !b.got.contains('two'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(b.got, ['one', 'two'], reason: told(b));
    });

    for (final fails in [
      'the first state save',
      'every state save for a while',
    ]) {
      test("F3 ($fails fails) Bob's phone registers under a new id with a "
          'message waiting for the old one, and starts again after. '
          'Client._registerNow: "Saved before anything is collected: what '
          'waits for an id this phone had is looked for after a restart '
          'too": he reads it', () async {
        final (_, dana, b, _, c) = await pair(peerOutboxFails: true);
        await dana.send(c, 'two');
        final ob = b as OutboxPhone;
        final was = b.client!.device;
        await http.delete(server.base.resolve('Device/$was'));
        var hits = 0;
        ob.atStart = (call, inv) {
          if (call == 'h:setState' && (hits++ == 0 || fails.startsWith('e'))) {
            throw const KeysError('the store failed at a save');
          }
        };
        final bob = await b.restart();
        await outcome(bob.collect);
        b.faults.on = null;
        ob.atStart = null;
        expect(hits, greaterThan(0), reason: 'the harness');
        await bob.collect();
        final now = bob.device;
        expect(now, isNot(was), reason: 'the harness');
        await b.restart();
        await finish(b.client!);
        expect(b.got, ['one', 'two'], reason: told(b));
        expect(b.told, isEmpty);
      });
    }
  });

  group('a stranger', () {
    for (final gone in [false, true]) {
      test(
        "G1 (sender ${gone ? 'is no Device' : 'its own'}) a stranger posts a "
        "blob made in a group of its own under the id of Alice's chat with "
        'Bob, his '
        'invitation not here yet. Client._chatWithSender: a row only if '
        'the chat "is the one chat of this phone and [e]\'s sender '
        '...: the sender made it and wrote there": no row',
        () async {
          final (a, b, cb) = await uninvited();
          final m = phone('mallory-phone');
          final mallory = await m.start();
          final own = await m.realKeys.start(id: cb.id);
          final kp = (await mallory.mailbox.takeKeyPackage(a.client!.device))!;
          await own.add([kp]);
          await own.confirm();
          final blob = await own.encrypt(bytesOf('nothing'));
          if (gone) {
            m.wire.rewrite = (body) =>
                body.replaceAll('Device/${mallory.device}', 'Device/no-such');
          }
          await mallory.mailbox.send(
            to: a.client!.device,
            label: Label.message,
            bytes: blob,
          );
          m.wire.rewrite = null;
          await finish(a.client!);
          expect(a.events, contains('undecryptable'), reason: 'the harness');
          expect(a.told, isEmpty, reason: 'rows told ${a.told}\n${told(a)}');
          await linkBack(b, cb, 'first');
          await finish(a.client!);
          expect(seen(a, cb, 'first'), [1, 0], reason: told(a));
        },
      );
    }

    for (final beside in ['nothing', 'a snapshot cut short']) {
      test('G2 a stranger whose Device is gone posts a first commit with '
          '$beside beside it, and a blob naming that conversation, ahead of '
          "Dana's message. The plan (thirty-seventh and fortieth reviews): a "
          'blob that cannot be read does not stop the collect: Bob reads '
          'her message, no row', () async {
        final (_, dana, b, _, c) = await pair();
        final m = phone('mallory-phone');
        final mallory = await m.start();
        final own = await m.realKeys.start();
        final change = await own.add([
          (await mallory.mailbox.takeKeyPackage(dana.device))!,
        ]);
        await own.confirm();
        final real = change.snapshot.groupInfo;
        m.wire.rewrite = (body) {
          final j = jsonDecode(body) as Map<String, dynamic>;
          j['sender'] = {'reference': 'Device/no-such'};
          if (beside == 'nothing' && body.contains(commitSystem)) {
            (j['payload'] as List<dynamic>).removeLast();
          }
          return jsonEncode(j);
        };
        await mallory.mailbox.sendCommit(
          to: [b.client!.device],
          conversation: own.id,
          epoch: BigInt.one,
          commit: change.commit,
          groupInfo: Uint8List.sublistView(real, 0, real.length ~/ 2),
        );
        await mallory.mailbox.send(
          to: b.client!.device,
          label: Label.message,
          bytes: await own.encrypt(bytesOf('nothing')),
        );
        m.wire.rewrite = null;
        await dana.send(c, 'two');
        expect(await finish(b.client!), isEmpty, reason: told(b));
        expect(b.got, ['one', 'two'], reason: told(b));
        expect(b.told, isEmpty);
      });
    }
  });

  group('messages late and again', () {
    test('H1 the link holds the first of 46 messages; Bob reads 45, his app '
        'is started again, and the first goes. Then every blob is posted '
        'again. The plan (forty-first, 8): "whatever was skipped can be '
        'read when it comes"; a copy is dropped: 46 once each, no '
        'row', () async {
      final (d, dana, b, _, c) = await pair();
      final release = d.wire.holdNextOtherPost();
      final first = outcome(() => dana.send(c, 'm0'));
      for (var i = 0; i < 200 && d.wire.otherPostsHeld == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      for (var i = 1; i < 46; i++) {
        await dana.send(c, 'm$i').timeout(const Duration(seconds: 20));
      }
      final blobs = await b.client!.mailbox.collect(count: 500);
      await finish(b.client!, times: 1);
      await b.restart();
      release();
      await first;
      blobs.addAll(await b.client!.mailbox.collect(count: 500));
      await finish(b.client!);
      for (final e in blobs) {
        await dana.mailbox.send(
          to: b.client!.device,
          label: e.label,
          bytes: e.bytes,
        );
      }
      await finish(b.client!);
      await b.restart();
      await finish(b.client!);
      expect(
        [b.got.length, b.got.toSet().length, b.told],
        [47, 47, isEmpty],
        reason: 'got ${b.got}\n${told(b)}',
      );
    });

    test("H2 Bob's key change lands while Dana's message waits for the "
        "lookup of his Device. D9's window, which the plan leaves open: no "
        'worse than that: he reads it or one row stands for it, and what '
        'she writes next is read', () async {
      final (d, dana, b, bob, c) = await pair();
      final release = d.wire.holdNextDeviceRead();
      final sending = outcome(() => dana.send(c, 'two'));
      for (var i = 0; i < 200 && d.wire.deviceReadsHeld == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await bob.refreshKeys(bob.keys.conversations().single);
      release();
      await sending;
      await finish(bob);
      await finish(dana);
      await dana.send(c, 'three');
      await finish(bob);
      final bc = bob.keys.conversation(c.id);
      expect(
        [shownTo(bob, bc, 'two') + rows(bob, bc).length, b.got.last],
        [1, 'three'],
        reason: 'got ${b.got}, rows ${b.told}',
      );
    });
  });

  group('prepare, deliver, discard', () {
    test('L1 a prepare whose lookup of the recipients fails is in the outbox, '
        'as Client.prepare says, and can be given up: it never goes', () async {
      final (d, dana, b, bob, c) = await pair();
      d.wire.failDeviceReads = true;
      expect(
        await outcome(() => dana.prepare(c, 'two')),
        isA<MailboxError>(),
      );
      d.wire.failDeviceReads = false;
      final u = dana.unsent(c.id).single;
      expect(await dana.discard(u), isTrue);
      await finish(dana);
      await finish(bob);
      expect(
        [dana.unsent(c.id), b.got],
        [
          isEmpty,
          ['one'],
        ],
      );
    });

    for (final how in ['Bob changes his key', 'Dana must rejoin']) {
      test('L2 ($how between prepare and deliver) delivered three times at '
          'once with a resend beside, and a discard tried. Client.deliver: '
          '"Safe to call again after a failure: the server keeps one copy '
          'per recipient": Bob is handed it once', () async {
        final (d, dana, b, bob, c) = await pair();
        final o = await dana.prepare(c, 'two');
        final u = dana.unsent(c.id).single;
        expect(await dana.discard(u), isFalse);
        if (how.startsWith('Bob')) {
          await bob.refreshKeys(bob.keys.conversations().single);
        } else {
          await breakStep(d, dana, c);
        }
        final all = await Future.wait([
          for (var i = 0; i < 3; i++)
            outcome(() async {
              await dana.deliver(o);
              return 'done';
            }),
          outcome(() async {
            await dana.resendOutbox();
            return 'done';
          }),
        ]);
        await finish(bob);
        await finish(dana);
        expect(
          [b.got, b.told, dana.unsent(c.id)],
          [
            ['one', 'two'],
            isEmpty,
            isEmpty,
          ],
          reason: '$all\ndana: ${told(d)}\nbob: ${told(b)}',
        );
      });
    }
  });

  group('the wait, with much waiting', () {
    test("N1 Bob's invitation is lost; 230 messages from Erin, an invitation "
        'from Carol and one a stranger made into the chat with Bob wait for '
        'Alice. She taps Start chat with Bob twice at once. The plan (39, '
        '2; 41, 1): a join from the snapshot: both taps give the one chat of '
        'two, and everything else is read', () async {
      final a = phone('alice-phone')
        ..retry = const Duration(hours: 6)
        ..inviteWait = const Duration(seconds: 10);
      final b = phone('bob-phone');
      final cp = phone('carol-phone');
      final e = phone('erin-phone')..retry = const Duration(hours: 6);
      final m = phone('mallory-phone');
      await a.start();
      final bob = await b.start();
      final carol = await cp.start();
      final erin = await e.start();
      final mallory = await m.start();
      final ce = await erin.open(a.name);
      await finish(a.client!);
      final cb = await bob.open(a.name);
      final alice = await again(a);
      for (var i = 0; i < 230; i++) {
        await erin.send(ce, 'e$i');
      }
      final cc = await carol.open(a.name);
      await carol.send(cc, 'from Carol');
      final forged = await m.realKeys.start(id: cb.id);
      final change = await forged.add([
        (await mallory.mailbox.takeKeyPackage(alice.device))!,
      ]);
      await mallory.mailbox.send(
        to: alice.device,
        label: Label.welcome,
        bytes: change.welcome!,
      );
      final gave = await Future.wait([
        outcome(() => alice.open(b.name)),
        outcome(() => alice.open(b.name)),
      ]).timeout(const Duration(seconds: 60));
      await finish(alice);
      expect(gave, everyElement(isA<Conversation>()), reason: told(a));
      expect(
        [
          for (final x in await a.realKeys.conversation(cb.id).members())
            x.name,
        ],
        unorderedEquals([a.name, b.name]),
      );
      expect(a.got.toSet(), {
        'from Carol',
        for (var i = 0; i < 230; i++) 'e$i',
      }, reason: told(a));
      expect(a.got, hasLength(231));
      expect(await oneChat(a, b, aHolds: 3), isEmpty, reason: told(a));
    }, timeout: long);
  });

  group('a row taken down', () {
    Future<void> sweep(String name, Inject inject, {required bool dies}) async {
      final bad = <String>[];
      final n = await eachStep((at, s, tag) async {
        final (d, dana0, b, bob, c) = await pair(base: s.base, tag: tag);
        var dana = dana0;
        // A message lost to a rejoin, its answer lost too, then sent again.
        // (Review 40's loseAndKeep.)
        await breakStep(d, dana, c);
        await bob.collect();
        b.wire.loseNextPostAnswer = true;
        await outcome(
          () => bob.send(bob.keys.conversations().single, 'meanwhile'),
        );
        await dana.collect();
        expect(d.told, [1], reason: 'the harness: ${told(d)}');
        await bob.collect();
        await bob.resendOutbox();
        final f = await inject(d, at, () => dana.collect());
        if (d.faults.dead) {
          dana = await d.restart();
        }
        await finish(dana);
        final times = d.got.where((t) => t == 'meanwhile').length;
        final now = [
          shownTo(dana, c, 'meanwhile'),
          rows(dana, c).length,
          if (!dies) ...[times, d.told.last],
        ];
        final want = [
          1,
          0,
          if (!dies) ...[1, 0],
        ];
        if (now.join(',') != want.join(',') || times > 1) {
          bad.add(
            '$name at $at (${f.hit}; threw ${f.threw}): [shown, rows, handed '
            'on, last told] $now, want $want, told ${d.told}\n'
            '    dana: ${told(d)}',
          );
        }
        for (final p in [d, b]) {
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

    for (final (name, inject, dies) in [
      ('each store call fails once', storeFault(isStoreCall), false),
      (
        'each history call fails after its work',
        historyFailsAfterWriting(),
        false,
      ),
      (
        'the app dies at each store call',
        storeFault(isStoreCall, kill: true),
        true,
      ),
      ('the app dies after each history call', historyDiesAfterWriting(), true),
    ]) {
      test('K1 ($name) in the collect that reads the copy sent again of a '
          'message a row stands for. The plan (U11; fortieth, 9 and 10): it '
          'is shown and handed on once, the row goes, and the app is told '
          'so', () {
        return sweep('K1 $name', inject, dies: dies);
      }, timeout: long);
    }
  });

  group('faults on both phones in one round', () {
    for (final op in ['Start chat', 'the collect that finds the invitation']) {
      test('P1 ($op) request i of hers fails while request j of his key '
          'change and message fails, every pair up to 24 by 8. Two people '
          'end in one chat, his message read once or a row for '
          'it', () async {
        final bad = <String>[];
        final cases = [
          for (var i = 0; i < 24; i++)
            for (var j = 0; j < 8; j++) (i, j),
        ];
        var next = 0;
        var hit = 0;
        Future<void> round() async {
          final (i, j) = cases[next++];
          final s = await TestServer.start();
          servers.add(s);
          final tag = 'p$i-$j-';
          final (a, b, cb) = await uninvited(base: s.base, tag: tag);
          if (op != 'Start chat') {
            await cutShort(a, b);
          }
          b.wire.failOtherPosts = false;
          final lose = (i + j).isOdd;
          final both = await Future.wait([
            wireFault(loseAnswer: lose)(
              a,
              i,
              () => op == 'Start chat'
                  ? a.client!.open(b.name)
                  : a.client!.collect(),
            ),
            wireFault(loseAnswer: !lose)(b, j, () async {
              final sent = outcome(() => b.client!.send(cb, 'first'));
              await outcome(() => b.client!.refreshKeys(cb));
              await sent;
            }),
          ]);
          if (both.every((f) => f.hit != null)) {
            hit++;
          }
          await finish(b.client!, times: 2);
          await finish(a.client!, times: 2);
          final problems = (await oneChat(a, b))
            ..removeWhere(
              (p) => p.contains('undecryptable') || p.contains('shows a row'),
            );
          final times = shown(a, 'first');
          final stands = rows(a.client!, cb).length;
          if (times > 1 ||
              times + stands == 0 ||
              a.got.where((t) => t == 'first').length > 1) {
            problems.add('first shown $times times, $stands rows');
          }
          if (problems.isNotEmpty) {
            bad.add(
              '$i/$j (${both[0].hit} / ${both[1].hit}): '
              '${problems.join('; ')}\n    alice: ${told(a)}\n'
              '    bob: ${told(b)}',
            );
          }
          for (final p in [a, b]) {
            await p.kill();
            p.client = null;
          }
          await s.stop();
          servers.remove(s);
          // ignore: avoid_print
          print('  $next of ${cases.length}');
        }

        // One alone first: ten at once each loaded the crypto library.
        await round();
        await Future.wait([
          for (var w = 0; w < 10; w++)
            () async {
              while (next < cases.length) {
                await round();
              }
            }(),
        ]);
        // ignore: avoid_print
        print(
          'P1 $op: ${cases.length} pairs, $hit with both, ${bad.length} bad',
        );
        expect(hit, greaterThan(0), reason: 'the harness');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('handed on', () {
    for (final what in ['message', 'read tick', 'call']) {
      for (final (name, inject) in [
        ('each store call fails once', storeFault(isStoreCall)),
        ('each history call fails after its work', historyFailsAfterWriting()),
      ]) {
        test('K2 ($what; $name) in the collect that reads it. '
            "Client._keep's note and the plan (fortieth, 10): what a history "
            'kept and then failed over is handed to the app at the retry: '
            'handed on once', () async {
          final bad = <String>[];
          final (d, dana, b, bob, c) = await pair();
          final bc = bob.keys.conversations().single;
          final heard = <String>[];
          dana.incoming.listen((m) => heard.add(m.text));
          dana.ticks.listen((t) => heard.add('${t.status}'));
          int? n;
          for (int? at; n == null || at! < n; at = (at ?? -1) + 1) {
            final text = 'two $at';
            var want = text;
            if (what == 'message') {
              await bob.send(bc, text);
            } else if (what == 'call') {
              await bob.sendCall(bc, text);
            } else {
              final id = await dana.send(c, text);
              await bob.collect();
              await settle(bob);
              await dana.collect();
              await bob.markSeen(bc, [id]);
              want = '2';
            }
            await settle(bob);
            await settle(dana);
            await dana.resendOutbox();
            await dana.keyChangesSettled;
            heard.clear();
            final f = await inject(d, at, () async {
              await outcome(dana.collect);
              await settle(dana);
            });
            n ??= f.seen;
            await finish(dana);
            final times = heard.where((t) => t == want).length;
            if (times != 1) {
              bad.add('at $at (${f.hit}): handed on $times times');
            }
          }
          // ignore: avoid_print
          print('K2 $what, $name: $n steps, ${bad.length} bad');
          expect(bad, isEmpty, reason: '${bad.join('\n')}\n${told(b)}');
        }, timeout: long);
      }
    }
  });

  group('giving up', () {
    test('L3 the app shows a message as not sent; the link comes back and it '
        'goes; the person, the list on the screen still the old one, gives up '
        'on it. Client.discard removes "an unsent message" and answers "False, '
        'with nothing removed": Bob has it, so the answer is not that it was '
        'removed', () async {
      final (d, dana, b, bob, c) = await pair();
      d.wire.failAll = true;
      await outcome(() => dana.send(c, 'two'));
      final u = dana.unsent(c.id).single;
      d.wire.failAll = false;
      await finish(dana);
      await finish(bob);
      expect(b.got, ['one', 'two'], reason: 'the harness');
      expect(await dana.discard(u), isFalse);
    });
  });
}
