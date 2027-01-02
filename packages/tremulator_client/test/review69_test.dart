// Sixty-ninth fresh review of F01 step 3 (2027-01-02, against r68-fixes): new
// tests of long outages and full disks, an invitation the key store cannot
// look into, a rival's change while changes are given back, and five people
// with faults at once. The harness classes are review 37's and 51's, imported;
// _Front and the helpers are review 68's, which keeps them to itself.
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

/// A phone whose time since boot goes with the server's ([_Front.ahead]).
class _Later extends Hers {
  _Later(String name, Directory dir, this.front) : super(name, dir, front.base);
  final _Front front;

  @override
  Duration uptime() => super.uptime() + front.ahead;

  /// Starts the app, with no link if [offline].
  Future<Client> startWith({required bool offline}) async {
    reply = offline ? (_) => throw http.ClientException('link down') : null;
    final c = await start();
    wire.failAll = offline;
    reply = null;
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
    tmp = Directory.systemTemp.createTempSync('review69');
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

  /// Restarts [p] if its app is dead, and lets it look, a few times.
  Future<void> recover(List<Hers> ps, {int rounds = 3}) async {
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

  group('a message that cannot be sent for a long time', () {
    for (final (how, tries) in [
      ('the server answers and stores nothing (507, its disk full)', 400),
      ('the server answers and stores nothing (507, its disk full)', 1100),
      ("the server holds no Device of Dana's for a while", 1100),
    ]) {
      test('G1 $how, and his phone tries again by itself $tries times. Then it '
          'goes, and he writes three more. She reads all, no row (RFC 9420 '
          'section 15.3: a receiver limits how far; the plan: it '
          '"stays there, shown as not sent", until taken, and the brief: no '
          'message lost)', () async {
        final (d, b, c) = await pair(
          peerRetry: const Duration(milliseconds: 1),
        );
        await bothFinish(d, b, rounds: 1);
        var sealed = 0;
        b.faults.on = (call, _) {
          if (call == 'c:encrypt') {
            sealed++;
          }
        };
        final stores = how.contains('507');
        b.reply = (r) => stores
            ? (posts(r, Label.message) ? (507, refusal) : null)
            : r.method == 'GET' &&
                  r.url.path.endsWith('/Device') &&
                  '${r.url}'.contains('dana')
            ? (200, '{"resourceType":"Bundle","type":"searchset"}')
            : null;
        final o = await outcome(() => b.client!.send(its(b, c), 'b1'));
        expect(o, isA<MailboxError>(), reason: 'the harness');
        final w = Stopwatch()..start();
        while (b.count('resend-failed') < tries &&
            w.elapsed < const Duration(minutes: 8)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        final tried = b.count('resend-failed');
        expect(b.client!.unsent(c.id).length, 1, reason: 'the harness');
        b.reply = null;
        while (b.client!.unsent(c.id).isNotEmpty &&
            w.elapsed < const Duration(minutes: 9)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        for (final t in ['b2', 'b3', 'b4']) {
          await outcome(() => b.client!.send(its(b, c), t));
        }
        await bothFinish(d, b);
        // How long it goes on: until his next key change is due.
        final first = [...d.got];
        final ticks = b.client!
            .messages(c.id)
            .firstWhere((m) => m.text == 'b1')
            .ticks;
        final counted = rows(
          d.client!,
          c,
        ).fold(0, (n, m) => n + m.unreadable);
        // ignore: avoid_print
        print(
          'G1 $how: tried $tried, sealed $sealed, in ${w.elapsed}; she read '
          '${d.got}, rows count $counted, his unsent '
          '${b.client!.unsent(c.id).length}, he shows ${said(b, c)}, '
          'ticks of b1 $ticks',
        );
        if (first.isEmpty) {
          for (var i = 0; i < 60 && d.got.isEmpty; i++) {
            await outcome(() => b.client!.send(its(b, c), 'more$i'));
            await bothFinish(d, b, rounds: 1);
          }
          // ignore: avoid_print
          print('G1 the first she reads after that: ${d.got}');
        }
        expect(first, ['b1', 'b2', 'b3', 'b4'], reason: 'rows count $counted');
        expect(counted, 0);
        // Encrypted once more for a try only if the chat moved on (ours).
        expect(sealed, lessThan(10));
      }, timeout: long);
    }

    test('G2 the server does not hold her Device, his phone waits long between '
        'tries, and it looks 1100 times meanwhile, as it does for each message '
        'of anyone else. Her Device is back: she reads what he wrote, no row '
        '(as G1)', () async {
      final (d, b, c) = await pair();
      await bothFinish(d, b, rounds: 1);
      var sealed = 0;
      b.faults.on = (call, _) {
        if (call == 'c:encrypt') {
          sealed++;
        }
      };
      b.reply = (r) =>
          r.method == 'GET' &&
              r.url.path.endsWith('/Device') &&
              '${r.url}'.contains('dana')
          ? (200, '{"resourceType":"Bundle","type":"searchset"}')
          : null;
      await outcome(() => b.client!.send(its(b, c), 'b1'));
      for (var i = 0; i < 1100; i++) {
        final failed = b.count('resend-failed');
        await outcome(() => b.client!.collect());
        for (var w = 0; w < 200 && b.count('resend-failed') == failed; w++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      }
      b.reply = null;
      await bothFinish(d, b);
      await outcome(() => b.client!.send(its(b, c), 'b2'));
      await bothFinish(d, b);
      final counted = rows(d.client!, c).fold(0, (n, m) => n + m.unreadable);
      // ignore: avoid_print
      print('G2 sealed $sealed, she read ${d.got}, rows count $counted');
      expect(d.got, ['b1', 'b2'], reason: 'rows count $counted');
      expect(counted, 0);
      // Encrypted once more for a try only if the chat moved on (ours).
      expect(sealed, lessThan(10));
    }, timeout: long);
  });

  /// What [a] sent and [b] neither has nor counts, and what is told twice.
  List<String> unaccounted(Hers a, Hers b, Conversation c) {
    final sent = {
      for (final m in a.client!.messages(c.id, limit: 500))
        if (m.outgoing && m.unreadable == 0) m.text,
    };
    final read = [
      for (final m in b.client!.messages(c.id, limit: 500))
        if (!m.outgoing && m.unreadable == 0) m.text,
    ];
    final counted = rows(b.client!, c).fold(0, (n, m) => n + m.unreadable);
    final missing = sent.difference(read.toSet());
    return [
      if (missing.length != counted)
        '${b.name} misses $missing of ${a.name}, and counts $counted',
      if (read.toSet().difference(sent).isNotEmpty)
        '${a.name} does not show ${read.toSet().difference(sent)}',
      if (read.toSet().length != read.length) '${b.name} twice: $read',
      if (b.got.toSet().length != b.got.length) '${b.name} told ${b.got}',
      if (a.client!.unsent(c.id).isNotEmpty) '${a.name} has some unsent',
    ];
  }

  group('the server lost changes 3 to 5, which he, away, never had', () {
    for (final what in ['changes his key', 'changes his key and writes']) {
      test('P1 she gives them back, and at each request of that in turn he '
          '$what. Each then reads the other; what either wrote is read or '
          'counted (the plan, fiftieth, B1; RFC 9420 section 14: one commit '
          'for an epoch; not reached by 68)', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          await bothFinish(d, b, rounds: 1);
          await d.client!.refreshKeys(its(d, c));
          await bothFinish(b, d, rounds: 1);
          for (var i = 0; i < 3; i++) {
            await d.client!.refreshKeys(its(d, c));
          }
          for (final r in await commits(s.base, c)) {
            if (epochOf(r) > 2) {
              await remove(s.base, 'Communication/${r['id']}');
            }
          }
          await d.restart();
          var seen = 0;
          String? hit;
          d.wire.gate = (w, l) async {
            if (seen++ == at) {
              hit = '$w $l';
              await outcome(() => b.client!.refreshKeys(its(b, c)));
              if (what.endsWith('writes')) {
                await outcome(() => b.client!.send(its(b, c), 'b1'));
              }
            }
          };
          final o1 = await outcome(() => d.client!.send(its(d, c), 'd1'));
          await outcome(() => d.client!.collect());
          await settle(d.client!);
          d.wire.gate = null;
          await recover([d, b]);
          final o2 = await outcome(() => d.client!.send(its(d, c), 'd2'));
          final o3 = await outcome(() => b.client!.send(its(b, c), 'b2'));
          await bothFinish(d, b);
          final wrong = [
            ...unaccounted(d, b, c),
            ...unaccounted(b, d, c),
            if (!b.got.contains('d2')) 'he did not read d2',
            if (!d.got.contains('b2')) 'she did not read b2',
          ];
          if (wrong.isNotEmpty) {
            bad.add(
              'at $at $hit: $wrong $o1 $o2 $o3\n${told(d)}\n\n${told(b)}',
            );
          }
          await end([d, b]);
          return seen;
        });
        // ignore: avoid_print
        print('P1 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }, timeout: long);
    }

    for (final away in [true, false]) {
      for (final forGood in [true, false]) {
        final how = forGood ? '' : ' at first';
        final he = away ? 'never had them' : 'has them too';
        test('P2 the server will not take the newest back (413)$how, and he '
            '$he. She starts again, both write, he changes his key, both '
            'write. The last is read both ways, and what came before is read '
            'or counted (the plan, fiftieth, L3, and sixty-seventh, 3; not '
            'reached by 68)', () async {
          final f = await _Front.start(server.base);
          final (d, b, c) = await pair(base: f.base);
          await bothFinish(d, b, rounds: 1);
          await d.client!.refreshKeys(its(d, c));
          await bothFinish(b, d, rounds: 1);
          for (var i = 0; i < 3; i++) {
            await d.client!.refreshKeys(its(d, c));
          }
          if (!away) {
            await bothFinish(b, d, rounds: 1);
          }
          for (final r in await commits(server.base, c)) {
            if (epochOf(r) > 2) {
              await remove(server.base, 'Communication/${r['id']}');
            }
          }
          final newest = (await its(d, c).epoch()).toInt();
          var refused = 0;
          f.refuse = (r) =>
              r.method == 'POST' &&
              (r.headers.value('If-None-Exist') ?? '').endsWith(
                '${conversationKey(c.id)}:$newest',
              ) &&
              (forGood || refused < 2) &&
              ++refused > 0 &&
              // His own change into it is another.
              (!forGood || refused < 30);
          await d.restart();
          final o = <Object>[
            await outcome(() => d.client!.send(its(d, c), 'd1')),
            await outcome(() => b.client!.send(its(b, c), 'b1')),
          ];
          await bothFinish(d, b);
          f.refuse = null;
          o.add(await outcome(() => b.client!.refreshKeys(its(b, c))));
          await bothFinish(d, b);
          o
            ..add(await outcome(() => d.client!.send(its(d, c), 'd2')))
            ..add(await outcome(() => b.client!.send(its(b, c), 'b2')));
          await bothFinish(d, b);
          final wrong = [
            ...unaccounted(d, b, c),
            ...unaccounted(b, d, c),
            if (!b.got.contains('d2')) 'he did not read d2',
            if (!d.got.contains('b2')) 'she did not read b2',
          ];
          // ignore: avoid_print
          print(
            'P2 $away $forGood: refused $refused, $wrong ${d.got} ${b.got}',
          );
          expect(refused, greaterThan(0), reason: 'the harness');
          expect(wrong, isEmpty, reason: '$o\n${told(d)}\n\n${told(b)}');
          await f.stop();
        });
      }
    }
  });

  group('the key store cannot look into an invitation (keys.inspect)', () {
    for (final kill in [false, true]) {
      for (final times in [1, 2, 3, 8]) {
        if (kill && times > 1) {
          continue;
        }
        test(
          'I1 from each of its calls on, $times in a row '
          '${kill ? 'kill the app' : 'fail'}. Three people invited him and '
          'wrote, one dated before her invitation, and Alice writes in a '
          'chat he has. He reads each once, no row (the plan, sixty-sixth, '
          '4: "only a key store that failed holds up every chat not held")',
          () async {
            final bad = <String>[];
            final n = await eachStep((at, s) async {
              final f = await _Front.start(s.base);
              final b = phone('bob-phone', base: f.base);
              final ps = [
                for (final n in ['alice', 'carol', 'dana', 'erin'])
                  phone('$n-phone', base: s.base),
              ];
              await b.start();
              final cs = <Conversation>[];
              for (final p in ps) {
                await p.start();
                cs.add(await p.client!.open(b.name));
                if (p == ps.first) {
                  await finish(b.client!, times: 1);
                }
              }
              final want = <String>{};
              for (var i = 0; i < 2; i++) {
                for (final (j, p) in ps.indexed) {
                  await p.client!.send(cs[j], '${p.name[0]}$i');
                  want.add('${p.name[0]}$i');
                }
              }
              lateInvites(f);
              var seen = 0;
              b.faults.on = (call, _) {
                if (call != 'k:inspect') {
                  return;
                }
                final now = seen++;
                if (now >= at && now < at + times) {
                  if (kill) {
                    b.faults.die(call);
                  }
                  throw const KeysError('the store failed at inspect');
                }
              };
              await outcome(() => b.client!.collect());
              await settle(b.client!);
              final first = seen;
              for (var i = 0; i < 8; i++) {
                if (b.faults.dead) {
                  await b.restart();
                }
                await finish(b.client!, times: 1);
              }
              final wrong = [
                if (b.got.length != want.length ||
                    !b.got.toSet().containsAll(want))
                  'read ${b.got}',
                if (b.told.isNotEmpty) 'rows ${b.told}',
                for (final p in ps)
                  if (b.got.indexOf('${p.name[0]}0') >
                      b.got.indexOf('${p.name[0]}1'))
                    'order of ${p.name}',
              ];
              if (wrong.isNotEmpty) {
                bad.add('at $at: $wrong\n${told(b)}');
              }
              await end([b, ...ps]);
              await f.stop();
              return first;
            });
            // ignore: avoid_print
            print('I1 $kill $times: $n steps, ${bad.length} bad');
            expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
          },
          timeout: long,
        );
      }
    }
  });

  group('his disk is full for a while', () {
    const writes = {
      'h:keep', 'h:mark', 'h:queue', 'h:update', 'h:move', 'h:setState', //
      'h:setOutboxState', 'h:dateQueued', 'h:sentQueued', 'h:finishSend',
      'h:dropQueued', 'h:purge', 'k:start', 'k:join', 'k:rejoin',
      'k:makeKeyPackage', 'k:drop', 'c:encrypt', 'c:receive', 'c:confirm',
      'c:discard', 'c:add', 'c:refreshKeys', 'c:destroy', 'c:countSent',
    };
    for (final part in [0, 1, 2]) {
      test('D1 random, part $part: every write on his phone fails, reads go, '
          'while both write, mark as seen, change keys, look and start again. '
          'Then there is room. Each has the same once, no row, nothing unsent, '
          'what he was told is gone apart; each sees her messages read (the '
          'plan, "A failure of the phone\'s own store"; the brief: a full '
          'disk)', () async {
        final bad = <String>[];
        final hits = <int>[];
        for (var round = 0; round < 25; round++) {
          final rnd = Random(69100 + 100 * part + round);
          final s = await TestServer.start();
          servers.add(s);
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          final did = <String>[];
          final must = <String>{};
          var full = false;
          var failed = 0;
          void fill() => b.faults.on = !full
              ? null
              : (call, _) {
                  if (writes.contains(call)) {
                    failed++;
                    throw KeysError('database or disk is full ($call)');
                  }
                };
          for (var i = 0; i < 24; i++) {
            final p = rnd.nextBool() ? b : d;
            if (i == 4 || i == 18) {
              full = !full;
              did.add(full ? 'FULL' : 'ROOM');
              fill();
            }
            switch (rnd.nextInt(8)) {
              case 0 || 1 || 2:
                final t = '${p.name[0]}$i';
                final o = await outcome(() => p.client!.send(its(p, c), t));
                // Told that it failed, and not in the outbox: not sent.
                final kept =
                    o is Uint8List ||
                    p.client!.unsent(c.id).any((m) => m.text == t);
                if (kept) {
                  must.add(t);
                }
                did.add('$t ${o is Uint8List ? 'sent' : '$o'}');
              case 3:
                await outcome(
                  () => p.client!.markSeen(its(p, c), [
                    for (final m in p.client!.messages(c.id, limit: 500))
                      if (!m.outgoing) m.id,
                  ]),
                );
                did.add('${p.name[0]} seen');
              case 4:
                final o = await outcome(() => p.client!.refreshKeys(its(p, c)));
                did.add('${p.name[0]} key $o');
              case 5:
                if (rnd.nextBool()) {
                  await p.kill();
                  final f = p == b && full;
                  final o = await outcome(p.start);
                  did.add('${p.name[0]} starts ${o is Client}');
                  if (f) {
                    fill();
                  }
                }
              default:
                await outcome(() => p.client!.collect());
                did.add('${p.name[0]} looks');
            }
          }
          full = false;
          fill();
          hits.add(failed);
          await recover([b, d], rounds: 4);
          for (final p in [b, d]) {
            await outcome(
              () => p.client!.markSeen(its(p, c), [
                for (final m in p.client!.messages(c.id, limit: 500))
                  if (!m.outgoing) m.id,
              ]),
            );
          }
          await recover([b, d]);
          final wrong = [
            ...await wrongIn(d, b, c, must),
            for (final p in [b, d])
              for (final m in p.client!.messages(c.id, limit: 500))
                if (m.outgoing && m.ticks.values.firstOrNull != 2)
                  '${m.text} shows ${m.ticks}',
          ];
          if (wrong.isNotEmpty) {
            bad.add(
              'round $round: $wrong\n${did.join('\n')}\n${told(b)}\n\n'
              '${told(d)}',
            );
          }
          await end([d, b]);
          await s.stop();
          servers.remove(s);
        }
        // ignore: avoid_print
        print('D1 $part: ${bad.length} bad, writes failed $hits');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }, timeout: long);
    }
  });

  group('five people, faults on all of them at once', () {
    for (final part in [0, 1, 2, 3]) {
      test('T1 random, part $part: nobody has a chat. All tap, write, ring, '
          'change keys, mark as seen and look at the same time, a fault at '
          'some step of each, some losing their Device. Then each two have one '
          'chat, each has in it what both wrote, once, nothing unsent, what is '
          'missing counted in a row (the plan, "One chat for two phones" and '
          '"A crash loses no message"; not reached by 68)', () async {
        final bad = <String>[];
        var hits = 0;
        var runs = 0;
        final kinds = faults.entries.toList();
        for (var round = 0; round < 12; round++) {
          final rnd = Random(69500 + 100 * part + round);
          final s = await TestServer.start();
          servers.add(s);
          final ps = [
            for (final n in ['alice', 'bob', 'carol', 'dana', 'erin'])
              phone('$n-phone', base: s.base)
                ..inviteWait = const Duration(seconds: 1),
          ];
          for (final p in ps) {
            await p.start();
          }
          final plan = <String>[];
          Future<void> run(Hers p) async {
            for (var turn = 0; turn < 2; turn++) {
              if (p.faults.dead) {
                await p.restart();
              }
              final MapEntry(key: what, value: (inject, _)) =
                  kinds[rnd.nextInt(kinds.length)];
              final at = rnd.nextInt(
                what.contains('request') || what.contains('answer') ? 80 : 500,
              );
              final ops = [
                for (var i = 0; i < 7; i++) (rnd.nextInt(9), rnd.nextInt(4)),
              ];
              final others = [
                for (final q in ps)
                  if (q != p) q,
              ];
              final done = await inject(p, at, () async {
                for (final (i, (o, to)) in ops.indexed) {
                  final q = others[to];
                  await outcome(() async {
                    final c = await p.client!.open(q.name);
                    return switch (o) {
                      0 || 1 || 2 || 3 => p.client!.send(
                        c,
                        '${p.name[0]}${q.name[0]}$turn$i',
                      ),
                      4 => p.client!.refreshKeys(c),
                      5 => p.client!.sendCall(c, 'ring'),
                      6 => p.client!.markSeen(c, [
                        for (final m in p.client!.messages(c.id))
                          if (!m.outgoing) m.id,
                      ]),
                      7 when turn == 1 && i == 2 => remove(
                        s.base,
                        'Device/${p.client!.device}',
                      ),
                      _ => p.client!.collect(),
                    };
                  });
                }
                await settle(p.client!);
                await p.client!.keyChangesSettled;
              });
              runs++;
              hits += done.hit == null ? 0 : 1;
              plan.add('${p.name} $what at $at ${done.hit} $ops');
            }
          }

          await Future.wait(ps.map(run));
          await recover(ps, rounds: 4);
          final wrong = <String>[];
          for (var i = 0; i < 5; i++) {
            for (var j = i + 1; j < 5; j++) {
              final (p, q) = (ps[i], ps[j]);
              final name = '${p.name}-${q.name}';
              var pq = await outcome(() => p.client!.open(q.name));
              var qp = await outcome(() => q.client!.open(p.name));
              if (pq is! Conversation || qp is! Conversation) {
                // Their packages may have been used up: written down.
                plan.add('$name again: $pq $qp');
                await recover([p, q]);
                pq = await outcome(() => p.client!.open(q.name));
                qp = await outcome(() => q.client!.open(p.name));
              }
              if (pq is! Conversation ||
                  qp is! Conversation ||
                  conversationKey(pq.id) != conversationKey(qp.id)) {
                wrong.add('$name: $pq $qp');
                continue;
              }
              final c = pq;
              await outcome(() => p.client!.send(c, 'z${p.name}$name'));
              await outcome(() => q.client!.send(its(q, c), 'z${q.name}$name'));
              await recover([p, q], rounds: 4);
              wrong.addAll([
                for (final w in [
                  ...unaccounted(p, q, c),
                  ...unaccounted(q, p, c),
                ])
                  '$name: $w',
                if (!q.got.contains('z${p.name}$name')) '$name: first not read',
                if (!p.got.contains('z${q.name}$name')) '$name: last not read',
                if ((await its(p, c).members()).length != 2) '$name: members',
              ]);
            }
          }
          for (final p in ps) {
            if (p.realKeys.conversations().length != 4) {
              wrong.add('${p.name} has ${p.realKeys.conversations().length}');
            }
          }
          if (wrong.isNotEmpty) {
            bad.add(
              'round $round: $wrong\n${plan.join('\n')}\n'
              '${ps.map((p) => '${p.name}: ${told(p)}').join('\n\n')}',
            );
          }
          await end(ps);
          await s.stop();
          servers.remove(s);
        }
        // ignore: avoid_print
        print('T1 $part: ${bad.length} bad, $hits of $runs faults came');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }, timeout: long);
    }
  });

  test('H1 both write once an hour for 24 days. What one look costs, and how '
      'many files the phone holds open, stop growing (the plan, "Where '
      'messages go": one file for each hour that holds anything)', () async {
    final f = await _Front.start(server.base)
      ..timed = true;
    _Later later(String name) {
      final p = _Later(
        name,
        Directory('${tmp.path}/p${dirs++}')..createSync(),
        f,
      )..retry = quiet;
      phones.add(p);
      return p;
    }

    final d = later('dana-phone');
    final b = later('bob-phone');
    await d.start();
    await b.start();
    final c = await d.client!.open(b.name);
    await finish(b.client!, times: 1);
    int open(_Later p) => Directory('/proc/self/fd')
        .listSync(followLinks: false)
        .whereType<Link>()
        .where((l) {
          try {
            return l.targetSync().startsWith('${p.dir.path}/');
          } on FileSystemException {
            return false;
          }
        })
        .length;
    final lines = <String>[];
    for (var h = 1; h <= 24 * 24; h++) {
      f.ahead += const Duration(hours: 1);
      for (final p in [d, b]) {
        await p.client!.wake();
        await p.client!.purgesSettled;
      }
      await d.client!.send(its(d, c), 'd$h');
      final w = Stopwatch()..start();
      await b.client!.collect();
      final took = w.elapsedMilliseconds;
      await settle(b.client!);
      await b.client!.send(its(b, c), 'b$h');
      await d.client!.collect();
      await settle(d.client!);
      if (h % 48 == 0) {
        final w = Stopwatch()..start();
        await b.restart();
        final start = w.elapsedMilliseconds;
        w.reset();
        final shown = said(b, c).length;
        final page = w.elapsedMilliseconds;
        lines.add(
          'day ${h ~/ 24}: a look $took ms, files open ${open(d)}, a start '
          '$start ms, the page $page ms, shown $shown, hours '
          '${b.realHistory.hours.length}',
        );
        // ignore: avoid_print
        print('H1 ${lines.last}');
      }
    }
    expect(d.got.length, 24 * 24);
    expect(b.got.length, 24 * 24);
    expect(said(d, c).length, inInclusiveRange(478, 482));
    await f.stop();
  }, timeout: long);

  group('the server takes nothing for a while and still answers', () {
    for (final part in [0, 1, 2]) {
      test(
        'S1 random, part $part: its disk is full, so every POST and PUT is '
        'answered 507 (or 500, or 503), reads go. Three people who may not '
        'have a chat yet tap, write, mark as seen, change keys and start '
        'again through it. Then there is room. Each two have one chat and '
        'the same in it once, no row, nothing unsent (the plan: a message '
        '"stays there, shown as not sent, until the server has taken it")',
        () async {
          final bad = <String>[];
          final hits = <int>[];
          for (var round = 0; round < 20; round++) {
            final rnd = Random(69300 + 100 * part + round);
            final s = await TestServer.start();
            servers.add(s);
            final ps = [
              for (final n in ['alice', 'bob', 'carol'])
                phone('$n-phone', base: s.base)
                  ..retry = quick
                  ..inviteWait = const Duration(seconds: 1),
            ];
            for (final p in ps) {
              await p.start();
            }
            var full = false;
            var hit = 0;
            void fill() {
              for (final p in ps) {
                p.reply = !full
                    ? null
                    : (r) {
                        if (r.method == 'GET' || r.method == 'DELETE') {
                          return null;
                        }
                        hit++;
                        return ([507, 500, 503][rnd.nextInt(3)], refusal);
                      };
              }
            }

            final did = <String>[];
            final want = <String, Set<String>>{};
            final from = 2 + rnd.nextInt(8);
            for (var i = 0; i < 30; i++) {
              if (i == from || i == from + 12) {
                full = !full;
                did.add(full ? 'FULL' : 'ROOM');
                fill();
              }
              final at = rnd.nextInt(3);
              final p = ps[at];
              final q = ps[(at + 1 + rnd.nextInt(2)) % 3];
              final pair = ([p.name, q.name]..sort()).join(' ');
              switch (rnd.nextInt(9)) {
                case 0 || 1 || 2 || 3:
                  final t = '${p.name[0]}${q.name[0]}$i';
                  final o = await outcome(() async {
                    final c = await p.client!.open(q.name);
                    final o = await outcome(() => p.client!.send(c, t));
                    if (o is Uint8List ||
                        p.client!.unsent(c.id).any((m) => m.text == t)) {
                      (want[pair] ??= {}).add(t);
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
                default:
                  await outcome(() => p.client!.collect());
                  did.add('${p.name} looks');
              }
            }
            hits.add(hit);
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
          print('S1 $part: ${bad.length} bad, refused $hits');
          expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
        },
        timeout: long,
      );
    }
  });

  group('phones off for days', () {
    for (final days in [9, 40]) {
      for (final part in [0, 1]) {
        final what = days == 9
            ? 'Nothing is past its 10 days: each has the same once, no row'
            : 'Nothing is told twice, no row, nothing older than 10 days '
                  'shown, and what either wrote in the last 9 is read';
        test(
          'W1 random, part $part: $days days pass by hours or days, each '
          'phone on or off for days, and write, change keys and look when '
          'on. $what (the plan, "Deleting" and "A crash loses no message")',
          () async {
            final bad = <String>[];
            for (var round = 0; round < 15; round++) {
              final rnd = Random(69700 + 100 * part + 10 * days + round);
              final s = await TestServer.start();
              servers.add(s);
              final f = await _Front.start(s.base)
                ..timed = true;
              _Later later(String name) {
                final p = _Later(
                  name,
                  Directory('${tmp.path}/p${dirs++}')..createSync(),
                  f,
                )..retry = quick;
                phones.add(p);
                return p;
              }

              final d = later('dana-phone');
              final b = later('bob-phone');
              await d.start();
              await b.start();
              final c = await d.client!.open(b.name);
              await finish(b.client!, times: 1);
              final did = <String>[];
              final written = <String, Duration>{};
              final end9 = Duration(days: days);
              final off = <_Later>{};
              for (var i = 0; f.ahead < end9; i++) {
                if (rnd.nextInt(3) == 0) {
                  var by = Duration(
                    hours: rnd.nextInt(4) == 0
                        ? rnd.nextInt(72)
                        : rnd.nextInt(9),
                  );
                  if (f.ahead + by > end9) {
                    by = end9 - f.ahead;
                  }
                  f.ahead += by;
                  did.add('+${by.inHours}h = ${f.ahead.inHours}');
                  for (final p in [d, b]) {
                    if (!off.contains(p)) {
                      await outcome(() => p.client!.wake());
                    }
                  }
                }
                final p = rnd.nextBool() ? d : b;
                if (off.contains(p)) {
                  if (rnd.nextInt(3) == 0) {
                    await p.start();
                    off.remove(p);
                    did.add('${p.name} on');
                  }
                  continue;
                }
                switch (rnd.nextInt(8)) {
                  case 0 || 1 || 2 || 3:
                    final t = '${p.name[0]}$i';
                    final o = await outcome(() => p.client!.send(its(p, c), t));
                    did.add('$t ${o is Uint8List ? 'sent' : '$o'}');
                    if (o is Uint8List) {
                      written[t] = f.ahead;
                    }
                  case 4:
                    final o = await outcome(
                      () => p.client!.refreshKeys(its(p, c)),
                    );
                    did.add('${p.name} key $o');
                  case 5:
                    await settle(p.client!);
                    await p.kill();
                    off.add(p);
                    did.add('${p.name} off');
                  default:
                    await outcome(() => p.client!.collect());
                    did.add('${p.name} looks');
                }
              }
              for (final p in off) {
                await p.start();
              }
              await recover([d, b]);
              for (final p in [d, b]) {
                await p.client!.wake();
                await p.client!.purgesSettled;
              }
              final recent = {
                for (final MapEntry(:key, :value) in written.entries)
                  if (end9 - value < const Duration(days: 9, hours: 1)) key,
              };
              final old = {
                for (final MapEntry(:key, :value) in written.entries)
                  if (end9 - value > const Duration(days: 10, hours: 1)) key,
              };
              final e1 = await its(d, c).epoch();
              final e2 = await its(b, c).epoch();
              final wrong = [
                if (days == 9) ...await wrongIn(d, b, c, written.keys.toSet()),
                if (e1 != e2) 'epochs $e1 $e2',
                for (final p in [d, b]) ...[
                  if (p.got.toSet().length != p.got.length) 'twice ${p.got}',
                  if (rows(p.client!, c).isNotEmpty) '${p.name} has a row',
                  if (recent.difference(said(p, c).toSet()).isNotEmpty)
                    [p.name, 'misses', recent.difference(said(p, c).toSet())],
                  if (old.intersection(said(p, c).toSet()).isNotEmpty)
                    [
                      p.name,
                      'still shows',
                      old.intersection(said(p, c).toSet()),
                    ],
                ],
              ];
              if (wrong.isNotEmpty) {
                bad.add(
                  'round $round: $wrong\n${did.join('\n')}\n${told(d)}\n\n'
                  '${told(b)}',
                );
              }
              await end([d, b]);
              await f.stop();
              await s.stop();
              servers.remove(s);
            }
            // ignore: avoid_print
            print('W1 $days $part: ${bad.length} bad');
            expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
          },
          timeout: long,
        );
      }
    }
  });

  group('a phone off while many people write', () {
    for (final what in ['fails', 'kills the app', 'answer is lost']) {
      test('N1 25 chats, 12 messages in each and two key changes, more than '
          'one page of 50, and while he collects every 40th request (or 300th '
          'store call) $what. He has each once, in the order written, no row, '
          'and every sender sees it delivered (the plan, "A crash loses no '
          'message" and "order"; RFC 9420 section 14)', () async {
        final b = phone('bob-phone')..drainPage = 50;
        await b.start();
        final ps = [for (var i = 0; i < 25; i++) phone('p$i-phone')];
        final cs = <Conversation>[];
        for (final p in ps) {
          await p.start();
          cs.add(await p.client!.open(b.name));
          if (p != ps.last && ps.indexOf(p) % 4 == 3) {
            // His stock of key packages is filled again.
            await finish(b.client!, times: 1);
          }
        }
        await finish(b.client!, times: 2);
        await b.kill();
        for (var i = 0; i < 12; i++) {
          for (final (j, p) in ps.indexed) {
            if (i == 4 || i == 8) {
              await p.client!.refreshKeys(cs[j]);
            }
            await p.client!.send(cs[j], 'p$j-$i');
          }
        }
        await b.start();
        var n = 0;
        var hit = 0;
        void arm() => b.faults.on = (call, _) {
          if (++n % 300 == 0) {
            hit++;
            b.faults.die(call);
          }
        };
        if (what == 'kills the app') {
          arm();
        } else {
          b.wire.loseAnswer = what == 'answer is lost';
          b.wire.gate = (_, _) async {
            if (++n % 40 == 0) {
              hit++;
              b.wire.failRequestAt = b.wire.requests;
            }
          };
        }
        for (var i = 0; i < 40 && b.got.length < 300; i++) {
          if (b.faults.dead) {
            await b.restart();
            arm();
          }
          await finish(b.client!, times: 1);
        }
        b.wire.gate = null;
        b.faults.on = null;
        if (b.faults.dead) {
          await b.restart();
        }
        await finish(b.client!);
        final wrong = <String>[];
        for (final (j, p) in ps.indexed) {
          await finish(p.client!, times: 1);
          final want = [for (var i = 0; i < 12; i++) 'p$j-$i'];
          final shown = said(b, cs[j]).reversed.toList();
          if ('$shown' != '$want') {
            wrong.add('p$j shows $shown');
          }
          if (rows(b.client!, cs[j]).isNotEmpty) {
            wrong.add('p$j a row');
          }
          for (final m in p.client!.messages(cs[j].id)) {
            if (m.ticks.isEmpty) {
              wrong.add('${m.text} no tick');
            }
          }
        }
        // A kill between keeping a message and handing it on leaves it in
        // history alone, "which the app reads at start" (_content).
        final told300 = b.got.length == 300 || what == 'kills the app';
        if (!told300 || b.got.toSet().length != b.got.length) {
          wrong.add('told ${b.got.length}, ${b.got.toSet().length}');
        }
        // ignore: avoid_print
        print('N1 $what: $hit faults, $n calls, ${wrong.length} wrong');
        expect(hit, greaterThan(0), reason: 'the harness');
        expect(wrong, isEmpty, reason: told(b));
      }, timeout: long);
    }
  });
}
