// Sixty-fifth fresh review of F01 step 3 (2027-01-02, against r64-fixes): new
// tests of a chat whose last change the server lost and which goes on all the
// same, key packages taken by many at once, blobs of a chat not known with the
// invitation dated after them, Device ids that come and go, a gap while both
// phones act at once, a slow link with odd pages, and the sign-in calls. The
// harness classes are review 37's and 51's, imported; _Front, _Pager and the
// helpers are review 64's, which keeps them to itself.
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
    tmp = Directory.systemTemp.createTempSync('review65');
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

  /// Posts a second Device record like [p]'s own; its id.
  Future<String> copyOf(Phone p, {Uri? base}) async {
    final on = base ?? server.base;
    final mine = (await held(on, 'Device')).firstWhere(
      (r) => r['id'] == p.client!.device,
    );
    final a = await http.post(
      on.resolve('Device'),
      headers: {'content-type': 'application/fhir+json'},
      body: jsonEncode({...mine}..remove('id')),
    );
    expect(a.statusCode, 201, reason: 'the harness');
    return (jsonDecode(a.body) as Map)['id'] as String;
  }

  /// Writes Device [id] back unchanged, as an administrator who saves its
  /// form does: its lastUpdated is new.
  Future<void> touch(String id, {Uri? base}) async {
    final at = (base ?? server.base).resolve('Device/$id');
    final now = await http.get(at);
    final a = await http.put(
      at,
      headers: {'content-type': 'application/fhir+json'},
      body: now.body,
    );
    expect(a.statusCode, 200, reason: 'the harness ${a.body}');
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

  /// Posts [r], changed by [with_], as a new resource: a stranger's.
  Future<String> post(
    Map<String, Object?> r,
    Map<String, Object?> with_, {
    Uri? base,
  }) async {
    final a = await http.post(
      (base ?? server.base).resolve('${r['resourceType']}'),
      headers: {'content-type': 'application/fhir+json'},
      body: jsonEncode({...r, ...with_}..remove('id')),
    );
    expect(a.statusCode, 201, reason: 'the harness ${a.body}');
    return (jsonDecode(a.body) as Map)['id'] as String;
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

  bool isOf(Map<String, Object?> r, Label l) =>
      jsonEncode(r['category']).contains('"${l.code}"');

  /// The server loses the change that led to the epoch both phones are in, and
  /// neither has kept it: review 64's U1. Each was heard from in that epoch if
  /// [heard].
  Future<(Hers, Hers, Conversation)> lostLast({
    required bool heard,
    Duration retry = quiet,
    void Function(Hers d, Hers b)? setUp,
  }) async {
    final (d, b, c) = await pair(
      retry: retry,
      peerRetry: retry,
      setUp: setUp,
    );
    await d.client!.refreshKeys(its(d, c));
    await bothFinish(b, d, rounds: 1);
    if (heard) {
      await b.client!.send(its(b, c), 'b0');
      await d.client!.send(its(d, c), 'd0');
      await bothFinish(b, d, rounds: 2);
    }
    final last = (await commits(server.base, c)).last;
    await remove(server.base, 'Communication/${last['id']}');
    forgetCommits(b, c);
    forgetCommits(d, c);
    return (d, b, c);
  }

  group('the server lost the change that led to the epoch both are in, neither '
      'kept it, and both were heard from in it (the plan, sixty-fourth, 4: the '
      'chat goes on)', () {
    for (final who in ['neither', 'she alone', 'both']) {
      test('K1 $who started again. Her key change is taken, as in any chat '
          '(DECISIONS.md D22: a phone changes its own key after 50 messages or '
          '7 days), and both read each other after it', () async {
        final (d, b, c) = await lostLast(heard: true);
        if (who != 'neither') {
          await d.restart();
        }
        if (who == 'both') {
          await b.restart();
        }
        final was = await its(d, c).epoch();
        final s1 = await outcome(() => d.client!.send(its(d, c), 'd1'));
        final s2 = await outcome(() => b.client!.send(its(b, c), 'b1'));
        await bothFinish(b, d, rounds: 2);
        final o = await outcome(() => d.client!.refreshKeys(its(d, c)));
        await bothFinish(b, d, rounds: 2);
        final now = await its(d, c).epoch();
        await outcome(() => d.client!.send(its(d, c), 'd2'));
        await outcome(() => b.client!.send(its(b, c), 'b2'));
        await bothFinish(b, d, rounds: 2);
        // ignore: avoid_print
        print(
          'K1 $who: $s1 $s2, change $o, epoch $was to $now, ${b.got} ${d.got}\n'
          '${told(d)}\n${told(b)}',
        );
        expect(b.got, ['one', 'd0', 'd1', 'd2']);
        expect(d.got, ['b0', 'b1', 'b2']);
        expect(o, isNot(isA<Exception>()));
        expect(now, greaterThan(was));
      });
    }

    test('K2 left to themselves, each writes ten with a change due every three '
        '(DECISIONS.md D22). The key changes, and all is read', () async {
      final (d, b, c) = await lostLast(
        heard: true,
        retry: quick,
        setUp: (d, b) {
          d.keyMessages = 3;
          b.keyMessages = 3;
        },
      );
      final was = await its(d, c).epoch();
      for (var i = 1; i <= 10; i++) {
        await outcome(() => d.client!.send(its(d, c), 'd$i'));
        await outcome(() => b.client!.send(its(b, c), 'b$i'));
        await d.client!.keyChangesSettled;
        await b.client!.keyChangesSettled;
        await bothFinish(b, d, rounds: 1);
      }
      final now = await its(d, c).epoch();
      // ignore: avoid_print
      print(
        'K2 $was to $now, ${b.got} ${d.got}, failed '
        '${d.count('key-change-failed')} ${b.count('key-change-failed')}, '
        'catch-ups failed ${d.count('catch-up-failed')}',
      );
      expect(b.got, ['one', for (var i = 0; i <= 10; i++) 'd$i']);
      expect(d.got, [for (var i = 0; i <= 10; i++) 'b$i']);
      expect(now, greaterThan(was));
    });

    test('K3 both start again and nobody writes, listening: his phone does not '
        'ask in a busy loop (client.dart, _collectNow: "Further apart each '
        'time")', () async {
      final (d, b, c) = await lostLast(heard: true, retry: quick);
      await d.restart();
      await b.restart();
      await b.client!.listen();
      await outcome(() => b.client!.send(its(b, c), 'b1'));
      await Future<void>.delayed(const Duration(seconds: 8));
      b.wire.requests = 0;
      await Future<void>.delayed(const Duration(seconds: 20));
      final idle = b.wire.requests;
      final each = <int>[];
      for (var i = 0; i < 4; i++) {
        b.wire.requests = 0;
        await outcome(() => b.client!.send(its(b, c), 'x$i'));
        each.add(b.wire.requests);
      }
      // ignore: avoid_print
      print('K3 idle $idle requests in 20 s, a send $each');
      expect(idle, lessThan(60));
    });

    for (final who in ['dana', 'bob']) {
      test('K4 only $who starts again, in the middle of a call and messages '
          'both ways (not reached by the sixty-fourth). Each is read once, '
          'none stands as sent unread', () async {
        final (d, b, c) = await lostLast(heard: true, retry: quick);
        final p = who == 'dana' ? d : b;
        final jobs = [
          for (var i = 0; i < 4; i++) ...[
            outcome(() => d.client!.send(its(d, c), 'd-$i')),
            outcome(() => b.client!.send(its(b, c), 'b-$i')),
          ],
        ];
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await p.restart();
        await Future.wait(jobs);
        final r1 = await outcome(() => d.client!.sendCall(its(d, c), 'ring d'));
        final r2 = await outcome(() => b.client!.sendCall(its(b, c), 'ring b'));
        await until(
          () =>
              d.client!.unsent(c.id).isEmpty && b.client!.unsent(c.id).isEmpty,
        );
        await bothFinish(b, d);
        final want = [
          'one',
          'b0',
          'd0',
          for (var i = 0; i < 4; i++) ...['d-$i', 'b-$i'],
        ]..sort();
        // ignore: avoid_print
        print(
          'K4 $who: $r1 $r2 ${said(d, c)} ${said(b, c)} ${d.calls} ${b.calls}',
        );
        expect([...said(d, c)]..sort(), want);
        expect([...said(b, c)]..sort(), want);
        expect(d.calls, r2 == 'done' ? ['ring b'] : isEmpty);
        expect(b.calls, r1 == 'done' ? ['ring d'] : isEmpty);
        expect([...rows(d.client!, c), ...rows(b.client!, c)], isEmpty);
      });
    }

    for (final junk in [false, true]) {
      test('K5 he holds a change whose offer failed just before${junk ? ', and '
                    'a stranger has posted junk as the next' : ''}; both start '
          'again. Each reads the other, none stands as sent unread', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await d.client!.refreshKeys(its(d, c));
        await bothFinish(b, d, rounds: 1);
        await b.client!.send(its(b, c), 'b0');
        await bothFinish(d, b);
        final last = (await commits(server.base, c)).last;
        b.wire.failCommitPosts = true;
        final held = await outcome(() => b.client!.refreshKeys(its(b, c)));
        await remove(server.base, 'Communication/${last['id']}');
        forgetCommits(b, c);
        forgetCommits(d, c);
        if (junk) {
          await post(last, {
            'identifier': [
              {
                'system': commitSystem,
                'value':
                    '${conversationKey(c.id)}:'
                    '${await its(d, c).epoch() + BigInt.one}',
              },
            ],
          });
        }
        await Future.wait([d.restart(), b.restart()]);
        final o = await Future.wait([
          outcome(() => d.client!.send(its(d, c), 'd1')),
          outcome(() => b.client!.send(its(b, c), 'b1')),
        ]);
        await until(
          () => b.got.contains('d1') && d.got.contains('b1'),
          most: const Duration(seconds: 10),
        );
        await bothFinish(b, d, rounds: 2);
        // ignore: avoid_print
        print(
          'K5 $junk: $held, $o ${b.got} ${d.got} unsent '
          '${d.client!.unsent(c.id).length} ${b.client!.unsent(c.id).length}\n'
          '${told(d)}\n${told(b)}',
        );
        expect(b.got, ['one', 'd1']);
        expect(d.got, ['b0', 'b1']);
      });
    }
  });

  group('key packages', () {
    Future<List<Map<String, Object?>>> packagesOf(Phone p) async => [
      for (final r in await held(server.base, 'Communication'))
        if (isOf(r, Label.keyPackage) &&
            (r['sender']! as Map)['reference'] == 'Device/${p.client!.device}')
          r,
    ];

    for (final paged in [false, true]) {
      test('T1 five people start a chat with him at once, thirty packages not '
          'his in front${paged ? ', in short and empty pages' : ''}. Each gets '
          'one of his five, no two the same, and he reads all five '
          '(RFC 9420 section 16.8: a key package is used once)', () async {
        for (var seed = 0; seed < 6; seed++) {
          final s = await TestServer.start();
          servers.add(s);
          final f = await _Front.start(s.base);
          addTearDown(f.stop);
          if (paged) {
            f.pager = _Pager(Random(seed), inner: seed.isOdd);
          }
          final b = phone('bob-phone', base: s.base);
          await b.start();
          final junk = (await held(
            s.base,
            'Communication',
          )).firstWhere((r) => isOf(r, Label.keyPackage));
          for (var i = 0; i < 30; i++) {
            await post(junk, {
              'payload': [
                {
                  'contentAttachment': {
                    'contentType': mlsMediaType,
                    'data': base64.encode([0, 1, 0, 5, ...List.filled(40, i)]),
                  },
                },
              ],
            }, base: s.base);
          }
          final es = [
            for (var i = 0; i < 5; i++) phone('e$i-phone', base: f.base),
          ];
          for (final e in es) {
            await e.start();
          }
          final o = await Future.wait([
            for (final e in es) outcome(() => e.client!.open(b.name)),
          ]);
          for (final (i, e) in es.indexed) {
            if (o[i] case final Conversation c) {
              await e.client!.send(c, 'e$i');
            }
          }
          await finish(b.client!);
          // ignore: avoid_print
          print('T1 $paged $seed: $o ${b.got} ${b.told}');
          expect(o, everyElement(isA<Conversation>()));
          expect([...b.got]..sort(), [for (var i = 0; i < 5; i++) 'e$i']);
          expect(b.told, isEmpty);
          await end([b, ...es]);
          await s.stop();
          servers.remove(s);
        }
      }, timeout: long);
    }

    for (final most in [20, 2]) {
      test('T2 the server will not delete his two newest packages (403), and '
          'gives $most on a page. She gets one of the other three '
          '(mailbox.dart, takeKeyPackage: "Another may still be '
          'given")', () async {
        final f = await _Front.start(server.base);
        addTearDown(f.stop);
        final b = phone('bob-phone');
        final d = phone('dana-phone', base: f.base);
        await b.start();
        await d.start();
        final his = await packagesOf(b)
          ..sort(
            (x, y) => '${(y['meta']! as Map)['lastUpdated']}'.compareTo(
              '${(x['meta']! as Map)['lastUpdated']}',
            ),
          );
        final stuck = {for (final r in his.take(2)) '${r['id']}'};
        f.most = most;
        d.reply = (r) =>
            r.method == 'DELETE' && stuck.contains(r.url.pathSegments.last)
            ? (
                403,
                '{"resourceType":"OperationOutcome","issue":[{"severity":'
                    '"error","code":"forbidden"}]}',
              )
            : null;
        final o = await outcome(() => d.client!.open(b.name));
        // ignore: avoid_print
        print('T2 $most: $o, ${his.length} there');
        expect(o, isA<Conversation>());
      });
    }
  });

  group('the invitation is dated after what she wrote (review64 B2: the '
      "server's clock was put back between)", () {
    /// Gives his collects with invitations last, dated now.
    void lateInvites(_Front f) => f.change = (r, body) {
      final entries = (body['entry'] as List?) ?? const [];
      if (!collects(r) || entries.isEmpty) {
        return null;
      }
      bool welcome(Object? e) =>
          isOf((e! as Map)['resource'] as Map<String, Object?>, Label.welcome);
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

    test('L1 she rang him at once. It rings (the plan, sixty-fourth, 5: "A '
        'message for a chat not known waits for the next collect whosever it '
        'seems")', () async {
      final f = await _Front.start(server.base);
      addTearDown(f.stop);
      final d = phone('dana-phone');
      final b = phone('bob-phone', base: f.base);
      await d.start();
      await b.start();
      final c = await d.client!.open(b.name);
      await d.client!.sendCall(c, 'ring');
      lateInvites(f);
      await finish(b.client!);
      // ignore: avoid_print
      print('L1 ${b.calls} ${told(b)}');
      expect(b.calls, ['ring']);
    });

    for (final what in [
      'nothing fails',
      'request fails',
      'request is the last thing the app does',
      'store call fails',
      'store call is the last thing the app does',
    ]) {
      test('L2 she wrote, changed her key, wrote, changed it again and wrote. '
          'As he looks, each $what in turn. He reads the three once, no row '
          '(the brief of these reviews)', () async {
        final bad = <String>[];
        final n = await eachStep(by: what.startsWith('store') ? 3 : 1, (
          at,
          s,
        ) async {
          final f = await _Front.start(s.base);
          final d = phone('dana-phone', base: s.base);
          final b = phone('bob-phone', base: f.base);
          await d.start();
          await b.start();
          final c = await d.client!.open(b.name);
          await d.client!.send(c, 'm1');
          await d.client!.refreshKeys(c);
          await d.client!.send(c, 'm2');
          await d.client!.refreshKeys(c);
          await d.client!.send(c, 'm3');
          lateInvites(f);
          final inject = switch (what) {
            'store call fails' => storeFault(isStoreCall),
            'store call is the last thing the app does' => storeFault(
              isStoreCall,
              kill: true,
            ),
            'request is the last thing the app does' => wireFault(
              loseAnswer: false,
              kill: true,
            ),
            _ => wireFault(loseAnswer: false),
          };
          final done = await inject(
            b,
            what == 'nothing fails' ? null : at,
            () async {
              for (var i = 0; i < 3; i++) {
                await outcome(() => b.client!.collect());
                await settle(b.client!);
              }
            },
          );
          if (b.faults.dead) {
            await b.restart();
          }
          await finish(b.client!);
          final shown = said(b, c).reversed.toList();
          if ('$shown' != '[m1, m2, m3]' ||
              b.got.toSet().length != b.got.length ||
              rows(b.client!, c).isNotEmpty) {
            bad.add(
              'at $at ${done.hit}: $shown ${b.got} ${b.told}\n${told(b)}',
            );
          }
          await end([d, b]);
          await f.stop();
          return what == 'nothing fails' ? 0 : done.seen;
        });
        // ignore: avoid_print
        print('L2 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n'));
      }, timeout: long);
    }

    for (final fails in [false, true]) {
      test('L4 his invitation is gone and she wrote'
          '${fails ? '; the key store fails once as his phone looks whose '
                    'chat it is' : ''}. A row counts the message (client.dart, '
          '_chatWithSender: "with no row it was gone from the server with '
          'nothing shown to either")', () async {
        final d = phone('dana-phone');
        final b = phone('bob-phone');
        await d.start();
        await b.start();
        final c = await d.client!.open(b.name);
        await d.client!.send(c, 'm1');
        for (final r in await held(server.base, 'Communication')) {
          if (isOf(r, Label.welcome)) {
            await remove(server.base, 'Communication/${r['id']}');
          }
        }
        final done = await storeFault((x) => x == 'k:verifySnapshot')(
          b,
          fails ? 0 : null,
          () async {
            for (var i = 0; i < 4; i++) {
              await outcome(() => b.client!.collect());
              await settle(b.client!);
            }
          },
        );
        final left = [
          for (final r in await held(server.base, 'Communication'))
            if (isOf(r, Label.message)) r['id'],
        ];
        // ignore: avoid_print
        print('L4 ${done.hit}: ${b.told}, on the server $left\n${told(b)}');
        expect(done.hit, fails ? 'k:verifySnapshot' : null);
        expect(left.isEmpty ? b.told : [1], [1]);
      });
    }

    test('L3 his phone sees the invitation only five looks after the message: '
        'a row counts it, what she writes next is read, once, and the row '
        'stays at one (client.dart, _chatWithSender: "What was written before '
        'this phone joins can never be read")', () async {
      final f = await _Front.start(server.base);
      addTearDown(f.stop);
      final d = phone('dana-phone');
      final b = phone('bob-phone', base: f.base);
      await d.start();
      await b.start();
      final c = await d.client!.open(b.name);
      await d.client!.send(c, 'm1');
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
      await finish(b.client!, times: 5);
      final at = [...b.told];
      f.change = null;
      await finish(b.client!);
      await d.client!.send(c, 'm2');
      await bothFinish(b, d);
      // ignore: avoid_print
      print('L3 row $at, then ${b.got} ${b.told} ${told(b)}');
      expect(at, [1]);
      expect(b.got, ['m2']);
      expect(rows(b.client!, c).single.unreadable, 1);
    });
  });

  group('his Device ids come and go', () {
    test('D1 his Device is taken away 40 times, each time just after she '
        'wrote to it, the app killed every third time. He reads all 40, in '
        'order (the plan, forty-first: what waits for the old id is '
        'collected)', () async {
      final (d, b, c) = await pair();
      for (var i = 0; i < 40; i++) {
        await d.client!.send(its(d, c), 'm$i');
        await remove(server.base, 'Device/${b.client!.device}');
        if (i % 3 == 2) {
          await b.restart();
        }
        await finish(b.client!, times: 2);
      }
      // ignore: avoid_print
      print(
        'D1 ${b.got.length}, ids ${b.client!.mailbox.formerDevices.length}',
      );
      expect(b.got, ['one', for (var i = 0; i < 40; i++) 'm$i']);
      expect(b.told, isEmpty);
    }, timeout: long);

    for (final paged in [false, true]) {
      test('D2 three records of his stand there, and one or another is saved '
          'again 40 times, so the oldest is ever another'
          '${paged ? ', the server giving odd pages' : ''}. He reads what she '
          'writes, his app listening, and does not go on registering (the '
          'plan, sixtieth, 3)', () async {
        final f = await _Front.start(server.base);
        addTearDown(f.stop);
        if (paged) {
          f.pager = _Pager(Random(7));
        }
        final (d, b, c) = await pair(
          base: f.base,
          peerRetry: quick,
          setUp: (_, b) => b.deviceCheck = const Duration(milliseconds: 300),
        );
        final ids = [
          b.client!.device,
          await copyOf(b),
          await copyOf(b),
        ];
        await b.client!.listen();
        final rnd = Random(65);
        for (var i = 0; i < 40; i++) {
          await touch(ids[rnd.nextInt(3)]);
          await d.client!.send(its(d, c), 'm$i');
          await Future<void>.delayed(Duration(milliseconds: rnd.nextInt(120)));
        }
        final all = await until(() => b.got.length == 41);
        await Future<void>.delayed(const Duration(seconds: 2));
        final n = b.count('registered');
        b.wire.requests = 0;
        await Future<void>.delayed(const Duration(seconds: 3));
        // ignore: avoid_print
        print(
          'D2 $paged: $all ${b.got.length}, registered $n times, then '
          '${b.count('registered') - n}, ${b.wire.requests} requests in 3 s',
        );
        expect(b.got.toSet(), {'one', for (var i = 0; i < 40; i++) 'm$i'});
        expect(b.got, hasLength(41));
        expect(b.count('registered') - n, 0);
      }, timeout: long);
    }
  });

  group('a gap, and both act at once', () {
    for (final gap in [false, true]) {
      test(
        '${gap ? 'G2 all changes but the newest are gone from the server, '
                  'kept by neither' : 'G1 some changes are gone from the '
                  'server, kept by one, both or neither'}; both write, ring, '
        'change keys and start again at once, '
        'again and again, some with odd pages. What stands as sent is read or '
        'counted, nothing comes twice, and in the end each reads the other '
        '(the brief of these reviews; the plan, D5 and D6 of the '
        'fifty-eighth)',
        () async {
          final bad = <String>[];
          var next = 0;
          var crossed = 0;
          Future<void> round(int seed) async {
            final rnd = Random((gap ? 66000 : 65000) + seed);
            final s = await TestServer.start();
            servers.add(s);
            final f = await _Front.start(s.base);
            if (seed % 3 == 0) {
              f.pager = _Pager(Random(seed), inner: seed.isOdd);
            }
            final (d, b, c) = await pair(
              base: f.base,
              retry: quick,
              peerRetry: quick,
            );
            final ps = [d, b];
            final did = <String>[];
            final wrote = [<String>[], <String>[]];
            for (var turn = 0; turn < 3; turn++) {
              // One goes ahead while the other does not look.
              final ahead = rnd.nextInt(2);
              for (var i = 0; i < 1 + rnd.nextInt(4); i++) {
                did.add(
                  'ahead $ahead ${await outcome(
                    () => ps[ahead].client!.refreshKeys(its(ps[ahead], c)),
                  )}',
                );
              }
              final all = await commits(s.base, c);
              final some = [
                for (final r in all.skip(1))
                  if (gap ? r != all.last : rnd.nextInt(3) == 0) r,
              ];
              for (final r in some) {
                await remove(s.base, 'Communication/${r['id']}');
              }
              did.add('lost ${some.map(epochOf).toList()} of ${all.length}');
              // The one ahead can always give its own back, or the other may:
              // with neither the chat may stand still, as the plan says.
              if (gap) {
                forgetCommits(d, c);
                forgetCommits(b, c);
              }
              final forgets = gap ? 2 : rnd.nextInt(3);
              if (forgets < 2 && forgets != ahead) {
                forgetCommits(ps[forgets], c);
                did.add('forgets $forgets');
              }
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
                    case 2:
                      await outcome(
                        () => ps[p].client!.sendCall(its(ps[p], c), 'ring'),
                      );
                    case 3:
                      await outcome(() => ps[p].client!.collect());
                    default:
                      final t = '$p-$turn-$i';
                      wrote[p].add(t);
                      final o = await outcome(
                        () => ps[p].client!.send(its(ps[p], c), t),
                      );
                      did.add('$t ${o is List ? 'sent' : o}');
                  }
                  await Future<void>.delayed(
                    Duration(milliseconds: rnd.nextInt(40)),
                  );
                }
              }

              await Future.wait([act(0), act(1)]);
            }
            bool settled() =>
                d.client!.unsent(c.id).isEmpty &&
                b.client!.unsent(c.id).isEmpty;
            final quietNow = await until(
              settled,
              most: Duration(seconds: gap ? 3 : 25),
            );
            await bothFinish(d, b);
            if (gap) {
              // One behind the gap crosses it when the other writes, and what
              // was written till then is counted (the plan, fifty-eighth).
              for (final t in ['cross', 'over']) {
                await outcome(() => d.client!.send(its(d, c), '$t-0'));
                await outcome(() => b.client!.send(its(b, c), '$t-1'));
                wrote[0].add('$t-0');
                wrote[1].add('$t-1');
                await until(settled, most: const Duration(seconds: 10));
                await bothFinish(d, b);
              }
            }
            final l1 = await outcome(() => d.client!.send(its(d, c), 'end0'));
            final l2 = await outcome(() => b.client!.send(its(b, c), 'end1'));
            await until(
              () => d.got.contains('end1') && b.got.contains('end0'),
              most: const Duration(seconds: 25),
            );
            await bothFinish(d, b);
            crossed += d.count('gap-crossed') + b.count('gap-crossed');
            final wrong = <String>[
              if (!(gap ? settled() : quietNow)) 'unsent stays',
            ];
            for (final p in [0, 1]) {
              final peer = ps[1 - p];
              final shown = said(peer, c);
              final missing = [
                for (final t in [...wrote[p], 'end$p'])
                  if (!shown.contains(t)) t,
              ];
              final counted = rows(
                peer.client!,
                c,
              ).fold(0, (n, m) => n + m.unreadable);
              if (missing.length != counted) {
                wrong.add('of $p missing $missing, counted $counted');
              }
              if (missing.contains('end$p')) {
                wrong.add('end$p not read');
              }
              if (peer.got.toSet().length != peer.got.length) {
                wrong.add('twice ${peer.got}');
              }
            }
            if (wrong.isNotEmpty) {
              bad.add(
                '$seed: $wrong $l1 $l2\n${did.join(', ')}\n${told(d)}\n\n'
                '${told(b)}',
              );
            }
            // ignore: avoid_print
            print('${gap ? 'G2' : 'G1'} $seed: $wrong');
            await end([d, b]);
            await f.stop();
            await s.stop();
            servers.remove(s);
          }

          await Future.wait([
            for (var w = 0; w < 4; w++)
              () async {
                while (next < (gap ? 24 : 60)) {
                  await round(next++);
                }
              }(),
          ]);
          // ignore: avoid_print
          print(
            '${gap ? 'G2' : 'G1'} crossed $crossed, ${bad.length} bad',
          );
          expect(bad, isEmpty, reason: bad.take(4).join('\n\n\n'));
        },
        timeout: long,
      );
    }
  });

  group('a slow link', () {
    test('S1 his link gives 6 kB a second with half a second before each '
        'answer, the server odd pages. She writes twenty, changes her key '
        'twice, he answers; each is read once, in order, no row '
        '(docs/NETWORK-CONDITIONS.md, P1: 50 kbit/s)', () async {
      final f = await _Front.start(server.base);
      addTearDown(f.stop);
      f.pager = _Pager(Random(5));
      final (d, b, c) = await pair(base: f.base, peerRetry: quick);
      b.link
        ..bytesPerSecond = 6250
        ..delay = () => const Duration(milliseconds: 500);
      for (var i = 0; i < 20; i++) {
        await d.client!.send(its(d, c), 'm$i');
        if (i == 7 || i == 14) {
          await d.client!.refreshKeys(its(d, c));
        }
      }
      final w = Stopwatch()..start();
      final o = await Future.wait([
        outcome(() => b.client!.collect()),
        outcome(() => b.client!.send(its(b, c), 'his')),
      ]);
      await until(
        () => b.got.length == 21 && b.client!.unsent(c.id).isEmpty,
        most: const Duration(minutes: 5),
      );
      final took = w.elapsed;
      await finish(d.client!);
      // ignore: avoid_print
      print('S1 $o after $took, ${b.got} ${d.got}');
      expect(b.got, ['one', for (var i = 0; i < 20; i++) 'm$i']);
      expect(d.got, ['his']);
      expect(b.told, isEmpty);
    }, timeout: long);
  });

  group('parts few tests touch', () {
    test('O1 her chat with him is on her phone, and his Device has been taken '
        'off the server, his app closed. Start chat gives her the chat '
        '(Client.open: "The one conversation with the phone named [peerName]: '
        'returned if it exists")', () async {
      final (d, b, c) = await pair();
      await b.kill();
      b.client = null;
      for (final r in await held(server.base, 'Device')) {
        if (r['id'] != d.client!.device) {
          await remove(server.base, 'Device/${r['id']}');
        }
      }
      final o = await outcome(() => d.client!.open(b.name));
      // ignore: avoid_print
      print('O1 $o');
      expect(o, isA<Conversation>());
      expect(conversationKey((o as Conversation).id), conversationKey(c.id));
    });

    for (final slash in ['', '/']) {
      test('O2 the server address is typed with "$slash" at its end. Signing '
          'in works as the rest does (the plan, sixty-first: "a server address '
          'typed with a slash at its end now works")', () async {
        final s = await TestServer.start(devMode: false);
        servers.add(s);
        final base = Uri.parse('${s.base}$slash');
        const password = 'Correct-horse-battery-9';
        final made = await outcome(
          () => register(
            base: base,
            username: 'alice',
            password: password,
          ).then((_) => 'made'),
        );
        final token = await outcome(
          () => login(base: base, username: 'alice', password: password),
        );
        // ignore: avoid_print
        print('O2 "$slash": $made ${token.runtimeType} $token');
        expect(made, 'made');
        expect(token, isA<String>());
      });
    }

    test('O3 both are in the app, she gives up a message as its tick comes, '
        'many times over, his phone fast. None is on his phone and gone from '
        'hers for good (ruled: one given up may have arrived, and then it '
        'comes back as sent with its tick)', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      await d.client!.listen();
      await b.client!.listen();
      final gone = <String>[];
      for (var i = 0; i < 30; i++) {
        d.wire
          ..loseNextPostAnswer = true
          ..failPostsAfterLoss = true;
        await outcome(() => d.client!.send(its(d, c), 'm$i'));
        await Future<void>.delayed(Duration(milliseconds: i * 4));
        for (final u in d.client!.unsent(c.id)) {
          if (await outcome(() => d.client!.discard(u)) == true) {
            gone.add(u.text);
          }
        }
        d.wire
          ..failPosts = false
          ..failPostsAfterLoss = false;
      }
      await until(() => d.client!.unsent(c.id).isEmpty);
      await bothFinish(b, d);
      final his = said(b, c).toSet();
      final hers = said(d, c).toSet();
      // ignore: avoid_print
      print(
        'O3 gave up ${gone.length}, he has ${his.length}, she ${hers.length}',
      );
      expect(his.difference(hers), isEmpty);
      expect(hers.difference(his), isEmpty);
      expect(b.got.toSet(), hasLength(b.got.length));
    }, timeout: long);

    test('O4 a hundred and thirty messages of both, six unsent for a dead '
        "link, read in pages of 7 by the last one's place: each once, newest "
        'first, as in one page (Client.messages)', () async {
      final (d, b, c) = await pair();
      for (var i = 0; i < 65; i++) {
        await d.client!.send(its(d, c), 'd$i');
        await b.client!.send(its(b, c), 'b$i');
        if (i % 9 == 0) {
          await bothFinish(d, b, rounds: 1);
        }
      }
      await bothFinish(d, b);
      d.wire.failPosts = true;
      for (var i = 0; i < 6; i++) {
        await outcome(() => d.client!.send(its(d, c), 'u$i'));
      }
      final paged = <String>[];
      Place? after;
      while (true) {
        final page = d.client!.messages(c.id, olderThan: after, limit: 7);
        if (page.isEmpty) {
          break;
        }
        paged.addAll([for (final m in page) m.text]);
        after = page.last.place;
      }
      final one = [
        for (final m in d.client!.messages(c.id, limit: 500)) m.text,
      ];
      // ignore: avoid_print
      print('O4 ${paged.length} ${one.length}');
      expect(paged, one);
      expect(one, hasLength(131));
      expect(d.client!.unsent(c.id), hasLength(6));
    });
  });
}
