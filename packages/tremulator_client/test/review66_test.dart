// Sixty-sixth fresh review of F01 step 3 (2027-01-02, against r65-fixes): new
// tests of a phone that goes on in an epoch the server lost the change of, of
// blobs of a chat not known beside an invitation that fails, of Start chat
// while the other's Device comes and goes, a gap on a slow link, more people
// at once than there are key packages, content a member of the chat made
// wrong, and the app closed part way. The harness classes are review 37's and
// 51's, imported; _Front, _Pager and the helpers are review 65's, which keeps
// them to itself.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random, min;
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

  /// Gives the pages of each search in place of the server.
  _Pager? pager;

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
    final odd = pager;
    if (odd != null && await odd.serve(r, _to, _prefix, base)) {
      return;
    }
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

/// Gives the whole answer to a search in pages of its own making, each with a
/// link to the next: short ones, empty ones and ones with only a remark
/// before, between and after the rest. R4B http.html 3.1.0.14 and
/// search.html 3.1.1.5.3, as mailbox.dart cites them: a client goes by the
/// `next` link, not by the number of entries.
class _Pager {
  _Pager(this._rnd, {this.inner = false});
  final Random _rnd;

  /// The most entries on a page.
  static const most = 3;

  /// Whether a page that holds something gives a link to an address only the
  /// server itself knows, as one behind a proxy may.
  final bool inner;
  final http.Client _c = http.Client();
  final Map<String, List<Object?>> _left = {};
  final Map<String, Map<String, Object?>> _shell = {};
  int _n = 0;
  int pages = 0;
  int empties = 0;

  Future<bool> serve(HttpRequest r, Uri to, String prefix, Uri base) async {
    final q = r.uri.queryParameters;
    if (r.method != 'GET' ||
        q.containsKey('_summary') ||
        !(q.containsKey('_count') || q.containsKey('cursor'))) {
      return false;
    }
    var key = q['cursor'];
    final wanted = int.parse(q['_count'] ?? '200');
    var status = 200;
    if (key == null) {
      final a = await _c.get(
        to.replace(
          path: r.uri.path.substring(prefix.length),
          queryParameters: {...q, '_count': '500'},
        ),
        headers: {
          if (r.headers.value('authorization') case final String t)
            'authorization': t,
        },
      );
      final body = jsonDecode(a.body) as Map<String, Object?>;
      status = a.statusCode;
      if (status != 200) {
        r.response
          ..statusCode = status
          ..headers.set('content-type', 'application/fhir+json')
          ..write(a.body);
        await r.response.close();
        return true;
      }
      key = 'c${_n++}';
      _left[key] = [...(body['entry'] as List?) ?? const <Object?>[]];
      _shell[key] = {...body}
        ..remove('entry')
        ..remove('link');
    }
    final left = _left[key]!;
    pages++;
    final kind = _rnd.nextInt(6);
    final give = kind < 2
        ? 0
        : min(left.length, 1 + _rnd.nextInt(min(most, wanted)));
    final page = [for (var i = 0; i < give; i++) left.removeAt(0)];
    final more = left.isNotEmpty || (give == 0 && _rnd.nextInt(3) > 0);
    if (give == 0) {
      empties++;
    }
    final query = 'cursor=$key&_count=$wanted';
    final path = r.uri.path.substring(prefix.length + 1);
    final url = give > 0 && inner
        ? 'http://10.11.12.13:9999/inner/$path?$query'
        : switch (_rnd.nextInt(3)) {
            0 => '$path?$query',
            1 => '$prefix/$path?$query',
            _ => '$base/$path?$query',
          };
    r.response.headers
      ..set('content-type', 'application/fhir+json')
      ..set('date', HttpDate.format(DateTime.now()));
    r.response.write(
      jsonEncode({
        ..._shell[key]!,
        'link': [
          {'relation': 'self', 'url': '$base/$path'},
          if (more) {'relation': 'next', 'url': url},
        ],
        'entry': [
          ...page,
          if (kind.isOdd)
            {
              'resource': {
                'resourceType': 'OperationOutcome',
                'issue': [
                  {'severity': 'information', 'code': 'informational'},
                ],
              },
              'search': {'mode': 'outcome'},
            },
        ],
      }),
    );
    await r.response.close();
    return true;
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
    tmp = Directory.systemTemp.createTempSync('review66');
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

  void forgetCommits(Phone p, Conversation c) => p.realHistory.setState(
    'commits-${conversationKey(c.id)}',
    Uint8List.fromList(utf8.encode('{}')),
  );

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

  /// Both are in an epoch whose change, and the [deep] - 1 before it, the
  /// server lost and neither kept, each heard from there; then both start
  /// again.
  Future<(Hers, Hers, Conversation)> lostOn(Uri base, {int deep = 1}) async {
    final (d, b, c) = await pair(base: base);
    for (var i = 0; i < deep; i++) {
      await d.client!.refreshKeys(its(d, c));
      await bothFinish(b, d, rounds: 1);
    }
    await b.client!.send(its(b, c), 'b0');
    await d.client!.send(its(d, c), 'd0');
    await bothFinish(b, d, rounds: 2);
    final all = await commits(base, c);
    for (final r in all.skip(all.length - deep)) {
      await remove(base, 'Communication/${r['id']}');
    }
    forgetCommits(b, c);
    forgetCommits(d, c);
    await d.restart();
    await b.restart();
    return (d, b, c);
  }

  group('the server lost the change into the epoch both are in, neither kept '
      'it, both were heard from there and have started again. He writes, '
      'changes his key and writes; she writes, changes her key, rings and '
      'looks (the plan, sixty-fifth, 2: "the phone goes on there")', () {
    for (final MapEntry(key: what, value: (inject, by)) in faults.entries) {
      for (final deep in [1, 2]) {
        test('K1 $deep lost: each $what in turn on her phone. In the end both '
            'have the same, once, no row', () async {
          final bad = <String>[];
          final n = await eachStep(by: by, (at, s) async {
            final (d, b, c) = await lostOn(s.base, deep: deep);
            await outcome(() => b.client!.send(its(b, c), 'w1'));
            final his = await outcome(() => b.client!.refreshKeys(its(b, c)));
            await outcome(() => b.client!.send(its(b, c), 'w2'));
            final did = <Object>[];
            final done = await inject(d, at, () async {
              did
                ..add(await outcome(() => d.client!.send(its(d, c), 'd1')))
                ..add(await outcome(() => d.client!.refreshKeys(its(d, c))))
                ..add(
                  await outcome(() => d.client!.sendCall(its(d, c), 'ring')),
                )
                ..add(await outcome(() => d.client!.collect()));
              await settle(d.client!);
              await d.client!.keyChangesSettled;
            });
            // What it did by itself can still be under way, and end it.
            for (var i = 0; i < 3; i++) {
              if (d.faults.dead) {
                await d.restart();
              }
              await bothFinish(d, b, rounds: 1);
              await settle(d.client!);
            }
            final o1 = await outcome(() => d.client!.send(its(d, c), 'd2'));
            final o2 = await outcome(() => b.client!.send(its(b, c), 'b2'));
            await bothFinish(d, b);
            final wrong = [
              ...await wrongIn(d, b, c, {'w1', 'w2', 'd2', 'b2'}),
              if (did.length > 2 && did[2] == 'done' && b.calls.isEmpty)
                'the call was taken and did not ring',
            ];
            if (wrong.isNotEmpty) {
              bad.add(
                'at $at ${done.hit}: $wrong, his change $his, she $did, then '
                '$o1 $o2\n${told(d)}\n\n${told(b)}',
              );
            }
            await end([d, b]);
            return done.seen;
          });
          // ignore: avoid_print
          print('K1 $deep $what: $n steps, ${bad.length} bad');
          expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
        }, timeout: long);
      }
    }
  });

  group('the server holds the change into their epoch and answers that it does '
      'not, for a while', () {
    for (final whose in ['hers', 'his', 'both']) {
      for (final again in [false, true]) {
        for (final holds in [false, true]) {
          test('H1 to $whose looks${again ? ', both started again' : ''}'
              '${holds ? ', she holding a change not taken' : ''}. Both write, '
              'ring and change keys, and do so again once it is right. Both '
              'have the same, once, no row (the brief: one wrong answer loses '
              'nothing)', () async {
            final f1 = await _Front.start(server.base);
            final f2 = await _Front.start(server.base);
            addTearDown(f1.stop);
            addTearDown(f2.stop);
            final d = phone('dana-phone', base: f1.base);
            final b = phone('bob-phone', base: f2.base);
            await d.start();
            await b.start();
            final c = await d.client!.open(b.name);
            await bothFinish(b, d, rounds: 1);
            await d.client!.refreshKeys(its(d, c));
            await bothFinish(b, d, rounds: 1);
            await b.client!.send(its(b, c), 'b0');
            await d.client!.send(its(d, c), 'd0');
            await bothFinish(b, d, rounds: 2);
            final at = await its(d, c).epoch();
            final key = '${conversationKey(c.id)}:$at';
            if (holds) {
              d.wire.failCommitPosts = true;
              await outcome(() => d.client!.refreshKeys(its(d, c)));
              d.wire.failCommitPosts = false;
            }
            if (again) {
              await d.restart();
              await b.restart();
            }
            // Not its copy either: the store that kept it is emptied.
            forgetCommits(d, c);
            forgetCommits(b, c);
            Map<String, Object?>? hide(HttpRequest r, Map<String, Object?> j) =>
                r.method != 'GET' || !'${r.uri}'.contains('identifier=')
                ? null
                : {
                    ...j,
                    'entry': [
                      for (final e in (j['entry'] as List?) ?? const [])
                        if (!jsonEncode(
                          ((e as Map)['resource'] as Map)['identifier'],
                        ).contains('"$key"'))
                          e,
                    ],
                  };
            if (whose != 'his') {
              f1.change = hide;
            }
            if (whose != 'hers') {
              f2.change = hide;
            }
            final did = <Object>[];
            for (final t in ['x', 'y']) {
              did.addAll([
                await outcome(() => b.client!.send(its(b, c), 'b$t')),
                await outcome(() => d.client!.send(its(d, c), 'd$t')),
                await outcome(() => d.client!.refreshKeys(its(d, c))),
                await outcome(() => b.client!.sendCall(its(b, c), 'ring$t')),
                await outcome(() => b.client!.refreshKeys(its(b, c))),
                await outcome(() => d.client!.sendCall(its(d, c), 'ring$t')),
              ]);
              await bothFinish(d, b, rounds: 1);
              f1.change = null;
              f2.change = null;
            }
            await bothFinish(d, b);
            final wrong = await wrongIn(d, b, c, {'bx', 'dx', 'by', 'dy'});
            final rang = [
              for (final (i, t) in ['x', 'y'].indexed) ...[
                if (did[i * 6 + 3] == 'done' && !d.calls.contains('ring$t'))
                  'his ring$t',
                if (did[i * 6 + 5] == 'done' && !b.calls.contains('ring$t'))
                  'her ring$t',
              ],
            ];
            // ignore: avoid_print
            print('H1 $whose $again $holds: $wrong $rang $did');
            expect(
              [...wrong, ...rang],
              isEmpty,
              reason:
                  '${told(d)}\n\n'
                  '${told(b)}',
            );
          });
        }
      }
    }
  });

  group('blobs of a chat not known', () {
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

    for (final what in [
      'request fails',
      'request is the last thing the app does',
      'look at the commits is answered with none',
      'store call fails',
      'history call fails after its work',
    ]) {
      final (inject, by) = faults[what]!;
      test('N1 three people start a chat with him, each writes, rings, changes '
          'her key and writes, their invitations dated after all that. As he '
          'looks, each $what in turn. He reads all six once, no row, and the '
          'three calls ring (the plan, sixty-fourth, 5, and sixty-fifth, 3 and '
          '4)', () async {
        final bad = <String>[];
        final n = await eachStep(by: by * 2, (at, s) async {
          final f = await _Front.start(s.base);
          final b = phone('bob-phone', base: f.base);
          await b.start();
          final ps = [
            for (final n in ['dana', 'carol', 'erik'])
              phone('$n-phone', base: s.base),
          ];
          final cs = <Conversation>[];
          for (final p in ps) {
            await p.start();
            final c = await p.client!.open(b.name);
            cs.add(c);
            await p.client!.send(c, '${p.name} 1');
            await p.client!.sendCall(c, p.name);
            await p.client!.refreshKeys(c);
            await p.client!.send(c, '${p.name} 2');
          }
          lateInvites(f);
          final done = await inject(b, at, () async {
            for (var i = 0; i < 3; i++) {
              await outcome(() => b.client!.collect());
              await settle(b.client!);
            }
          });
          if (b.faults.dead) {
            await b.restart();
          }
          await finish(b.client!, times: 4);
          final want = [
            for (final p in ps) ...['${p.name} 1', '${p.name} 2'],
          ]..sort();
          final shown = [for (final c in cs) ...said(b, c)]..sort();
          final row = [for (final c in cs) ...rows(b.client!, c)];
          final called = [...b.calls]..sort();
          final rang = [for (final p in ps) p.name]..sort();
          if ('$shown' != '$want' ||
              b.got.toSet().length != b.got.length ||
              row.isNotEmpty ||
              // A call read as the store fails is lost (known).
              (!what.contains('store') &&
                  !what.contains('history') &&
                  '$called' != '$rang')) {
            bad.add(
              'at $at ${done.hit}: $shown ${b.told} $called\n${told(b)}',
            );
          }
          await end([b, ...ps]);
          await f.stop();
          return done.seen;
        });
        // ignore: avoid_print
        print('N1 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n'));
      }, timeout: long);
    }

    test('N2 the server never shows him the Device of one who invited him '
        '(500). Two others invite him, one dated after her messages, and they '
        'write on. He reads and hears those, listening, and his phone does not '
        'ask in a busy loop; once the Device is shown he reads the first too, '
        'no row', () async {
      final f = await _Front.start(server.base);
      addTearDown(f.stop);
      final b = phone('bob-phone', base: f.base, retry: quick);
      await b.start();
      final ps = [
        for (final n in ['dana', 'carol', 'erik']) phone('$n-phone'),
      ];
      for (final p in ps) {
        await p.start();
      }
      var broken = true;
      b.reply = (r) =>
          broken && r.url.path.contains('Device/${ps[0].client!.device}')
          ? (500, '{"resourceType":"OperationOutcome"}')
          : null;
      lateInvites(f);
      final cs = <Conversation>[];
      for (final p in ps) {
        final c = await p.client!.open(b.name);
        cs.add(c);
        await p.client!.send(c, '${p.name} 1');
        await p.client!.sendCall(c, p.name);
      }
      await b.client!.listen();
      final two = await until(() => b.got.length == 2 && b.calls.length == 2);
      await ps[1].client!.send(cs[1], 'carol-phone 2');
      final three = await until(() => b.got.length == 3);
      await Future<void>.delayed(const Duration(seconds: 8));
      b.wire.requests = 0;
      await Future<void>.delayed(const Duration(seconds: 15));
      final idle = b.wire.requests;
      broken = false;
      final all = await until(() => b.got.length == 4 && b.calls.length == 3);
      // ignore: avoid_print
      print('N2 $two $three idle $idle $all ${b.got} ${b.calls} ${b.told}');
      expect(two, isTrue, reason: told(b));
      expect(three, isTrue);
      expect(idle, lessThan(80));
      expect(all, isTrue);
      expect(b.calls, hasLength(3));
      expect(b.told, isEmpty);
    });

    test(
      "N3 as N2, and a fourth's invitation is gone from the server; she has "
      'written. A row says he could not read her (client.dart, '
      '_chatWithSender: "with no row it was gone from the server with '
      'nothing shown to either"; the brief: "nothing waits for ever")',
      () async {
        final b = phone('bob-phone', retry: quick);
        await b.start();
        final x = phone('dana-phone');
        final y = phone('carol-phone');
        await x.start();
        await y.start();
        var broken = true;
        b.reply = (r) =>
            broken && r.url.path.contains('Device/${x.client!.device}')
            ? (500, '{"resourceType":"OperationOutcome"}')
            : null;
        final cy = await y.client!.open(b.name);
        for (final r in await held(server.base, 'Communication')) {
          if (isOf(r, Label.welcome)) {
            await remove(server.base, 'Communication/${r['id']}');
          }
        }
        await x.client!.open(b.name);
        await y.client!.send(cy, 'y1');
        await b.client!.listen();
        final row = await until(
          () => b.told.isNotEmpty,
          most: const Duration(seconds: 60),
        );
        final collects = b.wire.collectReads;
        broken = false;
        final after = await until(
          () => b.told.isNotEmpty,
          most: const Duration(seconds: 60),
        );
        // ignore: avoid_print
        print('N3 $row after $collects collects, once mended $after ${b.told}');
        expect(row, isTrue);
      },
    );
  });

  group('Start chat', () {
    for (final held_ in [true, false]) {
      test('O1 ${held_ ? 'on a chat she holds' : 'the first'}: his Device is '
          'taken off the server as each request of it leaves, and his phone '
          'registers again after. ${held_ ? 'She is given the chat' : 'At the '
                    'next tap there is one chat'}, and each reads the other '
          '(Client.open)', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final d = phone('dana-phone', base: s.base);
          final b = phone('bob-phone', base: s.base);
          await d.start();
          await b.start();
          Conversation? c;
          if (held_) {
            c = await d.client!.open(b.name);
            await d.client!.send(c, 'one');
            await bothFinish(b, d, rounds: 1);
            await d.restart();
          }
          final was = b.client!.device;
          var seen = 0;
          d.wire.gate = (what, _) async {
            if (seen++ == at) {
              await remove(s.base, 'Device/$was');
            }
          };
          final o = await outcome(() => d.client!.open(b.name));
          d.wire.gate = null;
          await finish(b.client!, times: 2);
          await finish(d.client!, times: 1);
          final o2 = await outcome(() => d.client!.open(b.name));
          final o3 = await outcome(() => b.client!.open(d.name));
          final wrong = <String>[
            if (held_ && o is! Conversation) 'given $o',
            if (!held_ && o is! Conversation && o is! MailboxError) 'threw $o',
            if (o2 is! Conversation) 'then $o2',
            if (o3 is! Conversation) 'he $o3',
          ];
          if (o2 is Conversation && o3 is Conversation) {
            if (conversationKey(o2.id) != conversationKey(o3.id)) {
              wrong.add('two chats');
            }
            final s1 = await outcome(() => d.client!.send(o2, 'd1'));
            final s2 = await outcome(() => b.client!.send(o3, 'b1'));
            await bothFinish(b, d);
            if (!b.got.contains('d1') || !d.got.contains('b1')) {
              wrong.add('$s1 $s2 ${b.got} ${d.got}');
            }
          }
          if (wrong.isNotEmpty) {
            bad.add('at $at: $wrong\n${told(d)}\n\n${told(b)}');
          }
          await end([d, b]);
          return seen;
        });
        // ignore: avoid_print
        print('O1 $held_: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n'));
      }, timeout: long);
    }

    for (final lost in [false, true]) {
      test(
        'O2 her first tap was left unfinished, the ${lost ? 'answer to her '
                  'commit lost' : 'commit not taken'} and the link then down, '
        'the app${lost ? '' : ' not'} killed. His Device goes and comes back '
        'under another id, and they both tap. One chat, each reads the other '
        '(Client._opening)',
        () async {
          final d = phone('dana-phone');
          final b = phone('bob-phone');
          await d.start();
          await b.start();
          d.wire.gate = (what, label) async {
            if (label == Label.commit.code) {
              if (lost) {
                d.wire
                  ..loseNextPostAnswer = true
                  ..failPostsAfterLoss = true;
              } else {
                d.wire.failAll = true;
              }
            }
          };
          final o = await outcome(() => d.client!.open(b.name));
          d.wire
            ..gate = null
            ..failAll = false
            ..failPosts = false
            ..failPostsAfterLoss = false;
          if (lost) {
            await d.restart();
          }
          await remove(server.base, 'Device/${b.client!.device}');
          final away = await outcome(() => d.client!.open(b.name));
          await finish(b.client!, times: 2);
          final both = await Future.wait([
            outcome(() => d.client!.open(b.name)),
            outcome(() => b.client!.open(d.name)),
          ]);
          await bothFinish(d, b);
          // ignore: avoid_print
          print('O2 $lost: $o, away $away, $both');
          expect(both, everyElement(isA<Conversation>()));
          final c = both[0] as Conversation;
          expect(
            conversationKey((both[1] as Conversation).id),
            conversationKey(c.id),
          );
          await d.client!.send(c, 'd1');
          await b.client!.send(both[1] as Conversation, 'b1');
          await bothFinish(b, d);
          expect(b.got, ['d1']);
          expect(d.got, ['b1']);
        },
      );
    }

    test(
      "O3 his Device is gone, and another person's phone has his name now. "
      'She is given a chat with the one the server lists, and the one before '
      'never reads it (the brief: nobody but the two is ever in it)',
      () async {
        final (d, b, c) = await pair();
        await remove(server.base, 'Device/${b.client!.device}');
        final given = await outcome(() => d.client!.open(b.name));
        expect(given, isA<Conversation>());
        await end([b]);
        final n = phone('bob-phone');
        await n.start();
        final o = await outcome(() => d.client!.open(b.name));
        expect(o, isA<Conversation>());
        final now = o as Conversation;
        expect(conversationKey(now.id), isNot(conversationKey(c.id)));
        await d.client!.send(now, 'to the new one');
        await finish(n.client!);
        expect(n.got, ['to the new one']);
        await d.restart();
        final later = await outcome(() => d.client!.open(b.name));
        expect(
          conversationKey((later as Conversation).id),
          conversationKey(now.id),
        );
      },
    );

    for (final listens in [false, true]) {
      test('O4 twelve people tap Start chat with him at once, twice, and he '
          '${listens ? 'listens' : 'looks between'}. Each who is refused taps '
          'again. All twelve end with a chat and he reads each once (the plan, '
          'forty-fourth: a phone makes more as they are taken)', () async {
        final b = phone('bob-phone', retry: listens ? quick : quiet);
        await b.start();
        if (listens) {
          await b.client!.listen();
        }
        final ps = [for (var i = 0; i < 12; i++) phone('p$i-phone')];
        await Future.wait([for (final p in ps) p.start()]);
        final chats = <int, Conversation>{};
        final said_ = <String>{};
        for (var round = 0; round < 12 && chats.length < 12; round++) {
          final o = await Future.wait([
            for (var i = 0; i < 12; i++)
              if (!chats.containsKey(i)) ...[
                outcome(
                  () => ps[i].client!.open(b.name),
                ).then((v) => (i, v)),
                outcome(
                  () => ps[i].client!.open(b.name),
                ).then((v) => (i, v)),
              ],
          ]);
          for (final (i, v) in o) {
            if (v is Conversation) {
              chats[i] = v;
            } else {
              said_.add('$v');
            }
          }
          if (listens) {
            await Future<void>.delayed(const Duration(seconds: 1));
          } else {
            await finish(b.client!, times: 1);
          }
        }
        for (final MapEntry(:key, :value) in chats.entries) {
          await ps[key].client!.send(value, 'p$key');
        }
        await until(() => b.got.length == 12, most: const Duration(seconds: 9));
        await finish(b.client!);
        // ignore: avoid_print
        print('O4 $listens ${chats.length} ${b.got} ${b.told} $said_');
        expect(chats, hasLength(12));
        expect(
          [...b.got]..sort(),
          [for (var i = 0; i < 12; i++) 'p$i']..sort(),
        );
        expect(b.told, isEmpty);
      }, timeout: long);
    }
  });

  group('a gap on a slow link', () {
    test('G1 random: some changes are gone from the server, kept by one, both '
        'or neither; the links give 6 kB a second, each request late by up to '
        '0.3 s and one in fifteen lost or its answer lost; both write, ring, '
        'change keys and are killed. What stands as sent is read or counted, '
        'nothing twice, and in the end each reads the other (the brief; '
        'docs/NETWORK-CONDITIONS.md, P1: 50 kbit/s)', () async {
      final bad = <String>[];
      var next = 0;
      Future<void> round(int seed) async {
        final rnd = Random(660000 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final f = await _Front.start(s.base);
        if (seed % 4 == 0) {
          f.pager = _Pager(Random(seed), inner: seed.isOdd);
        }
        final (d, b, c) = await pair(
          base: f.base,
          retry: quick,
          peerRetry: quick,
        );
        final ps = [d, b];
        final did = <String>[];
        void slow(Hers p) {
          p.link
            ..bytesPerSecond = 6250
            ..delay = () => Duration(milliseconds: rnd.nextInt(300));
          p.wire.gate = (what, _) async {
            final x = rnd.nextInt(30);
            if (x == 0) {
              throw http.ClientException('link down');
            }
            if (x == 1) {
              p.wire
                ..failRequestAt = p.wire.requests
                ..loseAnswer = true;
            }
          };
        }

        void fast(Hers p) {
          p.link
            ..bytesPerSecond = null
            ..delay = null;
          p.wire
            ..gate = null
            ..failRequestAt = null;
        }

        final wrote = [<String>[], <String>[]];
        var forgot = false;
        for (var turn = 0; turn < 2; turn++) {
          final ahead = rnd.nextInt(2);
          for (var i = 0; i < 1 + rnd.nextInt(3); i++) {
            await outcome(
              () => ps[ahead].client!.refreshKeys(its(ps[ahead], c)),
            );
          }
          final all = await commits(s.base, c);
          final some = [
            for (final r in all.skip(1))
              if (rnd.nextInt(3) == 0) r,
          ];
          for (final r in some) {
            await remove(s.base, 'Communication/${r['id']}');
          }
          did.add('ahead $ahead lost ${some.map(epochOf)} of ${all.length}');
          final forgets = rnd.nextInt(3);
          // Once in a round, and only one whose every change the other has:
          // with neither keeping it the chat may stand still, as the plan
          // says.
          if (forgets < 2 &&
              !forgot &&
              await its(ps[1 - forgets], c).epoch() >=
                  await its(ps[forgets], c).epoch()) {
            forgot = true;
            forgetCommits(ps[forgets], c);
            did.add('forgets $forgets');
          }
          ps.forEach(slow);
          Future<void> act(int p) async {
            for (var i = 0; i < 4; i++) {
              switch (rnd.nextInt(6)) {
                case 0:
                  did.add(
                    'keys $p ${await outcome(
                      () => ps[p].client!.refreshKeys(its(ps[p], c)),
                    )}',
                  );
                case 1:
                  did.add('start $p');
                  await ps[p].restart();
                  slow(ps[p]);
                case 2:
                  await outcome(
                    () => ps[p].client!.sendCall(its(ps[p], c), 'ring'),
                  );
                default:
                  final t = '$p-$turn-$i';
                  wrote[p].add(t);
                  final o = await outcome(
                    () => ps[p].client!.send(its(ps[p], c), t),
                  );
                  did.add('$t ${o is List ? 'sent' : o}');
              }
            }
          }

          await Future.wait([act(0), act(1)]);
        }
        ps.forEach(fast);
        bool settled() =>
            d.client!.unsent(c.id).isEmpty && b.client!.unsent(c.id).isEmpty;
        final ok = await until(settled, most: const Duration(seconds: 40));
        await bothFinish(d, b);
        await outcome(() => d.client!.send(its(d, c), 'end0'));
        await outcome(() => b.client!.send(its(b, c), 'end1'));
        await until(
          () => d.got.contains('end1') && b.got.contains('end0'),
          most: const Duration(seconds: 30),
        );
        await bothFinish(d, b);
        final wrong = <String>[if (!ok) 'unsent stays'];
        for (final p in [0, 1]) {
          final peer = ps[1 - p];
          final shown = said(peer, c);
          // One whose app died as it was written may be nowhere.
          final mine = said(ps[p], c);
          final missing = [
            for (final t in [...wrote[p], 'end$p'])
              if (mine.contains(t) && !shown.contains(t)) t,
          ];
          final counted = rows(
            peer.client!,
            c,
          ).fold(0, (n, m) => n + m.unreadable);
          if (missing.length != counted) {
            wrong.add('of $p missing $missing, counted $counted');
          }
          if (!shown.contains('end$p')) {
            wrong.add('end$p not read');
          }
          if (peer.got.toSet().length != peer.got.length) {
            wrong.add('twice ${peer.got}');
          }
        }
        if (wrong.isNotEmpty) {
          bad.add(
            '$seed: $wrong\n${did.join(', ')}\n${told(d)}\n\n${told(b)}',
          );
        }
        // ignore: avoid_print
        print('G1 $seed: $wrong');
        await end([d, b]);
        await f.stop();
        await s.stop();
        servers.remove(s);
      }

      await Future.wait([
        for (var w = 0; w < 10; w++)
          () async {
            while (next < 100) {
              await round(next++);
            }
          }(),
      ]);
      // ignore: avoid_print
      print('G1 ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.take(4).join('\n\n\n'));
    }, timeout: long);
  });

  group('content a member of the chat made wrong', () {
    /// Posts [blob] to [to] as [from] would.
    Future<void> postBlob(
      Hers from,
      Hers to,
      Uint8List blob,
      Label label,
    ) async {
      await from.client!.mailbox.send(
        to: to.client!.device,
        label: label,
        bytes: blob,
      );
    }

    test('F1 400 messages and tick reports of his with bytes changed, cut or '
        'added before they are encrypted, under any label. Each look ends '
        'well, and every good one between is read once (RFC 9420 and '
        'draft-ietf-mimi-content-10 as content.dart cites them: what is '
        'malformed is refused)', () async {
      final (d, b, c) = await pair();
      final id = await d.client!.send(its(d, c), 'mine');
      await bothFinish(b, d);
      final rnd = Random(66);
      final problems = <String>[];
      final want = <String>[];
      final labels = [Label.message, Label.status, Label.call];
      for (var i = 0; i < 400; i++) {
        final tick = rnd.nextBool();
        final good = Content.create(
          contentType: tick ? statusType : textType,
          content: tick
              ? encodeStatus([
                  (messageId: id, status: 1 + rnd.nextInt(2)),
                  (messageId: randomKey(), status: 2),
                ])
              : bytesOf('odd $i'),
          senderUri: senderUri(b.name),
          roomUri: roomUri(c.id),
          times: tick ? [DateTime.now().toUtc(), null] : null,
        ).encode();
        final bytes = [...good];
        for (var n = 1 + rnd.nextInt(3); n > 0; n--) {
          final at = rnd.nextInt(bytes.length);
          switch (rnd.nextInt(4)) {
            case 0:
              bytes[at] = rnd.nextInt(256);
            case 1:
              bytes.removeRange(at, bytes.length);
            case 2:
              bytes.insertAll(at, [for (var j = 0; j < 9; j++) 0xbf + j * 7]);
            default:
              bytes[at] = const [
                0x1b,
                0x3b,
                0x5f,
                0xfb,
                0xff,
                0xf9,
              ][rnd.nextInt(6)];
          }
          if (bytes.isEmpty) {
            bytes.add(rnd.nextInt(256));
          }
        }
        await postBlob(
          b,
          d,
          await its(b, c).encrypt(Uint8List.fromList(bytes)),
          labels[rnd.nextInt(3)],
        );
        if (i % 20 == 19) {
          await b.client!.send(its(b, c), 'good $i');
          want.add('good $i');
          try {
            await d.client!.collect().timeout(const Duration(seconds: 30));
          } on Object catch (e) {
            problems.add('$i: ${e.runtimeType} $e');
          }
          await settle(d.client!);
        }
      }
      await bothFinish(d, b);
      final left = await d.client!.mailbox.pending();
      final read = [
        for (final t in d.got)
          if (t.startsWith('good')) t,
      ];
      // ignore: avoid_print
      print(
        'F1 $problems left $left read ${read.length}, rows ${d.told}, '
        'others ${d.got.length - read.length}',
      );
      expect(problems, isEmpty);
      expect(read, want);
      expect(left, 0);
      expect(d.told, isEmpty);
    }, timeout: long);

    test('F2 reports with a thousand entries, the same message many times, '
        'times far off, and a status for a message of his own or one she gave '
        'up. Her message shows the last status he gave and stays within its '
        'day (Client._recordTicks)', () async {
      final (d, b, c) = await pair();
      final id = await d.client!.send(its(d, c), 'mine');
      await bothFinish(b, d);
      final his = await b.client!.send(its(b, c), 'his');
      await bothFinish(d, b);
      final was = d.client!
          .messages(c.id)
          .firstWhere((m) => m.text == 'mine')
          .time;
      for (final (entries, times) in [
        (
          [
            for (var i = 0; i < 1000; i++) (messageId: id, status: i % 3),
            (messageId: id, status: 2),
          ],
          null,
        ),
        (
          [(messageId: id, status: 2), (messageId: his, status: 2)],
          [DateTime.utc(1999), DateTime.utc(2199)],
        ),
        (
          [(messageId: id, status: 255)],
          <DateTime?>[null, null, DateTime.utc(1970)],
        ),
        (
          [(messageId: id, status: 2)],
          [DateTime.now().toUtc().add(const Duration(days: 3))],
        ),
      ]) {
        final bytes = Content.create(
          contentType: statusType,
          content: encodeStatus(entries),
          senderUri: senderUri(b.name),
          roomUri: roomUri(c.id),
          times: times,
        ).encode();
        await postBlob(b, d, await its(b, c).encrypt(bytes), Label.status);
        await finish(d.client!, times: 1);
      }
      final now = d.client!.messages(c.id).firstWhere((m) => m.text == 'mine');
      final other = d.client!.messages(c.id).firstWhere((m) => m.text == 'his');
      // ignore: avoid_print
      print('F2 ${now.ticks} ${now.time} $was, ${other.ticks}');
      expect(now.ticks, {b.name: 2});
      expect(now.time, was);
      expect(other.ticks, isEmpty);
      expect(await finish(d.client!), isEmpty);
    });
  });

  group('the app is closed part way', () {
    for (final op in ['listen', 'open', 'send', 'call', 'key change', 'seen']) {
      test('C1 as it does "$op", at each request in turn, the answers 30 ms '
          'late. Closing ends within 15 s, nothing is thrown to nobody, and '
          'after the next start each reads the other, once (Client.close: '
          '"Closes everything, after any collect still running")', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final d = phone('dana-phone', base: s.base, retry: quick);
          final b = phone('bob-phone', base: s.base);
          final loose = <String>[];
          var seen = 0;
          await runZonedGuarded(() async {
            await d.start();
            await b.start();
            Conversation? c;
            if (op != 'open') {
              c = await d.client!.open(b.name);
              await finish(b.client!, times: 1);
              await b.client!.send(its(b, c), 'b0');
              await finish(d.client!, times: 1);
            }
            d.link.delay = () => const Duration(milliseconds: 30);
            Future<void>? closing;
            final w = Stopwatch();
            d.wire.gate = (what, _) async {
              if (seen++ == at) {
                w.start();
                closing = d.client!.close();
              }
            };
            final cl = d.client!;
            final o = await outcome(
              () => switch (op) {
                'listen' => cl.listen(),
                'open' => cl.open(b.name),
                'send' => cl.send(its(d, c!), 'd1'),
                'call' => cl.sendCall(its(d, c!), 'ring'),
                'key change' => cl.refreshKeys(its(d, c!)),
                _ => cl.markSeen(its(d, c!), [
                  for (final m in cl.messages(c.id))
                    if (!m.outgoing) m.id,
                ]),
              },
            ).timeout(const Duration(seconds: 40), onTimeout: () => 'hung');
            final shut = await outcome(
              () => (closing ?? Future.value()).timeout(
                const Duration(seconds: 15),
              ),
            );
            final took = w.elapsed;
            await Future<void>.delayed(const Duration(milliseconds: 300));
            d.wire.gate = null;
            // Begun only now, at a request made beside the work above: the
            // restart must not take the stores from under it.
            final late = await outcome(
              () => (closing ?? Future.value()).timeout(
                const Duration(seconds: 15),
              ),
            );
            await d.restart();
            final wrong = <String>[
              if (o == 'hung') 'hung',
              if (shut != 'done') 'close $shut after $took',
              if (late != 'done') 'close later $late',
            ];
            final now = await outcome(() => d.client!.open(b.name));
            if (now is! Conversation) {
              wrong.add('then $now');
            } else {
              await finish(b.client!, times: 1);
              await outcome(() => d.client!.send(now, 'd2'));
              await outcome(() => b.client!.send(its(b, now), 'b2'));
              await bothFinish(b, d);
              wrong.addAll(await wrongIn(d, b, now, {'d2', 'b2'}));
              if (op == 'seen' &&
                  b.client!
                          .messages(now.id)
                          .firstWhere((m) => m.text == 'b0')
                          .ticks[d.name] !=
                      2 &&
                  o is! Exception) {
                wrong.add('his does not show read: $o');
              }
            }
            await end([d, b]);
            if (wrong.isNotEmpty) {
              bad.add('at $at: $wrong, $o\n${told(d)}\n\n${told(b)}');
            }
          }, (e, st) => loose.add('$e\n$st'));
          if (loose.isNotEmpty) {
            bad.add('at $at thrown to nobody: ${loose.take(2)}');
          }
          return seen;
        });
        // ignore: avoid_print
        print('C1 $op: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n'));
      }, timeout: long);
    }
  });
  group('changes gone from the server, one further down than the newest', () {
    for (final (under, newest) in [(2, true), (3, true), (3, false)]) {
      test(
        '${newest ? 'Z1' : 'Z2'} she made four, he has looked at none. Number '
        '$under is gone${newest ? ', and the newest' : ''}, the rest are '
        'there, and only she has them. She starts again and writes, and he '
        'reads it, no row (the plan, fifty-sixth, 1: "What the server lost is '
        'given back first")',
        () async {
          final (d, b, c) = await pair(retry: quick, peerRetry: quick);
          await bothFinish(d, b, rounds: 1);
          for (var i = 0; i < 4; i++) {
            await d.client!.refreshKeys(its(d, c));
          }
          final all = await commits(server.base, c);
          expect(all.map(epochOf), [1, 2, 3, 4, 5], reason: 'the harness');
          for (final r in all) {
            if (epochOf(r) == under || (newest && epochOf(r) == 5)) {
              await remove(server.base, 'Communication/${r['id']}');
            }
          }
          await d.restart();
          await outcome(() => d.client!.send(its(d, c), 'hers'));
          await bothFinish(b, d);
          await outcome(() => b.client!.send(its(b, c), 'his'));
          await bothFinish(d, b);
          expect(b.got, contains('hers'), reason: '${told(d)}\n${told(b)}');
          expect(d.got, contains('his'), reason: '${told(d)}\n${told(b)}');
          expect(b.told, isEmpty);
          expect(d.told, isEmpty);
          expect((await commits(server.base, c)).map(epochOf), [1, 2, 3, 4, 5]);
        },
      );
    }
  });
  group('blobs of a chat not known, at the look after the first', () {
    for (final known in [true, false]) {
      for (final call in [false, true]) {
        test('N5 Dana starts a chat with him and ${call ? 'rings' : 'writes'}, '
            'her invitation dated after it, with ${known ? "Carol's message "
                      'in a chat he has' : "Carol's invitation"} between. The '
            'request that deletes that one fails, once. He looks again: '
            '${call ? 'it rings' : 'he reads hers, no row'} (the plan, '
            'sixty-fifth, 3: a collect in which the invitation was not reached '
            'is not the one look it waits for)', () async {
          final f = await _Front.start(server.base);
          addTearDown(f.stop);
          final b = phone('bob-phone', base: f.base);
          final k = phone('carol-phone');
          final d = phone('dana-phone');
          for (final p in [b, k, d]) {
            await p.start();
          }
          Conversation? ck;
          if (known) {
            ck = await k.client!.open(b.name);
            await finish(b.client!, times: 1);
          }
          final cd = await d.client!.open(b.name);
          if (call) {
            await d.client!.sendCall(cd, 'ring');
          } else {
            await d.client!.send(cd, 'd1');
          }
          if (known) {
            await k.client!.send(ck!, 'k1');
          } else {
            await k.client!.open(b.name);
          }
          final from = 'Device/${d.client!.device}';
          bool hers(Object? e) =>
              isOf(
                (e! as Map)['resource'] as Map<String, Object?>,
                Label.welcome,
              ) &&
              jsonEncode(e).contains(from);
          f.change = (r, body) {
            final entries = (body['entry'] as List?) ?? const [];
            if (!collects(r) || !entries.any(hers)) {
              return null;
            }
            return {
              ...body,
              'entry': [
                ...entries.where((e) => !hers(e)),
                for (final e in entries.where(hers))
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
          var failed = 0;
          b.wire.gate = (what, _) async {
            if (what.startsWith('DELETE') && failed++ == 0) {
              throw http.ClientException('link down');
            }
          };
          final first = await outcome(() => b.client!.collect());
          b.wire.gate = null;
          await finish(b.client!);
          // ignore: avoid_print
          print('N5 $known $call: $first, ${b.got} ${b.calls} ${b.told}');
          expect(failed, greaterThan(0), reason: 'the harness');
          if (call) {
            expect(b.calls, ['ring'], reason: told(b));
          } else {
            expect(b.got, contains('d1'), reason: told(b));
          }
          expect(b.told, isEmpty);
        });
      }
    }

    test('N6 his phone has looked once at a message of a chat not known, and '
        'at the next look her invitation is there too, dated after it. He '
        'reads it, no row (the plan, sixty-fourth, 5: lost "though this phone '
        'joined in the same collect")', () async {
      final f = await _Front.start(server.base);
      addTearDown(f.stop);
      final b = phone('bob-phone', base: f.base);
      final d = phone('dana-phone');
      await b.start();
      await d.start();
      final c = await d.client!.open(b.name);
      await d.client!.send(c, 'd1');
      bool welcome(Object? e) => isOf(
        (e! as Map)['resource'] as Map<String, Object?>,
        Label.welcome,
      );
      var there = false;
      f.change = (r, body) {
        final entries = (body['entry'] as List?) ?? const [];
        return !collects(r)
            ? null
            : {
                ...body,
                'entry': [
                  ...entries.where((e) => !welcome(e)),
                  if (there)
                    for (final e in entries.where(welcome))
                      {
                        ...e as Map<String, Object?>,
                        'resource': {
                          ...e['resource']! as Map<String, Object?>,
                          'meta': {
                            'lastUpdated': DateTime.now()
                                .toUtc()
                                .toIso8601String(),
                          },
                        },
                      },
                ],
              };
      };
      await b.client!.collect();
      expect(b.got, isEmpty, reason: 'the harness');
      there = true;
      await finish(b.client!);
      // ignore: avoid_print
      print('N6 ${b.got} ${b.told}');
      expect(b.got, ['d1'], reason: told(b));
      expect(b.told, isEmpty);
    });

    for (final again in [false, true]) {
      test('N7 the server is put back to before their chat, he not having '
          'looked. She${again ? ' starts again,' : ''} writes, changes her key '
          'and writes, and he looks twice as each request of hers leaves, or '
          'one of his deletes fails. He reads both, no row (the plan, '
          'fifty-fifth, 2)', () async {
        final bad = <String>[];
        for (final cut in [false, true]) {
          final n = await eachStep((at, s) async {
            final b = phone('bob-phone', base: s.base);
            final d = phone('dana-phone', base: s.base);
            await b.start();
            await d.start();
            final c = await d.client!.open(b.name);
            await d.client!.send(c, 'd1');
            for (final r in await held(s.base, 'Communication')) {
              if (!isOf(r, Label.keyPackage)) {
                await remove(s.base, 'Communication/${r['id']}');
              }
            }
            if (again) {
              await d.restart();
            }
            final did = <Object>[];
            final done =
                await alsoAtRequest(() async {
                  if (cut) {
                    var n = 0;
                    b.wire.gate = (what, _) async {
                      if (what.startsWith('DELETE') && n++ == 0) {
                        throw http.ClientException('link down');
                      }
                    };
                  }
                  await outcome(() => b.client!.collect());
                  b.wire.gate = null;
                  await outcome(() => b.client!.collect());
                })(d, at, () async {
                  did
                    ..add(await outcome(() => d.client!.send(its(d, c), 'd2')))
                    ..add(await outcome(() => d.client!.refreshKeys(its(d, c))))
                    ..add(await outcome(() => d.client!.send(its(d, c), 'd3')));
                  await settle(d.client!);
                });
            await bothFinish(d, b);
            await outcome(() => b.client!.send(its(b, c), 'b1'));
            await bothFinish(d, b);
            final got = [
              for (final t in b.got)
                if (t != 'd1') t,
            ];
            if ('$got' != '[d2, d3]' ||
                b.told.isNotEmpty ||
                '${d.got}' != '[b1]') {
              bad.add(
                'cut $cut at $at ${done.hit}: ${b.got} ${b.told} ${d.got} '
                '$did\n${told(d)}\n\n${told(b)}',
              );
            }
            await end([d, b]);
            return done.seen;
          });
          // ignore: avoid_print
          print('N7 $again cut $cut: $n steps, ${bad.length} bad');
        }
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n'));
      }, timeout: long);
    }

    for (final status in [403, 503]) {
      test('P1 the server answers each request to take one of his key packages '
          'with $status for a while. She is told, and once it is right she and '
          'six others get a chat each (the plan, fifty-ninth, 4)', () async {
        final b = phone('bob-phone');
        await b.start();
        final ps = [for (var i = 0; i < 7; i++) phone('p$i-phone')];
        for (final p in ps) {
          await p.start();
          p.reply = (r) => r.method == 'DELETE'
              ? (
                  status,
                  '{"resourceType":"OperationOutcome","issue":[{"severity":'
                      '"error","code":"forbidden","diagnostics":"not now"}]}',
                )
              : null;
        }
        final first = <Object>[
          for (final p in ps) await outcome(() => p.client!.open(b.name)),
        ];
        for (final p in ps) {
          p.reply = null;
        }
        final chats = <Conversation>[];
        for (final p in ps) {
          for (var i = 0; i < 3; i++) {
            final o = await outcome(() => p.client!.open(b.name));
            if (o is Conversation) {
              chats.add(o);
              await p.client!.send(o, p.name);
              break;
            }
            await finish(b.client!, times: 1);
          }
        }
        await finish(b.client!);
        // ignore: avoid_print
        print('P1 $status ${first.toSet()} ${b.got} ${b.told}');
        expect(first, everyElement(isA<MailboxError>()));
        expect('${first.first}', contains('$status'));
        expect(chats, hasLength(7));
        expect([...b.got]..sort(), [for (final p in ps) p.name]);
        expect(b.told, isEmpty);
      });
    }

    test('N4 two messages waited once for their chat, which he has now. As he '
        'looks again each store call in turn fails, once. Both are read once, '
        'the first first (client.dart, _collectNow: "What else waits for one '
        'of them is left, in its order")', () async {
      final bad = <String>[];
      final n = await eachStep(by: 2, (at, s) async {
        final f = await _Front.start(s.base);
        final b = phone('bob-phone', base: f.base);
        final d = phone('dana-phone', base: s.base);
        await b.start();
        await d.start();
        final c = await d.client!.open(b.name);
        await d.client!.send(c, 'd1');
        await d.client!.send(c, 'd2');
        f.change = (r, body) => !collects(r)
            ? null
            : {
                ...body,
                'entry': [
                  for (final e in (body['entry'] as List?) ?? const [])
                    if (!isOf(
                      (e as Map)['resource'] as Map<String, Object?>,
                      Label.welcome,
                    ))
                      e,
                ],
              };
        await outcome(() => b.client!.collect());
        f.change = null;
        final done = await storeFault(isStoreCall)(b, at, () async {
          await outcome(() => b.client!.collect());
          await settle(b.client!);
        });
        await finish(b.client!);
        if ('${b.got}' != '[d1, d2]' || b.told.isNotEmpty) {
          bad.add(
            'at $at ${done.hit}: told ${b.got} ${b.told}\n'
            '${told(b)}',
          );
        }
        await end([b, d]);
        await f.stop();
        return done.seen;
      });
      // ignore: avoid_print
      print('N4 $n steps, ${bad.length} bad');
      for (final x in bad) {
        // ignore: avoid_print
        print('N4 bad ${x.split('\n').first}');
      }
      expect(bad, isEmpty, reason: bad.take(3).join('\n\n'));
    }, timeout: long);
  });

  group('the server put back to an earlier moment', () {
    for (final bad_ in [false, true]) {
      test('${bad_ ? 'R2 random, with odd pages, one request in twenty-five '
                    'lost or its answer lost, and one look at the commits in '
                    'twenty answered with none' : 'R1 random'}: both write, '
          'ring, change keys and start again; at random '
          'moments the server is put back to what it held before, twice. What '
          'stands as sent is read or counted, nothing twice, nothing stays '
          'unsent, and in the end each reads the other (the brief)', () async {
        final bad = <String>[];
        var next = 0;
        Future<void> round(int seed) async {
          final rnd = Random((bad_ ? 662000 : 661000) + seed);
          final s = await TestServer.start();
          servers.add(s);
          final live = seed.isEven;
          const slowly = Duration(hours: 1);
          final f = await _Front.start(s.base);
          if (bad_ && seed % 3 == 0) {
            f.pager = _Pager(Random(seed), inner: seed.isOdd);
          }
          final (d, b, c) = await pair(
            base: f.base,
            retry: live ? quick : slowly,
            peerRetry: live ? quick : slowly,
          );
          final ps = [d, b];
          void faulty(Hers p) {
            if (!bad_) {
              return;
            }
            p
              ..reply = ((r) => looksForCommit(r) && rnd.nextInt(20) == 0
                  ? (200, '{"resourceType":"Bundle","type":"searchset"}')
                  : null)
              ..wire.gate = (what, _) async {
                final x = rnd.nextInt(50);
                if (x == 0) {
                  throw http.ClientException('link down');
                }
                if (x == 1) {
                  p.wire
                    ..failRequestAt = p.wire.requests
                    ..loseAnswer = true;
                }
              };
          }

          ps.forEach(faulty);
          final did = <String>[];
          final wrote = [<String>[], <String>[]];
          Map<String, Map<String, Object?>>? backup;
          var back = 0;
          // Taken by the server after the backup and not yet read: gone with
          // it (the plan, fiftieth, 10: "Messages the backup lacks are gone").
          final gone = <String>{};
          for (var i = 0; i < 26; i++) {
            final p = rnd.nextInt(2);
            switch (rnd.nextInt(11)) {
              case 0 || 1:
                did.add(
                  'keys $p ${await outcome(
                    () => ps[p].client!.refreshKeys(its(ps[p], c)),
                  )}',
                );
              case 2:
                did.add('start $p');
                await ps[p].restart();
                faulty(ps[p]);
              case 3:
                await outcome(
                  () => ps[p].client!.sendCall(its(ps[p], c), 'ring$i'),
                );
              case 4 || 5:
                did.add('look $p');
                await finish(ps[p].client!, times: 1);
              case 6 when back < 2:
                if (backup == null) {
                  backup = {
                    for (final r in await held(s.base, 'Communication'))
                      '${r['id']}': r,
                  };
                  did.add('backup of ${backup.length}');
                } else {
                  final now = {
                    for (final r in await held(s.base, 'Communication'))
                      '${r['id']}',
                  };
                  for (final id in now.difference(backup.keys.toSet())) {
                    // The other phone may have read it and deleted it since.
                    final a = await http.delete(
                      s.base.resolve('Communication/$id'),
                    );
                    expect(
                      a.statusCode,
                      anyOf(200, 204, 404, 410),
                      reason: 'the harness: $id',
                    );
                  }
                  for (final id in backup.keys.toSet().difference(now)) {
                    final a = await http.put(
                      s.base.resolve('Communication/$id'),
                      headers: {'content-type': 'application/fhir+json'},
                      body: jsonEncode(backup[id]),
                    );
                    expect(
                      a.statusCode,
                      anyOf(200, 201),
                      reason: 'the harness ${a.body}',
                    );
                  }
                  did.add('back');
                  for (final x in [0, 1]) {
                    final shown = said(ps[1 - x], c);
                    gone.addAll(wrote[x].where((t) => !shown.contains(t)));
                  }
                  backup = null;
                  back++;
                }
              default:
                final t = '$p-$i';
                wrote[p].add(t);
                final o = await outcome(
                  () => ps[p].client!.send(its(ps[p], c), t),
                );
                did.add('$t ${o is List ? 'sent' : o}');
            }
          }
          for (final p in ps) {
            p
              ..reply = null
              ..wire.gate = null
              ..wire.failRequestAt = null;
          }
          await bothFinish(d, b);
          await outcome(() => d.client!.send(its(d, c), 'end0'));
          await outcome(() => b.client!.send(its(b, c), 'end1'));
          await bothFinish(d, b);
          await until(
            () =>
                d.client!.unsent(c.id).isEmpty &&
                b.client!.unsent(c.id).isEmpty,
          );
          await bothFinish(d, b);
          final wrong = <String>[
            for (final p in ps)
              if (p.client!.unsent(c.id).isNotEmpty) '${p.name} unsent stays',
          ];
          for (final p in [0, 1]) {
            final peer = ps[1 - p];
            final shown = said(peer, c);
            final missing = [
              for (final t in [...wrote[p], 'end$p'])
                if (!shown.contains(t)) t,
            ];
            final owed = [
              for (final t in missing)
                if (!gone.contains(t)) t,
            ];
            final counted = rows(
              peer.client!,
              c,
            ).fold(0, (n, m) => n + m.unreadable);
            final ticked = [
              for (final m in ps[p].client!.messages(c.id))
                if (m.outgoing && (m.ticks[peer.name] ?? 0) > 0) m.text,
            ];
            if (owed.length > counted || missing.length < counted) {
              wrong.add('of $p missing $missing, gone $gone, counted $counted');
            }
            if (missing.any(ticked.contains)) {
              wrong.add('of $p ticked and not read $missing');
            }
            if (!shown.contains('end$p')) {
              wrong.add('end$p not read');
            }
            if (peer.got.toSet().length != peer.got.length) {
              wrong.add('twice ${peer.got}');
            }
          }
          if (wrong.isNotEmpty) {
            bad.add(
              '$seed: $wrong\n${did.join(', ')}\n${told(d)}\n\n${told(b)}',
            );
          }
          // ignore: avoid_print
          print('${bad_ ? 'R2' : 'R1'} $seed back $back: $wrong');
          await end([d, b]);
          await f.stop();
          await s.stop();
          servers.remove(s);
        }

        await Future.wait([
          for (var w = 0; w < 6; w++)
            () async {
              while (next < 150) {
                await round(next++);
              }
            }(),
        ]);
        // ignore: avoid_print
        print('${bad_ ? 'R2' : 'R1'} ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(6).join('\n\n\n'));
      }, timeout: long);
    }
  });
}
