// Seventy-first fresh review of F01 step 3 (2027-01-02, against r70-fixes):
// new tests of what waits being read some 150 at a time, of a key change held
// while the chat goes on, of registering on a server that refuses writes, and
// of long ordinary use of several chats at once. The harness classes are
// review 37's, 47's and 50's, imported; _Front, _P and the helpers are
// review 70's, which keeps them to itself.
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
import 'review47_test.dart' show SlowLink;
import 'review50_test.dart' show ZPhone;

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

  /// Requests answered 413.
  bool Function(HttpRequest r)? refuse;

  /// How far the server's clock is ahead of the real one: what it stores and
  /// dates from then on is dated so, if [timed].
  bool timed = false;
  Duration ahead = Duration.zero;
  final Map<String, Duration> _storedAhead = {};
  final Map<String, String> _real = {};

  void _dateAll(Object? json) {
    if (json is! Map<String, Object?>) {
      return;
    }
    for (final e in (json['entry'] as List?) ?? const []) {
      _dateAll((e as Map)['resource']);
    }
    final meta = json['meta'];
    final id = json['id'];
    if (meta is Map<String, Object?> && id is String) {
      if (meta['lastUpdated'] case final String at) {
        final by = _storedAhead['${json['resourceType']}/$id'] ??= ahead;
        final now = DateTime.parse(at).add(by).toUtc().toIso8601String();
        _real[now] = at;
        meta['lastUpdated'] = now;
      }
    }
  }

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
    if (refuse?.call(r) ?? false) {
      await r.drain<void>();
      r.response.statusCode = 413;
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
    final since = r.uri.queryParameters['_lastUpdated'];
    final to = _to.replace(
      path: r.uri.path.substring(_prefix.length),
      query: timed && since != null
          ? Uri(
              queryParameters: {
                ...r.uri.queryParameters,
                '_lastUpdated': 'ge${_real[since.substring(2)]!}',
              },
            ).query
          : !r.uri.hasQuery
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
    if (timed && bytes.isNotEmpty) {
      final body = jsonDecode(utf8.decode(bytes));
      _dateAll(body);
      bytes = utf8.encode(jsonEncode(body));
    }
    r.response.statusCode = a.statusCode;
    for (final h in ['content-type', 'date', 'etag', 'location']) {
      final v = a.headers[h];
      if (v != null) {
        r.response.headers.set(
          h,
          h == 'date' && timed
              ? HttpDate.format(HttpDate.parse(v).add(ahead))
              : v,
        );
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

/// A phone: what it asks can be answered by a test, before the request goes
/// ([reply]) or after it has landed ([lose]); its clock can be wrong, and its
/// time since boot goes with [front]'s.
class _P extends ZPhone {
  _P(super.name, super.dir, super.base, [this.front]);
  final _Front? front;

  /// A status and body in place of the server's answer, or a throw.
  (int, String)? Function(http.BaseRequest r)? reply;

  /// Whether the answer to a request that has landed is lost.
  bool Function(http.BaseRequest r)? lose;

  /// Whether a request fails here and lands on the server only when [land]
  /// is called.
  bool Function(http.BaseRequest r)? later;
  final List<http.Request> onTheWay = [];

  Future<int> land() async {
    final now = [...onTheWay];
    onTheWay.clear();
    final c = http.Client();
    for (final r in now) {
      final q = http.Request(r.method, r.url)
        ..headers.addAll(r.headers)
        ..bodyBytes = r.bodyBytes;
      await http.Response.fromStream(await c.send(q));
    }
    c.close();
    return now.length;
  }

  /// Whether a request gets no answer at all, and never arrives.
  bool Function(http.BaseRequest r)? hangs;

  /// The link: what is left of what it will carry before it goes down.
  /// Null: no end.
  int? left;

  /// What came down the link, over every run.
  int came = 0;

  /// Every request made, over every run.
  int asked = 0;
  int packagesMade = 0;

  @override
  Duration uptime() => super.uptime() + (front?.ahead ?? Duration.zero);

  DateTime _clock() =>
      DateTime.now().toUtc().add(clockOff + (front?.ahead ?? Duration.zero));

  @override
  Future<Client> start({Duration limit = const Duration(days: 10)}) async {
    faults = Faults();
    wire = TestWire(faults, posted);
    link = SlowLink(wire);
    realKeys = await KeyStore.open(
      dbPath: '${dir.path}/keys.db',
      storageKey: storageKey,
      identity: await identity,
      now: _clock,
    );
    realHistory = await openHistory(
      dbPath: '${dir.path}/history.db',
      storageKey: storageKey,
      account: name,
      vault: vault,
    );
    faults.on = (call, _) {
      if (call == 'k:makeKeyPackage') {
        packagesMade++;
      }
    };
    final c = client = await Client.start(
      keys: FaultyKeys(realKeys, faults),
      history: FaultyHistory(realHistory, faults),
      mailbox: Mailbox(
        base: base,
        client: _Between(link, this),
        uptime: uptime,
        requestTimeout: requestTimeout,
        phoneClock: _clock,
        tokens: tokens,
      ),
      report: log.add,
      collectRetry: retry,
      inviteWait: inviteWait ?? const Duration(seconds: 10),
      bootCount: () => 3,
      limit: limit,
      deviceCheck: deviceCheck,
      drainPage: drainPage,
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

class _Between extends http.BaseClient {
  _Between(this._inner, this._p);
  final http.Client _inner;
  final _P _p;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    _p.asked++;
    final reply = _p.reply?.call(request);
    if (reply != null) {
      final body = utf8.encode(reply.$2);
      return http.StreamedResponse(
        Stream.value(body),
        reply.$1,
        contentLength: body.length,
        request: request,
        headers: {'content-type': 'application/fhir+json'},
      );
    }
    if (_p.hangs?.call(request) ?? false) {
      await Completer<void>().future;
    }
    if (request is http.Request && (_p.later?.call(request) ?? false)) {
      _p.onTheWay.add(request);
      throw http.ClientException('no answer', request.url);
    }
    final lost = _p.lose?.call(request) ?? false;
    final left = _p.left;
    if (left != null) {
      _p.left = left - 500 - (request.contentLength ?? 0);
      if (left <= 0) {
        throw http.ClientException('link down', request.url);
      }
    }
    final a = await _inner.send(request);
    _p.came += a.contentLength ?? 0;
    if (_p.left case final int there) {
      _p.left = there - 300 - (a.contentLength ?? 0);
      if (_p.left! <= 0) {
        await a.stream.drain<void>();
        throw http.ClientException('link went down', request.url);
      }
    }
    if (lost) {
      await a.stream.drain<void>();
      throw http.ClientException('answer lost', request.url);
    }
    return a;
  }

  @override
  void close() => _inner.close();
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
    tmp = Directory.systemTemp.createTempSync('review71');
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
  _P phone(String name, {Uri? base, Duration retry = quiet, _Front? front}) {
    final p = _P(
      name,
      Directory('${tmp.path}/p${dirs++}')..createSync(),
      base ?? server.base,
      front,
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

  Future<(_P, _P, Conversation)> pair({
    Uri? base,
    _Front? front,
    Duration retry = quiet,
    Duration peerRetry = quiet,
    void Function(_P d, _P b)? setUp,
  }) async {
    final d = phone('dana-phone', base: base, retry: retry, front: front);
    final b = phone('bob-phone', base: base, retry: peerRetry, front: front);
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

  /// Takes the Device [p] knows as its own off the server. Not one whose
  /// registering landed with the answer lost: removed before the phone ever
  /// learnt its id, what was sent to it is out of the phone's reach (T1,
  /// seed 70108, three unlikely things together).
  Future<void> dropDevice(Uri base, Phone p) async {
    final String id;
    try {
      id = p.client!.device;
    } on MailboxError {
      return;
    }
    await http.delete(base.resolve('Device/$id'));
  }

  Future<void> remove(Uri base, String what) async {
    final a = await http.delete(base.resolve(what));
    expect(a.statusCode, anyOf(200, 204), reason: 'the harness: $what');
  }

  /// What is wrong with a chat in which each has read all the other sent.
  Future<List<String>> wrongIn(
    _P d,
    _P b,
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

  /// Restarts [p] if its app is dead, and lets it look, a few times.
  Future<void> recover(List<_P> ps, {int rounds = 3}) async {
    for (var i = 0; i < rounds; i++) {
      for (final p in ps) {
        if (p.faults.dead) {
          await p.restart();
        }
        await finish(p.client!, times: 1);
      }
    }
  }

  const refusal = '{"resourceType":"OperationOutcome"}';

  Future<void> until(
    bool Function() done, {
    Duration limit = const Duration(seconds: 60),
  }) async {
    final w = Stopwatch()..start();
    while (!done() && w.elapsed < limit) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  bool commit(http.BaseRequest r) =>
      r.method == 'POST' &&
      (r.headers['If-None-Exist'] ?? '').contains(commitSystem);

  bool collects(http.BaseRequest r) =>
      r.method == 'GET' && r.url.queryParameters.containsKey('recipient');

  /// The server's clock, as fhir_db keeps it (`store_clock`, versionStamps),
  /// is [by] ahead of the real one: what it stores from now on is stamped one
  /// microsecond apart, as after its machine's clock was put back.
  Future<void> clockWasAhead(TestServer s, Duration by) => s.db.customStatement(
    'UPDATE store_clock SET last_stamp = '
    'max(last_stamp, ${DateTime.now().microsecondsSinceEpoch}) + '
    '${by.inMicroseconds}',
  );

  /// [names] each with a chat with [b], something said each way.
  Future<List<(_P, Conversation)>> chatsWith(
    _P b,
    List<String> names, {
    Uri? base,
  }) async {
    final all = <(_P, Conversation)>[];
    for (final n in names) {
      final p = phone('$n-phone', base: base);
      await p.start();
      final c = await p.client!.open(b.name);
      await p.client!.send(c, '$n one');
      await bothFinish(b, p, rounds: 2);
      all.add((p, c));
    }
    return all;
  }

  Future<List<String>> ticksMissing(_P p, Conversation c) async => [
    for (final m in p.client!.messages(c.id, limit: 2000))
      if (m.outgoing && m.ticks.isEmpty) '${p.name}: ${m.text} no tick',
  ];

  group('what waits is read 150 or so at a time', () {
    for (final part in [0, 1, 2, 3]) {
      test('B1 random, part $part: 200 to 420 wait for him from three people '
          'who change keys between, a fourth invites him on the way; pages '
          'odd; the link fails, his app is killed, answers are lost and more '
          'comes as he reads. All of it once, each chat in its order, no row '
          'ever told, every one ticked (the plan: "A crash loses no '
          'message")', () async {
        final bad = <String>[];
        for (var round = 0; round < 6; round++) {
          final rnd = Random(71000 + 100 * part + round);
          final s = await TestServer.start();
          servers.add(s);
          final f = await _Front.start(s.base);
          f.most = [null, 7, 50, 60][rnd.nextInt(4)];
          final b = phone('bob-phone', base: f.base, retry: quick)
            ..drainPage = [50, 200, 13][rnd.nextInt(3)];
          await b.start();
          final chats = await chatsWith(b, [
            'dana',
            'erin',
            'fay',
          ], base: f.base);
          await b.kill();
          b.got.clear();
          final want = <String, List<String>>{};
          Future<void> write(int i) async {
            final (p, c) = chats[rnd.nextInt(chats.length)];
            final t = '${p.name.split('-').first} $i';
            await p.client!.send(its(p, c), t);
            (want[p.name] ??= []).add(t);
          }

          final n = 200 + rnd.nextInt(220);
          final joins = rnd.nextInt(n);
          for (var i = 0; i < n; i++) {
            if (i == joins) {
              final g = phone('gus-phone', base: f.base);
              await g.start();
              chats.add((g, await g.client!.open(b.name)));
            }
            if (rnd.nextInt(40) == 0) {
              final (p, c) = chats[rnd.nextInt(chats.length)];
              await p.client!.refreshKeys(its(p, c));
            }
            await write(i);
          }
          var kills = 2;
          void trouble() {
            final odds = 8 + rnd.nextInt(40);
            b
              ..reply = (r) {
                if (kills > 0 && rnd.nextInt(150) == 0) {
                  kills--;
                  b.faults.dead = true;
                }
                return rnd.nextInt(odds) == 0
                    ? throw http.ClientException('down')
                    : null;
              }
              ..lose = (r) => rnd.nextInt(odds) == 0;
          }

          await b.start();
          for (var i = 0; i < 12; i++) {
            trouble();
            final reading = outcome(() => b.client!.collect());
            if (rnd.nextBool()) {
              await write(1000 + i);
            }
            await reading;
            if (rnd.nextInt(4) == 0) {
              final (_, c) = chats[rnd.nextInt(chats.length)];
              await outcome(() => b.client!.refreshKeys(its(b, c)));
            }
            if (b.faults.dead) {
              b
                ..reply = null
                ..lose = null;
              await b.restart();
            }
          }
          b
            ..reply = null
            ..lose = null;
          await finish(b.client!, times: 4);
          for (final (p, _) in chats) {
            await finish(p.client!, times: 2);
          }
          final wrong = <String>[
            if (b.told.isNotEmpty) 'told of rows ${b.told}',
            if (await b.client!.mailbox.pending() != 0) 'left on the server',
          ];
          for (final (p, c) in chats) {
            final who = p.name.split('-').first;
            final got = [
              for (final t in b.got)
                if (t.startsWith(who)) t,
            ];
            if (got.join(',') != (want[p.name] ?? []).join(',')) {
              wrong.add('$who wrote ${want[p.name]}\n he got $got');
            }
            if (rows(b.client!, c).isNotEmpty) {
              wrong.add('$who a row');
            }
            wrong.addAll(await ticksMissing(p, c));
          }
          if (wrong.isNotEmpty) {
            bad.add(
              'round $round ($n, page ${f.most}/${b.drainPage}): $wrong\n'
              '${told(b)}',
            );
          }
          await end([b, for (final (p, _) in chats) p]);
          await f.stop();
          await s.stop();
          servers.remove(s);
        }
        // ignore: avoid_print
        print('B1 $part: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(2).join('\n\n\n'));
      }, timeout: long);
    }

    for (final (by, pages) in [(50, 50), (200, 200), (50, 500)]) {
      test("B2 the server's clock was put back an hour, so 420 messages and "
          'two key changes among them are stamped a microsecond apart (fhir_db '
          'versionStamps), pages of $by, $pages at most a page: he reads all, '
          'once, in order, no row, and what comes after too', () async {
        final f = await _Front.start(server.base)
          ..most = by;
        final (d, b, c) = await pair(
          base: f.base,
          setUp: (d, b) => b.drainPage = pages,
        );
        await bothFinish(d, b, rounds: 1);
        await b.kill();
        await clockWasAhead(server, const Duration(hours: 1));
        for (var i = 0; i < 420; i++) {
          if (i == 130 || i == 310) {
            await d.client!.refreshKeys(its(d, c));
          }
          await d.client!.send(its(d, c), 'm$i');
        }
        await b.start();
        await finish(b.client!);
        expect(b.got.skip(1), [
          for (var i = 0; i < 420; i++) 'm$i',
        ], reason: told(b));
        await d.client!.send(its(d, c), 'after');
        await b.client!.send(its(b, c), 'back');
        await bothFinish(b, d);
        expect(b.got.last, 'after');
        expect(d.got, ['back']);
        expect(b.told, isEmpty);
        expect(await ticksMissing(d, c), isEmpty);
        await f.stop();
      }, timeout: long);
    }

    for (final cut in [false, true]) {
      test('B3 Gus invites him, then Erin writes 2 messages her invitation '
          'comes after (given again by a server put back; the plan, '
          'sixty-fourth, 5), 200 of Dana between'
          '${cut ? ', the link going once between, no delete taken' : ''}. '
          'He reads all, each once, no row told', () async {
        final f = await _Front.start(server.base);
        final b = phone('bob-phone', base: f.base, retry: quick);
        await b.start();
        final chats = await chatsWith(b, ['dana']);
        final (d, cd) = chats.single;
        await b.kill();
        b.got.clear();
        final g = phone('gus-phone');
        final e = phone('erin-phone');
        await g.start();
        await e.start();
        await g.client!.send(await g.client!.open(b.name), 'gus 0');
        final ce = await e.client!.open(b.name);
        final invitation = (await held(
          server.base,
          'Communication',
        )).where((r) => jsonEncode(r['category']).contains('welcome')).toList();
        final hers = invitation.firstWhere(
          (r) => jsonEncode(r['sender']).contains(e.client!.device),
        );
        await remove(server.base, 'Communication/${hers['id']}');
        await e.client!.send(ce, 'erin 0');
        await e.client!.send(ce, 'erin 1');
        for (var i = 0; i < 200; i++) {
          await d.client!.send(its(d, cd), 'dana $i');
        }
        await http.post(
          server.base.resolve('Communication'),
          headers: {'content-type': 'application/fhir+json'},
          body: jsonEncode(
            {...hers}
              ..remove('id')
              ..remove('meta'),
          ),
        );
        await e.client!.send(ce, 'erin 2');
        await b.start();
        if (cut) {
          var reads = 0;
          b.reply = (r) => r.method == 'DELETE'
              ? (507, refusal)
              : collects(r) && ++reads == 2
              ? throw http.ClientException('down')
              : null;
          await outcome(() => b.client!.collect());
          await settle(b.client!);
          await outcome(() => b.client!.collect());
          b.reply = null;
        }
        await finish(b.client!, times: 4);
        List<String> of(String who) => [
          for (final t in b.got)
            if (t.startsWith(who)) t,
        ];
        expect(b.told, isEmpty, reason: '${b.got.length} ${told(b)}');
        expect(of('erin').toSet(), {'erin 0', 'erin 1', 'erin 2'});
        expect(of('erin'), hasLength(3));
        expect(of('gus'), ['gus 0']);
        expect(of('dana'), [for (var i = 0; i < 200; i++) 'dana $i']);
        await f.stop();
      }, timeout: long);
    }

    test('B4 her chat is stuck at its first message (the server fails for '
        'her key change alone), 300 of hers and 300 of two others wait. The '
        'others are all read at once; she is, in order, once it answers '
        '(the plan, thirty-fifth: "the other conversations\' blobs are still '
        'read")', () async {
      final b = phone('bob-phone', retry: quick);
      await b.start();
      final chats = await chatsWith(b, ['dana', 'erin', 'fay']);
      await b.kill();
      b.got.clear();
      final (d, cd) = chats.first;
      await d.client!.refreshKeys(its(d, cd));
      for (var i = 0; i < 300; i++) {
        for (final (p, c) in chats) {
          await p.client!.send(
            its(p, c),
            '${p.name.split('-').first} $i',
          );
        }
      }
      await b.start();
      final her = base64Url.encode(cd.id);
      b.reply = (r) =>
          !collects(r) &&
              r.method == 'GET' &&
              (r.url.queryParameters['identifier'] ?? '').contains(
                commitSystem,
              ) &&
              (Uri.decodeFull('${r.url}').contains(her) ||
                  '${r.url}'.contains(conversationKey(cd.id)))
          ? (500, refusal)
          : null;
      await outcome(() => b.client!.collect());
      List<String> of(String who) => [
        for (final t in b.got)
          if (t.startsWith(who)) t,
      ];
      expect(of('dana'), isEmpty, reason: 'the harness');
      for (final who in ['erin', 'fay']) {
        expect(of(who), [for (var i = 0; i < 300; i++) '$who $i']);
      }
      b.reply = null;
      await finish(b.client!);
      expect(of('dana'), [for (var i = 0; i < 300; i++) 'dana $i']);
      expect(b.told, isEmpty);
    }, timeout: long);

    test('B5 three people write 360 in turn and he reads them in one go: he '
        'is told of them in the order they were written (the plan, '
        'sixty-seventh, 4: "what is written in several chats is told in '
        'order")', () async {
      final b = phone('bob-phone');
      await b.start();
      final chats = await chatsWith(b, ['dana', 'erin', 'fay']);
      await b.kill();
      b.got.clear();
      for (var i = 0; i < 360; i++) {
        final (p, c) = chats[i % 3];
        if (i % 100 == 99) {
          await p.client!.refreshKeys(its(p, c));
        }
        await p.client!.send(its(p, c), '$i');
      }
      await b.start();
      await finish(b.client!);
      // ignore: avoid_print
      print('B5 ${b.got.join(' ')}');
      expect(b.got, [for (var i = 0; i < 360; i++) '$i'], reason: told(b));
    }, timeout: long);

    for (final first in ['writes', 'changes his key', 'looks']) {
      test('B6 his key change landed with its answer lost and his app was '
          'killed; she wrote 170 before it and 170 after; Erin 200 between. '
          'Back, he $first first. All read once, in order, no row '
          '(the plan, D9)', () async {
        final b = phone('bob-phone', retry: quick);
        await b.start();
        final chats = await chatsWith(b, ['dana', 'erin']);
        final [(d, cd), (e, ce)] = chats;
        b.got.clear();
        for (var i = 0; i < 170; i++) {
          await d.client!.send(its(d, cd), 'dana $i');
        }
        b
          ..lose = commit
          ..reply = (r) =>
              collects(r) ? throw http.ClientException('down') : null;
        await outcome(() => b.client!.refreshKeys(its(b, cd)));
        await b.kill();
        b
          ..lose = null
          ..reply = null;
        for (var i = 0; i < 200; i++) {
          await e.client!.send(its(e, ce), 'erin $i');
        }
        for (var i = 170; i < 340; i++) {
          await d.client!.send(its(d, cd), 'dana $i');
        }
        await b.start();
        final o = await outcome(
          () => switch (first) {
            'writes' => b.client!.send(its(b, cd), 'b1'),
            'changes his key' => b.client!.refreshKeys(its(b, cd)),
            _ => b.client!.collect(),
          },
        );
        expect(o, isNot(isA<Exception>()), reason: '$o');
        await bothFinish(b, d);
        List<String> of(String who) => [
          for (final t in b.got)
            if (t.startsWith(who)) t,
        ];
        expect(of('dana'), [for (var i = 0; i < 340; i++) 'dana $i']);
        expect(of('erin'), [for (var i = 0; i < 200; i++) 'erin $i']);
        expect(b.told, isEmpty, reason: told(b));
        expect(
          await its(b, cd).epoch(),
          await its(d, cd).epoch(),
        );
      }, timeout: long);
    }
  });

  group('a key change the link will not carry', () {
    for (final part in [0, 1, 2, 3]) {
      test('H1 random, part $part: changes fail, land late, or land with the '
          'answer lost, on either phone or both, in two chats, while they '
          'write, ring, ask for a change, tap Start chat, lose a Device and '
          'start again. Then the link is good: the same in each chat once, no '
          'row, one epoch, every one ticked (D22; the plan, seventieth, '
          '2)', () async {
        final bad = <String>[];
        for (var round = 0; round < 16; round++) {
          final rnd = Random(71300 + 100 * part + round);
          final s = await TestServer.start();
          servers.add(s);
          final b = phone('bob-phone', base: s.base, retry: quick)
            ..keyMessages = 4;
          await b.start();
          final chats = await chatsWith(b, ['dana', 'erin'], base: s.base);
          final ps = [b, for (final (p, _) in chats) p];
          for (final p in ps.skip(1)) {
            p
              ..keyMessages = 5
              ..retry = quick;
            await p.restart();
          }
          final did = <String>[];
          final want = [<String>{}, <String>{}];
          final rang = [<String>{}, <String>{}];
          for (var i = 0; i < 60; i++) {
            final at = rnd.nextInt(2);
            final (p0, c) = chats[at];
            final p = rnd.nextBool() ? p0 : b;
            final other = identical(p, b) ? p0 : b;
            switch (rnd.nextInt(18)) {
              case < 8:
                final t = '${p.name[0]}$i';
                final o = await outcome(() => p.client!.send(its(p, c), t));
                did.add('$t ${o is Uint8List ? 'sent' : '$o'}');
                want[at].add(t);
              case 8 || 9:
                final k = rnd.nextInt(5);
                did.add('${p.name} changes $k');
                p
                  ..reply = null
                  ..lose = null
                  ..later = null;
                switch (k) {
                  case 0:
                    break;
                  case 1:
                    p.reply = (r) =>
                        commit(r) ? throw http.ClientException('cut') : null;
                  case 2:
                    p.later = commit;
                  case 3:
                    p.lose = commit;
                  case 4:
                    p.reply = (r) => commit(r) ? (500, refusal) : null;
                }
              case 10:
                did.add('${p.name} lands ${await p.land()}');
              case 11:
                final o = await outcome(
                  () => p.client!.refreshKeys(its(p, c)),
                );
                did.add('${p.name} key $o');
              case 12:
                await p.kill();
                await p.start();
                did.add('${p.name} starts');
              case 13:
                final o = await outcome(() => p.client!.open(other.name));
                did.add('${p.name} taps $o');
                if (o is MailboxError && '$o'.contains('no device named')) {
                  break;
                }
                if (o is! Conversation ||
                    conversationKey(o.id) != conversationKey(c.id)) {
                  bad.add('round $round tap $o');
                }
              case 14:
                final o = await outcome(
                  () => p.client!.sendCall(its(p, c), 'call $i'),
                );
                did.add('call $i $o');
                if (o == 'done') {
                  rang[at].add('${other.name} call $i');
                }
              case 15:
                if (rnd.nextInt(3) == 0) {
                  await dropDevice(s.base, p);
                  did.add('${p.name} Device gone');
                }
              default:
                await outcome(() => p.client!.collect());
                did.add('${p.name} looks');
            }
          }
          for (final p in ps) {
            p
              ..reply = null
              ..lose = null
              ..later = null;
          }
          if (rnd.nextBool()) {
            for (final p in ps) {
              await p.land();
            }
          }
          await until(
            () => chats.every(
              (x) =>
                  x.$1.client!.unsent(x.$2.id).isEmpty &&
                  b.client!.unsent(x.$2.id).isEmpty,
            ),
            limit: const Duration(seconds: 20),
          );
          await recover(ps, rounds: 4);
          for (final p in ps) {
            await p.land();
          }
          await recover(ps);
          final wrong = <String>[
            for (final p in ps)
              // A row may show until the copy sealed again is read (the
              // plan, forty-sixth, 8).
              if (p.told.isNotEmpty && p.told.last != 0)
                '${p.name} was told of rows ${p.told}',
          ];
          for (final (i, (p, c)) in chats.indexed) {
            final mine = said(p, c);
            final his = said(b, c);
            if (mine.toSet().length != mine.length ||
                his.toSet().length != his.length) {
              wrong.add('twice');
            }
            if (mine.toSet().difference(his.toSet()).isNotEmpty ||
                his.toSet().difference(mine.toSet()).isNotEmpty ||
                want[i].difference(his.toSet()).isNotEmpty) {
              wrong.add(
                '${p.name} ${want[i]}\n only hers '
                '${mine.toSet().difference(his.toSet())} only his '
                '${his.toSet().difference(mine.toSet())}',
              );
            }
            if (rows(p.client!, c).isNotEmpty ||
                rows(b.client!, c).isNotEmpty) {
              wrong.add('${p.name} a row');
            }
            final (x, y) = (await its(p, c).epoch(), await its(b, c).epoch());
            if (x != y) {
              wrong.add('${p.name} epochs $x $y');
            }
            final calls = {
              for (final t in p.calls) '${p.name} $t',
              for (final t in b.calls) '${b.name} $t',
            };
            if (rang[i].difference(calls).isNotEmpty) {
              wrong.add('never rang ${rang[i].difference(calls)}');
            }
            wrong
              ..addAll(await ticksMissing(p, c))
              ..addAll(await ticksMissing(b, c));
          }
          if (wrong.isNotEmpty) {
            bad.add(
              'round $round: $wrong\n${did.join('\n')}\n'
              '${ps.map((p) => '${p.name}: ${told(p)}').join('\n\n')}',
            );
          }
          await end(ps);
          await s.stop();
          servers.remove(s);
        }
        // ignore: avoid_print
        print('H1 $part: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(2).join('\n\n\n'));
      }, timeout: long);
    }

    test('H2 measured: a link that swallows what is larger than one packet '
        '(a black hole for path MTU discovery, RFC 2923 section 2.1), with no '
        'word of it. A change is due after 10 messages; he writes one each 5 '
        's for 5 minutes, and she writes too. Every message of his goes '
        'within one request timeout, and hers is read within one (ours; the '
        'plan, seventieth, 2: "the chat goes on in its epoch")', () async {
      // The app's own.
      const timeout = Duration(seconds: 30);
      final (d, b, c) = await pair(
        peerRetry: const Duration(seconds: 2),
        setUp: (d, b) => b
          ..keyMessages = 10
          ..requestTimeout = timeout,
      );
      await bothFinish(d, b, rounds: 1);
      b.hangs = (r) => (r.contentLength ?? 0) > 1500;
      final took = <int>[];
      final hers = <int>[];
      for (var i = 0; i < 40; i++) {
        final w = Stopwatch()..start();
        final o = await outcome(() => b.client!.send(its(b, c), 'b$i'));
        await until(() => b.client!.unsent(c.id).isEmpty);
        took.add(w.elapsedMilliseconds);
        w.reset();
        await d.client!.send(its(d, c), 'd$i');
        final n = b.got.length;
        unawaited(outcome(() => b.client!.collect()));
        await until(() => b.got.length > n);
        hers.add(w.elapsedMilliseconds);
        expect(o, isNotNull);
        await Future<void>.delayed(const Duration(seconds: 3));
      }
      // ignore: avoid_print
      print('H2 his went after ms $took\nhers read after ms $hers');
      b.hangs = null;
      await bothFinish(b, d);
      expect(d.got, [for (var i = 0; i < 40; i++) 'b$i']);
      expect(took.where((t) => t > timeout.inMilliseconds + 1000), isEmpty);
      expect(hers.where((t) => t > timeout.inMilliseconds + 1000), isEmpty);
    }, timeout: long);

    test('H3 his changes fail for long and hers go through: each of hers '
        'replaces his, he makes another, and both stay in step; once his go '
        'they do, and nothing of it is kept over a start (D22)', () async {
      final (d, b, c) = await pair(
        retry: quick,
        peerRetry: quick,
        setUp: (d, b) {
          b.keyMessages = 3;
          d.keyMessages = 4;
        },
      );
      b.reply = (r) => commit(r) ? throw http.ClientException('cut') : null;
      for (var i = 0; i < 40; i++) {
        await b.client!.send(its(b, c), 'b$i');
        await d.client!.send(its(d, c), 'd$i');
        if (i % 10 == 9) {
          final was = b.reply;
          await b.restart();
          b.reply = was;
        }
        await outcome(() => b.client!.collect());
      }
      final during = await its(b, c).epoch();
      b.reply = null;
      for (var i = 40; i < 50; i++) {
        await b.client!.send(its(b, c), 'b$i');
        await outcome(() => b.client!.collect());
        await b.client!.keyChangesSettled;
      }
      await bothFinish(b, d);
      // ignore: avoid_print
      print('H3 epoch $during then ${await its(b, c).epoch()}');
      expect(during, greaterThan(BigInt.from(5)));
      expect(await wrongIn(d, b, c, {}), isEmpty, reason: told(b));
      expect(d.got, [for (var i = 0; i < 50; i++) 'b$i']);
    }, timeout: long);

    test('H4 his change is held for long, his tries far apart, and then the '
        'server is put back to before his last change, which he gives back, '
        'or she joins again. With the link good he writes, and it goes at '
        'once: no wait left from the old change (ours: 5 s, the app retry '
        'being 2 s)', () async {
      final (d, b, c) = await pair(
        peerRetry: const Duration(seconds: 2),
        setUp: (d, b) => b.keyMessages = 3,
      );
      b.reply = (r) => commit(r) ? throw http.ClientException('cut') : null;
      for (var i = 0; i < 10; i++) {
        await outcome(() => b.client!.send(its(b, c), 'b$i'));
        await Future<void>.delayed(const Duration(milliseconds: 1500));
      }
      b.reply = null;
      final w = Stopwatch()..start();
      await b.client!.send(its(b, c), 'last');
      expect(w.elapsed, lessThan(const Duration(seconds: 5)));
      await outcome(() => b.client!.refreshKeys(its(b, c)));
      await bothFinish(b, d);
      expect(await wrongIn(d, b, c, {'last'}), isEmpty);
      expect(await its(b, c).epoch(), greaterThan(BigInt.one));
    }, timeout: long);
  });

  group('registering on a server that takes no writes', () {
    for (final (what, mine, other) in [
      ('holds his Device', 1, 0),
      ('holds two of his, made by a merge', 2, 0),
      ('holds his and an older one of his name with another key', 1, 1),
      ('no longer holds his', 0, 0),
      ('holds only one of his name with another key', 0, 1),
    ]) {
      test('G1 it $what, and his app starts; 10 s on there is room. He is '
          'never the other Device (the plan, "One chat for two phones"), reads '
          'what each of his was sent, once, and is read', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await bothFinish(d, b, rounds: 1);
        await b.kill();
        Future<String> copy({bool other = false}) async {
          final his = (await held(server.base, 'Device')).firstWhere(
            (r) => jsonEncode(r).contains('"${b.name}"'),
          );
          final body = {...his}
            ..remove('id')
            ..remove('meta');
          if (other) {
            body['identifier'] = [
              (his['identifier']! as List).first,
              {
                ...(his['identifier']! as List).last as Map<String, Object?>,
                'value': base64Url.encode(List.filled(32, 7)),
              },
            ];
          }
          final a = await http.post(
            server.base.resolve('Device'),
            headers: {'content-type': 'application/fhir+json'},
            body: jsonEncode(body),
          );
          expect(a.statusCode, 201, reason: 'the harness');
          return (jsonDecode(a.body) as Map)['id']! as String;
        }

        final was = b.client!.device;
        await d.client!.send(its(d, c), 'd1');
        String? foreign;
        if (other > 0) {
          foreign = await copy(other: true);
        }
        if (mine == 2) {
          await copy();
        }
        if (mine == 0) {
          await remove(server.base, 'Device/$was');
        }
        b.reply = (r) => r.method == 'GET' ? null : (507, refusal);
        await b.start();
        await outcome(() => b.client!.listen());
        await outcome(() => b.client!.collect());
        await outcome(() => b.client!.send(its(b, c), 'b1'));
        if (mine > 0) {
          await until(
            () => b.got.contains('d1'),
            limit: const Duration(seconds: 10),
          );
          expect(b.got, ['one', 'd1'], reason: told(b));
          expect(b.client!.device, isNot(foreign));
        }
        await Future<void>.delayed(const Duration(seconds: 5));
        b.reply = null;
        if (foreign != null && mine == 0) {
          // His own name is another's now: what may come of it is the
          // roster's (F26). Only that he is not that one.
          final id = await outcome(() async => b.client!.device);
          expect(id, isNot(foreign));
          return;
        }
        await until(
          () =>
              d.client!.unsent(c.id).isEmpty && b.client!.unsent(c.id).isEmpty,
        );
        await bothFinish(b, d);
        await d.client!.send(its(d, c), 'd2');
        await bothFinish(b, d);
        expect(d.got, ['b1'], reason: told(b));
        expect(b.got, ['one', 'd1', 'd2'], reason: told(b));
        expect(await wrongIn(d, b, c, {}), isEmpty);
      });
    }
  });

  group('ordinary use', () {
    test('O1 300 wait for him on a link that carries a message and not the '
        'report of 300 ticks (1500 bytes a request; the plan, '
        'seventieth, 2, has one that takes 1,080 and not 2,114). Within a '
        'minute of reading them '
        'he has told her of some: a report refused for its size goes in '
        'parts (fiftieth, L1)', () async {
      final (d, b, c) = await pair(peerRetry: quick);
      await bothFinish(d, b, rounds: 1);
      for (var i = 0; i < 300; i++) {
        await d.client!.send(its(d, c), 'm$i');
      }
      b.reply = (r) => (r.contentLength ?? 0) > 1500
          ? throw http.ClientException('cut')
          : null;
      await finish(b.client!, times: 1);
      expect(b.got, hasLength(301));
      for (var i = 0; i < 30; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        await outcome(() => b.client!.collect());
      }
      await finish(d.client!);
      final without = (await ticksMissing(d, c)).length;
      // ignore: avoid_print
      print('O1 $without of 300 with no tick, ${b.client!.ticksWaiting} wait');
      b.reply = null;
      await bothFinish(b, d);
      expect(await ticksMissing(d, c), isEmpty);
      expect(without, lessThan(300));
    }, timeout: long);

    test('O1b the same with 60, and then she writes one a second and he reads '
        'each: these are ticked though the report of the 60 does not go '
        '(D22: ticks say what arrived)', () async {
      final (d, b, c) = await pair(peerRetry: quick);
      await bothFinish(d, b, rounds: 1);
      for (var i = 0; i < 60; i++) {
        await d.client!.send(its(d, c), 'm$i');
      }
      b.reply = (r) => (r.contentLength ?? 0) > 1500
          ? throw http.ClientException('cut')
          : null;
      await finish(b.client!, times: 1);
      expect(b.got, hasLength(61));
      for (var i = 0; i < 20; i++) {
        await d.client!.send(its(d, c), 'n$i');
        await Future<void>.delayed(const Duration(seconds: 1));
        await outcome(() => b.client!.collect());
      }
      expect(b.got, hasLength(81), reason: 'the harness');
      await finish(d.client!);
      final without = await ticksMissing(d, c);
      // ignore: avoid_print
      print('O1b ${without.length} of 80 with no tick');
      b.reply = null;
      await bothFinish(b, d);
      expect(await ticksMissing(d, c), isEmpty);
      expect(without.where((t) => t.contains(' n')), isEmpty);
    }, timeout: long);

    test('O2 a week of two people: bursts, days with the app shut, each '
        'marking as seen, changing keys by age, on a server whose clock moves '
        'on; 10 days kept. What is not yet due is there once on both, what is '
        'due on neither, no row, and nothing waits on the server (the plan, '
        '"When a message is due")', () async {
      for (var round = 0; round < 4; round++) {
        final rnd = Random(71700 + round);
        final s = await TestServer.start();
        servers.add(s);
        final f = await _Front.start(s.base)
          ..timed = true;
        final (d, b, c) = await pair(
          base: f.base,
          front: f,
          retry: quick,
          peerRetry: quick,
        );
        final did = <String>[];
        final logged = [0, 0];
        void note(String what) {
          did.add('$what ${f.ahead}');
          for (final (i, p) in [d, b].indexed) {
            did.addAll([
              for (final e in p.log.skip(logged[i])) '   ${p.name} $e',
            ]);
            logged[i] = p.log.length;
          }
        }

        final at = <String, Duration>{'one': Duration.zero};
        for (var h = 0; h < 120; h++) {
          f.ahead += Duration(minutes: 30 + rnd.nextInt(360));
          final p = rnd.nextBool() ? d : b;
          note('step $h ${p.name}');
          switch (rnd.nextInt(6)) {
            case 0 || 1 || 2:
              for (var i = 0; i < 1 + rnd.nextInt(5); i++) {
                final t = '${p.name[0]}$h.$i';
                await p.client!.send(its(p, c), t);
                at[t] = f.ahead;
              }
            case 3:
              await p.restart();
            case 4:
              await p.client!.collect();
              await outcome(
                () => p.client!.markSeen(its(p, c), [
                  for (final m in p.client!.messages(c.id, limit: 100))
                    if (!m.outgoing && m.unreadable == 0) m.id,
                ]),
              );
            default:
              await p.client!.collect();
          }
        }
        await bothFinish(d, b);
        for (final p in [d, b]) {
          await p.client!.wake();
        }
        await bothFinish(d, b, rounds: 2);
        final due = {
          for (final MapEntry(:key, :value) in at.entries)
            if (f.ahead - value < const Duration(days: 9, hours: 22)) key,
        };
        final gone = {
          for (final MapEntry(:key, :value) in at.entries)
            if (f.ahead - value > const Duration(days: 10, hours: 2)) key,
        };
        for (final p in [d, b]) {
          final here = said(p, c);
          expect(here.toSet().length, here.length, reason: '$round twice');
          expect(due.difference(here.toSet()), isEmpty, reason: told(p));
          expect(gone.intersection(here.toSet()), isEmpty, reason: '$round');
          // A row may show until the copy sealed again is read (the plan,
          // forty-sixth, 8); none is left.
          expect(rows(p.client!, c), isEmpty, reason: did.join('\n'));
          expect(p.got.toSet().length, p.got.length);
          expect(await p.client!.mailbox.pending(), 0);
        }
        expect(await its(d, c).epoch(), await its(b, c).epoch());
        await end([d, b]);
        await f.stop();
        await s.stop();
        servers.remove(s);
      }
    }, timeout: long);

    test('O3 he writes 40 as fast as he can type while his link comes and goes '
        'every second or so and she answers each. Both read all, each '
        'once, and both show them alike (D22; a new one may overtake one not '
        'yet sent, the plan, forty-fourth)', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      await d.client!.listen();
      await outcome(() => b.client!.listen());
      final rnd = Random(7);
      var up = true;
      b.reply = (r) => up ? null : throw http.ClientException('down');
      final flap = Timer.periodic(
        const Duration(milliseconds: 700),
        (_) => up = rnd.nextBool(),
      );
      d.client!.incoming.listen((m) {
        unawaited(outcome(() => d.client!.send(its(d, c), 're ${m.text}')));
      });
      for (var i = 0; i < 40; i++) {
        unawaited(outcome(() => b.client!.send(its(b, c), 'b$i')));
        await Future<void>.delayed(
          Duration(milliseconds: 50 + rnd.nextInt(200)),
        );
      }
      flap.cancel();
      up = true;
      await until(() => d.got.length >= 40);
      await bothFinish(d, b, rounds: 4);
      expect(d.got.toSet(), {for (var i = 0; i < 40; i++) 'b$i'});
      expect(b.got.skip(1).toSet(), {for (var i = 0; i < 40; i++) 're b$i'});
      expect((d.got.length, b.got.length), (40, 41));
      expect(await wrongIn(d, b, c, {}), isEmpty, reason: told(b));
      expect(said(d, c), said(b, c));
    }, timeout: long);
  });
}
