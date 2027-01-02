// Fifty-eighth fresh review of F01 step 3 (2027-01-01, against r57-fixes): new
// tests with accounts as a hospital's server has them, the wake-up connection
// looked after while things fail, invitations from Devices that are gone, and
// days that pass: key ages, purges and ticks with the server put back in
// between. The harness classes are review 37's and 51's, imported; the
// helpers other reviews' main() keep to themselves are repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/src/connect_io.dart' show connectSocket;
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'review37_test.dart' hide main;
import 'review51_test.dart' show QPhone;

const _outcome = '{"resourceType":"OperationOutcome"}';

/// Time that passes for the server and every phone at once: each day is a
/// jump, and what was written before it is that much older after.
class Days {
  final List<(DateTime, Duration)> _jumps = [];

  /// When a blob put back from a backup was first written.
  final Map<String, DateTime> first = {};

  void pass(Duration d) => _jumps.add((DateTime.now().toUtc(), d));

  DateTime of(DateTime real) => _jumps
      .where((j) => !j.$1.isAfter(real))
      .fold(real, (t, j) => t.add(j.$2));

  DateTime get now => of(DateTime.now().toUtc());

  Duration get passed => _jumps.fold(Duration.zero, (t, j) => t + j.$2);
}

/// The server as it looks with [Days] passing.
class _Dated extends http.BaseClient {
  _Dated(this._inner, this._days);
  final http.Client _inner;
  final Days _days;

  void _date(Object? r) {
    if (r case {'id': final String id, 'meta': final Map<String, dynamic> m}) {
      final at = DateTime.tryParse('${m['lastUpdated']}');
      if (at != null) {
        m['lastUpdated'] = (_days.first[id] ?? _days.of(at.toUtc()))
            .toIso8601String();
      }
    }
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final r = await _inner.send(request);
    var body = await r.stream.bytesToString();
    if (body.startsWith('{')) {
      final j = jsonDecode(body) as Map<String, dynamic>;
      _date(j);
      for (final e in (j['entry'] as List?) ?? const []) {
        _date((e as Map)['resource']);
      }
      body = jsonEncode(j);
    }
    final bytes = utf8.encode(body);
    return http.StreamedResponse(
      Stream.value(bytes),
      r.statusCode,
      contentLength: bytes.length,
      request: r.request,
      headers: {
        ...r.headers,
        'content-length': '${bytes.length}',
        'date': HttpDate.format(_days.now),
      },
    );
  }

  @override
  void close() => _inner.close();
}

/// A phone that lives through [days].
class DayPhone extends QPhone {
  DayPhone(super.name, super.dir, super.base, this.days);
  final Days days;

  @override
  Future<Client> start({Duration limit = const Duration(days: 10)}) async {
    faults = Faults();
    wire = TestWire(faults, posted);
    realKeys = await KeyStore.open(
      dbPath: '${dir.path}/keys.db',
      storageKey: storageKey,
      identity: await identity,
      now: () => days.now,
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
        client: _Dated(wire, days),
        uptime: () => uptime() + days.passed,
        phoneClock: () => days.now,
        connectSocket: connectSocket,
      ),
      report: log.add,
      collectRetry: retry,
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

typedef Hers = QPhone;

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  // The MLS library is loaded once, before phones start side by side.
  setUpAll(() => Identity.create('first'));
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review58');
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
  Hers phone(String name, {Uri? base, Duration retry = quiet}) {
    final p = Hers(
      name,
      Directory('${tmp.path}/p${dirs++}')..createSync(),
      base ?? server.base,
    )..retry = retry;
    phones.add(p);
    return p;
  }

  Future<Object> outcome(Future<Object?> Function() op) =>
      // One that throws before it has a Future too.
      Future(op).then<Object>((v) => v ?? 'done', onError: (Object e) => e);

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

  Future<(Hers, Hers, Conversation)> pair({
    Uri? base,
    Duration retry = quiet,
    Duration peerRetry = quiet,
    void Function(Hers d, Hers b)? setUp,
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

  Conversation its(Phone p, Conversation c) => p.realKeys.conversation(c.id);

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

  const types = ['Device', 'Subscription', 'Communication'];

  Future<Map<String, List<Map<String, Object?>>>> backUp(Uri base) async => {
    for (final t in types) t: await held(base, t),
  };

  /// Puts the whole server back to [backup]: Devices, Subscriptions and
  /// messages (brief of this review: "restoring Device and Subscription
  /// records along with the messages").
  Future<void> restore(
    Uri base,
    Map<String, List<Map<String, Object?>>> backup,
  ) async {
    for (final t in types) {
      final now = {for (final r in await held(base, t)) r['id']};
      final then = {for (final r in backup[t]!) r['id']};
      for (final id in now.difference(then)) {
        final a = await http.delete(base.resolve('$t/$id'));
        expect(a.statusCode, anyOf(200, 204, 404), reason: 'the harness');
      }
      for (final r in backup[t]!) {
        if (!now.contains(r['id'])) {
          final a = await http.put(
            base.resolve('$t/${r['id']}'),
            headers: {'content-type': 'application/fhir+json'},
            body: jsonEncode(r),
          );
          expect(a.statusCode, anyOf(200, 201), reason: 'the harness: $t');
        }
      }
    }
  }

  /// Waits for [what], 50 ms at a time, [most] at most.
  Future<bool> until(
    bool Function() what, {
    Duration most = const Duration(seconds: 20),
  }) async {
    final w = Stopwatch()..start();
    while (!what() && w.elapsed < most) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return what();
  }

  group('accounts, as a server that people sign in to has them (fhirant '
      'db333da, role_scopes.dart, read: clinicianScopes)', () {
    const password = 'a-long-enough-password-123';

    Future<TestServer> signedIn(List<(String, String)> people) async {
      final s = await TestServer.start(devMode: false);
      servers.add(s);
      // The first account is the administrator's whatever it asks for.
      await register(base: s.base, username: 'root', password: password);
      final root = await login(
        base: s.base,
        username: 'root',
        password: password,
      );
      // The administrator makes the account, its owner sends a password and
      // shows the code, the administrator approves (fhirant
      // account_handler.dart, claimHandler and approveClaimHandler, read).
      Future<Map<String, dynamic>> post(
        String path,
        Map<String, Object> body, {
        bool asRoot = true,
      }) async {
        final r = await http.post(
          s.base.resolve(path),
          headers: {
            'content-type': 'application/json',
            if (asRoot) 'authorization': 'Bearer $root',
          },
          body: jsonEncode(body),
        );
        expect(r.statusCode, inInclusiveRange(200, 202), reason: r.body);
        return jsonDecode(r.body) as Map<String, dynamic>;
      }

      for (final (name, role) in people) {
        final wider = role.endsWith('let write a Device');
        final made = await post('/auth/register', {
          'username': name,
          'role': role.split(',').first,
          if (wider)
            'scopes': [
              'user/*.rs',
              'user/Communication.cud',
              'user/Device.cud',
            ],
        });
        final claim = await post('/auth/claim', {
          'username': name,
          'new_password': password,
        }, asRoot: false);
        await post('/admin/users/${made['id']}/approve', {
          'code': claim['code'] as String,
        });
      }
      return s;
    }

    TokenSource source(Uri base, String who) {
      String? kept;
      return ({required fresh}) async => kept = fresh || kept == null
          ? await login(base: base, username: who, password: password)
          : kept;
    }

    for (final role in [
      'admin',
      'clinician',
      'clinician, let write a Device',
    ]) {
      test('A1 two people whose role is $role: each starts the app, one taps '
          'Start chat and writes, the other listens and reads it, and '
          'answers (SPEC.md: "clinician-to-clinician")', () async {
        final s = await signedIn([('dana', role), ('bob', role)]);
        final d = phone('dana-phone', base: s.base, retry: quick)
          ..tokens = source(s.base, 'dana');
        final b = phone('bob-phone', base: s.base, retry: quick)
          ..tokens = source(s.base, 'bob');
        await d.start();
        await b.start();
        final hears = await outcome(() => b.client!.listen());
        final c = await outcome(() => d.client!.open(b.name));
        if (c is Conversation) {
          await outcome(() => d.client!.send(c, 'one'));
          await until(() => b.got.isNotEmpty);
          await outcome(() => b.client!.send(its(b, c), 'his'));
          await bothFinish(d, b);
        }
        // ignore: avoid_print
        print(
          'A1 $role: registered ${d.client!.registered} '
          '${b.client!.registered}; listen $hears; open $c; he ${b.got}, she '
          '${d.got}\n${told(d)}\n${told(b)}',
        );
        expect(
          [b.got, d.got],
          [
            ['one'],
            ['his'],
          ],
          reason: '${told(d)}\n${told(b)}',
        );
        expect(hears, 'done', reason: 'nothing wakes his phone');
      });
    }

    test("A2 his sign-in is refused as Dana's app, started with no link, "
        'registers inside a tap on a chat she holds. She is given the chat '
        'or told; what she writes says so, and goes once she is let in '
        '(mailbox session.dart, TokenRefused; Client.resume)', () async {
      final bad = <String>[];
      final n = await eachStep((at, s) async {
        final (d, b, c) = await pair(base: s.base);
        d.reply = (_) => throw const SocketException('link down');
        var asked = 0;
        var refusing = false;
        d.tokens = ({required fresh}) async {
          if (refusing && at != null && asked++ >= at) {
            throw const TokenRefused('signed out');
          }
          if (refusing) {
            asked++;
          }
          return 'x';
        };
        await d.restart();
        d.reply = null;
        refusing = true;
        final gave = await outcome(() => d.client!.open(b.name));
        final all = asked;
        if (gave is! MailboxSignInError &&
            (gave is! Conversation || '${gave.id}' != '${c.id}')) {
          bad.add('at $at: $gave');
        }
        final sent = await outcome(() => d.client!.send(its(d, c), 'two'));
        if (at != null && sent is! MailboxSignInError) {
          bad.add('at $at: the send said $sent');
        }
        refusing = false;
        await d.client!.resume();
        await bothFinish(d, b);
        await until(() => b.got.length > 1);
        await bothFinish(d, b);
        if ('${b.got}' != '[one, two]') {
          bad.add(
            'at $at: he read ${b.got}, refused '
            '${d.client!.signInRefused}\n ${told(d)}',
          );
        }
        await end([d, b]);
        return all;
      });
      // ignore: avoid_print
      print('A2 $n requests, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);
  });

  group('the wake-up connection looked after (the plan, fifty-seventh, 3)', () {
    Future<List<String>> subs(Uri base) async => [
      for (final r in await held(base, 'Subscription')) '${r['id']}',
    ];

    Future<void> removeSubs(Uri base) async {
      for (final id in await subs(base)) {
        final a = await http.delete(base.resolve('Subscription/$id'));
        expect(a.statusCode, anyOf(200, 204), reason: 'the harness');
      }
    }

    for (final (what, answer) in [
      ('refused (403)', (403, _outcome)),
      ('answered 500', (500, _outcome)),
      ('served (the control)', null),
    ]) {
      test('S1 his app listens, and each read of his Subscription is $what. '
          'Seven people tap Start chat with him, one after another, and each '
          'gets a chat (the plan, forty-fourth: his key packages are made '
          'up again; fiftieth, 8: one request the server answers with a '
          'refusal stops nothing else)', () async {
        final b = phone('bob-phone', retry: quick)
          ..deviceCheck = const Duration(seconds: 1)
          ..reply = (r) =>
              r.method == 'GET' && r.url.path.contains('/Subscription/')
              ? answer
              : null;
        await b.start();
        await b.client!.listen();
        // A day of it: the hour (1 s here) has gone.
        await Future<void>.delayed(const Duration(milliseconds: 2500));
        final gave = <Object>[];
        for (var i = 0; i < 7; i++) {
          final p = phone('p$i-phone');
          await p.start();
          final c = await outcome(() => p.client!.open(b.name));
          gave.add(c is Conversation ? 'chat' : c);
          if (c is Conversation) {
            await p.client!.send(c, 'm$i');
            await until(() => b.got.contains('m$i'));
          }
          await Future<void>.delayed(const Duration(milliseconds: 1500));
        }
        final left = await b.client!.mailbox.keyPackagesHeld();
        // ignore: avoid_print
        print('S1 $what: $gave, $left packages left, he ${b.got}');
        expect(gave, everyElement('chat'), reason: told(b));
        expect(b.got, [for (var i = 0; i < 7; i++) 'm$i']);
      });
    }

    test('S2 the server has turned his Subscription off, the record still '
        'there and the socket open. He hears her again once deviceCheck has '
        'gone (hl7.fhir.r4b.core 4.3.0, CodeSystem-subscription-status, code '
        'off: "Too many errors have occurred or the subscription has '
        'expired.")', () async {
      final (d, b, c) = await pair(
        retry: quick,
        peerRetry: quick,
        setUp: (_, b) => b.deviceCheck = const Duration(seconds: 1),
      );
      await b.client!.listen();
      for (final r in await held(server.base, 'Subscription')) {
        final a = await http.put(
          server.base.resolve('Subscription/${r['id']}'),
          headers: {'content-type': 'application/fhir+json'},
          body: jsonEncode({...r, 'status': 'off'}),
        );
        expect(a.statusCode, 200, reason: 'the harness ${a.body}');
      }
      final now = await held(server.base, 'Subscription');
      expect([for (final r in now) r['status']], ['off'], reason: 'harness');
      await Future<void>.delayed(const Duration(seconds: 3));
      await d.client!.send(c, 'two');
      final heard = await until(
        () => b.got.contains('two'),
        most: const Duration(seconds: 15),
      );
      // ignore: avoid_print
      print('S2 heard $heard');
      expect(heard, isTrue, reason: told(b));
    });

    for (final (what, lose) in [('fails', false), ('loses its answer', true)]) {
      test('S3 his Subscription is taken away, and one request after that '
          '$what, each in turn. He hears her again by himself, each message '
          'once, and one Subscription is left (two if the answer to its '
          'making was lost: the plan, fifty-first, 1, limit)', () async {
        final bad = <String>[];
        var next = 0;
        Future<void> one(int at) async {
          final s = await TestServer.start();
          servers.add(s);
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
            setUp: (_, b) => b.deviceCheck = const Duration(seconds: 1),
          );
          await b.client!.listen();
          await finish(b.client!, times: 1);
          b.wire
            ..requests = 0
            ..failRequestAt = at
            ..loseAnswer = lose;
          await removeSubs(s.base);
          await Future<void>.delayed(const Duration(seconds: 4));
          for (final t in ['two', 'three']) {
            await d.client!.send(c, t);
            if (!await until(() => b.got.contains(t))) {
              bad.add('at $at (${b.wire.failedRequest}): $t not heard');
            }
          }
          await Future<void>.delayed(const Duration(seconds: 2));
          final left = await subs(s.base);
          final lostMaking =
              lose && '${b.wire.failedRequest}'.contains('POST Subscription');
          if ('${b.got}' != '[one, two, three]' ||
              left.length > (lostMaking ? 2 : 1)) {
            bad.add(
              'at $at (${b.wire.failedRequest}): ${b.got}, $left\n ${told(b)}',
            );
          }
          await end([d, b]);
          await s.stop();
          servers.remove(s);
        }

        await Future.wait([
          for (var w = 0; w < 5; w++)
            () async {
              while (next < 16) {
                await one(next++);
              }
            }(),
        ]);
        // ignore: avoid_print
        print('S3 $what: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    for (final what in [
      'the app is closed',
      'the sign-in is refused, then he is let in',
      'his Device is removed too',
      'the app asks to listen',
      'she writes',
    ]) {
      test('S4 his Subscription is taken away, and at each request after it '
          '$what. He hears her, each message once, one Subscription left and '
          'nothing thrown to nobody', () async {
        final bad = <String>[];
        var next = 0;
        Future<void> one(int at) async {
          final s = await TestServer.start();
          servers.add(s);
          var refused = false;
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
            setUp: (_, b) => b
              ..deviceCheck = const Duration(seconds: 1)
              ..tokens = ({required fresh}) async =>
                  refused ? throw const TokenRefused('out') : 'x',
          );
          await b.client!.listen();
          await finish(b.client!, times: 1);
          // Before the gate: since the sixtieth's fixes a phone collects as it
          // starts to listen, and the app was closed, or listened again, at
          // one of those requests, which took the Subscription away first.
          await removeSubs(s.base);
          var seen = 0;
          Future<Object>? beside;
          b.wire.gate = (_, _) async {
            if (seen++ != at) {
              return;
            }
            switch (what) {
              case 'the app is closed':
                beside = outcome(
                  () => b.client!.close().timeout(const Duration(seconds: 40)),
                );
              case 'the sign-in is refused, then he is let in':
                refused = true;
              case 'his Device is removed too':
                await http.delete(
                  s.base.resolve('Device/${b.client!.device}'),
                );
              case 'the app asks to listen':
                beside = outcome(b.client!.listen);
              default:
                beside = outcome(() => d.client!.send(c, 'beside'));
            }
          };
          await until(() => seen > at, most: const Duration(seconds: 6));
          await Future<void>.delayed(const Duration(seconds: 2));
          b.wire.gate = null;
          final how = await (beside ?? Future<Object>.value('none'));
          if (how is Exception || how is Error) {
            bad.add('at $at: $how');
          }
          if (what == 'the app is closed') {
            await b.restart();
            await b.client!.listen();
          }
          if (refused) {
            refused = false;
            await b.client!.resume();
          }
          await Future<void>.delayed(const Duration(seconds: 4));
          for (final t in ['two', 'three']) {
            final o = await outcome(() => d.client!.send(c, t));
            if (!await until(() => b.got.contains(t))) {
              bad.add('at $at: $t not heard ($o)');
            }
          }
          await Future<void>.delayed(const Duration(seconds: 2));
          final left = await subs(s.base);
          if (b.got.toSet().length != b.got.length || left.length != 1) {
            bad.add('at $at: ${b.got}, $left\n ${told(b)}');
          }
          await end([d, b]);
          await s.stop();
          servers.remove(s);
        }

        await Future.wait([
          for (var w = 0; w < 5; w++)
            () async {
              while (next < 14) {
                await one(next++);
              }
            }(),
        ]);
        // ignore: avoid_print
        print('S4 $what: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    for (var part = 0; part < 3; part++) {
      test('S5 random, part $part: both listen and nobody collects by hand. '
          'Subscriptions and Devices are removed, the server is put back, '
          'apps start again, both write, call and change keys. Left alone, '
          'each then hears the other, nothing twice, and the Subscriptions '
          'do not pile up', () async {
        final bad = <String>[];
        await Future.wait([
          for (var seed = part * 5; seed < part * 5 + 5; seed++)
            () async {
              final s = await TestServer.start();
              servers.add(s);
              final rnd = Random(58000 + seed);
              final (d, b, c) = await pair(
                base: s.base,
                retry: quick,
                peerRetry: quick,
                setUp: (d, b) {
                  d.deviceCheck = const Duration(seconds: 1);
                  b.deviceCheck = const Duration(seconds: 1);
                },
              );
              await d.client!.listen();
              await b.client!.listen();
              var backup = await backUp(s.base);
              final trail = <String>[];
              for (var i = 0; i < 30; i++) {
                final p = rnd.nextBool() ? d : b;
                final what = rnd.nextInt(14);
                trail.add('#$i ${p.name} $what');
                switch (what) {
                  case < 5:
                    unawaited(
                      outcome(() => p.client!.send(its(p, c), '${p.name}$i')),
                    );
                  case 5:
                    unawaited(
                      outcome(() => p.client!.sendCall(its(p, c), 'c$i')),
                    );
                  case 6:
                    unawaited(
                      outcome(() => p.client!.refreshKeys(its(p, c))),
                    );
                  case 7 || 8:
                    for (final id in await subs(s.base)) {
                      await http.delete(s.base.resolve('Subscription/$id'));
                    }
                  case 9:
                    await http.delete(
                      s.base.resolve('Device/${p.client!.device}'),
                    );
                  case 10:
                    await p.restart();
                    await outcome(p.client!.listen);
                  case 11:
                    backup = await backUp(s.base);
                  case 12:
                    await restore(s.base, backup);
                  default:
                    unawaited(outcome(p.client!.listen));
                }
                await Future<void>.delayed(
                  Duration(milliseconds: rnd.nextInt(400)),
                );
              }
              await Future<void>.delayed(const Duration(seconds: 20));
              b.told.clear();
              d.told.clear();
              final gave = [
                await outcome(() => d.client!.send(its(d, c), 'hers')),
                await outcome(() => b.client!.send(its(b, c), 'his')),
              ];
              await until(
                () => b.got.contains('hers') && d.got.contains('his'),
                most: const Duration(seconds: 30),
              );
              await Future<void>.delayed(const Duration(seconds: 2));
              final left = await subs(s.base);
              final wrong = [
                if (!b.got.contains('hers')) 'hers not heard',
                if (!d.got.contains('his')) 'his not heard',
                for (final p in [d, b]) ...[
                  if (p.got.toSet().length != p.got.length) 'twice ${p.got}',
                  if (p.told.isNotEmpty) '${p.name} rows ${p.told}',
                  // Call setup may come twice: "one sent again can come
                  // twice" (calls.dart, _over), and the call code drops it.
                ],
                // A killed app leaves one until it listens again.
                if (left.length > 4) '${left.length} Subscriptions',
              ];
              if (wrong.isNotEmpty) {
                bad.add(
                  'seed $seed: $wrong $gave\n ${trail.join('; ')}\n '
                  '${told(d)}\n ${told(b)}',
                );
              }
              await end([d, b]);
              await s.stop();
              servers.remove(s);
            }(),
        ]);
        // ignore: avoid_print
        print('S5 $part: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('an invitation from a Device that is gone (the plan, fifty-seventh, '
      '2)', () {
    for (final history in [true, false]) {
      for (final (what, inject) in [
        ('request fails', wireFault(loseAnswer: false)),
        ('request loses its answer', wireFault(loseAnswer: true)),
        ('request kills her app', wireFault(loseAnswer: false, kill: true)),
        (
          'request kills her app, answer lost',
          wireFault(loseAnswer: true, kill: true),
        ),
        ('call on her stores fails', storeFault(isStoreCall)),
        (
          'call on her stores kills her app',
          storeFault(isStoreCall, kill: true),
        ),
      ]) {
        test('D1 Bob made the chat and wrote, his Device is gone and his '
            'phone has a new one'
            '${history ? '' : ', and the server has no history of it'}. Each '
            '$what in the collect that finds the invitation. She reads what '
            'he wrote, and what he writes next, in one chat', () async {
          final bad = <String>[];
          final n = await eachStep((at, s) async {
            final d = phone('dana-phone', base: s.base);
            final b = phone('bob-phone', base: s.base, retry: quick);
            await d.start();
            await d.client!.lookSettled;
            await b.start();
            await b.client!.lookSettled;
            final c = await b.client!.open(d.name);
            await b.client!.send(c, 'one');
            final was = b.client!.device;
            await http.delete(s.base.resolve('Device/$was'));
            await finish(b.client!);
            expect(b.client!.device, isNot(was), reason: 'the harness');
            if (!history) {
              d.reply = (r) => r.url.path.endsWith('/Device/$was/_history')
                  ? (404, _outcome)
                  : null;
            }
            final f = await inject(d, at, () async {
              await outcome(d.client!.collect);
              await outcome(() => d.client!.lookSettled);
            });
            if (at != null) {
              await d.restart();
            }
            await bothFinish(d, b);
            await outcome(() => b.client!.send(its(b, c), 'two'));
            await bothFinish(d, b);
            final gave = await outcome(() => d.client!.open(b.name));
            await outcome(() => d.client!.send(its(d, c), 'hers'));
            await bothFinish(b, d);
            if ('${said(d, c)..sort()}' != '[hers, one, two]' ||
                '${b.got}' != '[hers]' ||
                d.told.isNotEmpty ||
                chats(d).length != 1 ||
                chats(b).length != 1) {
              bad.add(
                'at $at (${f.hit}): ${said(d, c)} ${d.got} rows ${d.told}, he '
                '${b.got}, ${chats(d).length} chats, $gave\n ${told(d)}',
              );
            }
            await end([d, b]);
            return f.seen;
          });
          // ignore: avoid_print
          print('D1 $history $what: $n steps, ${bad.length} bad');
          expect(bad, isEmpty, reason: bad.take(4).join('\n'));
        }, timeout: long);
      }
    }

    for (final status in [403, 500]) {
      test('D3 Bob made the chat and wrote, his Device is gone, and the '
          "server answers the read of that Device's history with $status for "
          'a while. Eve, who writes meanwhile, is read at once; Bob is read '
          'once the server answers again (the plan, fiftieth, 8: one request '
          'the server answers with a refusal stops nothing else)', () async {
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone', retry: quick);
        final e = phone('eve-phone', retry: quick);
        for (final p in [d, b, e]) {
          await p.start();
          await p.client!.lookSettled;
        }
        final c = await b.client!.open(d.name);
        await b.client!.send(c, 'one');
        final was = b.client!.device;
        await http.delete(server.base.resolve('Device/$was'));
        await finish(b.client!);
        var asked = 0;
        d.reply = (r) {
          if (!r.url.path.endsWith('/Device/$was/_history')) {
            return null;
          }
          asked++;
          return (status, _outcome);
        };
        final ce = await e.client!.open(d.name);
        await e.client!.send(ce, 'eve one');
        for (var i = 0; i < 4; i++) {
          await outcome(d.client!.collect);
          await settle(d.client!);
        }
        expect(asked, isPositive, reason: 'the harness');
        final during = [...d.got];
        d.reply = null;
        await bothFinish(d, b);
        // ignore: avoid_print
        print('D3 $status: asked $asked, during $during, after ${d.got}');
        expect(during, ['eve one'], reason: told(d));
        expect(d.got, ['eve one', 'one'], reason: told(d));
        expect(d.told, isEmpty);
      });
    }

    for (final (who, fake) in [
      ('a Device that never was', 0),
      ("Bob's Device, gone", 1),
      ("Bob's Device, gone and with no history", 2),
      ("Bob's Device, which is there", 3),
    ]) {
      test('D2 a stranger starts a chat with Dana and writes, everything '
          'sent in the name of $who. Nothing of it stands in her chat with '
          'Bob or as his; then Bob and she write, one chat of two (DECISIONS '
          'D7: "phones trust the signature, not the server")', () async {
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone', retry: quick);
        final m = phone('mallory-phone', retry: quick);
        await d.start();
        await b.start();
        await d.client!.lookSettled;
        await b.client!.lookSettled;
        final his = b.client!.device;
        if (fake == 1 || fake == 2) {
          await http.delete(server.base.resolve('Device/$his'));
        }
        if (fake == 2) {
          d.reply = (r) => r.url.path.endsWith('/Device/$his/_history')
              ? (404, _outcome)
              : null;
        }
        await m.start();
        await m.client!.lookSettled;
        final own = m.client!.device;
        final named = fake == 0 ? 'never-was' : his;
        m.wire.rewrite = (body) => body.replaceAll(
          '"sender":{"reference":"Device/$own"}',
          '"sender":{"reference":"Device/$named"}',
        );
        final theirs = await outcome(() => m.client!.open(d.name));
        if (theirs is Conversation) {
          await outcome(() => m.client!.send(theirs, 'mallorys'));
        }
        final posts = await held(server.base, 'Communication');
        expect(
          posts.where((r) => '${r['sender']}'.contains(named)),
          isNotEmpty,
          reason: 'the harness',
        );
        await finish(d.client!);
        final early = [
          for (final c in d.realKeys.conversations())
            [for (final x in await c.members()) x.name],
        ];
        final names = <String?>{};
        d.client!.incoming.listen((i) => names.add(i.senderName));
        await finish(b.client!);
        final c = await b.client!.open(d.name);
        await b.client!.send(c, 'his');
        await bothFinish(d, b);
        final hers = await d.client!.open(b.name);
        await d.client!.send(hers, 'hers');
        await bothFinish(b, d);
        final in2 = [for (final x in await its(d, c).members()) x.publicKey];
        // ignore: avoid_print
        print('D2 $fake: early $early, she ${d.got} rows ${d.told}, $names');
        expect('${hers.id}', '${c.id}');
        expect(in2, hasLength(2));
        expect(said(d, c)..sort(), ['hers', 'his'], reason: told(d));
        expect(b.got, ['hers'], reason: told(b));
        expect(names, {'bob-phone'});
      });
    }
  });

  group('a server whose answers change by turns (the plan, fifty-seventh, 1: '
      '"A phone now counts its key packages when the commit it is in by '
      'stands on the server under another id than before, or not at all")', () {
    for (final what in ['nothing', 'another id']) {
      test('N1 every second look at the commits is answered with $what, for '
          'forty rounds of writing both ways. All is read once, five key '
          'packages wait for him, and no more than five were made', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await finish(b.client!);
        final had = b.posted.where((l) => l == Label.keyPackage.code).length;
        var n = 0;
        for (final p in [d, b]) {
          p.reply = (r) {
            final q = r.url.queryParameters;
            if (r.method == 'GET' &&
                q.containsKey('_elements') &&
                (n++).isEven) {
              return (
                200,
                what == 'nothing'
                    ? '{"resourceType":"Bundle","type":"searchset"}'
                    : jsonEncode({
                        'resourceType': 'Bundle',
                        'type': 'searchset',
                        'entry': [
                          {
                            'resource': {
                              'resourceType': 'Communication',
                              'id': 'other-$n',
                              'status': 'in-progress',
                              'identifier': [
                                {
                                  'system': commitSystem,
                                  'value': q['identifier']!
                                      .split(',')
                                      .first
                                      .split('|')
                                      .last,
                                },
                              ],
                            },
                          },
                        ],
                      }),
              );
            }
            return null;
          };
        }
        b.wire.requests = 0;
        final odd = <Object>[];
        for (var i = 0; i < 40; i++) {
          final (p, q) = i.isEven ? (d, b) : (b, d);
          final r = await outcome(() => p.client!.send(its(p, c), 'm$i'));
          if (r is Exception) {
            odd.add(r);
          }
          await finish(q.client!, times: 1);
        }
        final cost = b.wire.requests;
        d.reply = null;
        b.reply = null;
        await bothFinish(d, b);
        final made =
            b.posted.where((l) => l == Label.keyPackage.code).length - had;
        final there = await b.client!.mailbox.keyPackagesHeld();
        // ignore: avoid_print
        print('N1 $what: $cost requests, $made made, $there there, $odd');
        expect(b.got.toSet(), {
          'one',
          for (var i = 0; i < 40; i += 2) 'm$i',
        });
        expect(d.got.toSet(), {for (var i = 1; i < 40; i += 2) 'm$i'});
        expect(b.got.toSet().length, b.got.length);
        expect(there, 5);
        expect(made, lessThanOrEqualTo(5));
        expect(b.told, isEmpty);
      });
    }
  });

  group('a start with many chats (not reached by 57)', () {
    test('C1 five chats and twenty, in each of which she changed her key '
        'last. What a start and its first collect ask for grows with the '
        'chats and no faster', () async {
      final d = phone('dana-phone');
      await d.start();
      final cost = <int, int>{};
      for (var i = 0; i < 20; i++) {
        final p = phone('p$i-phone');
        await p.start();
        final c = await d.client!.open(p.name);
        await d.client!.send(c, 'm');
        await finish(p.client!, times: 1);
        await finish(d.client!, times: 1);
        await d.client!.refreshKeys(c);
        await end([p]);
        if (i == 4 || i == 19) {
          await finish(d.client!);
          await d.restart();
          await finish(d.client!, times: 1);
          cost[i + 1] = d.wire.requests;
        }
      }
      // ignore: avoid_print
      print('C1 requests by chats: $cost');
      expect(cost[20], lessThanOrEqualTo(cost[5]! * 4));
      expect(cost[20]! / 20, lessThan(6));
    }, timeout: long);
  });

  group('days pass', () {
    for (final back in [false, true]) {
      for (var part = 0; part < 3; part++) {
        test('T1 random, part $part: two people write, read, collect, change '
            'keys, start again, and a day or some pass between'
            '${back ? '; twice the server is put back from a backup' : ''}. '
            'What is collected within ten days of being sent is read once, '
            'nothing is kept longer, no row, ticks go forward, both show one '
            'order (SPEC.md: "deleted 10 days after sending"; '
            'F01-STEP3-PLAN.md, "When a message is due")', () async {
          final bad = <String>[];
          await Future.wait([
            for (var seed = part * 6; seed < part * 6 + 6; seed++)
              () async {
                final s = await TestServer.start();
                servers.add(s);
                final rnd = Random(58500 + seed);
                final days = Days();
                DayPhone make(String name) {
                  final p = DayPhone(
                    name,
                    Directory('${tmp.path}/p${dirs++}')..createSync(),
                    s.base,
                    days,
                  )..retry = quick;
                  phones.add(p);
                  return p;
                }

                final d = make('dana-phone');
                final b = make('bob-phone');
                await d.start();
                await b.start();
                final c = await d.client!.open(b.name);
                await bothFinish(b, d, rounds: 1);
                var backup = await backUp(s.base);
                final sentAt = <String, DateTime>{};
                final seenTwice = <String>[];
                final trail = <String>[];
                var lastBack = days.now.subtract(const Duration(days: 99));
                for (var i = 0; i < 50; i++) {
                  final p = rnd.nextBool() ? d : b;
                  final what = rnd.nextInt(16);
                  Object r = '';
                  switch (what) {
                    case < 5:
                      r = await outcome(
                        () => p.client!.send(its(p, c), '${p.name[0]}$i'),
                      );
                      if (r is List) {
                        sentAt['${p.name[0]}$i'] = days.now;
                      }
                    case < 9:
                      r = await outcome(p.client!.collect);
                      await settle(p.client!);
                    case 9:
                      final ids = [
                        for (final m in p.client!.messages(c.id))
                          if (!m.outgoing && m.unreadable == 0) m.id,
                      ];
                      r = await outcome(
                        () => p.client!.markSeen(its(p, c), ids),
                      );
                    case < 13:
                      days.pass(Duration(hours: 6 + rnd.nextInt(60)));
                      r = '${days.now}';
                    // A phone that goes on hears of the time from its next
                    // request.
                    case 13:
                      await p.restart();
                    case 14:
                      r = await outcome(
                        () => p.client!.refreshKeys(its(p, c)),
                      );
                    default:
                      await bothFinish(d, b, rounds: 1);
                  }
                  if (back && (i == 12 || i == 30)) {
                    backup = await backUp(s.base);
                    for (final x in backup['Communication']!) {
                      days.first['${x['id']}'] ??= days.of(
                        DateTime.parse(
                          '${(x['meta']! as Map)['lastUpdated']}',
                        ).toUtc(),
                      );
                    }
                    r = '$r backup';
                  }
                  if (back && (i == 22 || i == 42)) {
                    await restore(s.base, backup);
                    lastBack = days.now;
                    r = '$r put back';
                  }
                  trail.add('#$i ${p.name[0]} $what $r');
                }
                await bothFinish(d, b);
                final now = days.now;
                for (final (p, q) in [(d, b), (b, d)]) {
                  if (p.got.toSet().length != p.got.length) {
                    seenTwice.add('${p.name} twice ${p.got}');
                  }
                  final shows = said(p, c);
                  for (final m in p.client!.messages(c.id, limit: 500)) {
                    if (m.unreadable == 0 &&
                        now.difference(m.time) > const Duration(days: 10)) {
                      bad.add('seed $seed ${p.name} still shows ${m.text}');
                    }
                  }
                  for (final e in sentAt.entries) {
                    final young =
                        now.difference(e.value) < const Duration(days: 9);
                    if (young &&
                        e.value.isAfter(lastBack) &&
                        !shows.contains(e.key)) {
                      bad.add('seed $seed ${p.name} lacks ${e.key}');
                    }
                  }
                  if (!back && p.told.isNotEmpty) {
                    bad.add('seed $seed ${p.name} rows ${p.told}');
                  }
                  final last = <String, int>{};
                  for (final (id, st) in p.ticked) {
                    if ((last[id] ?? 0) > st) {
                      bad.add('seed $seed ${p.name} tick $id ${last[id]}>$st');
                    }
                    last[id] = st;
                  }
                  expect(q, isNotNull);
                }
                bad.addAll(seenTwice.map((t) => 'seed $seed $t'));
                if (!back && '${said(d, c)}' != '${said(b, c)}') {
                  bad.add('seed $seed order ${said(d, c)} ${said(b, c)}');
                }
                b.told.clear();
                d.told.clear();
                final gave = [
                  await outcome(() => d.client!.send(its(d, c), 'hers')),
                  await outcome(() => b.client!.send(its(b, c), 'his')),
                ];
                await bothFinish(b, d);
                if (!b.got.contains('hers') ||
                    !d.got.contains('his') ||
                    b.told.isNotEmpty ||
                    d.told.isNotEmpty) {
                  bad.add('seed $seed end: $gave ${b.got} ${d.got}');
                }
                if (bad.any((x) => x.startsWith('seed $seed '))) {
                  bad.add(
                    'log $seed: ${trail.join('; ')}\n ${told(d)}\n ${told(b)}',
                  );
                }
                await end([d, b]);
                await s.stop();
                servers.remove(s);
              }(),
          ]);
          // ignore: avoid_print
          print('T1 $back $part: ${bad.length} bad');
          expect(bad, isEmpty, reason: bad.join('\n'));
        }, timeout: long);
      }
    }
  });
}
