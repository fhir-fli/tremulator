// Sixty-seventh fresh review of F01 step 3 (2027-01-02, against r66-fixes): new
// tests of a phone half joined as its app was killed, a first join cut short
// beside a late invitation, a gap the server will not take back, the order
// messages are told in, people on their third Device, and faults on both
// phones at once. The harness classes are review 37's and 51's, imported;
// _Front and the helpers are review 66's, which keeps them to itself.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random, min;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'review37_test.dart' hide main;
import 'review51_test.dart' show QPhone;

typedef Hers = QPhone;

/// A server in front of a fhirant, which it reaches under [_prefix], as
/// behind a reverse proxy; [change] may rewrite a JSON answer.
class _Front {
  _Front._(this._s, this._to, this._prefix);
  final HttpServer _s;
  final Uri _to;
  final String _prefix;
  final http.Client _c = http.Client();
  Map<String, Object?>? Function(HttpRequest r, Map<String, Object?> body)?
  change;

  /// The longest request target taken, and how many were longer.
  int? longest;
  int tooLong = 0;

  /// The most entries on a page.
  int? most;

  /// Websockets made through it, and how many were opened.
  final Set<WebSocket> sockets = {};
  int opened = 0;

  /// Awaited before a websocket is passed on, and before any other request.
  Future<void> Function()? bind;
  Future<void> Function(HttpRequest r)? before;

  /// The server behind it does not answer.
  bool down = false;

  /// Requests taken.
  int taken = 0;

  /// Closes each websocket this long after the server has said it is bound.
  Duration? dropAfter;

  Uri get base => Uri.parse('http://127.0.0.1:${_s.port}$_prefix');

  static Future<_Front> start(Uri to, {String prefix = ''}) async {
    final f = _Front._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      to,
      prefix,
    );
    f._s.listen((r) => f._take(r).ignore());
    return f;
  }

  Future<void> _take(HttpRequest r) async {
    taken++;
    if (down) {
      await r.drain<void>();
      r.response.statusCode = 502;
      await r.response.close();
      return;
    }
    if (!r.uri.path.startsWith('$_prefix/')) {
      r.response.statusCode = 404;
      await r.response.close();
      return;
    }
    final limit = longest;
    if (limit != null && '${r.uri}'.length > limit) {
      tooLong++;
      await r.drain<void>();
      r.response.statusCode = 414;
      await r.response.close();
      return;
    }
    final asked = int.tryParse(r.uri.queryParameters['_count'] ?? '');
    final give = most;
    final to = _to.replace(
      path: r.uri.path.substring(_prefix.length),
      query: !r.uri.hasQuery
          ? null
          : give != null && asked != null && asked > give
          ? r.uri.query.replaceFirst('_count=$asked', '_count=$give')
          : r.uri.query,
    );
    if (WebSocketTransformer.isUpgradeRequest(r)) {
      await bind?.call();
      final far = await WebSocket.connect('${to.replace(scheme: 'ws')}');
      final near = await WebSocketTransformer.upgrade(r);
      opened++;
      void pass(WebSocket to, Object? m) {
        try {
          to.add(m);
        } on Object {
          // Closing: what is sent to it goes nowhere.
        }
      }

      sockets.add(near);
      near.listen(
        (m) {
          pass(far, m);
        },
        onDone: far.close,
        onError: (_) => far.close(),
      );
      far.listen(
        (m) {
          pass(near, m);
          final after = dropAfter;
          if (after != null && '$m'.startsWith('bound')) {
            Timer(after, near.close);
          }
        },
        onDone: near.close,
        onError: (_) => near.close(),
      );
      return;
    }
    await before?.call(r);
    final q = http.Request(r.method, to)
      ..bodyBytes = [for (final p in await r.toList()) ...p];
    r.headers.forEach((n, v) {
      if (!const ['host', 'content-length', 'connection'].contains(n)) {
        q.headers[n] = v.join(',');
      }
    });
    final a = await http.Response.fromStream(await _c.send(q));
    var bytes = a.bodyBytes;
    if (bytes.isNotEmpty && change != null) {
      final now = change!(
        r,
        jsonDecode(utf8.decode(bytes)) as Map<String, Object?>,
      );
      if (now != null) {
        bytes = utf8.encode(jsonEncode(now));
      }
    }
    r.response.statusCode = a.statusCode;
    for (final h in ['content-type', 'date', 'etag', 'location']) {
      final v = a.headers[h];
      if (v != null) {
        r.response.headers.set(h, v);
      }
    }
    r.response.add(bytes);
    await r.response.close();
  }

  Future<void> stop() async {
    await _s.close(force: true);
    _c.close();
  }
}

/// Keys whose conversation [bad] the store fails at, each call, for good: a
/// group damaged on the phone.
class _OneBad extends FaultyKeys {
  _OneBad(this._all, Faults f, this._damaged) : super(_all, f);
  final KeyStore _all;
  final Faults _damaged;
  String? bad;

  Conversation _of(Conversation given, Conversation inner) =>
      conversationKey(inner.id) == bad ? FaultyConv(inner, _damaged) : given;

  @override
  List<Conversation> conversations() {
    final inner = _all.conversations();
    return [
      for (final (i, c) in super.conversations().indexed) _of(c, inner[i]),
    ];
  }

  @override
  Conversation conversation(Uint8List id) =>
      _of(super.conversation(id), _all.conversation(id));
}

/// A phone one of whose conversations is damaged once [bad] is set.
class _Damaged extends Hers {
  _Damaged(super.name, super.dir, super.base);
  String? bad;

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
    final damaged = Faults()
      ..on = (call, _) => throw KeysError('damaged: $call');
    final c = client = await Client.start(
      keys: _OneBad(realKeys, faults, damaged)..bad = bad,
      history: FaultyHistory(realHistory, faults),
      mailbox: Mailbox(base: base, client: wire, uptime: uptime),
      report: log.add,
      collectRetry: retry,
      bootCount: () => 3,
      limit: limit,
    );
    c.incoming.listen(
      (m) => (m.label == Label.call ? calls : got).add(m.text),
    );
    c.unreadable.listen((m) => told.add(m.unreadable));
    return c;
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  // The MLS library is loaded once, before phones start side by side.
  setUpAll(() => Identity.create('first'));
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review67');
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

  Future<void> remove(Uri base, String what) async {
    final a = await http.delete(base.resolve(what));
    expect(a.statusCode, anyOf(200, 204), reason: 'the harness: $what');
  }

  /// A commit's epoch, from its identifier.
  int epochOf(Map<String, Object?> r) => int.parse(
    (((r['identifier']! as List).first as Map)['value'] as String)
        .split(':')
        .last,
  );

  Future<List<Map<String, Object?>>> commits(Uri base, Conversation c) async =>
      [
        for (final r in await held(base, 'Communication'))
          if (jsonEncode(r['identifier']).contains('${conversationKey(c.id)}:'))
            r,
      ]..sort((a, b) => epochOf(a) - epochOf(b));

  /// [r] is a collect read.
  bool collects(HttpRequest r) =>
      r.method == 'GET' &&
      r.uri.queryParameters.containsKey('recipient') &&
      r.uri.queryParameters['status'] == 'in-progress';

  /// Runs [one] for each step from 0 on, four at a time, until it says there
  /// were no more; the number there were.
  Future<int> eachStep(
    Future<int> Function(int at, TestServer s) one, {
    int by = 1,
  }) async {
    var next = 0;
    var steps = 1 << 30;
    var most = 0;
    await Future.wait([
      for (var w = 0; w < 4; w++)
        () async {
          while (next < steps) {
            final at = next;
            next += by;
            final s = await TestServer.start();
            servers.add(s);
            final n = await one(at, s);
            await s.stop();
            servers.remove(s);
            if (n > most) {
              most = n;
            }
            if (at >= n) {
              steps = min(steps, at);
            }
          }
        }(),
    ]);
    return most;
  }

  bool isOf(Map<String, Object?> r, Label l) =>
      jsonEncode(r['category']).contains('"${l.code}"');

  bool looksForCommit(http.BaseRequest r) =>
      r.method == 'GET' &&
      (r.url.queryParameters['identifier'] ?? '').contains(commitSystem);

  /// The [at]th look at the commits is answered with none, once: one wrong
  /// empty answer.
  Inject emptyLook() => (p, at, op) async {
    var seen = 0;
    String? hit;
    (p as Hers).reply = (r) {
      if (!looksForCommit(r) || seen++ != at) {
        return null;
      }
      hit = '${r.url.queryParameters['identifier']}';
      return (200, '{"resourceType":"Bundle","type":"searchset"}');
    };
    Object? threw;
    try {
      await op().timeout(const Duration(seconds: 60));
    } on Object catch (e) {
      threw = e;
    }
    p.reply = null;
    return (seen: seen, hit: hit, threw: threw);
  };

  final faults = <String, (Inject, int)>{
    'request fails': (wireFault(loseAnswer: false), 1),
    'answer is lost': (wireFault(loseAnswer: true), 1),
    'request is the last thing the app does': (
      wireFault(loseAnswer: false, kill: true),
      1,
    ),
    'answer is lost and the app killed': (
      wireFault(loseAnswer: true, kill: true),
      1,
    ),
    'look at the commits is answered with none': (emptyLook(), 1),
    'store call fails': (storeFault(isStoreCall), 7),
    'store call is the last thing the app does': (
      storeFault(isStoreCall, kill: true),
      7,
    ),
    'history call fails after its work': (historyFailsAfterWriting(), 5),
  };

  /// What is wrong with a chat in which each has read all the other sent.
  Future<List<String>> wrongIn(
    Hers d,
    Hers b,
    Conversation c,
    Set<String> must, {
    bool sameEpoch = true,
  }) async {
    final hers = said(d, c);
    final his = said(b, c);
    final e1 = await its(d, c).epoch();
    final e2 = await its(b, c).epoch();
    return [
      if (hers.toSet().length != hers.length) 'she has twice: $hers',
      if (his.toSet().length != his.length) 'he has twice: $his',
      if (hers.toSet().difference(his.toSet()).isNotEmpty)
        'only she has ${hers.toSet().difference(his.toSet())}',
      if (his.toSet().difference(hers.toSet()).isNotEmpty)
        'only he has ${his.toSet().difference(hers.toSet())}',
      if (must.difference(hers.toSet()).isNotEmpty)
        'missing ${must.difference(hers.toSet())}',
      if (d.got.toSet().length != d.got.length) 'she was told twice ${d.got}',
      if (b.got.toSet().length != b.got.length) 'he was told twice ${b.got}',
      if (rows(d.client!, c).isNotEmpty) 'she has a row',
      if (rows(b.client!, c).isNotEmpty) 'he has a row',
      if (d.client!.unsent(c.id).isNotEmpty) 'hers unsent',
      if (b.client!.unsent(c.id).isNotEmpty) 'his unsent',
      if (sameEpoch && e1 != e2) 'epochs $e1 $e2',
    ];
  }

  bool welcome(Object? e) =>
      isOf((e! as Map)['resource'] as Map<String, Object?>, Label.welcome);

  /// Gives the invitations last, dated now.
  void lateInvites(_Front f) => f.change = (r, body) {
    final entries = (body['entry'] as List?) ?? const [];
    if (!collects(r) || entries.isEmpty) {
      return null;
    }
    return {
      ...body,
      'entry': [
        ...entries.where((e) => !welcome(e)),
        for (final e in entries.where(welcome))
          {
            ...e as Map<String, Object?>,
            'resource': {
              ...e['resource']! as Map<String, Object?>,
              'meta': {
                'lastUpdated': DateTime.now().toUtc().toIso8601String(),
              },
            },
          },
      ],
    };
  };

  const outcomeJson = '{"resourceType":"OperationOutcome"}';

  group('an invitation half joined as the app was killed, and the server then '
      'answers each read of the Device that sent it with an error', () {
    for (final status in [403, 500]) {
      for (final where in ['k:join:after', 'h:setState after the join']) {
        test('H1 $status, killed at $where. Dana writes in a chat he has. He '
            'reads it (the plan, fifty-first, 6: "the other chats are read"; '
            'review51 E2 is the same invitation not half joined)', () async {
          final (d, b, c) = await pair(peerRetry: quick);
          final m = phone('mallory-phone');
          await m.start();
          final theirs = await m.client!.open(b.name);
          var joined = false;
          b.faults.on = (call, _) {
            if (where == call || (joined && call == 'h:setState')) {
              b.faults.die(call);
            }
            joined = joined || call == 'k:join:after';
          };
          await outcome(() => b.client!.collect());
          expect(b.faults.dead, isTrue, reason: 'the harness');
          expect(
            await b.realKeys.holds(theirs.id),
            isTrue,
            reason: 'the harness: half joined',
          );
          b.reply = (r) =>
              r.method == 'GET' &&
                  r.url.path.contains('Device/${m.client!.device}')
              ? (status, outcomeJson)
              : null;
          await b.restart();
          await d.client!.send(its(d, c), 'two');
          final saw = <Object>[];
          for (var i = 0; i < 4; i++) {
            saw.add(await outcome(() => b.client!.collect()));
            await settle(b.client!);
          }
          final wrote = await outcome(() => b.client!.send(its(b, c), 'back'));
          final k = phone('carol-phone');
          await k.start();
          final opened = await outcome(() => b.client!.open(k.name));
          // ignore: avoid_print
          print('H1 $status $where: ${b.got} $saw, wrote $wrote, $opened');
          expect(b.got, ['one', 'two'], reason: '$saw\n${told(b)}');
          expect(opened, isA<Conversation>(), reason: '$opened');
          b.reply = null;
          await finish(b.client!);
          expect(
            b.realKeys.conversations().map((x) => conversationKey(x.id)),
            contains(conversationKey(theirs.id)),
          );
        });
      }
    }
  });

  group('his first join from the snapshot is cut short; then her invitation '
      'and what she wrote come', () {
    for (final late in [false, true]) {
      for (final cut in ['its commit does not go', 'the key store fails']) {
        for (final again in [false, true]) {
          test(
            'A1 $cut${again ? ', his app starts again' : ''}, her invitation '
            '${late ? 'dated after her message' : 'first'}. He reads it, no '
            'row (the plan, sixty-fourth, 5, and the forty-second, A1)',
            () async {
              final f = await _Front.start(server.base);
              addTearDown(f.stop);
              final d = phone('dana-phone');
              final b = phone('bob-phone', base: f.base)
                ..inviteWait = const Duration(seconds: 1);
              await d.start();
              await b.start();
              d.wire.gate = (what, label) async {
                if (label == Label.welcome.code) {
                  throw http.ClientException('link down');
                }
              };
              final c = await d.client!.open(b.name);
              if (cut == 'its commit does not go') {
                b.wire.failCommitPosts = true;
              } else {
                b.faults.on = (call, _) {
                  if (call == 'k:rejoin') {
                    throw const KeysError('the store failed');
                  }
                };
              }
              final opened = await outcome(() => b.client!.open(d.name));
              expect(opened, isNot(isA<Conversation>()), reason: 'harness');
              if (again) {
                await b.restart();
              }
              d.wire.gate = null;
              await d.client!.send(c, 'd1');
              if (late) {
                lateInvites(f);
              }
              b.wire.failCommitPosts = false;
              b.faults.on = null;
              await finish(b.client!);
              await outcome(() => b.client!.send(its(b, c), 'b1'));
              await bothFinish(d, b);
              // ignore: avoid_print
              print(
                'A1 $late $cut $again: $opened ${b.got} ${b.told} ${d.got}',
              );
              expect(b.got, ['d1'], reason: told(b));
              expect(d.got, ['b1'], reason: '${told(b)}\n\n${told(d)}');
              expect(b.told, isEmpty);
            },
          );
        }
      }
    }
  });

  group('the newest change and one further down are gone, and the server takes '
      'each back but that one', () {
    for (final status in [413, 422, 403]) {
      for (final under in [2, 3]) {
        test('P1 $status for number $under. She starts again; each writes '
            'twice. The last is read both ways and nothing stays unsent '
            '(client.dart _catchUpWalk, fiftieth, L3: a change the server will '
            'not take must not stop every message)', () async {
          final (d, b, c) = await pair(retry: quick, peerRetry: quick);
          await bothFinish(d, b, rounds: 1);
          for (var i = 0; i < 4; i++) {
            await d.client!.refreshKeys(its(d, c));
          }
          for (final r in await commits(server.base, c)) {
            if (epochOf(r) == under || epochOf(r) == 5) {
              await remove(server.base, 'Communication/${r['id']}');
            }
          }
          await d.restart();
          var refused = 0;
          d.reply = (r) {
            if (r.method == 'POST' &&
                (r.headers['If-None-Exist'] ?? '').endsWith(
                  '${conversationKey(c.id)}:$under',
                )) {
              refused++;
              return (status, outcomeJson);
            }
            return null;
          };
          // What she writes over the gap may be lost to him, with a row (the
          // plan, sixtieth, "What was written over the gap before is not
          // read, and a row counts it").
          final o1 = await outcome(() => d.client!.send(its(d, c), 'hers'));
          await bothFinish(b, d);
          final o2 = await outcome(() => b.client!.send(its(b, c), 'his'));
          await bothFinish(d, b);
          final o3 = await outcome(() => d.client!.send(its(d, c), 'hers2'));
          final o4 = await outcome(() => b.client!.send(its(b, c), 'his2'));
          await bothFinish(d, b);
          // ignore: avoid_print
          print(
            'P1 $status $under: refused $refused, ${d.got} ${b.got} '
            '${d.told} ${b.told} '
            '${(await commits(server.base, c)).map(epochOf)} '
            '${[o1, o2, o3, o4].whereType<MailboxError>()}',
          );
          final why = '${told(d)}\n\n${told(b)}';
          expect(b.got, contains('hers2'), reason: why);
          expect(d.got, containsAll(['his', 'his2']), reason: why);
          expect(b.got.contains('hers') || b.told.isNotEmpty, isTrue);
          expect(d.client!.unsent(c.id), isEmpty);
        });
      }
    }
  });

  group('the order messages are told in', () {
    for (final third in [false, true]) {
      test(
        'T1 Dana opens a chat with him and writes, Carol writes in hers'
        '${third ? ', Alice opens one and writes' : ''}. He looks: he is told '
        'of them in the order they were written (_invitationsFirst: "what is '
        'written in several chats is told in the order it was written")',
        () async {
          final b = phone('bob-phone');
          final k = phone('carol-phone');
          final d = phone('dana-phone');
          final a = phone('alice-phone');
          for (final p in [b, k, d, a]) {
            await p.start();
          }
          final ck = await k.client!.open(b.name);
          await finish(b.client!, times: 1);
          await d.client!.send(await d.client!.open(b.name), 'd1');
          await k.client!.send(ck, 'k1');
          if (third) {
            await a.client!.send(await a.client!.open(b.name), 'a1');
          }
          await finish(b.client!);
          // ignore: avoid_print
          print('T1 $third: ${b.got}');
          expect(b.got, ['d1', 'k1', if (third) 'a1'], reason: told(b));
        },
      );
    }
  });

  group('people on their third Device', () {
    for (final MapEntry(key: what, value: (inject, by)) in faults.entries) {
      test('D1 she invites him from one Device, writes from her next, changes '
          'her key and writes from a third, the ones before removed. As he '
          'looks, each $what in turn. He reads both once, no row, and she '
          'reads his answer (the plan, fifty-seventh, V1: a Device gone still '
          'counts)', () async {
        final bad = <String>[];
        final n = await eachStep(by: by, (at, s) async {
          final d = phone('dana-phone', base: s.base);
          final b = phone('bob-phone', base: s.base);
          await b.start();
          await d.start();
          Future<void> again() async {
            await remove(s.base, 'Device/${d.client!.device}');
            await d.restart();
          }

          final c = await d.client!.open(b.name);
          await again();
          await d.client!.send(its(d, c), 'd1');
          await d.client!.refreshKeys(its(d, c));
          await again();
          await d.client!.send(its(d, c), 'd2');
          final done = await inject(b, at, () async {
            await b.client!.collect();
            await settle(b.client!);
            await b.client!.lookSettled;
          });
          if (b.faults.dead) {
            await b.restart();
          }
          await finish(b.client!);
          await outcome(() => b.client!.send(its(b, c), 'b1'));
          await bothFinish(d, b);
          final wrong = await wrongIn(d, b, c, {'d1', 'd2', 'b1'});
          if (wrong.isNotEmpty) {
            bad.add('at $at ${done.hit}: $wrong\n${told(b)}\n\n${told(d)}');
          }
          await end([d, b]);
          return done.seen;
        });
        // ignore: avoid_print
        print('D1 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }, timeout: long);
    }
  });

  group('faults on both phones at once', () {
    for (final part in [0, 1, 2, 3]) {
      test('F1 random, part $part: both write, ring, change keys and look at '
          'the same time, a fault at some step of each. In the end both have '
          'the same, once, no row, nothing unsent (the plan, "A crash loses '
          'no message")', () async {
        final bad = <String>[];
        final rnd = Random(6700 + part);
        // A wrong empty answer is W1's, which it showed here first.
        final kinds = [
          for (final e in faults.entries)
            if (!e.key.contains('commits')) e,
        ];
        for (var round = 0; round < 40; round++) {
          final s = await TestServer.start();
          servers.add(s);
          final (d, b, c) = await pair(base: s.base);
          final plan = <String>[];
          Future<void> run(Hers p, String t) async {
            final MapEntry(key: what, value: (inject, _)) =
                kinds[rnd.nextInt(kinds.length)];
            final at = rnd.nextInt(
              what.contains('request') || what.contains('answer is')
                  ? 30
                  : what.contains('commits')
                  ? 8
                  : 250,
            );
            final ops = [for (var i = 0; i < 5; i++) rnd.nextInt(6)];
            final done = await inject(p, at, () async {
              for (final (i, o) in ops.indexed) {
                await outcome(
                  () => switch (o) {
                    0 || 1 || 2 => p.client!.send(its(p, c), '$t$i'),
                    3 => p.client!.refreshKeys(its(p, c)),
                    4 => p.client!.sendCall(its(p, c), 'ring$t$i'),
                    _ => p.client!.collect(),
                  },
                );
              }
              await settle(p.client!);
              await p.client!.keyChangesSettled;
            });
            plan.add('${p.name} $what at $at ${done.hit} $ops');
          }

          await Future.wait([run(d, 'd'), run(b, 'b')]);
          for (var i = 0; i < 3; i++) {
            for (final p in [d, b]) {
              if (p.faults.dead) {
                await p.restart();
              }
            }
            await bothFinish(d, b, rounds: 1);
          }
          final o1 = await outcome(() => d.client!.send(its(d, c), 'dz'));
          final o2 = await outcome(() => b.client!.send(its(b, c), 'bz'));
          await bothFinish(d, b, rounds: 4);
          final wrong = await wrongIn(d, b, c, {'dz', 'bz'});
          if (wrong.isNotEmpty) {
            bad.add(
              'round $round: $wrong, $plan, $o1 $o2\n${told(d)}\n\n'
              '${told(b)}',
            );
          }
          await end([d, b]);
          await s.stop();
          servers.remove(s);
        }
        // ignore: avoid_print
        print('F1 $part: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }, timeout: long);
    }
    for (final part in [0, 1, 2]) {
      test(
        'F3 random, part $part: both write, change keys, look and lose their '
        'Devices on the server again and again at the same time, a fault at '
        'some step of each. In the end both have the same, once, no row, '
        'nothing unsent (the plan, "A crash loses no message")',
        () async {
          final bad = <String>[];
          final rnd = Random(67300 + part);
          // A wrong empty answer is W1's, which it showed here first.
          final kinds = [
            for (final e in faults.entries)
              if (!e.key.contains('commits')) e,
          ];
          for (var round = 0; round < 40; round++) {
            final s = await TestServer.start();
            servers.add(s);
            final (d, b, c) = await pair(base: s.base);
            final plan = <String>[];
            Future<void> run(Hers p, String t) async {
              final MapEntry(key: what, value: (inject, _)) =
                  kinds[rnd.nextInt(kinds.length)];
              final at = rnd.nextInt(
                what.contains('request') || what.contains('answer is')
                    ? 30
                    : what.contains('commits')
                    ? 8
                    : 250,
              );
              final ops = [for (var i = 0; i < 8; i++) rnd.nextInt(6)];
              final done = await inject(p, at, () async {
                for (final (i, o) in ops.indexed) {
                  await outcome(
                    () => switch (o) {
                      0 || 1 || 2 => p.client!.send(its(p, c), '$t$i'),
                      3 => p.client!.refreshKeys(its(p, c)),
                      4 => remove(s.base, 'Device/${p.client!.device}'),
                      _ => p.client!.collect(),
                    },
                  );
                }
                await settle(p.client!);
                await p.client!.keyChangesSettled;
              });
              plan.add('${p.name} $what at $at ${done.hit} $ops');
            }

            await Future.wait([run(d, 'd'), run(b, 'b')]);
            for (var i = 0; i < 3; i++) {
              for (final p in [d, b]) {
                if (p.faults.dead) {
                  await p.restart();
                }
              }
              await bothFinish(d, b, rounds: 1);
            }
            final o1 = await outcome(() => d.client!.send(its(d, c), 'dz'));
            final o2 = await outcome(() => b.client!.send(its(b, c), 'bz'));
            await bothFinish(d, b, rounds: 4);
            final wrong = await wrongIn(d, b, c, {'dz', 'bz'});
            if (wrong.isNotEmpty) {
              bad.add(
                'round $round: $wrong, $plan, $o1 $o2\n${told(d)}\n\n'
                '${told(b)}',
              );
            }
            await end([d, b]);
            await s.stop();
            servers.remove(s);
          }
          // ignore: avoid_print
          print('F3 $part: ${bad.length} bad');
          expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
        },
        timeout: long,
      );
    }
  });

  test('G1 one of his chats is damaged on his phone and fails at every call. '
      'After a start he reads what Dana writes, writes to her, starts a chat '
      'with Carol, and one Alice starts reaches him (the plan, twentieth: one '
      "conversation's unreadable group does not stop the others)", () async {
    final b = _Damaged(
      'bob-phone',
      Directory('${tmp.path}/bad')..createSync(),
      server.base,
    )..retry = quick;
    phones.add(b);
    final m = phone('mallory-phone', retry: quick);
    final d = phone('dana-phone');
    final k = phone('carol-phone');
    final a = phone('alice-phone');
    for (final p in [b, m, d, k, a]) {
      await p.start();
    }
    final cm = await m.client!.open(b.name);
    await m.client!.send(cm, 'm1');
    await finish(b.client!);
    final c = await d.client!.open(b.name);
    await d.client!.send(c, 'd1');
    await finish(b.client!);
    expect(b.got, ['m1', 'd1'], reason: 'the harness');
    b.bad = conversationKey(cm.id);
    await b.restart();
    await m.client!.send(cm, 'm2');
    await d.client!.send(c, 'd2');
    final problems = await finish(b.client!);
    final wrote = await outcome(() => b.client!.send(its(b, c), 'b1'));
    final again = await outcome(() => b.client!.open(d.name));
    final opened = await outcome(() => b.client!.open(k.name));
    await a.client!.send(await a.client!.open(b.name), 'a1');
    problems.addAll(await finish(b.client!));
    await finish(d.client!);
    // ignore: avoid_print
    print('G1 ${b.got} ${d.got} $problems $wrote $again $opened');
    final why = '$problems\n${told(b)}';
    expect(b.got, containsAll(['d2', 'a1']), reason: why);
    expect(d.got, ['b1'], reason: why);
    expect(again, isA<Conversation>(), reason: '$again');
    expect(opened, isA<Conversation>(), reason: '$opened');
  });

  for (final gone in [
    [1, 3],
    [1, 2, 3],
    [1, 2],
  ]) {
    // Number 1 among them always: with it there only the invitation is gone,
    // and what she wrote before he joins is lost, with a row (the plan, J3).
    test('Q1 she opened a chat, changed her key twice and he has not looked. '
        'Changes $gone and the invitation are gone. She starts again and '
        'writes. He reads it, she him, no row (the plan, fifty-fifth, 2, and '
        'sixty-sixth, 5)', () async {
      final b = phone('bob-phone', retry: quick);
      final d = phone('dana-phone', retry: quick);
      await b.start();
      await d.start();
      final c = await d.client!.open(b.name);
      await d.client!.refreshKeys(its(d, c));
      await d.client!.refreshKeys(its(d, c));
      for (final r in await held(server.base, 'Communication')) {
        if (isOf(r, Label.welcome) ||
            (isOf(r, Label.commit) && gone.contains(epochOf(r)))) {
          await remove(server.base, 'Communication/${r['id']}');
        }
      }
      await d.restart();
      await outcome(() => d.client!.send(its(d, c), 'd1'));
      await finish(b.client!);
      final o = await outcome(() => b.client!.open(d.name));
      await outcome(() => b.client!.send(its(b, c), 'b1'));
      await bothFinish(d, b);
      // ignore: avoid_print
      print('Q1 $gone: ${b.got} ${b.told} ${d.got} $o');
      final why = '${told(d)}\n\n${told(b)}';
      expect(b.got, ['d1'], reason: why);
      expect(d.got, ['b1'], reason: why);
      expect(b.told, isEmpty);
    });
  }

  test('W1 her key change lands as his message leaves, and the look he makes '
      'after it is answered with none, once. He writes again. She reads both, '
      'no row (the plan, forty-sixth, E3: a message a key change got in front '
      'of is sent again)', () async {
    final (d, b, c) = await pair(retry: quick, peerRetry: quick);
    await bothFinish(d, b, rounds: 1);
    var n = 0;
    b.wire.gate = (what, label) async {
      if (label == Label.message.code && n++ == 0) {
        await d.client!.refreshKeys(its(d, c));
        var seen = 0;
        b.reply = (r) => looksForCommit(r) && seen++ == 0
            ? (200, '{"resourceType":"Bundle","type":"searchset"}')
            : null;
      }
    };
    await outcome(() => b.client!.send(its(b, c), 'b1'));
    await outcome(() => b.client!.send(its(b, c), 'b2'));
    await bothFinish(d, b);
    // ignore: avoid_print
    print('W1 ${d.got} ${d.told}');
    expect(d.got, containsAll(['b1', 'b2']), reason: '${told(b)}\n${told(d)}');
    expect(rows(d.client!, c), isEmpty);
  });

  group('ticks with faults on both phones at once', () {
    for (final part in [0, 1, 2]) {
      test('F2 random, part $part: both write, mark what they have seen, '
          'change keys and look at the same time, a fault at some step of '
          'each. In the end each sees of his own messages just what the other '
          'did with them (D9; the plan: ticks are truthful)', () async {
        final bad = <String>[];
        final rnd = Random(67200 + part);
        final kinds = faults.entries.toList();
        for (var round = 0; round < 40; round++) {
          final s = await TestServer.start();
          servers.add(s);
          final (d, b, c) = await pair(base: s.base);
          final plan = <String>[];
          final seen = <Hers, Set<String>>{d: {}, b: {}};
          Future<void> mark(Hers p) async {
            final ms = [
              for (final m in p.client!.messages(c.id, limit: 500))
                if (!m.outgoing && m.unreadable == 0) m,
            ];
            final done = await outcome(
              () => p.client!.markSeen(its(p, c), [for (final m in ms) m.id]),
            );
            if (done is bool) {
              seen[p]!.addAll(ms.map((m) => m.text));
            }
          }

          Future<void> run(Hers p, String t) async {
            final MapEntry(key: what, value: (inject, _)) =
                kinds[rnd.nextInt(kinds.length)];
            final at = rnd.nextInt(
              what.contains('request') || what.contains('answer is')
                  ? 30
                  : what.contains('commits')
                  ? 8
                  : 250,
            );
            final ops = [for (var i = 0; i < 6; i++) rnd.nextInt(6)];
            final done = await inject(p, at, () async {
              for (final (i, o) in ops.indexed) {
                await outcome(
                  () => switch (o) {
                    0 || 1 => p.client!.send(its(p, c), '$t$i'),
                    2 => p.client!.refreshKeys(its(p, c)),
                    3 => mark(p),
                    _ => p.client!.collect(),
                  },
                );
              }
              await settle(p.client!);
              await p.client!.keyChangesSettled;
            });
            plan.add('${p.name} $what at $at ${done.hit} $ops');
          }

          await Future.wait([run(d, 'd'), run(b, 'b')]);
          for (var i = 0; i < 3; i++) {
            for (final p in [d, b]) {
              if (p.faults.dead) {
                await p.restart();
              }
            }
            await bothFinish(d, b, rounds: 1);
          }
          await bothFinish(d, b);
          final wrong = await wrongIn(d, b, c, {'one'});
          for (final (p, q) in [(d, b), (b, d)]) {
            for (final m in p.client!.messages(c.id, limit: 500)) {
              if (!m.outgoing) {
                continue;
              }
              final want = seen[q]!.contains(m.text) ? 2 : 1;
              final has = m.ticks[q.name];
              // A mark that failed part way may have gone all the same.
              if (has != want && !(want == 1 && has == 2)) {
                wrong.add('${m.text} of ${p.name}: tick $has, not $want');
              }
            }
          }
          if (wrong.isNotEmpty) {
            bad.add(
              'round $round: $wrong, $plan\n${told(d)}\n\n${told(b)}',
            );
          }
          await end([d, b]);
          await s.stop();
          servers.remove(s);
        }
        // ignore: avoid_print
        print('F2 $part: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }, timeout: long);
    }
  });
}
