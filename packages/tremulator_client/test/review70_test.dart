// Seventieth fresh review of F01 step 3 (2027-01-02, against r69-fixes): new
// tests of a message tried again, a server whose disk is full and refuses
// deletes too, one that will not let a phone write, links that take only
// small requests, and wrong phone clocks together with these. The harness
// classes are review 37's, 47's and 50's, imported; _Front and the helpers
// are review 69's, which keeps them to itself.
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
    tmp = Directory.systemTemp.createTempSync('review70');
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

  bool posts(http.BaseRequest r, Label l) =>
      r is http.Request && r.method == 'POST' && r.body.contains('"${l.code}"');
  Future<void> until(
    bool Function() done, {
    Duration limit = const Duration(seconds: 60),
  }) async {
    final w = Stopwatch()..start();
    while (!done() && w.elapsed < limit) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  // fhirant refuses every write with 507 when its disk runs low, a DELETE of
  // a resource among them: its storage_floor.dart, storageNeedOf ('DELETE' is
  // StorageNeed.record), read at the commit tremulator_test_server pins.
  (int, String)? diskFull(http.BaseRequest r) =>
      r.method == 'GET' ? null : (507, refusal);

  group('a message tried again (Client._tried)', () {
    for (final part in [0, 1, 2, 3]) {
      test('T1 random, part $part: posts fail, land with the answer lost or '
          'are answered 507, reads fail, either changes keys, loses its Device '
          'on the server, is killed or gives a message up, with several '
          'waiting. Then the link is good: each has the same once, no row, '
          'nothing unsent, one epoch (the plan: a message "stays there, shown '
          'as not sent, until the server has taken it")', () async {
        final bad = <String>[];
        for (var round = 0; round < 25; round++) {
          final rnd = Random(70100 + 100 * part + round);
          final s = await TestServer.start();
          servers.add(s);
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          final did = <String>[];
          final want = <String>{'one'};
          void mood(_P p) {
            final k = rnd.nextInt(7);
            did.add('${p.name} mood $k');
            bool post(http.BaseRequest r) => r.method == 'POST';
            p
              ..reply = null
              ..lose = null;
            switch (k) {
              case 0 || 1:
                break;
              case 2:
                p.lose = post;
              case 3:
                p.reply = (r) => post(r) ? (507, refusal) : null;
              case 4:
                p.reply = (r) =>
                    post(r) ? throw http.ClientException('down') : null;
              case 5:
                p.lose = (r) => post(r) && rnd.nextBool();
              case 6:
                p.reply = (r) => rnd.nextInt(4) == 0
                    ? throw http.ClientException('down')
                    : null;
            }
          }

          for (var i = 0; i < 35; i++) {
            final p = rnd.nextBool() ? d : b;
            switch (rnd.nextInt(12)) {
              case 0 || 1 || 2 || 3:
                final t = '${p.name[0]}$i';
                final o = await outcome(() => p.client!.send(its(p, c), t));
                did.add('$t ${o is Uint8List ? 'sent' : '$o'}');
                if (o is Uint8List ||
                    p.client!.unsent(c.id).any((m) => m.text == t)) {
                  want.add(t);
                }
              case 4 || 5:
                mood(p);
              case 6:
                final o = await outcome(
                  () => p.client!.refreshKeys(its(p, c)),
                );
                did.add('${p.name} key $o');
              case 7:
                await p.kill();
                final o = await outcome(p.start);
                did.add('${p.name} starts ${o is Client}');
              case 8:
                if (rnd.nextInt(3) == 0) {
                  await dropDevice(s.base, p);
                  did.add('${p.name} Device gone');
                }
              case 9:
                final u = p.client!.unsent(c.id);
                if (u.isNotEmpty) {
                  final m = u[rnd.nextInt(u.length)];
                  final o = await outcome(() => p.client!.discard(m));
                  did.add('gives up ${m.text} $o');
                  if (o == true) {
                    want.remove(m.text);
                  }
                }
              case 10:
                await Future<void>.delayed(const Duration(milliseconds: 500));
              default:
                await outcome(() => p.client!.collect());
                did.add('${p.name} looks');
            }
          }
          for (final p in [d, b]) {
            p
              ..reply = null
              ..lose = null;
          }
          await until(
            () =>
                d.client!.unsent(c.id).isEmpty &&
                b.client!.unsent(c.id).isEmpty,
            limit: const Duration(seconds: 20),
          );
          await recover([d, b], rounds: 4);
          final wrong = await wrongIn(d, b, c, want);
          for (final p in [d, b]) {
            for (final m in p.client!.messages(c.id, limit: 500)) {
              if (m.outgoing && m.ticks.isEmpty) {
                wrong.add('${m.text} no tick');
              }
            }
          }
          if (wrong.isNotEmpty) {
            bad.add(
              'round $round: $wrong\n${did.join('\n')}\n${told(d)}\n\n'
              '${told(b)}',
            );
          }
          await end([d, b]);
          await s.stop();
          servers.remove(s);
        }
        // ignore: avoid_print
        print('T1 $part: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }, timeout: long);
    }

    for (final between in [
      'nothing',
      'she changes her key',
      'he changes his key',
      'her Device is made again',
      'his Device is made again',
      'his app is killed',
      'ten days less an hour pass',
    ]) {
      test('T2 his first copy landed with its answer lost, she read and '
          'deleted it, another waits behind it, and then $between. Each is '
          'read once, in order, no row, and ticked (D9; the plan: "A crash '
          'loses no message")', () async {
        final f = await _Front.start(server.base)
          ..timed = true;
        final (d, b, c) = await pair(base: f.base, front: f);
        await bothFinish(d, b, rounds: 1);
        b.lose = (r) => posts(r, Label.message);
        expect(
          await outcome(() => b.client!.send(its(b, c), 'b1')),
          isA<MailboxError>(),
        );
        b
          ..lose = null
          ..reply = (r) => posts(r, Label.message) ? (507, refusal) : null;
        await outcome(() => b.client!.send(its(b, c), 'b2'));
        await outcome(() => b.client!.collect());
        await settle(b.client!);
        await finish(d.client!, times: 1);
        expect(d.got, ['b1'], reason: 'the harness');
        switch (between) {
          case 'she changes her key':
            await d.client!.refreshKeys(its(d, c));
          case 'he changes his key':
            await b.client!.refreshKeys(its(b, c));
          case 'her Device is made again':
            await remove(server.base, 'Device/${d.client!.device}');
            await finish(d.client!, times: 2);
          case 'his Device is made again':
            await remove(server.base, 'Device/${b.client!.device}');
            await finish(b.client!, times: 2);
          case 'his app is killed':
            final was = b.reply;
            await b.kill();
            b.reply = was;
            await b.start();
          case 'ten days less an hour pass':
            f.ahead = const Duration(days: 9, hours: 23);
            await d.client!.wake();
            await b.client!.wake();
        }
        await finish(b.client!, times: 1);
        b.reply = null;
        await bothFinish(b, d);
        expect(d.got, ['b1', 'b2'], reason: '${told(d)}\n\n${told(b)}');
        expect(said(d, c).take(2), ['b2', 'b1']);
        expect(said(b, c).take(2), ['b2', 'b1']);
        expect(rows(d.client!, c), isEmpty);
        expect(b.client!.unsent(c.id), isEmpty);
        for (final m in b.client!.messages(c.id)) {
          if (m.outgoing) {
            expect(m.ticks, isNotEmpty, reason: m.text);
          }
        }
        await f.stop();
      });
    }
  });

  group('the disk of the server is full, and it refuses deletes too', () {
    for (final part in [0, 1, 2]) {
      test('F1 random, part $part: three people tap, write, mark as seen, '
          'change keys, start again through it. Then there is room: one chat '
          'for each two, the same in it once, no row, nothing unsent (the '
          'plan: a message "stays there, shown as not sent, until the server '
          'has taken it"; RFC 4918 section 11.5, as fhirant quotes it: '
          '"considered to be temporary")', () async {
        final bad = <String>[];
        for (var round = 0; round < 20; round++) {
          final rnd = Random(70300 + 100 * part + round);
          final s = await TestServer.start();
          servers.add(s);
          final ps = [
            for (final n in ['alice', 'bob', 'carol'])
              phone('$n-phone', base: s.base, retry: quick)
                ..inviteWait = const Duration(seconds: 1),
          ];
          for (final p in ps) {
            await p.start();
          }
          var full = false;
          final did = <String>[];
          final want = <String, Set<String>>{};
          final from = 2 + rnd.nextInt(8);
          for (var i = 0; i < 30; i++) {
            if (i == from || i == from + 12) {
              full = !full;
              did.add(full ? 'FULL' : 'ROOM');
              for (final p in ps) {
                p.reply = full ? diskFull : null;
              }
            }
            final at = rnd.nextInt(3);
            final p = ps[at];
            final q = ps[(at + 1 + rnd.nextInt(2)) % 3];
            final two = ([p.name, q.name]..sort()).join(' ');
            switch (rnd.nextInt(9)) {
              case 0 || 1 || 2 || 3:
                final t = '${p.name[0]}${q.name[0]}$i';
                final o = await outcome(() async {
                  final c = await p.client!.open(q.name);
                  final o = await outcome(() => p.client!.send(c, t));
                  if (o is Uint8List ||
                      p.client!.unsent(c.id).any((m) => m.text == t)) {
                    (want[two] ??= {}).add(t);
                  }
                  return o;
                });
                did.add('$t ${o is Uint8List ? 'sent' : '$o'}');
              case 4:
                final o = await outcome(() async {
                  final c = await p.client!.open(q.name);
                  await p.client!.refreshKeys(c);
                  return 'done';
                });
                did.add('${p.name} key $o');
              case 5:
                await p.kill();
                final o = await outcome(p.start);
                did.add('${p.name} starts ${o is Client}');
              case 6:
                await outcome(() async {
                  final c = await p.client!.open(q.name);
                  await p.client!.markSeen(c, [
                    for (final m in p.client!.messages(c.id))
                      if (!m.outgoing && m.unreadable == 0) m.id,
                  ]);
                  return 'done';
                });
                did.add('${p.name} sees ${q.name}');
              default:
                await outcome(() => p.client!.collect());
                did.add('${p.name} looks');
            }
          }
          for (final p in ps) {
            p.reply = null;
          }
          await recover(ps, rounds: 4);
          final wrong = <String>[];
          for (final (i, j) in [(0, 1), (0, 2), (1, 2)]) {
            final (p, q) = (ps[i], ps[j]);
            final pq = await outcome(() => p.client!.open(q.name));
            final qp = await outcome(() => q.client!.open(p.name));
            if (pq is! Conversation ||
                qp is! Conversation ||
                conversationKey(pq.id) != conversationKey(qp.id)) {
              wrong.add('${p.name} ${q.name}: $pq $qp');
              continue;
            }
            await outcome(() => p.client!.send(pq, 'z$i$j'));
            await outcome(() => q.client!.send(qp, 'z$j$i'));
            await bothFinish(p, q);
            wrong.addAll([
              for (final w in await wrongIn(p, q, pq, {
                ...?want['${p.name} ${q.name}'],
                'z$i$j',
                'z$j$i',
              }))
                '${p.name} ${q.name}: $w',
            ]);
          }
          for (final p in ps) {
            final left = await p.client!.mailbox.pending();
            if (left != 0) {
              wrong.add('${p.name} leaves $left on the server');
            }
            final stock = await p.client!.mailbox.keyPackagesHeld();
            if (stock < 3 || stock > 10) {
              wrong.add('${p.name} has $stock key packages out');
            }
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
        print('F1 $part: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }, timeout: long);
    }

    test('F2 it filled while 130 messages waited, more than two pages of 50. '
        'He reads each once, in order; once there is room nothing of his is '
        'left there (D8) and she sees each delivered (D9)', () async {
      final (d, b, c) = await pair();
      await bothFinish(d, b, rounds: 1);
      await b.kill();
      b.drainPage = 50;
      await b.start();
      for (var i = 0; i < 130; i++) {
        await d.client!.send(its(d, c), 'm$i');
      }
      b.reply = diskFull;
      await finish(b.client!);
      final all = [for (var i = 0; i < 130; i++) 'm$i'];
      expect(b.got.skip(1), all, reason: told(b));
      await b.restart();
      await finish(b.client!);
      b.reply = null;
      await bothFinish(b, d);
      expect(b.got.skip(1), all);
      expect(rows(b.client!, c), isEmpty);
      expect(await b.client!.mailbox.pending(), 0);
      for (final m in d.client!.messages(c.id, limit: 500)) {
        expect(m.ticks, isNotEmpty, reason: m.text);
      }
    }, timeout: long);

    for (final days in [9, 12, 21, 45]) {
      test(
        'F3 for $days days, his phone reading on each. What he read is told '
        'once, what is past its 10 days is not shown again, no row, and '
        'nothing of his is left there after (the plan, "Deleting")',
        () async {
          final f = await _Front.start(server.base)
            ..timed = true;
          final (d, b, c) = await pair(base: f.base, front: f);
          for (var i = 0; i < 3; i++) {
            await d.client!.send(its(d, c), 'm$i');
          }
          b.reply = diskFull;
          d.reply = diskFull;
          for (var day = 0; day < days; day++) {
            f.ahead += const Duration(days: 1);
            for (final p in [b, d]) {
              await outcome(() => p.client!.wake());
              await finish(p.client!, times: 1);
            }
            if (day % 4 == 3) {
              await b.restart();
              await finish(b.client!, times: 1);
            }
          }
          d.reply = null;
          b.reply = null;
          await bothFinish(b, d);
          await outcome(() => d.client!.send(its(d, c), 'after'));
          await outcome(() => b.client!.send(its(b, c), 'back'));
          await bothFinish(b, d);
          expect(b.got, ['one', 'm0', 'm1', 'm2', 'after'], reason: told(b));
          expect(d.got, ['back'], reason: told(d));
          expect(b.told, isEmpty, reason: told(b));
          expect(rows(b.client!, c), isEmpty);
          expect(
            said(b, c),
            days < 10 ? hasLength(6) : ['back', 'after'],
            reason: told(b),
          );
          expect(await b.client!.mailbox.pending(), 0);
          await f.stop();
        },
        timeout: long,
      );
    }

    test('F4 measured: two people took a key package of hers, then it filled, '
        'and she looks 300 times. Once there is room she has her stock, and '
        'new people reach her (the plan, sixtieth, 4, rules one key made for '
        'each such try)', () async {
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone');
      final e = phone('erin-phone');
      for (final p in [d, b, e]) {
        await p.start();
      }
      await b.client!.open(d.name);
      await e.client!.open(d.name);
      d.reply = diskFull;
      await finish(d.client!, times: 1);
      final before = d.packagesMade;
      for (var i = 0; i < 300; i++) {
        await outcome(() => d.client!.collect());
        await d.client!.lookSettled;
      }
      final made = d.packagesMade - before;
      d.reply = null;
      await finish(d.client!);
      final stock = await d.client!.mailbox.keyPackagesHeld();
      // ignore: avoid_print
      print('F4 $made made in 300 looks, $stock there after');
      expect(stock, inInclusiveRange(5, 8));
      final g = phone('gus-phone');
      await g.start();
      final c = await g.client!.open(d.name);
      await g.client!.send(c, 'hello');
      await finish(d.client!);
      expect(d.got, ['hello']);
    }, timeout: long);

    for (final (what, status) in [
      ('its disk is full (507)', 507),
      ('it lets her read and not write (403)', 403),
    ]) {
      test(
        'F5 $what, and her app starts again. The server still has her '
        'Device and a message for her, and answers every read: she reads '
        'it (fhirant, storage_floor.dart: "Reading, searching and '
        r'$export go on working"; the plan, fifty-ninth, K1: a server that '
        'answers and will not take her key packages stops nothing else)',
        () async {
          final (d, b, c) = await pair(retry: quick);
          await bothFinish(d, b, rounds: 1);
          await d.kill();
          await b.client!.send(its(b, c), 'early');
          d.reply = (r) => r.method == 'GET' ? null : (status, refusal);
          await d.start();
          await outcome(() => d.client!.collect());
          await outcome(() => d.client!.listen());
          await until(
            () => d.got.isNotEmpty,
            limit: const Duration(seconds: 15),
          );
          expect(d.got, ['early'], reason: told(d));
        },
      );
    }

    test('F7 her app starts while it is full. She taps Bob: their chat is '
        'given with what was in it, and what she writes stays as not sent; '
        'she starts again, and with room it goes, once (the plan, '
        'sixty-fifth, O1: "the chat is here all the same"; a message "stays '
        'there, shown as not sent, until the server has taken it")', () async {
      final (d, b, c) = await pair(retry: quick);
      await bothFinish(d, b, rounds: 1);
      await d.kill();
      d.reply = diskFull;
      await d.start();
      for (var i = 0; i < 2; i++) {
        final o = await outcome(() => d.client!.open(b.name));
        expect(o, isA<Conversation>(), reason: told(d));
        expect(conversationKey((o as Conversation).id), conversationKey(c.id));
        await outcome(() => d.client!.send(o, 'd$i'));
        expect(
          d.client!.unsent(c.id).map((m) => m.text),
          [for (var j = 0; j <= i; j++) 'd$j'],
        );
        await d.restart();
      }
      d.reply = null;
      await until(() => d.client!.unsent(c.id).isEmpty);
      await bothFinish(b, d);
      expect(await wrongIn(d, b, c, {'one', 'd0', 'd1'}), isEmpty);
      expect(b.got, ['one', 'd0', 'd1'], reason: told(d));
    });

    test('F6 her app starts while it is full, and it is so for 15 s. With room '
        'again, all comes by itself, the app asking for nothing: what waited, '
        'and then a new message by its wake-up (the plan, forty-seventh, 5: '
        'listen is tried again)', () async {
      final (d, b, c) = await pair(retry: quick);
      await bothFinish(d, b, rounds: 1);
      await d.kill();
      await b.client!.send(its(b, c), 'early');
      d.reply = diskFull;
      await d.start();
      final l = await outcome(() => d.client!.listen());
      await Future<void>.delayed(const Duration(seconds: 15));
      d.reply = null;
      await until(
        () => d.got.contains('early'),
        limit: const Duration(seconds: 10),
      );
      await Future<void>.delayed(const Duration(seconds: 2));
      await b.client!.send(its(b, c), 'late');
      await until(
        () => d.got.contains('late'),
        limit: const Duration(seconds: 5),
      );
      expect(d.got, ['early', 'late'], reason: '$l ${told(d)}');
      expect(await held(server.base, 'Subscription'), hasLength(1));
    });
  });

  group('the server will not let him write for days', () {
    for (final (what, status) in [
      ('refuses his token (401)', 401),
      ('forbids it (403)', 403),
      ('is overloaded (429)', 429),
      ('hides it (404)', 404),
    ]) {
      test('D1 it $what for his posts alone. He reads on, and what he wrote '
          'stays as not sent; let in again, all of it goes, once, in order; '
          'what it cost is bounded (the plan: it "stays there, shown as not '
          'sent, until the server has taken it")', () async {
        final (d, b, c) = await pair(peerRetry: quick);
        await bothFinish(d, b, rounds: 1);
        await outcome(() => b.client!.listen());
        b.reply = (r) => r.method == 'POST' ? (status, refusal) : null;
        for (var i = 0; i < 5; i++) {
          await outcome(() => b.client!.send(its(b, c), 'b$i'));
        }
        final asked = b.asked;
        for (var i = 0; i < 20; i++) {
          await d.client!.send(its(d, c), 'd$i');
          await outcome(() => b.client!.collect());
          await outcome(() => b.client!.resume());
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
        final cost = b.asked - asked;
        // ignore: avoid_print
        print('D1 $status: $cost requests, ${b.packagesMade} packages');
        expect(b.got.skip(1), [for (var i = 0; i < 20; i++) 'd$i']);
        expect(b.client!.unsent(c.id).map((m) => m.text), [
          for (var i = 0; i < 5; i++) 'b$i',
        ]);
        b.reply = null;
        await outcome(() => b.client!.resume());
        await until(() => b.client!.unsent(c.id).isEmpty);
        await bothFinish(b, d);
        expect(d.got, [for (var i = 0; i < 5; i++) 'b$i'], reason: told(b));
        expect(rows(d.client!, c), isEmpty);
        expect(rows(b.client!, c), isEmpty);
        for (final m in d.client!.messages(c.id)) {
          if (m.outgoing) {
            expect(m.ticks, isNotEmpty, reason: m.text);
          }
        }
      });
    }

    test('D2 his sign-in fails (the token source throws, then gives an old '
        'token) for a long time and he starts again within it. Signed in, all '
        'is as if it had not been', () async {
      var mode = 0;
      final (d, b, c) = await pair(
        peerRetry: quick,
        setUp: (d, b) => b
          ..tokens = ({required fresh}) async {
            if (mode == 1) {
              throw const SocketException('no sign-in server');
            }
            return mode == 2 ? 'old' : 'good';
          }
          ..reply = (r) => r.headers['authorization'] == 'Bearer old'
              ? (401, refusal)
              : null,
      );
      await bothFinish(d, b, rounds: 1);
      for (final m in [1, 2, 1]) {
        mode = m;
        await outcome(() => b.client!.send(its(b, c), 'b$m${b.log.length}'));
        await d.client!.send(its(d, c), 'd$m${b.log.length}');
        await outcome(() => b.client!.collect());
        await b.kill();
        await outcome(b.start);
        final before = b.asked;
        await Future<void>.delayed(const Duration(seconds: 3));
        // Nothing hammers a server that has said no.
        expect(b.asked - before, lessThan(60));
      }
      final want = [
        for (final m in b.client!.unsent(c.id)) m.text,
      ];
      expect(want, hasLength(3));
      mode = 0;
      await outcome(() => b.client!.resume());
      await until(() => b.client!.unsent(c.id).isEmpty);
      await bothFinish(b, d);
      expect(d.got, want, reason: told(b));
      expect(b.got, hasLength(4));
      expect(await wrongIn(d, b, c, {...want}), isEmpty);
    });
  });

  group('a link that takes only small requests', () {
    for (final drop in [true, false]) {
      final how = drop
          ? 'drops what is larger'
          : 'lands what is larger and its answer is lost';
      test(
        'S1 it $how. A long message waits; he gives it up, and the short '
        'ones after it go, and another chat never waited (the plan, '
        'forty-eighth, 3: "Each conversation\'s outbox goes by itself")',
        () async {
          final (d, b, c) = await pair(peerRetry: quick);
          final e = phone('erin-phone');
          await e.start();
          final ce = await b.client!.open(e.name);
          await bothFinish(d, b, rounds: 1);
          await bothFinish(e, b, rounds: 1);
          bool big(http.BaseRequest r) => (r.contentLength ?? 0) > 12000;
          if (drop) {
            b.reply = (r) => big(r) ? throw http.ClientException('cut') : null;
          } else {
            b.lose = big;
          }
          final text = 'long ${'x' * 20000}';
          await outcome(() => b.client!.send(its(b, c), text));
          for (var i = 0; i < 3; i++) {
            await outcome(() => b.client!.send(its(b, c), 'b$i'));
            await b.client!.send(ce, 'e$i');
          }
          await finish(e.client!, times: 1);
          expect(e.got, ['e0', 'e1', 'e2']);
          await until(
            () => b.client!.unsent(c.id).isEmpty,
            limit: const Duration(seconds: 3),
          );
          await finish(d.client!, times: 1);
          for (final m in b.client!.unsent(c.id)) {
            if (m.text == text) {
              await until(
                () => false,
                limit: const Duration(milliseconds: 100),
              );
              var gone = false;
              for (var i = 0; i < 200 && !gone; i++) {
                gone =
                    await b.client!.discard(m) ||
                    !b.client!.unsent(c.id).any((u) => u.text == text);
                await Future<void>.delayed(const Duration(milliseconds: 20));
              }
              expect(gone, isTrue, reason: 'the harness');
            }
          }
          await until(() => b.client!.unsent(c.id).isEmpty);
          await bothFinish(d, b);
          expect(
            d.got.where((t) => t != text),
            ['b0', 'b1', 'b2'],
            reason: told(b),
          );
          expect(await wrongIn(d, b, c, {'b0', 'b1', 'b2'}), isEmpty);
        },
      );
    }

    for (final (what, limit) in [
      (
        'a link that lets small requests through, his text among them, and '
            'cuts what is larger, his key change among it',
        1500,
      ),
      (
        'a server that answers 500 to his key changes alone (an index or a '
            'table of its own at fault)',
        null,
      ),
    ]) {
      test(
        'S2 $what: a change is due after 10 messages, and he writes 30. '
        'She reads all 30 while it lasts '
        '(D22: a phone changes its own key, which needs nothing from the '
        'person; the plan, fiftieth, 5: "A key change always too large '
        'stopped the chat" was a fault; forty-eighth, 3, has such a link)',
        () async {
          final (d, b, c) = await pair(
            peerRetry: quick,
            setUp: (d, b) => b.keyMessages = 10,
          );
          await bothFinish(d, b, rounds: 1);
          final sizes = <String, Set<int>>{};
          bool commit(http.BaseRequest r) =>
              r.method == 'POST' &&
              (r.headers['If-None-Exist'] ?? '').contains(commitSystem);
          b.reply = (r) {
            if (r.method == 'POST') {
              (sizes[commit(r) ? 'change' : 'other'] ??= {}).add(
                r.contentLength ?? 0,
              );
            }
            if (limit == null) {
              return commit(r) ? (500, refusal) : null;
            }
            return (r.contentLength ?? 0) > limit
                ? throw http.ClientException('cut')
                : null;
          };
          for (var i = 0; i < 30; i++) {
            await outcome(() => b.client!.send(its(b, c), 'b$i'));
            await outcome(() => d.client!.collect());
          }
          await Future<void>.delayed(const Duration(seconds: 15));
          await finish(d.client!);
          final during = [...d.got];
          b.reply = null;
          await until(() => b.client!.unsent(c.id).isEmpty);
          await bothFinish(b, d);
          // ignore: avoid_print
          print(
            'S2 read while it lasted ${during.length}, after ${d.got.length}; '
            'sizes $sizes; epoch ${await its(b, c).epoch()}',
          );
          expect(d.got, [for (var i = 0; i < 30; i++) 'b$i']);
          expect(await wrongIn(d, b, c, {}), isEmpty);
          expect(during, hasLength(30), reason: told(b));
        },
        timeout: long,
      );
    }
  });

  group('a backlog over a link that comes and goes', () {
    for (final (n, windows) in [(200, 20), (400, 40), (800, 60)]) {
      test('K1 $n short messages wait for his phone. Its link is up 30 s at '
          '300 kbit/s, some 1,125 kB, and then down, as P4 is, $windows times '
          'over. He reads them all in that time, once, in order, no row '
          '(docs/SUCCESS.md: "100% of messages reach the intended recipient '
          'across a 24-hour P4 replay")', () async {
        final (d, b, c) = await pair();
        await bothFinish(d, b, rounds: 1);
        await b.kill();
        for (var i = 0; i < n; i++) {
          await d.client!.send(its(d, c), 'm$i');
        }
        await d.client!.keyChangesSettled;
        await b.start();
        await finish(b.client!, times: 0);
        b.came = 0;
        final read = <int>[];
        for (var i = 0; i < windows && b.got.length <= n; i++) {
          b.left = 1125000;
          // What its own retry does in a window.
          for (var j = 0; j < 20 && b.left! > 0 && b.got.length <= n; j++) {
            await outcome(() => b.client!.collect());
            await settle(b.client!);
          }
          read.add(b.got.length - 1);
        }
        // ignore: avoid_print
        print('K1 $n: read after each window $read, ${b.came} bytes came');
        expect(b.got.skip(1), [for (var i = 0; i < n; i++) 'm$i']);
        expect(rows(b.client!, c), isEmpty);
      }, timeout: long);
    }
  });

  group('a phone whose clock is wrong', () {
    for (final part in [0, 1, 2, 3]) {
      test('C1 random, part $part: clocks jump by minutes, days or years, or '
          'to 1970, while the disk of the server fills, the link goes, a '
          'Device is removed, keys change and apps start again. Once the '
          'server answers, clocks still wrong, each has the same once, no '
          'row, one epoch (the plan, "When a message is due": the server\'s '
          "clock counts, not the phone's)", () async {
        final bad = <String>[];
        for (var round = 0; round < 20; round++) {
          final rnd = Random(70700 + 100 * part + round);
          final s = await TestServer.start();
          servers.add(s);
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          final did = <String>[];
          final want = <String>{'one'};
          final offs = [
            Duration.zero,
            const Duration(minutes: 7),
            const Duration(days: -1),
            const Duration(days: 1, hours: 3),
            const Duration(days: 40),
            const Duration(days: -400),
            const Duration(days: 3650),
            -Duration(
              milliseconds: DateTime.now().millisecondsSinceEpoch,
            ),
          ];
          for (var i = 0; i < 30; i++) {
            final p = rnd.nextBool() ? d : b;
            switch (rnd.nextInt(12)) {
              case 0 || 1 || 2 || 3:
                final t = '${p.name[0]}$i';
                final o = await outcome(() => p.client!.send(its(p, c), t));
                did.add('$t ${o is Uint8List ? 'sent' : '$o'}');
                if (o is Uint8List ||
                    p.client!.unsent(c.id).any((m) => m.text == t)) {
                  want.add(t);
                }
              case 4 || 5:
                p.clockOff = offs[rnd.nextInt(offs.length)];
                did.add('${p.name} clock ${p.clockOff}');
              case 6:
                final k = rnd.nextInt(3);
                p.reply = [
                  null,
                  diskFull,
                  (http.BaseRequest r) => throw http.ClientException('down'),
                ][k];
                did.add('${p.name} link $k');
              case 7:
                await p.kill();
                final o = await outcome(p.start);
                did.add('${p.name} starts ${o is Client}');
              case 8:
                final o = await outcome(
                  () => p.client!.refreshKeys(its(p, c)),
                );
                did.add('${p.name} key $o');
              case 9:
                if (rnd.nextInt(3) == 0) {
                  await dropDevice(s.base, p);
                  did.add('${p.name} Device gone');
                }
              default:
                await outcome(() => p.client!.collect());
                did.add('${p.name} looks');
            }
          }
          d.reply = null;
          b.reply = null;
          await until(
            () =>
                d.client!.unsent(c.id).isEmpty &&
                b.client!.unsent(c.id).isEmpty,
            limit: const Duration(seconds: 20),
          );
          await recover([d, b], rounds: 4);
          final wrong = await wrongIn(d, b, c, want);
          for (final p in [d, b]) {
            for (final m in p.client!.messages(c.id, limit: 500)) {
              final off = m.time.difference(DateTime.now().toUtc()).abs();
              if (off > const Duration(minutes: 10)) {
                wrong.add('${p.name} dates ${m.text} ${m.time}');
              }
            }
          }
          if (wrong.isNotEmpty) {
            bad.add(
              'round $round: $wrong\n${did.join('\n')}\n${told(d)}\n\n'
              '${told(b)}',
            );
          }
          await end([d, b]);
          await s.stop();
          servers.remove(s);
        }
        // ignore: avoid_print
        print('C1 $part: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }, timeout: long);
    }

    for (final (what, off) in [
      ('a day slow', const Duration(days: -1)),
      ('a year slow', const Duration(days: -365)),
      ('a day fast', const Duration(days: 1)),
      ('a year fast', const Duration(days: 365)),
    ]) {
      test("C2 his first start has the phone's clock $what, and it is put "
          'right while she is trying to write to him. They end in one chat '
          'and each reads the other; his keys there are ones others take '
          '(RFC 9420 section 7.2: a lifetime is checked against the '
          "reader's clock)", () async {
        final b = phone('bob-phone', retry: quick)..clockOff = off;
        final d = phone('dana-phone', retry: quick);
        await b.start();
        await d.start();
        final first = await outcome(() => d.client!.open(b.name));
        b.clockOff = Duration.zero;
        await b.restart();
        await finish(b.client!);
        final c = await outcome(() => d.client!.open(b.name));
        expect(c, isA<Conversation>(), reason: '$first ${told(d)}');
        await d.client!.send(c as Conversation, 'd1');
        await bothFinish(b, d);
        final cb = await b.client!.open(d.name);
        await b.client!.send(cb, 'b1');
        await bothFinish(b, d);
        // ignore: avoid_print
        print('C2 $what: first ${first is Conversation ? 'ok' : first}');
        expect(await wrongIn(d, b, c, {'d1', 'b1'}), isEmpty);
      });
    }
  });

  group('ordinary use', () {
    test('O1 odd texts: empty, blank, newlines, a NUL, right to left, joined '
        'emoji, quotes, 60,000 letters. Each is read as it was written, on '
        'both phones, after a restart too (RFC 9420 carries bytes)', () async {
      final texts = [
        '',
        ' ',
        'a\nb\r\nc\t',
        'nul \u0000 inside',
        '\u202eabc\u202c مرحبا שלום',
        '👨‍👩‍👧‍👦 🏽 e\u0301',
        r'{"a":"b\"}</div>',
        'é' * 60000,
      ];
      final (d, b, c) = await pair();
      final o = <Object>[
        for (final t in texts)
          await outcome(() => d.client!.send(its(d, c), t)),
      ];
      await bothFinish(b, d);
      final went = [
        for (final (i, t) in texts.indexed)
          if (o[i] is Uint8List) t,
      ];
      // ignore: avoid_print
      print('O1 ${went.length} of ${texts.length} taken');
      expect(went.length, greaterThanOrEqualTo(texts.length - 1));
      expect(b.got.skip(1), went);
      await b.restart();
      await d.restart();
      expect(said(b, c).reversed.skip(1), went);
      expect(said(d, c).reversed.skip(1), went);
      expect(rows(b.client!, c), isEmpty);
    });

    test('O5 he opens a chat with his own name. It is refused or is a chat '
        'like any other, within 20 s; and his chat with her goes on (ours: no '
        'hang, and nobody but the two in a chat)', () async {
      final (d, b, c) = await pair();
      final o = await outcome(
        () => b.client!.open(b.name).timeout(const Duration(seconds: 20)),
      );
      // ignore: avoid_print
      print('O5 $o');
      expect(o, isNot(isA<TimeoutException>()));
      await outcome(() => b.client!.send(its(b, c), 'b1'));
      await outcome(() => d.client!.send(its(d, c), 'd1'));
      await bothFinish(b, d);
      expect(await wrongIn(d, b, c, {'b1', 'd1'}), isEmpty);
    });

    test('O2 a team of 8 who each tap all the others at the same moment and '
        'write at once: 28 chats, each with both texts once, no row (the '
        'plan, oneToOneId: "the one conversation with" a phone)', () async {
      final ps = [
        for (var i = 0; i < 8; i++)
          phone('p$i-phone', retry: quick)
            ..inviteWait = const Duration(seconds: 2),
      ];
      for (final p in ps) {
        await p.start();
        await p.client!.listen();
      }
      final o = await Future.wait([
        for (final p in ps)
          for (final q in ps)
            if (p != q)
              outcome(() async {
                for (var i = 0; ; i++) {
                  try {
                    final c = await p.client!.open(q.name);
                    return await p.client!.send(c, '${p.name}>${q.name}');
                  } on MailboxError {
                    if (i == 10) {
                      rethrow;
                    }
                    await Future<void>.delayed(const Duration(seconds: 1));
                  }
                }
              }),
      ]);
      for (var i = 0; i < 4; i++) {
        await Future.wait([for (final p in ps) finish(p.client!, times: 1)]);
      }
      final wrong = <String>[
        for (final x in o)
          if (x is! Uint8List) '$x',
      ];
      for (final p in ps) {
        final want = {
          for (final q in ps)
            if (q != p) '${q.name}>${p.name}',
        };
        if (p.got.length != 7 || !p.got.toSet().containsAll(want)) {
          wrong.add('${p.name} got ${p.got}');
        }
        final cs = p.realKeys.conversations();
        if (cs.length != 7) {
          wrong.add('${p.name} holds ${cs.length} chats');
        }
        for (final c in cs) {
          if (rows(p.client!, c).isNotEmpty) {
            wrong.add('${p.name} a row');
          }
          final n = (await c.members()).length;
          if (n != 2) {
            wrong.add('${p.name} $n members');
          }
        }
      }
      expect(wrong, isEmpty, reason: ps.map(told).join('\n\n'));
    }, timeout: long);

    test('O3 both write 150 each as fast as they can with wake-ups on, '
        'reading and marking as seen as they go. Each has 300 once in one '
        'order, no row, and every tick says read (D9)', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      for (final p in [d, b]) {
        await p.client!.listen();
        p.client!.incoming.listen((m) {
          unawaited(
            outcome(() => p.client!.markSeen(its(p, c), [m.messageId!])),
          );
        });
      }
      await Future.wait([
        for (final p in [d, b])
          () async {
            for (var i = 0; i < 150; i++) {
              await outcome(() => p.client!.send(its(p, c), '${p.name[0]}$i'));
            }
          }(),
      ]);
      await until(() => d.got.length >= 150 && b.got.length >= 151);
      await bothFinish(d, b, rounds: 4);
      expect(await wrongIn(d, b, c, {}), isEmpty);
      expect(said(d, c), hasLength(301));
      expect(said(d, c), said(b, c));
      for (final p in [d, b]) {
        for (final m in p.client!.messages(c.id, limit: 500)) {
          if (m.outgoing && m.text != 'one') {
            expect(m.ticks.values, [2], reason: '${p.name} ${m.text}');
          }
        }
      }
    }, timeout: long);

    test('O4 a call is set up while the link fails at each request in turn '
        '(or its answer is lost): an offer and a hang-up, tried again as the '
        'call code does. Each that is sent is handed on once at least and no '
        'chat row comes of it, and the chat goes on (the plan, sixty-first: '
        'call setup is never a row)', () async {
      for (final lost in [false, true]) {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          await bothFinish(d, b, rounds: 1);
          await d.client!.refreshKeys(its(d, c));
          var seen = 0;
          void arm(_P p) {
            bool hit(http.BaseRequest r) => seen++ == at;
            if (lost) {
              p.lose = hit;
            } else {
              p.reply = (r) =>
                  hit(r) ? throw http.ClientException('down') : null;
            }
          }

          arm(b);
          for (final t in ['offer', 'hangup']) {
            for (var i = 0; i < 3; i++) {
              final o = await outcome(() => b.client!.sendCall(its(b, c), t));
              if (o is! MailboxError) {
                break;
              }
            }
          }
          b
            ..lose = null
            ..reply = null;
          await bothFinish(d, b);
          await outcome(() => b.client!.send(its(b, c), 'b1'));
          await outcome(() => d.client!.send(its(d, c), 'd1'));
          await bothFinish(d, b);
          final wrong = [
            ...await wrongIn(d, b, c, {'b1', 'd1'}),
            if (!d.calls.toSet().containsAll(['offer', 'hangup']))
              'calls ${d.calls}',
          ];
          if (wrong.isNotEmpty) {
            bad.add('at $at $wrong\n${told(d)}\n\n${told(b)}');
          }
          await end([d, b]);
          return seen;
        });
        // ignore: avoid_print
        print('O4 lost $lost: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }
    }, timeout: long);
  });
}
