// Sixty-fourth fresh review of F01 step 3 (2027-01-01, against r63-fixes): new
// tests of a server that pages as R4B lets it (short, empty and remark-only
// pages, links of its own inner address), sends that go round five times, a
// wide gap crossed with a fault at each step, many blobs for chats not known,
// sign-ins let in again during a back-off, and older parts few tests touch.
// The harness classes are review 37's and 51's, imported; the helpers other
// reviews' main() keep to themselves are repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random, min;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/src/content.dart' show Status, bytesOfHex;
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

/// [_was] at another address, its files and keys the same.
class _Same extends QPhone {
  _Same(this._was, Uri base) : super(_was.name, _was.dir, base);
  final QPhone _was;

  @override
  Uint8List get storageKey => _was.storageKey;

  @override
  Future<Identity> get identity => _was.identity;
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
    tmp = Directory.systemTemp.createTempSync('review64');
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

  Map<String, Object?> withNext(Map<String, Object?> body, String url) => {
    ...body,
    'link': [
      for (final l in (body['link'] as List?) ?? const [])
        if ((l as Map)['relation'] != 'next') l,
      {'relation': 'next', 'url': url},
    ],
  };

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

  group('a server that gives short pages, empty ones and ones with only a '
      'remark (the plan, sixty-third, 5: "All searches that page go through '
      'one reader")', () {
    for (final inner in [false, true]) {
      test('P1 ${inner ? 'its links give an address only it knows; ' : ''}two '
          'people start a chat, write forty, change keys, start again, give '
          'a message up, and five others start a chat with him. All is read '
          'once, in order, and his key packages stay five', () async {
        final f = await _Front.start(server.base, prefix: '/fhir');
        addTearDown(f.stop);
        f.pager = _Pager(Random(64), inner: inner);
        final (d, b, c) = await pair(
          base: f.base,
          setUp: (d, b) => b.deviceCheck = quick,
        );
        final sent = <String>[];
        for (var i = 0; i < 40; i++) {
          await d.client!.send(its(d, c), 'm$i');
          sent.add('m$i');
          if (i % 13 == 5) {
            await d.client!.refreshKeys(its(d, c));
          }
          if (i == 20) {
            await d.restart();
          }
        }
        final had = <int>[];
        final problems = await finish(b.client!, times: 2);
        had.add(await b.client!.mailbox.keyPackagesHeld());
        // Its answer lost, the copy taken back.
        d.wire.loseNextPostAnswer = true;
        final lost = await outcome(() => d.client!.send(its(d, c), 'never'));
        final u = d.client!.unsent(c.id);
        final gave = u.isEmpty
            ? 'nothing unsent'
            : await outcome(() => d.client!.discard(u.single));
        await b.restart();
        for (var i = 0; i < 5; i++) {
          final e = phone('e$i-phone', base: f.base);
          await e.start();
          final o = await e.client!.open(b.name);
          await e.client!.send(o, 'e$i');
        }
        for (var i = 0; i < 3; i++) {
          problems.addAll(await finish(b.client!, times: 1));
          await Future<void>.delayed(const Duration(milliseconds: 250));
          had.add(await b.client!.mailbox.keyPackagesHeld());
        }
        await finish(d.client!);
        final ticks = [
          for (final m in d.client!.messages(c.id, limit: 100)) m.ticks[b.name],
        ];
        // ignore: avoid_print
        print(
          'P1 $inner: ${f.pager!.pages} pages, ${f.pager!.empties} empty, '
          '$lost $gave, held $had, $problems, ${b.got}',
        );
        expect(b.got, ['one', ...sent, for (var i = 0; i < 5; i++) 'e$i']);
        expect(b.told, isEmpty);
        expect(gave, true);
        expect(problems, isEmpty);
        expect(had.last, 5);
        expect(ticks, everyElement(Status.delivered.code));
      });
    }

    for (final what in ['empty', 'remark']) {
      test('P2 the server holds two copies of her invitation, its answer lost, '
          'and the look for them begins with a page that is empty or holds '
          'only a remark ($what) and has a next link (the plan, sixtieth, 6: '
          '"The server has it, so it is taken as sent"). It is, and what she '
          'writes goes', () async {
        final f = await _Front.start(server.base);
        addTearDown(f.stop);
        final d = phone('dana-phone', base: f.base, retry: quick);
        final b = phone('bob-phone');
        await d.start();
        await b.start();
        // Held back from trying again until the copy is there.
        d.wire.gate = (_, posted) async {
          if (posted == Label.welcome.code && !d.wire.failPosts) {
            d.wire
              ..gate = null
              ..failPostsAfterLoss = true
              ..loseNextPostAnswer = true;
          }
        };
        final first = await outcome(() => d.client!.open(b.name));
        final c = first as Conversation;
        final up = (await held(server.base, 'Communication')).firstWhere(
          (r) => jsonEncode(r['category']).contains('"${Label.welcome.code}"'),
        );
        await post(up, {});
        var given = 0;
        f.change = (r, body) {
          final q = r.uri.queryParameters;
          if (r.method != 'GET' ||
              !'${q['identifier']}'.contains(uploadSystem) ||
              q.containsKey('page')) {
            return null;
          }
          given++;
          return withNext(
            {
              ...body,
              'entry': [
                if (what == 'remark')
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
            },
            '${r.uri.replace(queryParameters: {...q, 'page': '2'})}',
          );
        };
        d.wire
          ..failPosts = false
          ..failPostsAfterLoss = false;
        final after = await outcome(() => d.client!.send(c, 'after'));
        await until(
          () => d.client!.unsent(c.id).isEmpty,
          most: const Duration(seconds: 5),
        );
        final unsent = [for (final m in d.client!.unsent(c.id)) m.text];
        await finish(b.client!);
        // ignore: avoid_print
        print(
          'P2 $what: $first, given $given, unsent $unsent, $after\n'
          '${b.got} ${told(d)}',
        );
        expect(given, isPositive, reason: 'the harness');
        expect(unsent, isEmpty);
        expect(b.got, ['after']);
      });
    }

    for (final url in ['http://[bad', 'urn:uuid:1', '::::', 'mailto:a@b']) {
      test('P3 an empty page with the next link "$url". She is told the link '
          'failed, and what she writes goes once it is right (Mailbox._send: '
          '"comes back as a MailboxError, so callers catch one '
          'type")', () async {
        final f = await _Front.start(server.base);
        addTearDown(f.stop);
        final (d, b, c) = await pair(base: f.base, retry: quick);
        f.change = (r, body) =>
            body['resourceType'] == 'Bundle' &&
                !r.uri.queryParameters.containsKey('_summary')
            ? withNext({...body, 'entry': <Object?>[]}, url)
            : null;
        final got = <String, Object>{
          'send': await outcome(() => d.client!.send(its(d, c), 'two')),
          'call': await outcome(() => d.client!.sendCall(its(d, c), 'ring')),
          'open': await outcome(() => d.client!.open('carol-phone')),
          'collect': await outcome(() => b.client!.collect()),
          'keys': await outcome(() => b.client!.refreshKeys(its(b, c))),
        };
        f.change = null;
        await until(() => d.client!.unsent(c.id).isEmpty);
        await finish(b.client!);
        // ignore: avoid_print
        print('P3 $url: $got ${b.got}');
        expect(b.got, ['one', 'two']);
        for (final MapEntry(:key, :value) in got.entries) {
          expect(
            value,
            // Done is right too: none of these needs every page.
            isNot(isA<Error>()),
            reason: '$key ${value.runtimeType}',
          );
        }
      });
    }

    test('P4 three people only listen; they write, call, change keys, start '
        'again, all at once, every search paged so. Each message comes once, '
        'no row stays', () async {
      final bad = <String>[];
      var next = 0;
      var messages = 0;
      Future<void> round(int seed) async {
        final rnd = Random(64000 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final f = await _Front.start(s.base);
        f.pager = _Pager(Random(seed), inner: seed.isOdd);
        final ps = [
          for (final n in ['dana', 'bob', 'carol'])
            phone('$n-phone', base: f.base, retry: quick)
              ..keyMessages = 4
              ..deviceCheck = const Duration(seconds: 1)
              ..inviteWait = const Duration(seconds: 5),
        ];
        for (final p in ps) {
          await p.start();
          await p.client!.listen();
        }
        final wrote = <({int from, int to, String text})>[];
        final chats = <String, Set<String>>{};
        final did = <String>[];
        String two(int a, int b) => a < b ? '$a$b' : '$b$a';
        Future<void> person(int p) async {
          for (var i = 0; i < 14; i++) {
            final q = (p + 1 + rnd.nextInt(2)) % 3;
            switch (rnd.nextInt(8)) {
              case 0:
                final k = chats[two(p, q)]?.first;
                if (k != null) {
                  final r = await outcome(
                    () => ps[p].client!.refreshKeys(
                      ps[p].realKeys.conversation(bytesOfHex(k)),
                    ),
                  );
                  did.add('keys $p$q $r');
                }
              case 1 when rnd.nextInt(3) == 0:
                did.add('start $p');
                await ps[p].client!.close();
                await ps[p].restart();
                await outcome(ps[p].client!.listen);
              default:
                final o = await outcome(
                  () => ps[p].client!.open(ps[q].name),
                );
                if (o is! Conversation) {
                  did.add('open $p$q $o');
                  continue;
                }
                (chats[two(p, q)] ??= {}).add(conversationKey(o.id));
                final t = '$p$q-$i';
                final r = await outcome(() => ps[p].client!.send(o, t));
                did.add('$t ${r is List ? 'sent' : r}');
                wrote.add((from: p, to: q, text: t));
            }
            await Future<void>.delayed(
              Duration(milliseconds: rnd.nextInt(80)),
            );
          }
        }

        await Future.wait([for (var p = 0; p < 3; p++) person(p)]);
        List<String> shown(int p, int q) => [
          for (final k in chats[two(p, q)] ?? const <String>{})
            ...said(ps[q], ps[q].realKeys.conversation(bytesOfHex(k))),
        ];
        await until(
          () => wrote.every((m) => shown(m.from, m.to).contains(m.text)),
          most: const Duration(seconds: 40),
        );
        await Future<void>.delayed(const Duration(milliseconds: 600));
        messages += wrote.length;
        final wrong = [
          for (final m in wrote)
            if (shown(m.from, m.to).where((t) => t == m.text).length != 1)
              'not once: ${m.text} of ${shown(m.from, m.to)}',
          for (final e in chats.entries)
            if (e.value.length != 1) 'two chats ${e.key}',
          for (final p in ps)
            if (p.got.toSet().length != p.got.length) '${p.name} twice',
          for (final e in chats.entries)
            for (final p in e.key.split('').map(int.parse))
              for (final k in e.value)
                if (rows(
                  ps[p].client!,
                  ps[p].realKeys.conversation(bytesOfHex(k)),
                ).isNotEmpty)
                  '$p has a row in ${e.key}',
        ];
        if (wrong.isNotEmpty) {
          bad.add(
            '$seed: $wrong\n${did.join(', ')}\n'
            '${[for (final p in ps) told(p)].join('\n')}',
          );
        }
        await end(ps);
        await f.stop();
        await s.stop();
        servers.remove(s);
      }

      await Future.wait([
        for (var w = 0; w < 4; w++)
          () async {
            while (next < 24) {
              await round(next++);
            }
          }(),
      ]);
      // ignore: avoid_print
      print('P4 $messages messages, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.take(4).join('\n\n'));
    }, timeout: long);

    test('P5 twenty packages not his stand before his one good one, and as she '
        'looks through them one in front goes between two pages. She gets his '
        '(the plan, fifty-third, 7: "others are looked past, up to '
        '1,000")', () async {
      final f = await _Front.start(server.base);
      addTearDown(f.stop);
      final b = phone('bob-phone');
      final d = phone('dana-phone', base: f.base);
      await b.start();
      await d.start();
      bool isKp(Map<String, Object?> r) =>
          jsonEncode(r['category']).contains('"${Label.keyPackage.code}"');
      final all = await held(server.base, 'Communication');
      final me = 'Device/${b.client!.device}';
      final his = [
        for (final r in all)
          if (isKp(r) && (r['sender']! as Map)['reference'] == me) r,
      ];
      final hers = all.firstWhere(
        (r) => isKp(r) && (r['sender']! as Map)['reference'] != me,
      );
      for (final r in his.skip(1)) {
        await remove(server.base, 'Communication/${r['id']}');
      }
      final front = [
        // His is the first of her second page of twenty.
        for (var i = 0; i < 20; i++)
          await post(hers, {'sender': his[0]['sender']}),
      ];
      var pages = 0;
      f.before = (r) async {
        if ('${r.uri.queryParameters['category']}'.endsWith(
              Label.keyPackage.code,
            ) &&
            '${r.uri.queryParameters['sender']}' == me &&
            pages++ == 1) {
          await remove(server.base, 'Communication/${front[3]}');
        }
      };
      final o = await outcome(() => d.client!.open(b.name));
      // ignore: avoid_print
      print('P5 $o after $pages pages');
      expect(pages, greaterThan(1), reason: 'the harness');
      expect(o, isA<Conversation>());
    });
  });

  group('a key change gets in front', () {
    for (final junk in [false, true]) {
      test('C1 of his message five times over${junk ? ', a junk commit '
                    'posted ahead of each' : ''}, and of his call. He is told '
          'neither went; left alone the message goes, she reads it once, no '
          'row stays, and he sees it delivered (Client._inStep: "Given up '
          'after _rejoinTries, the message not sent")', () async {
        final (d, b, c) = await pair(peerRetry: quick);
        final first = (await commits(server.base, c)).first;
        var crossed = 0;
        b.wire.gate = (what, posted) async {
          if (posted != Label.message.code && posted != Label.call.code) {
            return;
          }
          crossed++;
          await d.client!.refreshKeys(its(d, c));
          if (junk) {
            await post(first, {
              'identifier': [
                {
                  'system': commitSystem,
                  'value':
                      '${conversationKey(c.id)}:'
                      '${await its(d, c).epoch() + BigInt.two}',
                },
              ],
            });
          }
        };
        final o = await outcome(() => b.client!.send(its(b, c), 'his'));
        final n = crossed;
        final call = await outcome(
          () => b.client!.sendCall(its(b, c), 'ring'),
        );
        await finish(d.client!, times: 1);
        final before = [...d.got, ...d.calls];
        b.wire.gate = null;
        final went = await until(() => b.client!.unsent(c.id).isEmpty);
        await bothFinish(d, b);
        final again = await outcome(
          () => b.client!.sendCall(its(b, c), 'ring 2'),
        );
        await finish(d.client!);
        await finish(b.client!);
        final tick = b.client!
            .messages(c.id)
            .where((m) => m.text == 'his')
            .map((m) => m.ticks[d.name]);
        // ignore: avoid_print
        print(
          'C1 junk $junk: $o after $n, call $call, she had $before, then '
          '${d.got} ${d.calls} told ${d.told}, $again, tick $tick\n'
          '${told(b)}\n${told(d)}',
        );
        expect(went, isTrue);
        expect(d.got, ['his']);
        expect(rows(d.client!, c), isEmpty);
        expect(d.calls.where((t) => t == 'ring 2'), hasLength(1));
        expect(tick, [Status.delivered.code]);
        expect(said(b, c), said(d, c));
      });
    }

    test('C2 she changes her key without a pause while he writes thirty and '
        'calls ten times, both listening; then each in turn is killed at a '
        'time of its own. In the end she reads all once, in his order, no row '
        'stays, and a call that was taken rang', () async {
      final bad = <String>[];
      for (var seed = 0; seed < 12; seed++) {
        final rnd = Random(6420 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final (d, b, c) = await pair(
          base: s.base,
          retry: quick,
          peerRetry: quick,
        );
        await d.client!.listen();
        await b.client!.listen();
        var on = true;
        final changing = () async {
          while (on) {
            await outcome(() => d.client!.refreshKeys(its(d, c)));
            await Future<void>.delayed(Duration(milliseconds: rnd.nextInt(8)));
          }
        }();
        final rang = <String>[];
        var killed = false;
        for (var i = 0; i < 40; i++) {
          if (i % 4 == 3) {
            final r = await outcome(
              () => b.client!.sendCall(its(b, c), 'ring $i'),
            );
            if (r == 'done') {
              rang.add('ring $i');
            }
          } else {
            await outcome(() => b.client!.send(its(b, c), 'm$i'));
          }
          if (seed.isOdd && i == 10 + seed) {
            killed = true;
            await b.restart();
            await b.client!.listen();
          }
        }
        on = false;
        await changing;
        final want = [
          for (var i = 0; i < 40; i++)
            if (i % 4 != 3) 'm$i',
        ];
        await until(
          () =>
              want.every(said(d, c).contains) &&
              rang.every(d.calls.contains) &&
              rows(d.client!, c).isEmpty,
        );
        await finish(b.client!, times: 2);
        final hers = said(d, c).reversed.skip(1).toList();
        if (hers.toSet().length != hers.length ||
            hers.length != want.length ||
            '$hers' != '${said(b, c).reversed.skip(1).toList()}' ||
            (!killed && '$hers' != '$want') ||
            rows(d.client!, c).isNotEmpty ||
            !rang.every(d.calls.contains)) {
          bad.add(
            '$seed: $hers\nhis ${said(b, c)}\nrang $rang ${d.calls}\n'
            'rows ${rows(d.client!, c).length}\n${told(b)}\n${told(d)}',
          );
        }
        // ignore: avoid_print
        print(
          'C2 $seed: ${b.count('crossed-key-change')} crossed, '
          '${rang.length} rang, ${bad.length} bad',
        );
        await end([d, b]);
        await s.stop();
        servers.remove(s);
      }
      expect(bad, isEmpty, reason: bad.take(3).join('\n\n'));
    }, timeout: long);
  });

  group('a gap of twenty changes, all but the last gone from the server', () {
    for (final (what, by) in [
      ('request fails', 1),
      ('answer is lost', 1),
      ('request is the last thing the app does', 1),
      ('store call fails', 5),
      ('store call is the last thing the app does', 5),
    ]) {
      test('G1 she has written past it. As he crosses, each $what'
          '${by > 1 ? ' (every ${by}th)' : ''}. Each then reads the other, '
          'hers of before read or counted, nothing twice (the plan, D5, D6 of '
          'the fifty-eighth)', () async {
        final bad = <String>[];
        final n = await eachStep(by: by, (at, s) async {
          final (d, b, c) = await pair(base: s.base);
          for (var i = 0; i < 20; i++) {
            await d.client!.refreshKeys(its(d, c));
          }
          final all = await commits(s.base, c);
          for (final r in all.sublist(all.length - 20, all.length - 1)) {
            await remove(s.base, 'Communication/${r['id']}');
          }
          final o = await outcome(() => d.client!.send(its(d, c), 'over'));
          final inject = switch (what) {
            'request fails' => wireFault(loseAnswer: false),
            'answer is lost' => wireFault(loseAnswer: true),
            'store call fails' => storeFault(isStoreCall),
            'store call is the last thing the app does' => storeFault(
              isStoreCall,
              kill: true,
            ),
            _ => wireFault(loseAnswer: false, kill: true),
          };
          final done = await inject(b, at, () async {
            // The first look leaves it as not reached yet; a later one
            // crosses.
            for (var i = 0; i < 3; i++) {
              await outcome(() => b.client!.collect());
              await settle(b.client!);
            }
          });
          if (at >= done.seen) {
            // ignore: avoid_print
            print('G1 $what, none at $at: ${done.seen} steps, ${told(b)}');
          }
          if (b.faults.dead) {
            await b.restart();
          }
          final problems = <String>[
            ...await finish(b.client!),
            ...await finish(d.client!, times: 2),
          ];
          final o2 = await outcome(() => b.client!.send(its(b, c), 'his'));
          final o3 = await outcome(() => d.client!.send(its(d, c), 'hers'));
          await bothFinish(b, d);
          final counted = rows(
            b.client!,
            c,
          ).fold(0, (n, m) => n + m.unreadable);
          final hers = said(b, c);
          if (!hers.contains('hers') ||
              hers.toSet().length != hers.length ||
              (o is! Exception && !hers.contains('over') && counted != 1) ||
              (hers.contains('over') && counted != 0) ||
              !d.got.contains('his') ||
              d.got.toSet().length != d.got.length ||
              rows(d.client!, c).isNotEmpty ||
              problems.isNotEmpty) {
            bad.add(
              'at $at ${done.hit}: $o $o2 $o3, he $hers counted $counted, she '
              '${d.got}, $problems\n${told(b)}\n${told(d)}',
            );
          }
          await end([d, b]);
          return done.seen;
        });
        // ignore: avoid_print
        print('G1 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(4).join('\n\n'));
      }, timeout: long);
    }
  });

  group('each waits for the other', () {
    for (final again in [false, true]) {
      test('U1 the server lost the change that led to the epoch both are in, '
          'and neither phone has kept it${again ? '; both start again' : ''}. '
          'Both write, more than once. Nothing stands as sent that the other '
          'did not read, nothing hangs, and in the end each reads the other '
          '(the brief of these reviews: "two people end in one '
          'chat")', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await d.client!.refreshKeys(its(d, c));
        await bothFinish(b, d, rounds: 1);
        final last = (await commits(server.base, c)).last;
        await remove(server.base, 'Communication/${last['id']}');
        forgetCommits(b, c);
        forgetCommits(d, c);
        if (again) {
          await Future.wait([d.restart(), b.restart()]);
        }
        final o = await Future.wait([
          outcome(() => d.client!.send(its(d, c), 'hers')),
          outcome(() => b.client!.send(its(b, c), 'his')),
        ]).timeout(const Duration(seconds: 30));
        await bothFinish(b, d, rounds: 2);
        final tap = await outcome(() => d.client!.open(b.name));
        await until(
          () => b.got.contains('hers') && d.got.contains('his'),
          most: const Duration(seconds: 15),
        );
        final wrong = [
          if (!b.got.contains('hers') && d.client!.unsent(c.id).isEmpty)
            'hers stands as sent',
          if (!d.got.contains('his') && b.client!.unsent(c.id).isEmpty)
            'his stands as sent',
        ];
        // ignore: avoid_print
        print(
          'U1 again $again: $o, tap $tap, he ${b.got} she ${d.got}, unsent '
          '${d.client!.unsent(c.id).length} ${b.client!.unsent(c.id).length}'
          '\n${told(b)}\n${told(d)}',
        );
        expect(wrong, isEmpty);
        expect(b.got, contains('hers'));
        expect(d.got, contains('his'));
      });
    }
  });

  group('blobs for chats his phone does not know', () {
    /// A copy of [r] with another conversation id of the same length, [n].
    Map<String, Object?> strayOf(Map<String, Object?> r, Uint8List id, int n) {
      final att = ((r['payload']! as List).first as Map).values.first as Map;
      final bytes = base64.decode(att['data'] as String);
      var at = -1;
      for (var i = 0; i + id.length <= bytes.length && at < 0; i++) {
        var same = true;
        for (var j = 0; j < id.length && same; j++) {
          same = bytes[i + j] == id[j];
        }
        at = same ? i : -1;
      }
      bytes
        ..[at] = n
        ..[at + 1] = n >> 8
        ..[at + 2] = 64;
      return {
        'payload': [
          {
            'contentAttachment': {
              'contentType': att['contentType'],
              'data': base64.encode(bytes),
            },
          },
        ],
      };
    }

    for (final how in ['', 'killed', 'fail']) {
      test('B1 eighty at once, among messages of Dana and Carol'
          '${switch (how) {
            'killed' => '; the app is killed after the first look',
            'fail' => '; every third look or deletion fails for a while',
            _ => '',
          }}. He reads theirs at the first look, in order, once, no row, and '
          'the strays go (the plan, fifty-second, A1: "once only, and what '
          'comes after it is read meanwhile")', () async {
        final (d, b, c) = await pair();
        final e = phone('carol-phone');
        await e.start();
        final ce = await e.client!.open(b.name);
        await finish(b.client!, times: 1);
        await d.client!.send(its(d, c), 'd0');
        final model = (await held(server.base, 'Communication')).firstWhere(
          (r) => jsonEncode(r['category']).contains('"${Label.message.code}"'),
        );
        for (var i = 0; i < 80; i++) {
          await post(
            model,
            {...strayOf(model, c.id, i), 'identifier': null}
              ..removeWhere((k, v) => false),
          );
          if (i % 20 == 10) {
            await d.client!.send(its(d, c), 'd$i');
            await e.client!.send(ce, 'e$i');
          }
        }
        if (how == 'fail') {
          var n = 0;
          b.wire.gate = (what, _) async {
            if (n++ % 3 == 2 && n < 200) {
              throw http.ClientException('link down');
            }
          };
        }
        final o = await outcome(() => b.client!.collect());
        final at = [...b.got];
        if (how == 'killed') {
          await b.restart();
        }
        await finish(b.client!, times: how == 'fail' ? 8 : 3);
        b.wire.gate = null;
        await finish(b.client!);
        final left = [
          for (final r in await held(server.base, 'Communication'))
            if (jsonEncode(r['recipient'] ?? '').contains(b.client!.device) &&
                jsonEncode(r['category']).contains('"${Label.message.code}"'))
              r['id'],
        ];
        final want = [
          'one',
          'd0',
          for (final i in [10, 30, 50, 70]) ...['d$i', 'e$i'],
        ];
        // ignore: avoid_print
        print(
          'B1 $how: $o, at the first $at, then ${b.got}, left '
          '${left.length}, rows ${b.told}, ${b.wire.requests} requests',
        );
        expect(b.got, want);
        if (how == '') {
          expect(at, want);
        }
        expect(left, isEmpty);
        expect(b.told, isEmpty);
      });
    }

    test('B2 the server dates her invitation after the message she wrote '
        'next (its clock was put back between the two: a server other than '
        'fhirant may date by its clock alone), and gives them so. He reads '
        'her, no row (the brief: no message lost, no wrong "could not be '
        'read" row)', () async {
      final f = await _Front.start(server.base);
      addTearDown(f.stop);
      final d = phone('dana-phone');
      final b = phone('bob-phone', base: f.base);
      await d.start();
      await b.start();
      final c = await d.client!.open(b.name);
      await d.client!.send(c, 'two');
      f.change = (r, body) {
        final entries = (body['entry'] as List?) ?? const [];
        if (!collects(r) || entries.isEmpty) {
          return null;
        }
        bool welcome(Object? e) =>
            jsonEncode(((e! as Map)['resource'] as Map)['category']).contains(
              '"${Label.welcome.code}"',
            );
        final last = DateTime.now().toUtc().toIso8601String();
        return {
          ...body,
          'entry': [
            ...entries.where((e) => !welcome(e)),
            for (final e in entries.where(welcome))
              {
                ...e as Map<String, Object?>,
                'resource': {
                  ...e['resource']! as Map<String, Object?>,
                  'meta': {'lastUpdated': last},
                },
              },
          ],
        };
      };
      await finish(b.client!);
      // ignore: avoid_print
      print('B2 ${b.got} ${b.told} ${told(b)}');
      expect(b.got, ['two']);
      expect(b.told, isEmpty);
    });
  });

  group('copies of his Device', () {
    test('D1 200 copies are there and somebody takes them away one at a time, '
        'the oldest first, his own among the first; his phone looks in '
        'between. The server takes request lines of 8000 octets (RFC 9110 '
        'section 4.1, as the plan cites it, sixty-second, 3). He still reads '
        'what Dana writes', () async {
      final f = await _Front.start(server.base);
      addTearDown(f.stop);
      f.longest = 8000;
      final (d, b, c) = await pair(
        setUp: (_, b) => b.deviceCheck = const Duration(milliseconds: 1),
      );
      await b.kill();
      phones.remove(b);
      final same = _Same(b, f.base)
        ..retry = quiet
        ..deviceCheck = const Duration(milliseconds: 1);
      phones.add(same);
      await same.start();
      final ids = [same.client!.device];
      for (var i = 0; i < 200; i++) {
        ids.add(await copyOf(same));
      }
      var bad = 0;
      for (final id in ids.take(200)) {
        await remove(server.base, 'Device/$id');
        bad += (await finish(same.client!, times: 1)).length;
      }
      final o = await outcome(() => d.client!.send(its(d, c), 'two'));
      final problems = await finish(same.client!);
      // ignore: avoid_print
      print(
        'D1 $o ${same.got}, kept ${same.client!.mailbox.formerDevices.length}, '
        'too long ${f.tooLong}, threw $bad, ${problems.take(1)}',
      );
      expect(same.got, contains('two'));
    }, timeout: long);

    for (final what in [
      'request fails',
      'request is the last thing the app does',
      'store call fails',
      'store call is the last thing the app does',
    ]) {
      test('D2 a copy comes and his phone finds it; each $what in turn as it '
          'looks. Then his own record is saved again, she writes, and the '
          'copy is removed. He reads her, once (the plan, sixty-third, '
          '4)', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(
            base: s.base,
            setUp: (_, b) => b.deviceCheck = const Duration(milliseconds: 1),
          );
          final copy = await copyOf(b, base: s.base);
          final inject = switch (what) {
            'request fails' => wireFault(loseAnswer: false),
            'store call fails' => storeFault(isStoreCall),
            'store call is the last thing the app does' => storeFault(
              isStoreCall,
              kill: true,
            ),
            _ => wireFault(loseAnswer: false, kill: true),
          };
          final done = await inject(b, at, () async {
            await b.client!.collect();
            await settle(b.client!);
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await b.client!.lookSettled;
          });
          if (b.faults.dead) {
            await b.restart();
          }
          await finish(b.client!, times: 2);
          final knew = b.client!.mailbox.formerDevices.contains(copy);
          // Killed here, so that only what was saved is known.
          await touch(b.client!.device, base: s.base);
          await d.client!.send(its(d, c), 'two');
          await b.kill();
          await remove(s.base, 'Device/$copy');
          await b.start();
          await finish(b.client!);
          if ('${b.got}' != '[one, two]' || b.told.isNotEmpty) {
            bad.add('at $at ${done.hit}: knew $knew ${b.got}\n${told(b)}');
          }
          await end([d, b]);
          return done.seen;
        });
        // ignore: avoid_print
        print('D2 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(4).join('\n\n'));
      }, timeout: long);
    }
  });

  group('the sign-in is let in again during a back-off', () {
    for (final when in [0, 300, 1500]) {
      test('S1 the server was away long enough for each wait to be the '
          'longest (6.4 s at a retry of 200 ms), then his sign-in is refused, '
          'and he is let in ${when}ms after that is known. What he wrote '
          'goes, his read tick goes, and he reads and hears her, within 2 s '
          '(Client.resume: "collects, and sends the ticks that '
          'waited")', () async {
        final f = await _Front.start(server.base);
        addTearDown(f.stop);
        var refused = false;
        final d = phone('dana-phone', retry: quick);
        final b = phone('bob-phone', base: f.base, retry: quick)
          ..tokens = ({required fresh}) async =>
              refused ? throw const TokenRefused('out') : 'x';
        await d.start();
        await b.start();
        final c = await d.client!.open(b.name);
        await b.client!.listen();
        await d.client!.listen();
        await d.client!.send(c, 'one');
        expect(await until(() => b.got.isNotEmpty), isTrue);
        final one = b.client!.messages(c.id).single.id;
        f.down = true;
        for (final x in f.sockets.toList()) {
          await x.close();
        }
        await outcome(() => b.client!.send(its(b, c), 'his'));
        await outcome(() => b.client!.markSeen(its(b, c), [one]));
        await d.client!.send(c, 'two');
        await Future<void>.delayed(const Duration(seconds: 14));
        refused = true;
        f.down = false;
        expect(await until(() => b.client!.signInRefused), isTrue);
        await Future<void>.delayed(Duration(milliseconds: when));
        refused = false;
        final w = Stopwatch()..start();
        await b.client!.resume();
        bool all() =>
            b.got.contains('two') &&
            d.got.contains('his') &&
            d.client!
                    .messages(c.id)
                    .firstWhere((m) => m.text == 'one')
                    .ticks[b.name] ==
                Status.read.code;
        final done = await until(all);
        final took = w.elapsed;
        await Future<void>.delayed(const Duration(seconds: 1));
        w.reset();
        await d.client!.send(c, 'three');
        await until(() => b.got.contains('three'));
        // ignore: avoid_print
        print('S1 $when: $done after $took, then ${w.elapsed}, ${b.got}');
        expect(done, isTrue);
        expect(took, lessThan(const Duration(seconds: 2)));
        expect(b.got, ['one', 'two', 'three']);
        expect(w.elapsed, lessThan(const Duration(seconds: 2)));
      });
    }

    test('S2 two requests ask for a token at once, and the refusal of the '
        'second comes after he was let in again. He still reads and hears '
        'her, or is told he is signed out again', () async {
      var refused = false;
      final late_ = Completer<void>();
      var n = 0;
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone', retry: quick)
        ..tokens = ({required fresh}) async {
          if (!refused) {
            return 'x';
          }
          if (n++ == 1) {
            await late_.future;
          }
          throw const TokenRefused('out');
        };
      await d.start();
      await b.start();
      final c = await d.client!.open(b.name);
      await b.client!.listen();
      await d.client!.send(c, 'one');
      expect(await until(() => b.got.isNotEmpty), isTrue);
      refused = true;
      final sends = [
        for (var i = 0; i < 2; i++)
          outcome(() => b.client!.sendCall(its(b, c), 'ring $i')),
      ];
      final coll = outcome(() => b.client!.collect());
      await until(() => b.client!.signInRefused);
      refused = false;
      await b.client!.resume();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      // Counted from here: with the first refusal not yet told, the late one
      // is the first he is told of, and it is told.
      final told = b.count('sign-in-refused');
      late_.complete();
      await Future.wait([...sends, coll]);
      await d.client!.send(c, 'two');
      final heard = await until(
        () => b.got.contains('two'),
        most: const Duration(seconds: 5),
      );
      // ignore: avoid_print
      print(
        'S2 asked $n, heard $heard, out ${b.client!.signInRefused}, told '
        '${b.count('sign-in-refused')}',
      );
      expect(heard || b.count('sign-in-refused') > told, isTrue);
    });
  });

  group('wake-ups after a bad spell', () {
    for (final what in [
      'the app asks to listen itself',
      'the app asks three times at once',
      'his Device is removed and made again',
      'another Device of his appears',
      'nobody asks',
    ]) {
      test('W1 the server was away for 14 s and his connections were cut. It '
          'is back; $what. He hears her by himself, each message once, and '
          'one connection of his is open (Client.listen; the plan, '
          'sixty-first, 3)', () async {
        final f = await _Front.start(server.base);
        addTearDown(f.stop);
        final (d, b, c) = await pair(
          peerRetry: quick,
          setUp: (_, b) => b.deviceCheck = const Duration(milliseconds: 500),
        );
        await b.kill();
        final him = _Same(b, f.base)
          ..retry = quick
          ..deviceCheck = const Duration(milliseconds: 500);
        phones
          ..remove(b)
          ..add(him);
        await him.start();
        await him.client!.listen();
        await finish(him.client!, times: 1);
        f.down = true;
        for (final x in f.sockets.toList()) {
          await x.close();
        }
        await Future<void>.delayed(const Duration(seconds: 14));
        final was = him.client!.device;
        if (what.contains('removed')) {
          await remove(server.base, 'Device/$was');
        } else if (what.contains('another')) {
          await copyOf(him);
        }
        f.down = false;
        final asked = switch (what) {
          'the app asks to listen itself' => await outcome(him.client!.listen),
          'the app asks three times at once' => await outcome(
            () => Future.wait([
              for (var i = 0; i < 3; i++) him.client!.listen(),
            ]),
          ),
          _ => 'not',
        };
        // Long enough for the longest wait, 32 times 200 ms.
        if (!what.contains('asks') || what == 'nobody asks') {
          await until(
            () => f.sockets.any((x) => x.readyState == WebSocket.open),
            most: const Duration(seconds: 10),
          );
          await Future<void>.delayed(const Duration(seconds: 2));
        }
        final w = Stopwatch()..start();
        await d.client!.send(its(d, c), 'two');
        await until(() => him.got.contains('two'));
        final took = w.elapsed;
        await Future<void>.delayed(const Duration(seconds: 2));
        await d.client!.send(its(d, c), 'three');
        await until(() => him.got.contains('three'));
        final open = f.sockets
            .where((x) => x.readyState == WebSocket.open)
            .length;
        // ignore: avoid_print
        print('W1 $what: $asked, $took, ${him.got}, $open open');
        expect(him.got, ['two', 'three']);
        expect(took, lessThan(const Duration(seconds: 2)));
        expect(open, 1);
      });
    }
  });

  group('older parts', () {
    test('O1 the app closes twice at once, and calls made after it has closed '
        'end, each with an error of its own kind', () async {
      final (d, b, c) = await pair();
      final conv = its(d, c);
      final closed = await outcome(
        () => Future.wait([d.client!.close(), d.client!.close()]),
      ).timeout(const Duration(seconds: 20));
      final after = <String, Object>{};
      for (final (name, op) in <(String, Future<Object?> Function())>[
        ('collect', () => d.client!.collect()),
        ('send', () => d.client!.send(conv, 'x')),
        ('open', () => d.client!.open(b.name)),
        ('call', () => d.client!.sendCall(conv, 'x')),
        ('seen', () => d.client!.markSeen(conv, [Uint8List(32)])),
        ('keys', () => d.client!.refreshKeys(conv)),
        ('listen', d.client!.listen),
        ('close', d.client!.close),
      ]) {
        after[name] = await outcome(
          op,
        ).timeout(const Duration(seconds: 20), onTimeout: () => 'hung');
      }
      // ignore: avoid_print
      print(
        'O1 $closed ${after.map((k, v) => MapEntry(k, '${v.runtimeType} '
        '$v'))}',
      );
      expect(after.values, isNot(contains('hung')));
      expect(closed, isA<List<void>>());
      await d.restart();
      await d.client!.send(its(d, c), 'two');
      await finish(b.client!);
      expect(b.got, ['one', 'two']);
    });

    test('O2 his sign-in is refused as the app starts; let in, the app starts '
        'again on the same open stores and the same mailbox. He reads what '
        'waits, once, and the first try does nothing more '
        '(Client.start: "A start that fails leaves nothing '
        'running")', () async {
      final (d, b, c) = await pair();
      await d.client!.send(its(d, c), 'two');
      await b.kill();
      final keys = await KeyStore.open(
        dbPath: '${b.dir.path}/keys.db',
        storageKey: b.storageKey,
        identity: await b.identity,
      );
      final history = await openHistory(
        dbPath: '${b.dir.path}/history.db',
        storageKey: b.storageKey,
        account: b.name,
        vault: b.vault,
      );
      var refused = true;
      final mailbox = Mailbox(
        base: server.base,
        uptime: b.uptime,
        tokens: ({required fresh}) async =>
            refused ? throw const TokenRefused('out') : 'x',
      );
      final log = <Map<String, Object?>>[];
      Future<Client> go() => Client.start(
        keys: keys,
        history: history,
        mailbox: mailbox,
        report: log.add,
        collectRetry: quick,
        bootCount: () => 3,
      );
      final first = await outcome(go);
      final n = log.length;
      await Future<void>.delayed(const Duration(seconds: 1));
      final more = log.length - n;
      refused = false;
      final cl = await go();
      b.client = cl;
      final got = <String>[];
      cl.incoming.listen((m) => got.add(m.text));
      await finish(cl);
      // ignore: avoid_print
      print('O2 $first, $more more, $got');
      expect(first, isA<MailboxSignInError>());
      expect(more, 0);
      expect(got, ['two']);
      await cl.close();
      b.client = null;
      phones.remove(b);
    });

    test('O3 he writes five with prepare and delivers them last first, two at '
        'once, a collect and a resend beside them, the answer to one lost; '
        'then both start again. Each is read once, and both phones show one '
        'order (the plan, forty-eighth: the time the other phone '
        'shows)', () async {
      final bad = <String>[];
      for (var seed = 0; seed < 12; seed++) {
        final rnd = Random(6430 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final (d, b, c) = await pair(
          base: s.base,
          retry: quick,
          peerRetry: quick,
        );
        final ready = [
          for (var i = 0; i < 5; i++) await b.client!.prepare(its(b, c), 'm$i'),
        ]..shuffle(rnd);
        b.wire.loseNextPostAnswer = true;
        await Future.wait([
          for (final o in ready) ...[
            outcome(() => b.client!.deliver(o)),
            if (rnd.nextBool()) outcome(() => b.client!.deliver(o)),
          ],
          outcome(() => b.client!.resendOutbox()),
          outcome(() => b.client!.collect()),
          outcome(() => d.client!.send(its(d, c), 'hers')),
        ]);
        await until(() => b.client!.unsent(c.id).isEmpty);
        await bothFinish(d, b);
        await d.restart();
        await b.restart();
        await bothFinish(d, b);
        final hers = said(d, c);
        final his = said(b, c);
        if ('$hers' != '$his' ||
            hers.length != 7 ||
            d.got.toSet().length != d.got.length ||
            d.got.length != 5) {
          bad.add('$seed: $hers\n$his\n${d.got}\n${told(b)}');
        }
        await end([d, b]);
        await s.stop();
        servers.remove(s);
      }
      // ignore: avoid_print
      print('O3 ${bad.length} bad of 12');
      expect(bad, isEmpty, reason: bad.take(3).join('\n\n'));
    }, timeout: long);

    test(
      'O4 a text cut in the middle of a picture character (half a '
      'surrogate pair, as a field that counts code units leaves it) stands '
      'the same on both phones, and what is written after it comes',
      () async {
        final (d, b, c) = await pair();
        final o = await outcome(
          () => d.client!.send(its(d, c), 'hurt \u{D83D}'),
        );
        await d.client!.send(its(d, c), 'two');
        await bothFinish(b, d);
        await d.restart();
        await b.restart();
        // ignore: avoid_print
        print('O4 $o ${jsonEncode(said(d, c))} ${jsonEncode(said(b, c))}');
        expect(said(b, c).first, 'two');
        // Half a character is drawn as U+FFFD: what UTF-8 makes of it.
        expect([
          for (final t in said(d, c)) utf8.decode(utf8.encode(t)),
        ], said(b, c));
      },
    );

    test('O5 random: one person in ten chats, half of them slow or failing at '
        'any request, writes, reads and marks seen at once, and the app is '
        'closed in the middle. In the end every message is read once, and '
        'every one marked shows read', () async {
      final bad = <String>[];
      for (var seed = 0; seed < 8; seed++) {
        final rnd = Random(6450 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final me = phone('me-phone', base: s.base, retry: quick);
        await me.start();
        final others = <Hers>[];
        final chats = <Conversation>[];
        for (var i = 0; i < 10; i++) {
          final p = phone('p$i-phone', base: s.base, retry: quick);
          await p.start();
          others.add(p);
          chats.add(
            i.isEven
                ? await me.client!.open(p.name)
                : await p.client!.open(me.name),
          );
        }
        for (final p in [me, ...others]) {
          await p.client!.listen();
        }
        await until(() => me.count('joined') == 5);
        void rough() => me.reply = (r) {
          if (rnd.nextInt(12) == 0) {
            throw const SocketException('link down');
          }
          return null;
        };
        rough();
        final to = <int, List<String>>{};
        final from = <int, List<String>>{};
        Future<void> part(int i) async {
          for (var j = 0; j < 5; j++) {
            (from[i] ??= []).add('p$i-$j');
            await outcome(
              () => others[i].client!.send(its(others[i], chats[i]), 'p$i-$j'),
            );
            if (me.faults.dead) {
              continue;
            }
            (to[i] ??= []).add('me$i-$j');
            final r = await outcome(
              () => me.client!.send(its(me, chats[i]), 'me$i-$j'),
            );
            if (r is! MailboxError && r is! List) {
              to[i]!.removeLast();
            }
            await outcome(
              () => me.client!.markSeen(its(me, chats[i]), [
                for (final m in me.client!.messages(chats[i].id))
                  if (!m.outgoing) m.id,
              ]),
            );
            await Future<void>.delayed(Duration(milliseconds: rnd.nextInt(90)));
          }
        }

        await Future.wait([for (var i = 0; i < 10; i++) part(i)]);
        final closed = await outcome(
          () => me.client!.close(),
        ).timeout(const Duration(seconds: 30), onTimeout: () => 'hung');
        me.reply = null;
        await me.restart();
        await me.client!.listen();
        bool all() => [
          for (var i = 0; i < 10; i++)
            to[i]!.every(said(others[i], chats[i]).contains) &&
                from[i]!.every(said(me, chats[i]).contains),
        ].every((x) => x);
        await until(all, most: const Duration(seconds: 30));
        for (var i = 0; i < 10; i++) {
          await me.client!.markSeen(its(me, chats[i]), [
            for (final m in me.client!.messages(chats[i].id))
              if (!m.outgoing) m.id,
          ]);
        }
        List<Object?> ticks(int i) => [
          for (final m in others[i].client!.messages(chats[i].id))
            if (m.outgoing) m.ticks[me.name],
        ];
        await until(
          () => [for (var i = 0; i < 10; i++) ...ticks(i)].every((t) => t == 2),
        );
        for (var i = 0; i < 10; i++) {
          final hers = said(others[i], chats[i]);
          final mine = said(me, chats[i]);
          if (closed == 'hung' ||
              '${[...hers]..sort()}' != '${[...to[i]!, ...from[i]!]..sort()}' ||
              '$hers' != '$mine' ||
              ticks(i).any((t) => t != 2) ||
              rows(me.client!, chats[i]).isNotEmpty ||
              rows(others[i].client!, chats[i]).isNotEmpty) {
            bad.add(
              '$seed chat $i: $hers\n$mine\n${ticks(i)} $closed\n'
              '${told(others[i])}',
            );
          }
        }
        // ignore: avoid_print
        print('O5 $seed: ${bad.length} bad');
        await end([me, ...others]);
        await s.stop();
        servers.remove(s);
      }
      expect(bad, isEmpty, reason: bad.take(4).join('\n\n'));
    }, timeout: long);
  });
}
