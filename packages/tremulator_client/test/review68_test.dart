// Sixty-eighth fresh review of F01 step 3 (2027-01-02, against r67-fixes): new
// tests of a first join cut short at each step, chats half joined, changes
// given back with faults, blobs of chats not known in odd orders, three
// people with faults at once, and names that differ by little. The harness
// classes are review 37's and 51's, imported; _Front and the helpers are
// review 67's, which keeps them to itself.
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
    tmp = Directory.systemTemp.createTempSync('review68');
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

  void forgetCommits(Phone p, Conversation c) => p.realHistory.setState(
    'commits-${conversationKey(c.id)}',
    Uint8List.fromList(utf8.encode('{}')),
  );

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

  group('his first join from the snapshot, her invitation not there yet', () {
    for (final MapEntry(key: what, value: (inject, by)) in faults.entries) {
      for (final late in [false, true]) {
        test('A1 each $what in turn as he taps. Then her invitation goes'
            '${late ? ', dated after what she writes' : ''}, and she writes. '
            'Both tap and write. One chat, each has the same once, no row (the '
            'plan, sixty-seventh, 2; the brief: "state survives a kill at any '
            'store or network call")', () async {
          final bad = <String>[];
          final n = await eachStep(by: by, (at, s) async {
            final f = await _Front.start(s.base);
            final d = phone('dana-phone', base: s.base);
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
            final done = await inject(b, at, () async {
              await b.client!.open(d.name);
              await b.client!.lookSettled;
            });
            if (b.faults.dead) {
              await b.restart();
            }
            d.wire.gate = null;
            final o1 = await outcome(() => d.client!.send(its(d, c), 'd1'));
            if (late) {
              lateInvites(f);
            }
            await recover([b, d]);
            final tap = await outcome(() => b.client!.open(d.name));
            final o2 = await outcome(() => b.client!.send(its(b, c), 'b1'));
            await outcome(() => d.client!.send(its(d, c), 'd2'));
            await bothFinish(d, b);
            final wrong = [
              ...await wrongIn(d, b, c, {'d1', 'd2', 'b1'}),
              if (b.realKeys.conversations().length != 1) 'not one chat',
              if (tap is! Conversation) 'his tap gave $tap',
            ];
            if (wrong.isNotEmpty) {
              bad.add(
                'at $at ${done.hit}: $wrong $o1 $o2\n${told(b)}\n\n${told(d)}',
              );
            }
            await end([d, b]);
            await f.stop();
            return done.seen;
          });
          // ignore: avoid_print
          print('A1 $late $what: $n steps, ${bad.length} bad');
          expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
        }, timeout: long);
      }
    }
  });

  group('his first join was taken by the server and its answer lost, and her '
      'invitation comes too', () {
    for (final MapEntry(key: what, value: (inject, by)) in faults.entries) {
      for (final again in [false, true]) {
        test(
          'A2 ${again ? 'his app starts again, and ' : ''}each $what in turn '
          'as he looks. Each has the same once, no row (the plan, '
          'forty-second, A3 and A4: a join the server took is kept)',
          () async {
            final bad = <String>[];
            final n = await eachStep(by: by, (at, s) async {
              final d = phone('dana-phone', base: s.base);
              final b = phone('bob-phone', base: s.base)
                ..inviteWait = const Duration(seconds: 1);
              await d.start();
              await b.start();
              d.wire.gate = (what, label) async {
                if (label == Label.welcome.code) {
                  throw http.ClientException('link down');
                }
              };
              final c = await d.client!.open(b.name);
              var lost = 0;
              b.wire.gate = (what, label) async {
                if (label == Label.commit.code) {
                  lost++;
                  b.wire
                    ..failRequestAt = b.wire.requests
                    ..loseAnswer = true;
                } else if (lost > 0) {
                  throw http.ClientException('link down');
                }
              };
              // A tap that ended before it joined is made again: one did, in a
              // run beside a whole suite (2027-01-02).
              final taps = <Object?>[];
              while (lost == 0 && taps.length < 5) {
                taps.add(await outcome(() => b.client!.open(d.name)));
              }
              b.wire
                ..gate = null
                ..failRequestAt = null;
              expect(lost, 1, reason: 'the harness: $taps ${told(b)}');
              d.wire.gate = null;
              final o1 = await outcome(() => d.client!.send(its(d, c), 'd1'));
              if (again) {
                await b.restart();
              }
              final done = await inject(b, at, () async {
                await b.client!.collect();
                await settle(b.client!);
                await b.client!.lookSettled;
              });
              await recover([b, d]);
              final o2 = await outcome(() => b.client!.send(its(b, c), 'b1'));
              await outcome(() => d.client!.send(its(d, c), 'd2'));
              await bothFinish(d, b);
              final wrong = await wrongIn(d, b, c, {'d1', 'd2', 'b1'});
              if (wrong.isNotEmpty) {
                bad.add(
                  'at $at ${done.hit}: $wrong $o1 '
                  '$o2\n${told(b)}\n\n${told(d)}',
                );
              }
              await end([d, b]);
              return done.seen;
            });
            // ignore: avoid_print
            print('A2 $again $what: $n steps, ${bad.length} bad');
            expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
          },
          timeout: long,
        );
      }
    }
  });

  /// [b] half joined [m]'s chat as his app was killed, and started again.
  Future<Conversation> halfJoined(Hers b, Hers m) async {
    final theirs = await m.client!.open(b.name);
    b.faults.on = (call, _) {
      if (call == 'k:join:after') {
        b.faults.die(call);
      }
    };
    await outcome(() => b.client!.collect());
    expect(b.faults.dead, isTrue, reason: 'the harness');
    return theirs;
  }

  test("S1 Mallory's invitation is half joined. He taps Start chat with Dana, "
      'whose chat he holds, and the link goes as each request leaves. He is '
      'given that chat each time (the plan, thirty-sixth, O11: with the link '
      'down "the chat on the phone is given"; fifty-sixth, O1: also if it went '
      'since the name was looked up)', () async {
    final bad = <String>[];
    final n = await eachStep((at, s) async {
      final (d, b, c) = await pair(base: s.base);
      await b.client!.open(d.name);
      final m = phone('mallory-phone', base: s.base);
      await m.start();
      await halfJoined(b, m);
      await b.restart();
      var left = 0;
      b.wire.gate = (what, _) async {
        if (left++ >= at) {
          throw http.ClientException('link down');
        }
      };
      final o = await outcome(() => b.client!.open(d.name));
      final seen = left;
      b.wire.gate = null;
      if (o is! Conversation ||
          conversationKey(o.id) != conversationKey(c.id)) {
        bad.add('from request $at on: $o');
      }
      await end([d, b, m]);
      return seen;
    });
    // ignore: avoid_print
    print('S1 $n steps, bad $bad');
    expect(bad, isEmpty);
  }, timeout: long);

  for (final status in [403, 500]) {
    for (final writes in [false, true]) {
      test('S2 $status for her Device: her invitation half joined as his app '
          'was killed, he taps Start chat with her'
          '${writes ? ', she having written' : ''}. Once the server shows her '
          'Device, by itself or at his next tap, there is one chat and each '
          'reads the other, no row (Client._settleAll: "each waits for the '
          'next collect or open")', () async {
        final b = phone('bob-phone', retry: quick)
          ..inviteWait = const Duration(seconds: 1);
        final d = phone('dana-phone');
        await b.start();
        await d.start();
        final c = await halfJoined(b, d);
        if (writes) {
          await d.client!.send(its(d, c), 'd1');
        }
        b.reply = (r) =>
            r.method == 'GET' &&
                r.url.path.contains('Device/${d.client!.device}')
            ? (status, outcomeJson)
            : null;
        await b.restart();
        final t1 = await outcome(() => b.client!.open(d.name));
        final t2 = await outcome(() => b.client!.open(d.name));
        final before = b.wire.made.length;
        await Future<void>.delayed(const Duration(seconds: 3));
        final asked = b.wire.made.length - before;
        b.reply = null;
        final t3 = await outcome(() => b.client!.open(d.name));
        await outcome(() => b.client!.send(its(b, c), 'b1'));
        await outcome(() => d.client!.send(its(d, c), 'd2'));
        await bothFinish(d, b);
        // ignore: avoid_print
        print(
          'S2 $status $writes: $t1 $t2 $t3, asked $asked ${b.got} ${d.got}',
        );
        expect(t3, isA<Conversation>(), reason: told(b));
        final wrong = await wrongIn(d, b, c, {if (writes) 'd1', 'd2', 'b1'});
        expect(wrong, isEmpty, reason: '${told(b)}\n\n${told(d)}');
        expect(asked, lessThan(200));
      });
    }
  }

  group('he holds a chat with her, and taps Start chat with her again', () {
    for (final MapEntry(key: what, value: (inject, _)) in faults.entries) {
      test('I1 each $what in turn${what.contains('store') ? ' (all)' : ''}. He '
          'taps once more: the same chat, and the server holds no start of a '
          'second (the brief: "two people end in one chat")', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          final k = phone('carol-phone', base: s.base);
          await k.start();
          await b.client!.open(k.name);
          final had = (await held(
            s.base,
            'Communication',
          )).where((r) => isOf(r, Label.commit)).length;
          Object? first;
          final done = await inject(b, at, () async {
            first = await outcome(() => b.client!.open(d.name));
          });
          if (b.faults.dead) {
            await b.restart();
          }
          final o = await outcome(() => b.client!.open(d.name));
          final now = (await held(
            s.base,
            'Communication',
          )).where((r) => isOf(r, Label.commit)).length;
          final same =
              o is Conversation &&
              conversationKey(o.id) == conversationKey(c.id) &&
              (first is! Conversation ||
                  conversationKey((first! as Conversation).id) ==
                      conversationKey(c.id));
          if (!same || now != had) {
            bad.add('at $at ${done.hit}: $first, $o, $had $now\n${told(b)}');
          }
          await end([d, b, k]);
          return done.seen;
        });
        // ignore: avoid_print
        print('I1 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }, timeout: long);
    }
  });

  group('the server lost changes 2 to 5, which both have', () {
    for (final MapEntry(key: what, value: (inject, by)) in faults.entries) {
      for (final both in [false, true]) {
        for (final refused in [false, true]) {
          test('P2 ${refused ? 'and will not take number 3 back. ' : ''}'
              '${both ? 'Both start' : 'She starts'} again and '
              '${both ? 'both write at once' : 'writes'}, each $what in turn '
              'on her phone. In the end both have the same once, no row (the '
              'plan, fiftieth, B1, and sixty-seventh, 3)', () async {
            final bad = <String>[];
            final n = await eachStep(by: by, (at, s) async {
              final f = await _Front.start(s.base);
              final (d, b, c) = await pair(base: f.base);
              await bothFinish(d, b, rounds: 1);
              for (var i = 0; i < 4; i++) {
                await d.client!.refreshKeys(its(d, c));
              }
              await bothFinish(b, d, rounds: 2);
              for (final r in await commits(s.base, c)) {
                if (epochOf(r) > 1) {
                  await remove(s.base, 'Communication/${r['id']}');
                }
              }
              f.refuse = !refused
                  ? null
                  : (r) =>
                        r.method == 'POST' &&
                        (r.headers.value('If-None-Exist') ?? '').endsWith(
                          '${conversationKey(c.id)}:3',
                        );
              await d.restart();
              if (both) {
                await b.restart();
              }
              late Faulted done;
              await Future.wait([
                () async {
                  done = await inject(d, at, () async {
                    await outcome(() => d.client!.send(its(d, c), 'd1'));
                    await outcome(() => d.client!.collect());
                    await settle(d.client!);
                  });
                }(),
                if (both) outcome(() => b.client!.send(its(b, c), 'b1')),
              ]);
              await recover([d, b]);
              final o1 = await outcome(() => d.client!.send(its(d, c), 'd2'));
              final o2 = await outcome(() => b.client!.send(its(b, c), 'b2'));
              await outcome(() => b.client!.refreshKeys(its(b, c)));
              final o3 = await outcome(() => d.client!.send(its(d, c), 'd3'));
              await bothFinish(d, b);
              final wrong = await wrongIn(d, b, c, {
                'd2',
                'b2',
                'd3',
                if (both) 'b1',
              });
              if (wrong.isNotEmpty) {
                bad.add(
                  'at $at ${done.hit}: $wrong $o1 $o2 $o3\n${told(d)}\n\n'
                  '${told(b)}',
                );
              }
              await end([d, b]);
              await f.stop();
              return done.seen;
            });
            // ignore: avoid_print
            print('P2 $both $refused $what: $n steps, ${bad.length} bad');
            expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
          }, timeout: long);
        }
      }
    }
  });

  test('P3 as P2, with 12 to 120 junk commits a stranger posted under the '
      'numbers the server lost. She starts again and both write. Each has the '
      'same once, no row (Mailbox.commitsHeld: "kept out by others posted '
      'under the same identifiers"; the plan, twenty-sixth: the first the '
      'server took is the one)', () async {
    for (final junk in [12, 120]) {
      final s = await TestServer.start();
      servers.add(s);
      final (d, b, c) = await pair(base: s.base);
      for (var i = 0; i < 4; i++) {
        await d.client!.refreshKeys(its(d, c));
      }
      await bothFinish(b, d, rounds: 2);
      // Under numbers that are there: a junk one that takes a lost number is
      // another matter (the plan, sixtieth: a written limit).
      for (final r in await commits(s.base, c)) {
        if (epochOf(r) case 3 || 5) {
          await remove(s.base, 'Communication/${r['id']}');
        }
      }
      for (var i = 0; i < junk; i++) {
        final r = (await commits(s.base, c)).firstWhere((r) => epochOf(r) == 2);
        final a = await http.post(
          s.base.resolve('Communication'),
          headers: {'content-type': 'application/fhir+json'},
          body: jsonEncode(
            {...r}
              ..remove('id')
              ..remove('meta'),
          ),
        );
        expect(a.statusCode, 201, reason: 'the harness');
      }
      await d.restart();
      final o1 = await outcome(() => d.client!.send(its(d, c), 'd1'));
      final o2 = await outcome(() => b.client!.send(its(b, c), 'b1'));
      await bothFinish(d, b);
      final wrong = await wrongIn(d, b, c, {'d1', 'b1'});
      // ignore: avoid_print
      print(
        'P3 $junk: $wrong ${(await commits(s.base, c)).map(epochOf).toSet()}',
      );
      expect(wrong, isEmpty, reason: '$o1 $o2\n${told(d)}\n\n${told(b)}');
      await end([d, b]);
    }
  });

  group('invitations in odd orders', () {
    /// Gives [f]'s collect answers in the order of [rank], dated so.
    void ranked(
      _Front f,
      int Function(Map<String, Object?> resource, int at) rank,
    ) {
      final day = DateTime.now().toUtc().subtract(const Duration(minutes: 5));
      f.change = (r, body) {
        final entries = (body['entry'] as List?) ?? const [];
        if (!collects(r) || entries.isEmpty) {
          return null;
        }
        final all = [
          for (final (i, e) in entries.indexed)
            (
              rank((e as Map)['resource'] as Map<String, Object?>, i),
              e as Map<String, Object?>,
            ),
        ]..sort((a, b) => a.$1 - b.$1);
        return {
          ...body,
          'entry': [
            for (final (n, e) in all)
              {
                ...e,
                'resource': {
                  ...e['resource']! as Map<String, Object?>,
                  'meta': {
                    'lastUpdated': day
                        .add(Duration(milliseconds: n))
                        .toIso8601String(),
                  },
                },
              },
          ],
        };
      };
    }

    for (final part in [0, 1]) {
      test('M1 random, part $part: five people start a chat with him, write '
          'twice, ring and some change keys; some have a new Device since, '
          'some sent a second invitation for a key package that is not his. '
          'All in a random order as he looks. He reads each once, each '
          "person's in order, no row, and each call rings (the plan, "
          'sixty-fourth, 5, and sixty-seventh, 4)', () async {
        final bad = <String>[];
        for (var round = 0; round < 12; round++) {
          final rnd = Random(68100 + 100 * part + round);
          final s = await TestServer.start();
          servers.add(s);
          final f = await _Front.start(s.base);
          final b = phone('bob-phone', base: f.base);
          final x = phone('xeno-phone', base: s.base);
          await b.start();
          await x.start();
          final ps = [
            for (var i = 0; i < 5; i++) phone('p$i-phone', base: s.base),
          ];
          for (final p in ps) {
            await p.start();
          }
          final want = <String>{};
          // Whose each Device is or was.
          final whose = <String, int>{};
          for (final (i, p) in ps.indexed) {
            whose['Device/${p.client!.device}'] = i;
            final c = await p.client!.open(b.name);
            if (rnd.nextInt(3) == 0) {
              // An invitation for a key package of another phone, as from her.
              final kp = await p.client!.mailbox.takeKeyPackage(
                x.client!.device,
              );
              final junk = await p.realKeys.start();
              final change = await junk.add([kp!]);
              await p.client!.mailbox.send(
                to: b.client!.device,
                label: Label.welcome,
                bytes: change.welcome!,
              );
              await junk.destroy();
            }
            await p.client!.send(c, '$i-1');
            await p.client!.sendCall(c, 'ring$i');
            if (rnd.nextInt(3) == 0) {
              await remove(s.base, 'Device/${p.client!.device}');
              await p.restart();
              whose['Device/${p.client!.device}'] = i;
            }
            if (rnd.nextBool()) {
              await p.client!.refreshKeys(its(p, c));
            }
            await p.client!.send(its(p, c), '$i-2');
            want.addAll(['$i-1', '$i-2']);
          }
          // One place for each blob, kept over his looks; a person's own
          // messages keep their order.
          final place = <String, int>{};
          ranked(f, (r, at) {
            final id = r['id']! as String;
            final from = '${whose[(r['sender'] as Map?)?['reference']]}';
            if (isOf(r, Label.welcome)) {
              return place[id] ??= rnd.nextInt(1000);
            }
            if (!place.containsKey(id)) {
              final last = place['from $from'] ?? rnd.nextInt(600);
              place[id] = place['from $from'] = last + 1 + rnd.nextInt(60);
            }
            return place[id]!;
          });
          final problems = await finish(b.client!, times: 5);
          final wrong = [
            ...problems,
            if (b.got.length != want.length || !b.got.toSet().containsAll(want))
              'read ${b.got}',
            for (var i = 0; i < 5; i++) ...[
              if (!b.calls.contains('ring$i')) 'ring$i did not',
              if (b.got.indexOf('$i-1') > b.got.indexOf('$i-2')) 'order of $i',
            ],
            if (b.told.isNotEmpty) 'rows ${b.told}',
          ];
          if (wrong.isNotEmpty) {
            bad.add('round $round: $wrong\n${told(b)}');
          }
          await end([b, x, ...ps]);
          await f.stop();
          await s.stop();
          servers.remove(s);
        }
        // ignore: avoid_print
        print('M1 $part: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }, timeout: long);
    }

    for (final MapEntry(key: what, value: (inject, by)) in faults.entries) {
      test('M2 two messages and a call of a chat not known are given at one '
          'look without her invitation, and with it at the next; she has '
          'changed her key between them. At that look each $what in turn. He '
          'reads both once, no row (client.dart, _handleMessage: "one wrong '
          'answer, and the message was deleted unread", E4, fifty-first; the '
          'plan, sixty-second, 6)', () async {
        final bad = <String>[];
        final n = await eachStep(by: by, (at, s) async {
          final f = await _Front.start(s.base);
          final d = phone('dana-phone', base: s.base);
          final b = phone('bob-phone', base: f.base);
          await d.start();
          await b.start();
          final c = await d.client!.open(b.name);
          await d.client!.send(c, 'd1');
          await d.client!.refreshKeys(its(d, c));
          await d.client!.send(c, 'd2');
          await d.client!.sendCall(c, 'ring');
          f.change = (r, body) => !collects(r) || body['entry'] == null
              ? null
              : {
                  ...body,
                  'entry': [
                    for (final e in body['entry']! as List)
                      if (!welcome(e)) e,
                  ],
                };
          await b.client!.collect();
          await settle(b.client!);
          await b.client!.lookSettled;
          f.change = null;
          final done = await inject(b, at, () async {
            await b.client!.collect();
            await settle(b.client!);
            await b.client!.lookSettled;
          });
          await recover([b, d]);
          await outcome(() => b.client!.send(its(b, c), 'b1'));
          await bothFinish(d, b);
          final wrong = [
            ...await wrongIn(d, b, c, {'d1', 'd2', 'b1'}),
            // A call and a store that failed as it was read: written down.
            if (b.calls.isEmpty && !what.contains('store')) 'no ring',
          ];
          if (wrong.isNotEmpty) {
            bad.add('at $at ${done.hit}: $wrong\n${told(b)}\n\n${told(d)}');
          }
          await end([d, b]);
          await f.stop();
          return done.seen;
        });
        // ignore: avoid_print
        print('M2 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }, timeout: long);
    }
  });

  group('a gap he crosses by joining again', () {
    for (final MapEntry(key: what, value: (inject, by)) in faults.entries) {
      test('L1 she wrote, made four changes, two and three of them gone for '
          'good, and wrote and rang. He had written an answer with no link. As '
          'he looks each $what in turn. He has all she wrote before the gap, '
          'what came over it is counted, and then each reads the other, once '
          '(Client._overGap; the plan, sixtieth, "a row counts it")', () async {
        final bad = <String>[];
        final n = await eachStep(by: by, (at, s) async {
          final (d, b, c) = await pair(base: s.base);
          b.wire.failAll = true;
          await outcome(() => b.client!.send(its(b, c), 'b0'));
          await d.client!.send(its(d, c), 'd1');
          for (var i = 0; i < 4; i++) {
            await d.client!.refreshKeys(its(d, c));
          }
          for (final r in await commits(s.base, c)) {
            if (epochOf(r) case 2 || 3) {
              await remove(s.base, 'Communication/${r['id']}');
            }
          }
          forgetCommits(d, c);
          await d.client!.send(its(d, c), 'over');
          b.wire.failAll = false;
          final done = await inject(b, at, () async {
            await b.client!.collect();
            await settle(b.client!);
            await b.client!.resendOutbox();
          });
          await recover([b, d]);
          final o1 = await outcome(() => d.client!.send(its(d, c), 'd2'));
          final o2 = await outcome(() => b.client!.send(its(b, c), 'b2'));
          await bothFinish(d, b, rounds: 4);
          final hers = said(d, c);
          final his = said(b, c);
          final counted = rows(
            b.client!,
            c,
          ).fold(0, (n, m) => n + m.unreadable);
          final wrong = [
            if (!his.toSet().containsAll(['d1', 'd2', 'b0', 'b2'])) 'he $his',
            if (!hers.toSet().containsAll(['d1', 'd2', 'b2'])) 'she $hers',
            // Sent before he knew of the gap, it is counted (the same).
            if (!hers.contains('b0') && rows(d.client!, c).length != 1)
              'she $hers, no row',
            if (!his.contains('over') && counted != 1) 'counted $counted',
            if (b.got.toSet().length != b.got.length) 'twice ${b.got}',
            if (d.got.toSet().length != d.got.length) 'twice ${d.got}',
            if (b.client!.unsent(c.id).isNotEmpty) 'his unsent',
            if (d.client!.unsent(c.id).isNotEmpty) 'hers unsent',
          ];
          if (wrong.isNotEmpty) {
            bad.add(
              'at $at ${done.hit}: $wrong $o1 $o2\n${told(b)}\n\n${told(d)}',
            );
          }
          await end([d, b]);
          return done.seen;
        });
        // ignore: avoid_print
        print('L1 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }, timeout: long);
    }
  });

  group('three people, faults on all of them at once', () {
    for (final part in [0, 1, 2, 3]) {
      test('T1 random, part $part: nobody has a chat. All tap, write, ring, '
          'change keys, mark as seen and look at the same time, a fault or two '
          'at some step of each, some losing their Device. Then each pair has '
          'one chat, each has in it what both wrote, once, nothing unsent, '
          'what is missing counted in a row (the plan, "One chat for two '
          'phones" and "A crash loses no message")', () async {
        final bad = <String>[];
        final kinds = faults.entries.toList();
        for (var round = 0; round < 40; round++) {
          final rnd = Random(68000 + 1000 * part + round);
          final s = await TestServer.start();
          servers.add(s);
          final ps = [
            for (final n in ['dana-phone', 'bob-phone', 'carol-phone'])
              phone(n, base: s.base)..inviteWait = const Duration(seconds: 1),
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
                what.contains('request') || what.contains('answer') ? 40 : 250,
              );
              final ops = [
                for (var i = 0; i < 5; i++) (rnd.nextInt(9), rnd.nextInt(2)),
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
              plan.add('${p.name} $what at $at ${done.hit} $ops');
            }
          }

          await Future.wait(ps.map(run));
          await recover(ps, rounds: 4);
          final wrong = <String>[];
          for (final (p, q) in [
            (ps[0], ps[1]),
            (ps[1], ps[2]),
            (ps[2], ps[0]),
          ]) {
            final pq = await outcome(() => p.client!.open(q.name));
            final qp = await outcome(() => q.client!.open(p.name));
            final name = '${p.name}-${q.name}';
            if (pq is! Conversation ||
                qp is! Conversation ||
                conversationKey(pq.id) != conversationKey(qp.id)) {
              wrong.add('$name: $pq $qp');
              continue;
            }
            await outcome(() => p.client!.send(pq, 'z${p.name}$name'));
            await outcome(() => q.client!.send(qp, 'z${q.name}$name'));
            await recover([p, q], rounds: 4);
            for (final (a, b) in [(p, q), (q, p)]) {
              final sent = [
                for (final m in a.client!.messages(pq.id, limit: 500))
                  if (m.outgoing && m.unreadable == 0) m.text,
              ];
              final read = [
                for (final m in b.client!.messages(pq.id, limit: 500))
                  if (!m.outgoing && m.unreadable == 0) m.text,
              ];
              final missing = sent.toSet().difference(read.toSet());
              final counted = rows(
                b.client!,
                pq,
              ).fold(0, (n, m) => n + m.unreadable);
              if (missing.length != counted ||
                  read.toSet().difference(sent.toSet()).isNotEmpty ||
                  !read.contains('z${a.name}$name') ||
                  read.toSet().length != read.length ||
                  a.client!.unsent(pq.id).isNotEmpty) {
                wrong.add(
                  '${a.name} to ${b.name}: sent $sent read $read counted '
                  '$counted unsent ${a.client!.unsent(pq.id).length}',
                );
              }
              if (counted > 0) {
                plan.add('(${b.name} counts $counted of ${a.name}: $missing)');
              }
            }
            if ((await its(p, pq).members()).length != 2) {
              wrong.add('$name has more than two in it');
            }
          }
          for (final p in ps) {
            if (p.got.toSet().length != p.got.length) {
              wrong.add('${p.name} told twice ${p.got}');
            }
            if (p.realKeys.conversations().length != 2) {
              wrong.add('${p.name} has ${p.realKeys.conversations().length}');
            }
          }
          final counts = plan.where((l) => l.startsWith('(')).toList();
          if (counts.isNotEmpty) {
            // ignore: avoid_print
            print('T1 $part round $round $counts');
          }
          if (wrong.isNotEmpty) {
            bad.add(
              'round $round: $wrong\n${plan.join('\n')}\n'
              '${ps.map(told).join('\n\n')}',
            );
          }
          await end(ps);
          await s.stop();
          servers.remove(s);
        }
        // ignore: avoid_print
        print('T1 $part: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }, timeout: long);
    }
  });

  group('names', () {
    for (final (one, two) in [
      ('bob-phone', 'Bob-Phone'),
      ('bob-phone', 'BOB-PHONE'),
      ('jose\u0301-phone', 'jos\u00e9-phone'),
      ('bob phone', 'bob  phone'),
      ('jose-phone', 'jos\u00e9-phone'),
    ]) {
      test('N1 a phone named "$one" and another person\'s named "$two" (code '
          'points ${two.runes.last}). Each has its own Device, and what Dana '
          'writes to each is read by that one alone (client.dart, '
          'Mailbox._nameValue: "a phone was given the Device of another whose '
          'name differed by a comma or a blank and took its messages"; the '
          'plan, forty-third, H1)', () async {
        final a = phone(one);
        final b = phone(two);
        final d = phone('dana-phone');
        await a.start();
        final second = await outcome(b.start);
        await d.start();
        final own = b.client != null && a.client!.device != b.client!.device;
        final o1 = await outcome(
          () async => d.client!.send(await d.client!.open(one), 'to the first'),
        );
        final o2 = await outcome(
          () async =>
              d.client!.send(await d.client!.open(two), 'to the second'),
        );
        await finish(a.client!);
        if (b.client != null) {
          await finish(b.client!);
        }
        // ignore: avoid_print
        print('N1 "$one" "$two": own $own, $second, $o1 $o2 ${a.got} ${b.got}');
        expect(own, isTrue, reason: 'one Device for two people');
        expect(a.got, ['to the first'], reason: told(a));
        expect(b.got, ['to the second'], reason: told(b));
      });
    }
  });

  for (final label in [
    'call',
    'seen tick',
    'message, its stored time not told',
  ]) {
    for (final looks in [0, 1, 2]) {
      test('W2 her key change lands as his $label leaves, and look $looks at '
          'the commits after it is answered with none, once. She is told (the '
          'plan, sixty-seventh, 5; the brief: "ticks truthful")', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await bothFinish(d, b, rounds: 1);
        final of = switch (label) {
          'call' => Label.call,
          'seen tick' => Label.status,
          _ => Label.message,
        };
        var n = 0;
        b.wire
          ..stripStored = label.startsWith('message')
          ..gate = (what, l) async {
            if (l == of.code && n++ == 0) {
              await d.client!.refreshKeys(its(d, c));
              var seen = 0;
              b.reply = (r) => looksForCommit(r) && seen++ == looks
                  ? (200, '{"resourceType":"Bundle","type":"searchset"}')
                  : null;
            }
          };
        final one = b.client!.messages(c.id).firstWhere((m) => m.text == 'one');
        await outcome(
          () => switch (label) {
            'call' => b.client!.sendCall(its(b, c), 'ring'),
            'seen tick' => b.client!.markSeen(its(b, c), [one.id]),
            _ => b.client!.send(its(b, c), 'b1'),
          },
        );
        await bothFinish(d, b);
        final tick = d.client!
            .messages(c.id)
            .firstWhere((m) => m.text == 'one')
            .ticks[b.name];
        // ignore: avoid_print
        print('W2 $label $looks: crossed $n, ${d.calls} ${d.got} $tick');
        expect(n, greaterThan(0), reason: 'the harness');
        final why = '${told(b)}\n\n${told(d)}';
        switch (label) {
          case 'call':
            expect(d.calls, contains('ring'), reason: why);
          case 'seen tick':
            expect(tick, 2, reason: why);
          default:
            expect(d.got, ['b1'], reason: why);
        }
        expect(rows(d.client!, c), isEmpty, reason: why);
      });
    }
  }

  test('K1 her Device lists a key that cannot be read now. He taps Start chat '
      'with her, whose chat he holds: he is given it (the plan, sixty-fifth, '
      '6: the chat held is given when the server lists no Device of that name, '
      '"or none with a key")', () async {
    final (d, b, c) = await pair();
    await b.client!.open(d.name);
    final dev = (await held(
      server.base,
      'Device',
    )).firstWhere((r) => r['id'] == d.client!.device);
    for (final i in (dev['identifier']! as List).cast<Map<String, Object?>>()) {
      if (i['system'] == signingKeySystem) {
        i['value'] = '%%%';
      }
    }
    final a = await http.put(
      server.base.resolve('Device/${d.client!.device}'),
      headers: {'content-type': 'application/fhir+json'},
      body: jsonEncode(dev),
    );
    expect(a.statusCode, 200, reason: 'the harness ${a.body}');
    final o = await outcome(() => b.client!.open(d.name));
    // ignore: avoid_print
    print('K1 $o');
    expect(o, isA<Conversation>());
    expect(conversationKey((o as Conversation).id), conversationKey(c.id));
  });

  group('ten days', () {
    for (final part in [0, 1, 2]) {
      test('R1 random, part $part: both write, mark as seen, lose the link for '
          'days and start again while up to five days go by at a time. Each '
          'shows a message until ten days after the server stored it and not '
          'after, one collected later never, one unsent for ten days stays '
          'unsent, and no hour that has ended is kept (the plan, "When a '
          'message is due"; SPEC.md: "deleted 10 days after '
          'sending")', () async {
        final bad = <String>[];
        for (var round = 0; round < 25; round++) {
          final rnd = Random(68500 + 100 * part + round);
          final s = await TestServer.start();
          servers.add(s);
          final f = await _Front.start(s.base)
            ..timed = true;
          final d = _Later(
            'dana-phone',
            Directory('${tmp.path}/p${dirs++}')..createSync(),
            f,
          )..retry = quiet;
          final b = _Later(
            'bob-phone',
            Directory('${tmp.path}/p${dirs++}')..createSync(),
            f,
          )..retry = quiet;
          phones.addAll([d, b]);
          final ps = [d, b];
          await d.start();
          await b.start();
          final c = await d.client!.open(b.name);
          await finish(b.client!, times: 2);
          final written = <String, (_Later, Duration)>{};
          final stored = <String, Duration>{};
          final read = <String>{};
          final offline = <_Later>{};
          final did = <String>[];
          const limit = Duration(days: 10);
          Future<void> look(_Later p) async {
            if (offline.contains(p)) {
              return;
            }
            final q = p == d ? b : d;
            // Its own unsent ones go first.
            await p.client!.resendOutbox();
            for (final MapEntry(key: t, value: (by, at)) in written.entries) {
              if (by == p && !stored.containsKey(t) && f.ahead - at < limit) {
                stored[t] = f.ahead;
              }
            }
            await finish(p.client!, times: 2);
            for (final MapEntry(key: t, value: at) in stored.entries) {
              if (written[t]!.$1 == q && f.ahead - at < limit) {
                read.add(t);
              }
            }
          }

          void check(_Later p) {
            final shown = said(p, c)..sort();
            final want = [
              for (final MapEntry(key: t, value: at) in stored.entries)
                if (f.ahead - at < limit &&
                    (written[t]!.$1 == p || read.contains(t)))
                  t,
            ]..sort();
            final unsent = [for (final m in p.client!.unsent(c.id)) m.text]
              ..sort();
            final wait = [
              for (final MapEntry(key: t, value: (by, _)) in written.entries)
                if (by == p && !stored.containsKey(t)) t,
            ]..sort();
            final kept = [
              for (final h in p.realHistory.hours)
                if (!hourEnd(h).isAfter(
                  DateTime.now().toUtc().add(
                    f.ahead - const Duration(seconds: 30),
                  ),
                ))
                  h,
            ];
            if ('$shown' != '$want' ||
                '$unsent' != '$wait' ||
                kept.isNotEmpty) {
              bad.add(
                'round $round ${p.name} shows $shown, not $want; unsent '
                '$unsent, not $wait; kept $kept\n${did.join(', ')}\n${told(p)}',
              );
            }
          }

          for (var i = 0; i < 30 && bad.length < 3; i++) {
            final p = ps[rnd.nextInt(2)];
            switch (rnd.nextInt(9)) {
              case 0 || 1 || 2:
                final t = '${p.name[0]}$i';
                written[t] = (p, f.ahead);
                did.add('$t${offline.contains(p) ? ' offline' : ''}');
                final o = await outcome(
                  () => p.client!.send(its(p, c), t),
                );
                if (o is Uint8List) {
                  stored[t] = f.ahead;
                }
              case 3 || 4:
                // Never on the hour: the two clocks differ by seconds.
                f.ahead += Duration(
                  hours: rnd.nextInt(120),
                  minutes: 5 + rnd.nextInt(7),
                );
                did.add('ahead ${f.ahead}');
                for (final p in ps) {
                  await p.client!.wake();
                  await p.client!.purgesSettled;
                }
              case 5:
                if (offline.remove(p)) {
                  p.wire.failAll = false;
                } else {
                  offline.add(p);
                  p.wire.failAll = true;
                }
                did.add('${p.name} ${offline.contains(p) ? 'off' : 'on'}');
              case 6:
                did.add('${p.name} starts');
                await p.kill();
                await p.startWith(offline: offline.contains(p));
              case 7:
                await outcome(
                  () => p.client!.markSeen(its(p, c), [
                    for (final m in p.client!.messages(c.id, limit: 500))
                      if (!m.outgoing) m.id,
                  ]),
                );
              default:
                if (!offline.contains(p)) {
                  await p.client!.refreshKeys(its(p, c));
                  // It reads what waits before it moves.
                  did.add('${p.name} key');
                }
            }
            await look(d);
            await look(b);
            await look(d);
            ps.forEach(check);
          }
          await end(ps);
          await f.stop();
          await s.stop();
          servers.remove(s);
        }
        // ignore: avoid_print
        print('R1 $part: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(3).join('\n\n\n'));
      }, timeout: long);
    }
  });
}
