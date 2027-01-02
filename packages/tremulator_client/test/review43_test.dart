// Forty-third fresh review of F01 step 3 (2026-12-31, against 2969b2d6): new
// tests against what the forty-second review's fixes changed, and against
// parts no recent review touched. The harness classes are review 37's own,
// imported; the helpers its main() keeps to itself are repeated here, as
// reviews 41 and 42 do.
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
import 'review42_test.dart' show OutboxPhone;

/// A [Phone] signed in by a token the sign-in server can refuse.
class TokenPhone extends Phone {
  TokenPhone(super.name, super.dir, super.base);

  bool refused = false;
  int asked = 0;

  @override
  Future<Client> start({Duration limit = const Duration(days: 10)}) async {
    faults = Faults();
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
      history: FaultyHistory(realHistory, faults),
      mailbox: Mailbox(
        base: base,
        client: wire,
        uptime: uptime,
        tokens: ({required fresh}) async {
          asked++;
          if (refused) {
            throw const TokenRefused('signed out');
          }
          return 'a token';
        },
      ),
      report: log.add,
      collectRetry: retry,
      bootCount: () => 3,
      limit: limit,
    );
    c.incoming.listen((m) => got.add(m.text));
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
    tmp = Directory.systemTemp.createTempSync('review43');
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

  /// What [p]'s person sees of [texts], each sent by the other: what is
  /// shown more than once, or not at all with no row standing for it.
  List<String> amiss(Phone p, Conversation c, List<String> texts) {
    final standing = rows(p.client!, c).isNotEmpty;
    return [
      for (final t in texts)
        if (shownTo(p.client!, c, t) case final n
            when n > 1 || (n == 0 && !standing))
          '${p.name} shows $t $n times, rows: $standing',
      for (final t in texts)
        if (p.got.where((x) => x == t).length > 1)
          '${p.name} was handed $t more than once',
    ];
  }

  group('a join that lands late', () {
    for (final when in [
      'after she joined by the invitation',
      'just after her phone looked for it',
    ]) {
      for (final dies in [false, true]) {
        test("A1 ($when${dies ? ', her app started again' : ''}) Alice's "
            'join from the snapshot is posted, and the link holds it: her '
            "phone is told it failed. Bob's invitation and message come, "
            'she collects, and the server takes the held commit. The plan '
            '(one chat; forty-first, 4): one chat, a message each '
            'way', () async {
          final (a, b, cb) = await uninvited();
          String? held;
          a.wire
            ..rewrite = (body) {
              if (body.contains(commitSystem)) {
                held = body;
              }
              return body;
            }
            ..gate = (what, code) async {
              if (code == Label.commit.code) {
                throw http.ClientException('timed out');
              }
            };
          final cut = await outcome(() => a.client!.open(b.name));
          a.wire
            ..gate = null
            ..rewrite = null;
          expect(cut, isA<MailboxError>(), reason: 'the harness');
          expect(held, isNotNull, reason: 'the harness: ${told(a)}');
          var landed = false;
          Future<void> land() async {
            if (landed) {
              return;
            }
            landed = true;
            final r = await http.post(
              a.base.resolve('Communication'),
              headers: {
                'content-type': 'application/fhir+json',
                'If-None-Exist':
                    'identifier=$commitSystem|${conversationKey(cb.id)}:2',
              },
              body: held,
            );
            expect(r.statusCode, 201, reason: 'the harness: ${r.body}');
          }

          await linkBack(b, cb, 'first');
          if (when.startsWith('just')) {
            // The look is the one commit read for epoch 2 once the
            // invitation has been found; the destroy follows it.
            a.faults.on = (call, inv) {
              if (call == 'c:destroy') {
                unawaited(land());
              }
            };
          }
          await a.client!.collect();
          a.faults.on = null;
          await land();
          if (dies) {
            await a.restart();
          }
          await finish(a.client!);
          await finish(b.client!);
          final problems = await oneChat(a, b);
          problems
            ..removeWhere(
              (p) => p.contains('undecryptable') || p.contains('shows a row'),
            )
            ..addAll(amiss(a, cb, ['first']));
          expect(
            problems,
            isEmpty,
            reason: 'alice: ${told(a)}\nbob: ${told(b)}',
          );
        });
      }
    }
  });

  group('a rejoin refused', () {
    test('B1 Dana changes her key (refreshKeys) when she must rejoin, and '
        "each time Bob's own change is kept first. The plan (fortieth, 7): "
        'nothing is sealed after a rejoin the server refused, in an epoch '
        'nobody else is in; what she writes next Bob reads, no '
        'row', () async {
      final (d, dana, b, bob, c) = await pair();
      await breakStep(d, dana, c);
      await bob.collect();
      var offers = 0;
      d.wire.gate = (w, code) async {
        if (code == Label.commit.code && offers++ == 1) {
          await bob.refreshKeys(bob.keys.conversations().single);
        }
      };
      final gave = await outcome(() async {
        await dana.refreshKeys(c);
        return 'done';
      });
      d.wire.gate = null;
      final sent = await outcome(() => dana.send(c, 'two'));
      await finish(bob);
      await finish(dana);
      await finish(bob);
      expect(
        [shownTo(bob, c, 'two'), rows(bob, c).length],
        [1, 0],
        reason:
            'refreshKeys gave $gave, send $sent\ndana: ${told(d)}\n'
            'bob: ${told(b)}',
      );
    });

    test('B2 a third phone posts the commit Dana would rejoin after, its '
        'snapshot one no member signed, and she has had a rejoin refused: '
        'what the retry timer costs. Measured, and it stops at '
        'close', () async {
      final (d, dana, b, bob, c) = await pair(
        // The client's own default.
        retry: const Duration(seconds: 2),
      );
      final m = phone('mallory-phone');
      final mallory = await m.start();
      await breakStep(d, dana, c);
      await bob.collect();
      var offers = 0;
      d.wire.gate = (w, code) async {
        if (code == Label.commit.code && offers++ == 1) {
          await gatecrash(m, mallory, c.id, dana);
        }
      };
      await outcome(dana.collect);
      d.wire.gate = null;
      await settle(dana);
      d.wire.requests = 0;
      await Future<void>.delayed(const Duration(seconds: 15));
      final first = d.wire.requests;
      await Future<void>.delayed(const Duration(seconds: 15));
      final second = d.wire.requests - first;
      // ignore: avoid_print
      print('B2: requests in 15 s, then the next 15 s: $first, $second');
      await dana.close();
      final at = d.wire.requests;
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(d.wire.requests, at, reason: 'after close');
      expect(first, greaterThan(0), reason: 'the harness: ${told(d)}');
    });
  });

  group('a rejoin refused, and the person signed out', () {
    for (final at in ['during the rejoins', 'between two tries']) {
      test("B3 Dana's rejoins are refused, Bob's key changes kept first, and "
          'her sign-in is refused $at. Client._refused: "no more retries, '
          'since none can succeed until the person is let in again"; '
          '"cleared by resume": nothing is asked for while she is out, and '
          'once she is in again with nobody tapping she reads what Bob '
          'writes next, no row', () async {
        final d = TokenPhone(
          'dana-phone',
          Directory('${tmp.path}/dana-phone')..createSync(),
          server.base,
        )..retry = const Duration(milliseconds: 300);
        phones.add(d);
        final b = phone('bob-phone')..retry = const Duration(hours: 6);
        final dana = await d.start();
        final bob = await b.start();
        final c = await dana.open(b.name);
        await bob.collect();
        await dana.send(c, 'one');
        await bob.collect();
        await settle(bob);
        await dana.collect();
        await settle(dana);
        await breakStep(d, dana, c);
        await bob.collect();
        var offers = 0;
        d.wire.gate = (w, code) async {
          if (code == Label.commit.code && offers++ > 0) {
            await bob.refreshKeys(bob.keys.conversations().single);
            if (offers == 3 && at.startsWith('during')) {
              d.refused = true;
            }
          }
        };
        await outcome(dana.collect);
        d.refused = true;
        await Future<void>.delayed(const Duration(seconds: 2));
        expect(dana.signInRefused, isTrue, reason: 'the harness: ${told(d)}');
        final asked = d.asked;
        await Future<void>.delayed(const Duration(seconds: 2));
        expect(d.asked, asked, reason: 'asked again while signed out');
        d
          ..refused = false
          ..wire.gate = null;
        await dana.resume();
        await Future<void>.delayed(const Duration(seconds: 2));
        await bob.collect();
        await bob.send(bob.keys.conversations().single, 'after');
        await finish(dana, times: 1);
        expect(
          [d.got, rows(dana, c).length],
          [
            ['after'],
            0,
          ],
          reason: 'dana: ${told(d)}\nbob: ${told(b)}',
        );
      });
    }
  });

  group('handed on, and the same blob again', () {
    /// Calls [at] to [at] + [run] - 1 fail, before their work or after it.
    Inject several(int run, {required bool after}) => (p, at, op) async {
      var seen = 0;
      String? hit;
      void step(String call) {
        final i = seen++;
        if (at != null && i >= at && i < at + run) {
          hit ??= call;
          throw KeysError('the store failed at $call');
        }
      }

      if (after) {
        p.faults.after = step;
      } else {
        p.faults.on = (call, _) => step(call);
      }
      final Object? threw;
      try {
        threw = await outcome(op);
      } finally {
        p.faults
          ..on = null
          ..after = null;
      }
      return (seen: seen, hit: hit, threw: threw);
    };

    for (final what in ['message', 'read tick', 'call']) {
      for (final after in [false, true]) {
        for (final run in [2, 7]) {
          test('C1 ($what; $run store calls in a row fail '
              '${after ? 'after' : 'before'} their work) while two copies of '
              'its blob wait, and two things behind it. The plan (fortieth, '
              '10; forty-second, 6; "no message twice"): each handed on '
              'once, in order', () async {
            final bad = <String>[];
            final (d, dana, b, bob, c) = await pair();
            final bc = bob.keys.conversations().single;
            final heard = <String>[];
            dana.incoming.listen((m) => heard.add(m.text));
            dana.ticks.listen((t) => heard.add('${t.status}'));
            int? n;
            for (int? at; n == null || at! < n; at = (at ?? -1) + 1) {
              final want = <String>[];
              if (what == 'read tick') {
                final id = await dana.send(c, 'q$at');
                await bob.collect();
                await settle(bob);
                await dana.collect();
                await bob.markSeen(bc, [id]);
                want.add('2');
              } else if (what == 'call') {
                await bob.sendCall(bc, 'x $at');
                want.add('x $at');
              } else {
                await bob.send(bc, 'x $at');
                want.add('x $at');
              }
              await settle(bob);
              for (final e in await dana.mailbox.collect()) {
                await bob.mailbox.send(
                  to: dana.device,
                  label: e.label,
                  bytes: e.bytes,
                );
              }
              await bob.send(bc, 'y $at');
              await bob.sendCall(bc, 'z $at');
              want.addAll(['y $at', 'z $at']);
              await settle(dana);
              heard.clear();
              final f = await several(run, after: after)(d, at, () async {
                await outcome(dana.collect);
                await settle(dana);
              });
              n ??= f.seen;
              await finish(dana);
              await finish(bob, times: 1);
              if (heard.join(',') != want.join(',') || d.told.isNotEmpty) {
                bad.add('at $at (${f.hit}): heard $heard, rows ${d.told}');
              }
            }
            // ignore: avoid_print
            print('C1 $what $run $after: $n steps, ${bad.length} bad');
            expect(bad, isEmpty, reason: bad.join('\n'));
          }, timeout: long);
        }
      }
    }
  });

  group('the invitation kept over a restart', () {
    for (final MapEntry(:key, :value) in {
      'the app dies at each store call': storeFault(isStoreCall, kill: true),
      'the app dies after each history call': historyDiesAfterWriting(),
      'the app dies with each answer lost': wireFault(
        loseAnswer: true,
        kill: true,
      ),
      'each store call fails once': storeFault(isStoreCall),
      'each request fails': wireFault(loseAnswer: false),
    }.entries) {
      test("D1 ($key) Bob's invitation waits on his phone, his app was "
          "started again, and Alice's phone has registered again meanwhile. "
          'His link is back and he writes. The plan (forty-first, 6; '
          'forty-second, 1): the invitation goes to the name the chat was '
          'opened to: one chat, his message read once', () async {
        final bad = <String>[];
        final n = await eachStep((at, s, tag) async {
          final (a, b, cb) = await uninvited(base: s.base, tag: tag);
          await again(a);
          await b.restart();
          final f = await value(
            b,
            at,
            () => b.client!.send(b.client!.keys.conversation(cb.id), 'first'),
          );
          if (b.faults.dead) {
            await b.restart();
          }
          await finish(b.client!);
          await finish(a.client!);
          final was = b.client!.unsent(cb.id).isNotEmpty;
          final kept = b.client!
              .messages(cb.id)
              .any((m) => m.outgoing && m.text == 'first');
          final problems = await oneChat(a, b);
          if (shown(a, 'first') != (kept ? 1 : 0) || was) {
            problems.add(
              'first shown ${shown(a, 'first')} times, kept $kept, unsent $was',
            );
          }
          if (problems.isNotEmpty) {
            bad.add(
              'at $at (${f.hit}; ${f.threw}): ${problems.join('; ')}\n'
              '    alice: ${told(a)}\n    bob: ${told(b)}',
            );
          }
          for (final p in [a, b]) {
            await p.kill();
            p.client = null;
          }
          return f.seen;
        });
        // ignore: avoid_print
        print('D1 $key: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('a first join cut short, used before it is finished', () {
    for (final how in ['a message', 'a call', 'a key change']) {
      for (final slow in [false, true]) {
        test("E1 ($how${slow ? ', a slow link' : ''}) Alice's first join was "
            "cut short; Bob's invitation and message wait. Her app was "
            'started again and sends into the chat it lists. The plan '
            '(forty-second, 3): asked before every try, the invitation is '
            'joined: his message read, hers too, no row', () async {
          final (a, b, cb) = await uninvited();
          await cutShort(a, b);
          await linkBack(b, cb, 'first');
          final alice = await a.restart();
          if (slow) {
            a.wire.gate = (_, _) =>
                Future<void>.delayed(const Duration(milliseconds: 300));
          }
          final c = alice.keys.conversation(cb.id);
          final gave = await outcome(() async {
            if (how == 'a message') {
              await alice.send(c, 'hers');
            } else if (how == 'a call') {
              await alice.sendCall(c, 'ring');
            } else {
              await alice.refreshKeys(c);
            }
            return 'done';
          });
          a.wire.gate = null;
          await finish(alice);
          await finish(b.client!);
          await finish(alice);
          final problems = await oneChat(
            a,
            b,
            aMustHave: ['first'],
            bMustHave: [if (how == 'a message') 'hers'],
          );
          expect(
            [
              ...problems,
              if (gave is! String &&
                  gave is! Uint8List &&
                  gave is! MailboxError)
                'the app was given $gave',
            ],
            isEmpty,
            reason: 'gave $gave\nalice: ${told(a)}\nbob: ${told(b)}',
          );
        });
      }
    }
  });

  group('closing', () {
    test('F1 a copy is left to settle, the key store fails as the last '
        'collect settles it, and the app closes (the person signs out). '
        'Client.close: "A collect that fails meanwhile is reported, not '
        'thrown"; "Closes everything"', () async {
      final a = phone('alice-phone')..retry = const Duration(hours: 6);
      final b = phone('bob-phone')..retry = const Duration(hours: 6);
      await a.start();
      final bob = await b.start();
      await bob.open(a.name);
      a.faults.on = (call, inv) {
        if (call == 'k:join:after') {
          a.faults.die(call);
        }
      };
      await outcome(a.client!.collect);
      final alice = await a.restart();
      a.faults.on = (call, inv) {
        if (call == 'k:holds') {
          throw const KeysError('the key store failed once');
        }
      };
      final gave = await outcome(alice.collect);
      a.faults.on = null;
      // Reported and not thrown since the sixty-seventh fresh review, 1: the
      // other chats go on.
      expect(
        a.events.join(' '),
        contains('not-settled'),
        reason: 'the harness: gave $gave',
      );
      var closed = false;
      a.faults.after = (call) {
        if (call == 'h:close') {
          closed = true;
        }
      };
      final end = await outcome(() async {
        await alice.close();
        return 'closed';
      });
      a.faults.after = null;
      expect([end, closed], ['closed', true]);
    });
  });

  group('what a stranger can leave on the server', () {
    Map<String, Object?> blob({
      required String to,
      required Object? data,
      String label = 'message',
      String? commit,
    }) => {
      'resourceType': 'Communication',
      'status': 'in-progress',
      'category': [
        {
          'coding': [
            {'system': labelSystem, 'code': label},
          ],
        },
      ],
      'sender': {'reference': 'Device/no-such'},
      'recipient': [
        {'reference': 'Device/$to'},
      ],
      if (commit != null)
        'identifier': [
          {'system': commitSystem, 'value': commit},
        ],
      'payload': [
        {
          'contentAttachment': {'contentType': mlsMediaType, 'data': ?data},
        },
      ],
    };

    for (final data in ['AAAAA', '!!!!', '', null, 'AA=A']) {
      for (final where in ['for Bob', 'as the next commit']) {
        test('G1 (data "$data", $where) one posts it. The plan '
            '(thirty-fifth; thirty-seventh): one thing that cannot be read '
            "stops neither a collect nor a chat: Bob reads Dana's "
            'message', () async {
          final (d, dana, b, bob, c) = await pair();
          final r = await http.post(
            server.base.resolve('Communication'),
            headers: {'content-type': 'application/fhir+json'},
            body: jsonEncode(
              blob(
                to: bob.device,
                data: data,
                label: where == 'for Bob'
                    ? Label.message.code
                    : Label.commit.code,
                commit: where == 'for Bob'
                    ? null
                    : '${conversationKey(c.id)}:2',
              ),
            ),
          );
          // ignore: avoid_print
          print('G1 "$data" $where: the server answered ${r.statusCode}');
          final sent = await outcome(() => dana.send(c, 'two'));
          final problems = await finish(bob);
          expect(
            [b.got, problems],
            [
              ['one', 'two'],
              isEmpty,
            ],
            reason: 'send gave $sent\ndana: ${told(d)}\nbob: ${told(b)}',
          );
        });
      }
    }
  });

  group('names', () {
    for (final name in [
      'Nambi, Grace',
      'José García',
      'R&D phone',
      'ward|3',
      'grace+1',
      'グレース',
    ]) {
      test('H1 a phone is named "$name" and another person has one named '
          '"Nambi". FHIR R4B search.html (Escaping Search Parameters): a '
          r'comma, "|", "$" and "\" in a value are escaped; and the name is '
          'whatever the person gives: it registers as itself, is found by '
          'its name, and each gets what is sent to it', () async {
        final other = phone('Nambi');
        final g = phone(name, tag: 'x${name.hashCode}-');
        final b = phone('bob-phone');
        final on = await other.start();
        final gn = await g.start();
        final bob = await b.start();
        expect(gn.registered, isTrue, reason: told(g));
        expect(gn.device, isNot(on.device), reason: told(g));
        final c = await bob.open(name);
        await bob.send(c, 'for you');
        await finish(gn);
        await finish(on);
        expect(
          [g.got, other.got],
          [
            ['for you'],
            isEmpty,
          ],
        );
      });
    }
  });

  group('names', () {
    test('H2 a phone named "Nambi, Grace" registers after one named "Nambi" '
        'who is in a chat with Bob. Bob writes to Nambi, and the other '
        'phone collects first. SPEC and the plan: no message lost silently: '
        'Nambi reads it', () async {
      final n = phone('Nambi');
      final g = phone('Nambi, Grace', tag: 'g-');
      final b = phone('bob-phone');
      final nambi = await n.start();
      final bob = await b.start();
      final c = await bob.open(n.name);
      await bob.send(c, 'one');
      await finish(nambi);
      expect(n.got, ['one'], reason: 'the harness');
      final grace = await g.start();
      await bob.send(c, 'for you');
      await finish(grace);
      await finish(nambi);
      await finish(bob);
      expect(
        amiss(n, c, ['for you']),
        isEmpty,
        reason:
            'Devices ${nambi.device} and ${grace.device}\n'
            'the other phone: ${told(g)}\nbob: ${told(b)}',
      );
    });
  });

  group('a Device gone while the app runs', () {
    test("L1 Bob's Device is removed from the server (any clinician account "
        'can, the plan, thirty-ninth, 2) while his app is open. Dana '
        'writes; his app comes to the front and collects, three times over '
        '5 s. The plan has a phone "whose Device the server no longer held" '
        'register again and be written to at its new id: he reads it, or '
        'his app is told something is wrong', () async {
      final (_, dana, b, bob, c) = await pair();
      final gone = await http.delete(
        server.base.resolve('Device/${bob.device}'),
      );
      expect(gone.statusCode, anyOf(200, 204), reason: 'the harness');
      b.log.clear();
      await outcome(() => dana.send(c, 'two'));
      final threw = <String>[];
      for (var i = 0; i < 3; i++) {
        threw.addAll(await finish(bob, times: 1));
        await finish(dana, times: 1);
        await Future<void>.delayed(const Duration(milliseconds: 1500));
      }
      await finish(bob, times: 1);
      expect(
        b.got.contains('two') || threw.isNotEmpty || b.log.isNotEmpty,
        isTrue,
        reason:
            'got ${b.got}, his collects threw $threw, reported '
            '${told(b)}; unsent at Dana: ${dana.unsent(c.id).length}',
      );
    });
  });

  group('two registrations', () {
    test("I1 Bob made the chat, his invitation is lost, his phone's Device is "
        'removed and registered again twice, his message sent under the '
        'second id. The plan (forty-first, 2): a message "for a chat not '
        'joined yet, went with no row (K1)": Alice reads it or a row stands '
        'for it', () async {
      final (a, b, cb) = await uninvited();
      await again(b);
      b.wire.failOtherPosts = false;
      await b.client!.send(b.client!.keys.conversation(cb.id), 'first');
      final was = a.client!.device;
      final w = await http.get(
        server.base.resolve('Communication?recipient=Device/$was&_count=100'),
      );
      final found = jsonDecode(w.body) as Map<String, dynamic>;
      for (final e in found['entry'] as List<dynamic>? ?? const <dynamic>[]) {
        final r = (e as Map<String, dynamic>)['resource'];
        if (jsonEncode(r).contains('"${Label.welcome.code}"')) {
          await http.delete(
            server.base.resolve(
              'Communication/${(r as Map<String, dynamic>)['id']}',
            ),
          );
        }
      }
      await again(b);
      await finish(a.client!);
      await outcome(() => a.client!.open(b.name));
      await finish(a.client!);
      expect(amiss(a, cb, ['first']), isEmpty, reason: told(a));
    });
  });

  group('giving up', () {
    test('J1 random: messages prepared, delivered, given up and resent at '
        'once over a link that drops. Client.discard: true only if it was '
        'removed unsent; the plan: no message lost silently, none twice: '
        "each is Bob's once, or was given up, or is shown not "
        'sent', () async {
      final bad = <String>[];
      for (var seed = 0; seed < 12; seed++) {
        final s = await TestServer.start();
        servers.add(s);
        final (d, dana, b, bob, c) = await pair(base: s.base, tag: 'j$seed-');
        final rng = Random(seed);
        final gone = <String, bool>{};
        final work = <Future<void>>[];
        d.wire.gate = (what, code) async {
          await Future<void>.delayed(Duration(milliseconds: rng.nextInt(12)));
          if (code == Label.message.code && rng.nextInt(4) == 0) {
            throw http.ClientException('dropped before it left');
          }
        };
        for (var i = 0; i < 20; i++) {
          final text = 'm$i';
          work
            ..add(
              outcome(() async {
                final o = await dana.prepare(c, text);
                final tries = [
                  for (var j = 0; j < 1 + rng.nextInt(3); j++)
                    outcome(() async {
                      await dana.deliver(o);
                      return 'ok';
                    }),
                ];
                await Future.wait(tries);
                return 'ok';
              }).then((_) {}),
            )
            ..add(
              Future<void>.delayed(
                Duration(milliseconds: rng.nextInt(60)),
                () async {
                  for (final u in dana.unsent(c.id)) {
                    if (rng.nextInt(3) == 0) {
                      final r = await outcome(() => dana.discard(u));
                      if (r == true) {
                        gone[u.text] = true;
                      }
                    }
                  }
                  await outcome(() async {
                    await dana.resendOutbox();
                    return 'ok';
                  });
                },
              ),
            );
        }
        await Future.wait(work);
        d.wire.gate = null;
        await finish(dana);
        await finish(bob);
        await finish(dana);
        for (var i = 0; i < 20; i++) {
          final t = 'm$i';
          final times = b.got.where((x) => x == t).length;
          final mine = dana
              .messages(c.id, limit: 1000)
              .where((m) => m.outgoing && m.text == t)
              .length;
          final unsent = dana.unsent(c.id).where((u) => u.text == t).length;
          final ok = (gone[t] ?? false)
              ? times == 0 && mine == 0 && unsent == 0
              : times == 1 && mine == 1 && unsent == 0;
          if (!ok) {
            bad.add(
              'seed $seed $t: Bob $times, hers $mine, unsent $unsent, '
              'given up ${gone[t]}',
            );
          }
        }
        for (final p in [d, b]) {
          await p.kill();
          p.client = null;
        }
        await s.stop();
        servers.remove(s);
      }
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);
  });

  group('a message that failed once', () {
    test('K1 one request of a send fails; the link holds again, her app is '
        'open and woken by the server, and nobody writes to her. '
        'Client.collectRetry says why a failed collect is tried again: it '
        'would "otherwise leave what is waiting until the next message"; and '
        'DECISIONS.md, of a tick: it "goes when the link is back": the '
        'message reaches Bob within 10 s', () async {
      final (_, dana, b, bob, c) = await pair(
        retry: const Duration(milliseconds: 200),
      );
      final d = phones.first;
      await dana.listen();
      await bob.listen();
      d.wire.failOtherPosts = true;
      expect(
        await outcome(() => dana.send(c, 'two')),
        isA<MailboxError>(),
        reason: 'the harness',
      );
      d.wire.failOtherPosts = false;
      for (var i = 0; i < 100 && !b.got.contains('two'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(b.got, ['one', 'two'], reason: 'dana: ${told(d)}');
    });
  });

  group('after the review', () {
    test('K2 a message to somebody whose Device is gone does not hold one '
        'to another person, written after it, when both go again', () async {
      final (_, dana, b, bob, c) = await pair();
      final d = phones.first;
      final cp = phone('carol-phone');
      final carol = await cp.start();
      final cc = await dana.open(cp.name);
      await finish(carol);
      final gone = await http.delete(
        server.base.resolve('Device/${bob.device}'),
      );
      expect(gone.statusCode, anyOf(200, 204), reason: 'the harness');
      d.wire.failOtherPosts = true;
      await outcome(() => dana.send(c, 'to Bob'));
      await outcome(() => dana.send(cc, 'to Carol'));
      d.wire.failOtherPosts = false;
      await dana.resendOutbox();
      await finish(carol);
      expect(
        [cp.got, dana.unsent(c.id).length, dana.unsent(cc.id).length],
        [
          ['to Carol'],
          1,
          0,
        ],
        reason: told(d),
      );
    });

    test('H3 names that differ only in case are two phones. FHIR R4B '
        'datatypes.html: "Identifier.value is to be treated as case '
        'sensitive unless knowledge of the Identifier.system allows" '
        'otherwise', () async {
      final low = phone('grace', tag: 'low-');
      final up = phone('Grace', tag: 'up-');
      final b = phone('bob-phone');
      final l = await low.start();
      final u = await up.start();
      final bob = await b.start();
      expect(u.device, isNot(l.device));
      await bob.send(await bob.open('Grace'), 'for you');
      await finish(l);
      await finish(u);
      expect(
        [up.got, low.got],
        [
          ['for you'],
          isEmpty,
        ],
      );
    });
  });

  group('given up', () {
    for (final what in ['the app tries it again twice', 'two tries wait']) {
      test("J2 ($what) a message's send fails and the person gives up on it: "
          'Client.discard answers true, "Removes an unsent message from the '
          'outbox". Bob is not sent it', () async {
        final (d, dana, b, bob, c) = await pair();
        final o = await dana.prepare(c, 'two');
        d.wire.failOtherPosts = true;
        expect(
          await outcome(() async {
            await dana.deliver(o);
            return 'sent';
          }),
          isA<MailboxError>(),
          reason: 'the harness',
        );
        d.wire.failOtherPosts = false;
        final removing = dana.discard(dana.unsent(c.id).single);
        final tries = <Object>[];
        Future<void> again() async => tries.add(
          await outcome(() async {
            await dana.deliver(o);
            return 'ended';
          }),
        );
        if (what.startsWith('two')) {
          await Future.wait([again(), again()]);
        } else {
          expect(await removing, isTrue, reason: 'the harness');
          await again();
          await again();
        }
        expect(await removing, isTrue, reason: 'the harness');
        await finish(bob);
        await finish(dana);
        final hers = dana
            .messages(c.id)
            .where((m) => m.outgoing && m.text == 'two')
            .length;
        expect(
          [b.got, hers, dana.unsent(c.id)],
          [
            ['one'],
            0,
            isEmpty,
          ],
          reason: 'the tries gave $tries\ndana: ${told(d)}',
        );
      });
    }
  });

  group('two people over a bad link, nobody tapping', () {
    for (final (kills, hard, strange) in [
      (false, false, false),
      (true, false, false),
      (true, true, false),
      (true, false, true),
    ]) {
      test('S1 random${kills ? ', the apps killed too' : ''}'
          '${hard ? ', far more failing' : ''}'
          '${strange ? ', invitations lost, blobs posted again and a third '
                    'phone inviting into their chat' : ''}: both tap Start '
          'chat, write, call, read and change keys, woken by the server, '
          'while requests fail, answers are lost and the stores fail. Then '
          'the link holds and nobody taps anything. The plan ("Proof"; '
          'twentieth on): within 20 s each message sent is shown once or a '
          'row stands for it, nothing waits unsent, no row without a '
          'message lost, one chat of two, ticks only forward and '
          'true', () async {
        final bad = <String>[];
        // Another range of seeds can be asked for.
        final env = Platform.environment;
        final from = int.parse(env['R43_FROM'] ?? '0');
        final count = int.parse(env['R43_COUNT'] ?? '30');
        Future<void> round(int seed) async {
          final s = await TestServer.start();
          servers.add(s);
          final rng = Random(seed);
          final a = phone('alice-phone', base: s.base, tag: 's$seed-')
            ..retry = const Duration(milliseconds: 200)
            ..inviteWait = const Duration(seconds: 1);
          final b = phone('bob-phone', base: s.base, tag: 's$seed-')
            ..retry = const Duration(milliseconds: 200)
            ..inviteWait = const Duration(seconds: 1);
          final both = [a, b];
          final sent = {a: <String>[], b: <String>[]};
          // Written as the app died: only if its history holds it.
          final maybe = {a: <String>[], b: <String>[]};
          void hook(Phone p) {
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
                  // The test asks for a handle too.
                  call != 'k:conversation' &&
                  rng.nextInt(hard ? 120 : 400) == 0) {
                throw KeysError('the store failed at $call');
              }
            };
            if (hard) {
              p.faults.after = (call) {
                if (call != 'h:close' && rng.nextInt(120) == 0) {
                  throw KeysError('the store failed after $call');
                }
              };
            }
          }

          final steps = <String>[];
          for (final p in both) {
            await p.start();
            await p.client!.listen();
            hook(p);
          }
          Future<void> act(Phone p, Phone q, int i) async {
            final cl = p.client!;
            final r = rng.nextInt(100);
            final c = p.realKeys.conversations().firstOrNull;
            final handle = c == null ? null : cl.keys.conversation(c.id);
            if (handle == null || r < 12) {
              steps.add('${p.name} opens');
              await outcome(
                () => cl.open(q.name).timeout(const Duration(seconds: 20)),
              );
            } else if (r < 62) {
              final t = '${p.name[0]}$i';
              steps.add('${p.name} sends $t');
              final gave = await outcome(
                () => cl.send(handle, t).timeout(const Duration(seconds: 20)),
              );
              // A store that failed before the outbox held it: the app was
              // told so with the store's own error.
              if (gave is! KeysError) {
                sent[p]!.add(t);
              }
              if (gave is TimeoutException) {
                bad.add('seed $seed: a send hung');
              }
            } else if (r < 72) {
              steps.add('${p.name} reads');
              await outcome(
                () async => cl.markSeen(handle, [
                  for (final m in cl.messages(handle.id, limit: 1000))
                    if (!m.outgoing && m.unreadable == 0) m.id,
                ]),
              );
            } else if (r < 82) {
              steps.add('${p.name} changes key');
              await outcome(() async {
                await cl.refreshKeys(handle);
                return 'ok';
              });
            } else if (r < 90) {
              steps.add('${p.name} calls');
              await outcome(() async {
                await cl.sendCall(handle, 'ring');
                return 'ok';
              });
            } else if (kills) {
              // At one of its next store calls, in the middle of something.
              final t = '${p.name[0]}$i';
              final what = rng.nextInt(4);
              var left = rng.nextInt(60);
              steps.add(
                '${p.name} dies $left calls into ${[
                  'sending $t',
                  'a collect',
                  'a key change',
                  'Start chat',
                ][what]}',
              );
              final failing = p.faults.on!;
              p.faults.on = (call, inv) {
                if (left-- == 0) {
                  p.faults.die(call);
                }
                failing(call, inv);
              };
              if (what == 0) {
                maybe[p]!.add(t);
              }
              await outcome(
                () async => switch (what) {
                  0 => cl.send(handle, t),
                  1 => cl.collect(),
                  2 => cl.refreshKeys(handle).then((_) => 'ok'),
                  _ => cl.open(q.name),
                }.timeout(const Duration(seconds: 20)),
              );
              await p.restart();
              await outcome(() async {
                await p.client!.listen();
                // As the lab app does after it listens.
                await p.client!.collect();
                return 'ok';
              });
              hook(p);
            } else {
              await Future<void>.delayed(const Duration(milliseconds: 30));
            }
          }

          final m = strange
              ? phone('mallory-phone', base: s.base, tag: 's$seed-')
              : null;
          await m?.start();
          final at = s.base.resolve('Communication');
          Future<void> meddle() async {
            final p = rng.nextBool() ? a : b;
            final r = await http.get(
              at.replace(
                queryParameters: {
                  'recipient': 'Device/${p.client!.device}',
                  '_count': '100',
                },
              ),
            );
            final found = jsonDecode(r.body) as Map<String, dynamic>;
            for (final e
                in found['entry'] as List<dynamic>? ?? const <dynamic>[]) {
              final blob =
                  (e as Map<String, dynamic>)['resource']
                      as Map<String, dynamic>;
              final kind = jsonEncode(blob['category']);
              if (kind.contains('"${Label.commit.code}"')) {
                continue;
              }
              if (kind.contains('"${Label.welcome.code}"') && rng.nextBool()) {
                steps.add('an invitation for ${p.name} is lost');
                await http.delete(
                  s.base.resolve('Communication/${blob['id']}'),
                );
              } else if (rng.nextInt(3) == 0) {
                steps.add('a blob for ${p.name} comes again');
                await http.post(
                  at,
                  headers: {'content-type': 'application/fhir+json'},
                  body: jsonEncode(
                    blob
                      ..remove('id')
                      ..remove('meta')
                      ..remove('identifier'),
                  ),
                );
              }
            }
            if (rng.nextInt(4) == 0) {
              steps.add('${p.name} is invited by a third phone');
              final id = pairChatId(
                a.realKeys.identity.publicKey,
                b.realKeys.identity.publicKey,
                0,
              );
              if (await m!.realKeys.holds(id)) {
                await m.realKeys.drop(id);
              }
              final kp = await m.client!.mailbox.takeKeyPackage(
                p.client!.device,
              );
              if (kp != null) {
                final own = await m.realKeys.start(id: id);
                await m.client!.mailbox.send(
                  to: p.client!.device,
                  label: Label.welcome,
                  bytes: (await own.add([kp])).welcome!,
                );
              }
            }
          }

          for (var i = 0; i < 24; i++) {
            if (strange) {
              await meddle();
            }
            if (rng.nextBool()) {
              await act(a, b, 2 * i);
              await act(b, a, 2 * i + 1);
            } else {
              await Future.wait([act(a, b, 2 * i), act(b, a, 2 * i + 1)]);
            }
          }
          for (final p in both) {
            p.wire
              ..gate = null
              ..loseNextPostAnswer = false;
            p.faults
              ..on = null
              ..after = null;
          }
          List<String> look() {
            final out = <String>[];
            final ia = a.realKeys.conversations();
            final ib = b.realKeys.conversations();
            if (ia.length > 1 || ib.length > 1) {
              out.add('holds ${ia.length} and ${ib.length} conversations');
            }
            if (ia.isEmpty || ib.isEmpty) {
              out.add('a chat is missing: ${ia.length}, ${ib.length}');
              return out;
            }
            if (conversationKey(ia[0].id) != conversationKey(ib[0].id)) {
              out.add('two chats');
            }
            for (final (p, q) in [(a, b), (b, a)]) {
              final c = ia[0];
              final hers = {
                for (final m in p.client!.messages(c.id, limit: 1000))
                  if (m.outgoing) m.text,
              };
              final all = [
                ...sent[p]!,
                for (final t in maybe[p]!)
                  if (hers.contains(t)) t,
              ];
              final shownOnce = [
                for (final t in all) shownTo(q.client!, c, t),
              ];
              final lost = shownOnce.where((n) => n == 0).length;
              final stands = rows(q.client!, c).length;
              if (shownOnce.any((n) => n > 1)) {
                out.add('${q.name} shows one twice');
              }
              if (lost > 0 && stands == 0) {
                final which = [
                  for (final (i, t) in all.indexed)
                    if (shownOnce[i] == 0) t,
                ];
                out.add('${q.name} is missing $which with no row');
              }
              if (lost == 0 && stands > 0) {
                out.add('${q.name} has a row and lost nothing');
              }
              if (p.client!.unsent(c.id).isNotEmpty) {
                out.add('${p.name} has unsent messages');
              }
              for (final t in all) {
                if (q.got.where((x) => x == t).length > 1) {
                  out.add('${q.name} was handed $t twice');
                }
              }
              for (final m in p.client!.messages(c.id, limit: 1000)) {
                if (m.outgoing &&
                    m.ticks.isNotEmpty &&
                    shownTo(q.client!, c, m.text) == 0) {
                  out.add('${m.text} ticked and not there');
                }
              }
            }
            return out;
          }

          // The last tap each makes, if the chat never got made.
          for (final (p, q) in [(a, b), (b, a)]) {
            await outcome(
              () => p.client!.open(q.name).timeout(const Duration(seconds: 30)),
            );
          }
          // And each comes back to the app once: what waits unsent goes
          // after a collect (K1 is the test of a phone nobody touches).
          for (final p in both) {
            await outcome(p.client!.collect);
          }
          var problems = look();
          final w = Stopwatch()..start();
          while (problems.isNotEmpty && w.elapsed.inSeconds < 20) {
            await Future<void>.delayed(const Duration(milliseconds: 250));
            problems = look();
          }
          if (problems.isNotEmpty) {
            bad.add(
              'seed $seed: ${problems.join('; ')}\n  steps: $steps\n'
              '  alice: ${told(a)}\n  bob: ${told(b)}',
            );
          }
          // ignore: avoid_print
          print('S1 seed $seed: ${problems.join('; ')}');
          for (final p in [...both, ?m]) {
            await p.kill();
            p.client = null;
          }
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
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });
}
