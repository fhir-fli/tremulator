// Sixty-second fresh review of F01 step 3 (2027-01-01, against r61-fixes):
// new tests of what waits for a copy of a Device while the phone only
// listens, wake-up connections that last a while after a bad spell, short
// pages, faults while a phone switches Device or crosses a gap, the app closed
// part way, and three people with the whole server put back. The harness
// classes are review 37's and 51's, imported; the helpers other reviews'
// main() keep to themselves are repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random, max;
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

  /// Websockets open through it, and how many were opened.
  final Set<WebSocket> sockets = {};
  int opened = 0;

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

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  // The MLS library is loaded once, before phones start side by side.
  setUpAll(() => Identity.create('first'));
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review62');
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

  /// Puts Devices and Communications back to [then].
  Future<void> restore(Uri base, List<Map<String, Object?>> then) async {
    final now = [
      ...await held(base, 'Device'),
      ...await held(base, 'Communication'),
    ];
    String at(Map<String, Object?> r) => '${r['resourceType']}/${r['id']}';
    final keep = {for (final r in then) at(r)};
    final there = {for (final r in now) at(r)};
    for (final r in now) {
      if (!keep.contains(at(r))) {
        // Or a phone, still running, took it off meanwhile.
        final a = await http.delete(base.resolve(at(r)));
        expect(a.statusCode, anyOf(200, 204, 404), reason: 'the harness');
      }
    }
    for (final r in then) {
      if (!there.contains(at(r))) {
        final a = await http.put(
          base.resolve(at(r)),
          headers: {'content-type': 'application/fhir+json'},
          body: jsonEncode(r),
        );
        expect(a.statusCode, anyOf(200, 201), reason: 'the harness ${a.body}');
      }
    }
  }

  group('what waits for a copy of his Device while his phone only listens '
      '(the plan, sixty-first, 1: "Every look now keeps the ids it '
      'finds")', () {
    for (final gone in [true, false]) {
      test('A1 his phone has seen the copy, his own record is saved again, '
          'she writes, and '
          '${gone ? 'the copy is removed' : 'the copy is saved again'} '
          'before his next look. He reads her by himself', () async {
        final d = phone('dana-phone');
        final b = phone('bob-phone', retry: quick)
          ..deviceCheck = const Duration(seconds: 3);
        await d.start();
        await b.start();
        final c = await d.client!.open(b.name);
        await b.client!.listen();
        await d.client!.send(c, 'one');
        expect(await until(() => b.got.contains('one')), isTrue);
        final copy = await copyOf(b);
        expect(
          await until(() => b.client!.mailbox.deviceCopies == 1),
          isTrue,
          reason: 'the harness',
        );
        await b.client!.lookSettled;
        final was = b.client!.device;
        await touch(was);
        final sent = await outcome(() => d.client!.send(c, 'two'));
        if (gone) {
          await remove(server.base, 'Device/$copy');
        } else {
          await touch(copy);
        }
        final to = [
          for (final r in await held(server.base, 'Communication'))
            if (jsonEncode(r['recipient']).contains(copy)) r['id'],
        ];
        final w = Stopwatch()..start();
        final read = await until(
          () => b.got.contains('two'),
          most: const Duration(seconds: 25),
        );
        // ignore: avoid_print
        print(
          'A1 gone $gone: sent $sent, for the copy $to, read $read after '
          '${w.elapsed}, switched ${b.client!.device != was}\n${told(b)}',
        );
        expect(to, hasLength(1), reason: 'the harness: before his look');
        expect(read, isTrue, reason: 'eight looks later');
      });
    }

    for (final (what, inject) in [
      ('fails', storeFault(isStoreCall)),
      ('is his last', storeFault(isStoreCall, kill: true)),
      ('fails after writing', historyFailsAfterWriting()),
      ('writes and is his last', historyDiesAfterWriting()),
    ]) {
      test('A2 the copy is the oldest and she has written. His phone '
          'switches, and each store call in turn $what. He reads her once, '
          'Carol can start a chat with him', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          final copy = await copyOf(b, base: s.base);
          await touch(b.client!.device, base: s.base);
          await d.client!.send(c, 'two');
          b.client!.mailbox.deviceCopies = 1;
          final f = await inject(b, at, () async {
            for (var i = 0; i < 2; i++) {
              await outcome(b.client!.collect);
              await settle(b.client!);
              await Future<void>.delayed(const Duration(milliseconds: 50));
              await b.client!.lookSettled;
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
          });
          if (b.faults.dead) {
            await b.restart();
          }
          b.client!.mailbox.deviceCopies = 1;
          await finish(b.client!);
          await d.client!.send(c, 'three');
          await remove(s.base, 'Device/$copy');
          await bothFinish(b, d);
          final e = phone('carol-phone', base: s.base);
          await e.start();
          final o = await outcome(() => e.client!.open(b.name));
          if (o is Conversation) {
            await e.client!.send(o, 'carol');
          }
          await finish(b.client!);
          if ('${b.got}' != '[one, two, three, carol]' || b.told.isNotEmpty) {
            // Read before a death, and not handed on: in his history.
            final shown = said(b, c);
            if (!shown.contains('two') ||
                !shown.contains('three') ||
                shown.length != shown.toSet().length ||
                !b.got.contains('carol') ||
                b.got.length != b.got.toSet().length ||
                b.told.isNotEmpty) {
              bad.add(
                'at $at (${f.hit}): ${b.got} $shown ${b.told} $o\n${told(b)}',
              );
            }
          }
          await end([d, b, e]);
          return f.seen;
        });
        // ignore: avoid_print
        print('A2 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(5).join('\n'));
      }, timeout: long);
    }

    test('A3 somebody posts 200 Devices like his, they are removed, and the '
        'server takes request lines of 8000 octets (RFC 9110 section 4.1: '
        '"RECOMMENDED that all senders and recipients support, at a '
        'minimum, URIs with lengths of 8000 octets"). He still reads '
        'her', () async {
      final f = await _Front.start(server.base);
      addTearDown(f.stop);
      final d = phone('dana-phone');
      final b = phone('bob-phone', base: f.base);
      await d.start();
      await b.start();
      final c = await d.client!.open(b.name);
      await d.client!.send(c, 'one');
      await bothFinish(b, d);
      f.longest = 8000;
      for (var i = 0; i < 2; i++) {
        final ids = [for (var j = 0; j < 100; j++) await copyOf(b)];
        b.client!.mailbox.deviceCopies = 1;
        await finish(b.client!, times: 1);
        for (final id in ids) {
          await remove(server.base, 'Device/$id');
        }
        await finish(b.client!, times: 1);
      }
      await d.client!.send(c, 'two');
      final problems = await finish(b.client!);
      // ignore: avoid_print
      print(
        'A3 too long ${f.tooLong}, ids '
        '${b.client!.mailbox.formerDevices.length}, threw ${problems.length}',
      );
      expect(b.got, ['one', 'two']);
    });
  });

  group('the wake-up connection', () {
    for (final bad in [false, true]) {
      test('W1 ${bad ? 'six connections are cut at once; after that' : ''} '
          'each lasts 2.5 s (retry 100 ms: at the 2 s of the app, 50 s). '
          'She writes every half second. Once the link is as it stays, no '
          'message waits long', () async {
        final (d, _, _) = await pair();
        final f = await _Front.start(server.base);
        addTearDown(f.stop);
        final b = phone(
          'ben-phone',
          base: f.base,
          retry: const Duration(milliseconds: 100),
        );
        await b.start();
        final c = await d.client!.open(b.name);
        await b.client!.collect();
        f.dropAfter = Duration(milliseconds: bad ? 20 : 2500);
        await outcome(b.client!.listen);
        await until(() => f.opened >= (bad ? 7 : 1));
        f.dropAfter = const Duration(milliseconds: 2500);
        await Future<void>.delayed(const Duration(seconds: 8));
        final waits = <int>[];
        final w = Stopwatch()..start();
        final at = <String, int>{};
        b.client!.incoming.listen((m) {
          final t = at[m.text];
          if (t != null) {
            waits.add(w.elapsedMilliseconds - t);
          }
        });
        for (var i = 0; i < 60; i++) {
          at['m$i'] = w.elapsedMilliseconds;
          await d.client!.send(its(d, c), 'm$i');
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
        await until(() => b.got.length >= 60);
        final late = waits.where((m) => m > 1000).length;
        // ignore: avoid_print
        print(
          'W1 bad $bad: ${waits.length} came, $late after more than 1 s, '
          'longest ${waits.reduce(max)} ms, opened ${f.opened}',
        );
        expect(b.got, [for (var i = 0; i < 60; i++) 'm$i']);
        expect(
          late,
          lessThan(6),
          reason: 'of 60, waits ${waits.where((m) => m > 1000)}',
        );
      }, timeout: long);
    }
  });

  group('a server that gives three to a page (R4B search.html 3.1.1.5.3: it '
      '"may return less than the client requested")', () {
    test('T1 he has five key packages out, and his phone counts them at '
        'each look. No more are made', () async {
      final f = await _Front.start(server.base);
      addTearDown(f.stop);
      f.most = 3;
      final b = phone('bob-phone', base: f.base)..deviceCheck = quick;
      await b.start();
      final had = <int>[];
      for (var i = 0; i < 6; i++) {
        had.add(await b.client!.mailbox.keyPackagesHeld());
        await Future<void>.delayed(const Duration(milliseconds: 250));
        await finish(b.client!, times: 1);
      }
      // ignore: avoid_print
      print('T1 $had');
      expect(had, everyElement(5));
    });

    test('T2 two people start a chat, write 20, change keys, start again '
        'and give up a message whose answer was lost: as with long '
        'pages', () async {
      final f = await _Front.start(server.base);
      addTearDown(f.stop);
      f.most = 3;
      final (d, b, c) = await pair(base: f.base);
      for (var i = 0; i < 20; i++) {
        await d.client!.send(its(d, c), 'm$i');
        if (i == 9) {
          await d.client!.refreshKeys(its(d, c));
        }
      }
      // The last reaches the server and she is not told.
      d.wire
        ..failPostsAfterLoss = true
        ..loseNextPostAnswer = true;
      final o = await outcome(() => d.client!.send(its(d, c), 'never mind'));
      expect(o, isA<MailboxError>(), reason: 'the harness');
      Object gave = false;
      for (var i = 0; i < 100 && gave == false; i++) {
        final m = d.client!.unsent(c.id).firstOrNull;
        if (m == null) {
          break;
        }
        gave = await outcome(() => d.client!.discard(m));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      d.wire
        ..failPosts = false
        ..failPostsAfterLoss = false;
      await bothFinish(b, d);
      // ignore: avoid_print
      print('T2 gave up $gave, he ${b.got}');
      expect(gave, isTrue);
      expect(
        b.got,
        ['one', for (var i = 0; i < 20; i++) 'm$i'],
        reason:
            'given up on, and the copy still waited there (the plan, '
            'forty-fifth, 6: "a copy still on the server is taken back")',
      );
    });
  });

  group('gaps and wrong answers', () {
    for (final (what, inject) in [
      ('request fails', wireFault(loseAnswer: false)),
      ('request is his last', wireFault(loseAnswer: false, kill: true)),
      ('store call fails', storeFault(isStoreCall)),
      ('store call is his last', storeFault(isStoreCall, kill: true)),
    ]) {
      test('G1 a gap is before him, she has written and calls him. As he '
          'crosses, each $what. Then each calls the other: each call comes '
          'once', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          for (var i = 0; i < 2; i++) {
            await d.client!.refreshKeys(its(d, c));
          }
          final all = await commits(s.base, c);
          await remove(s.base, 'Communication/${all[all.length - 2]['id']}');
          forgetCommits(d, c);
          await outcome(() => d.client!.send(its(d, c), 'over'));
          await outcome(() => d.client!.sendCall(its(d, c), 'first'));
          final f = await inject(b, at, () async {
            await outcome(b.client!.collect);
            await outcome(b.client!.collect);
            await outcome(() => b.client!.sendCall(its(b, c), 'early'));
          });
          if (b.faults.dead) {
            await b.restart();
          }
          await bothFinish(b, d);
          final went = [
            await outcome(() => d.client!.sendCall(its(d, c), 'hers')),
            await outcome(() => b.client!.sendCall(its(b, c), 'his')),
          ];
          await bothFinish(b, d);
          final counted = rows(b.client!, c).fold(
            0,
            (n, m) => n + m.unreadable,
          );
          if (went.any((o) => o != 'done') ||
              b.calls.where((t) => t == 'hers').length != 1 ||
              d.calls.where((t) => t == 'his').length != 1 ||
              d.calls.where((t) => t == 'early').length > 1 ||
              b.calls.where((t) => t == 'first').length > 1 ||
              counted + (b.got.contains('over') ? 1 : 0) != 1) {
            bad.add(
              'at $at (${f.hit}): he ${b.calls} ${b.got} $counted, she '
              '${d.calls}, $went\n${told(b)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('G1 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(5).join('\n'));
      }, timeout: long);
    }

    for (final junk in [false, true]) {
      test('G2 he changed his key while she was away, the server lost that '
          'change and his phone has not kept it'
          '${junk ? ', and a stranger posted an old one as the next' : ''}. '
          'He writes: she reads it, or he is not shown it as sent (the '
          'plan: a message "stays there, shown as not sent, until the '
          'server has taken it"; fifty-third, P1)', () async {
        final (d, b, c) = await pair();
        await d.client!.refreshKeys(its(d, c));
        await bothFinish(b, d);
        await b.client!.refreshKeys(its(b, c));
        final all = await commits(server.base, c);
        await remove(server.base, 'Communication/${all.last['id']}');
        forgetCommits(b, c);
        if (junk) {
          final last = all.last;
          final key = '${conversationKey(c.id)}:${epochOf(last) + 1}';
          final a = await http.post(
            server.base.resolve('Communication'),
            headers: {'content-type': 'application/fhir+json'},
            body: jsonEncode(
              {
                ...last,
                'identifier': [
                  {'system': commitSystem, 'value': key},
                ],
              }..remove('id'),
            ),
          );
          expect(a.statusCode, 201, reason: 'the harness ${a.body}');
        }
        await b.restart();
        final o = await outcome(() => b.client!.send(its(b, c), 'his'));
        await bothFinish(d, b);
        final counted = rows(d.client!, c).fold(0, (n, m) => n + m.unreadable);
        final unsent = [for (final m in b.client!.unsent(c.id)) m.text];
        // ignore: avoid_print
        print(
          'G2 junk $junk: $o, she ${d.got} counted $counted, unsent $unsent\n'
          'his: ${told(b)}\nhers: ${told(d)}',
        );
        expect(d.got.contains('his') || unsent.contains('his'), isTrue);
      });
    }

    test('G3 he starts again after her two changes, a message in each epoch '
        'and one of his own unsent. Each look at the commits in turn is '
        'answered with none. He reads all, no row (the plan, fifty-first, '
        '3)', () async {
      final bad = <String>[];
      final n = await eachStep((at, s) async {
        final (d, b, c) = await pair(base: s.base);
        b.wire.failPosts = true;
        await outcome(() => b.client!.send(its(b, c), 'his'));
        await b.kill();
        for (var i = 0; i < 3; i++) {
          await d.client!.send(its(d, c), 'm$i');
          if (i < 2) {
            await d.client!.refreshKeys(its(d, c));
          }
        }
        var seen = 0;
        b.reply = (r) {
          if (r.method == 'GET' &&
              (r.url.queryParameters['identifier'] ?? '').contains(
                commitSystem,
              )) {
            final i = seen++;
            if (i == at) {
              return (
                200,
                '{"resourceType":"Bundle","type":"searchset","total":0}',
              );
            }
          }
          return null;
        };
        await b.start();
        await finish(b.client!);
        final n = seen;
        b.reply = null;
        await bothFinish(b, d);
        if ('${b.got}' != '[one, m0, m1, m2]' ||
            b.told.isNotEmpty ||
            '${d.got}' != '[his]') {
          bad.add('at $at: ${b.got} ${b.told} ${d.got} ${d.told}\n${told(b)}');
        }
        await end([d, b]);
        return n;
      });
      // ignore: avoid_print
      print('G3 $n looks, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.take(5).join('\n'));
    }, timeout: long);

    for (final call in [false, true]) {
      test('G5 she has changed her key, his phone runs and has not collected '
          'since, and he ${call ? 'calls' : 'writes to'} her. Each look at '
          'the commits in turn is answered with none, once. '
          '${call ? 'It rings' : 'She reads it'}, or he is told it did not '
          'go (the same)', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          await d.client!.refreshKeys(its(d, c));
          var seen = 0;
          b.reply = (r) {
            if (r.method == 'GET' &&
                (r.url.queryParameters['identifier'] ?? '').contains(
                  commitSystem,
                ) &&
                seen++ == at) {
              return (
                200,
                '{"resourceType":"Bundle","type":"searchset","total":0}',
              );
            }
            return null;
          };
          final o = await outcome(
            () => call
                ? b.client!.sendCall(its(b, c), 'his')
                : b.client!.send(its(b, c), 'his'),
          );
          final n = seen;
          b.reply = null;
          await bothFinish(d, b);
          final came = call ? d.calls : d.got;
          if ('$came' != '[his]' && !(call && o is MailboxError) ||
              rows(d.client!, c).isNotEmpty) {
            bad.add(
              'at $at of $n: ${o is List ? 'sent' : o}, she $came counted '
              '${d.told}, his unsent ${b.client!.unsent(c.id).length}\n'
              '${told(b)}\nhers ${told(d)}',
            );
          }
          await end([d, b]);
          return n;
        });
        // ignore: avoid_print
        print('G5 call $call: $n looks, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(5).join('\n'));
      }, timeout: long);
    }

    for (final (what, inject) in [
      ('fails', wireFault(loseAnswer: false)),
      ('is his last', wireFault(loseAnswer: true, kill: true)),
    ]) {
      test('G4 his invitation is lost and he taps Start chat, so he joins '
          'from the snapshot; each request in turn $what. She changes her '
          'key and writes. One chat, each reads the other', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final d = phone('dana-phone', base: s.base);
          final b = phone('bob-phone', base: s.base)
            ..inviteWait = const Duration(seconds: 1);
          await d.start();
          await b.start();
          final c = await d.client!.open(b.name);
          for (final r in await held(s.base, 'Communication')) {
            if (jsonEncode(r['category']).contains(Label.welcome.code)) {
              await remove(s.base, 'Communication/${r['id']}');
            }
          }
          final f = await inject(b, at, () async {
            await outcome(() => b.client!.open(d.name));
          });
          if (b.faults.dead) {
            await b.restart();
          }
          await d.client!.refreshKeys(its(d, c));
          await outcome(() => d.client!.send(its(d, c), 'hers'));
          await finish(b.client!, times: 2);
          final o = await outcome(() => b.client!.open(d.name));
          if (o is Conversation) {
            await outcome(() => b.client!.send(o, 'his'));
          }
          await bothFinish(d, b);
          await outcome(() => d.client!.send(its(d, c), 'last'));
          await bothFinish(b, d);
          final counted = o is Conversation
              ? rows(b.client!, c).fold(0, (n, m) => n + m.unreadable)
              : -1;
          if (o is! Conversation ||
              '${o.id}' != '${c.id}' ||
              '${d.got}' != '[his]' ||
              !b.got.contains('last') ||
              b.got.length != b.got.toSet().length ||
              counted + (b.got.contains('hers') ? 1 : 0) != 1 ||
              (await its(b, c).members()).length != 2) {
            bad.add(
              'at $at (${f.hit}): $o he ${b.got} $counted she ${d.got}\n'
              '${told(b)}\nhers ${told(d)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('G4 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(5).join('\n'));
      }, timeout: long);
    }

    test('G6 his invitation is lost, and she has written. As his phone '
        'collects, each look at the commits in turn is answered with none, '
        'once. A row says he could not read her (the plan, fortieth: what '
        'was written before a phone joins is counted in a row; fifty-first, '
        '3)', () async {
      final bad = <String>[];
      final n = await eachStep((at, s) async {
        final d = phone('dana-phone', base: s.base);
        final b = phone('bob-phone', base: s.base);
        await d.start();
        await b.start();
        final c = await d.client!.open(b.name);
        await d.client!.send(c, 'hers');
        for (final r in await held(s.base, 'Communication')) {
          if (jsonEncode(r['category']).contains(Label.welcome.code)) {
            await remove(s.base, 'Communication/${r['id']}');
          }
        }
        var seen = 0;
        b.reply = (r) {
          if (r.method == 'GET' &&
              (r.url.queryParameters['identifier'] ?? '').contains(
                commitSystem,
              ) &&
              seen++ == at) {
            return (
              200,
              '{"resourceType":"Bundle","type":"searchset","total":0}',
            );
          }
          return null;
        };
        await finish(b.client!);
        final n = seen;
        b.reply = null;
        final left = [
          for (final r in await held(s.base, 'Communication'))
            if (jsonEncode(r['category']).contains(Label.message.code)) r['id'],
        ];
        if (left.isEmpty && '${b.told}' != '[1]') {
          bad.add(
            'at $at: told ${b.told}, hers unsent '
            '${d.client!.unsent(c.id).length}\n${told(b)}',
          );
        }
        await end([d, b]);
        return n;
      });
      // ignore: avoid_print
      print('G6 $n looks, ${bad.length} bad');
      expect(n, isPositive, reason: 'the harness');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);
  });

  group('the app is closed (Client.close, not killed)', () {
    final ops = <String, Future<void> Function(Hers d, Hers b, Conversation c)>{
      'she writes': (d, b, c) async {
        await d.client!.send(c, 'two');
      },
      'she changes her key and writes': (d, b, c) async {
        await d.client!.refreshKeys(c);
        await d.client!.send(c, 'two');
      },
      'she reads what he wrote past his key change': (d, b, c) async {
        await d.client!.collect();
        await d.client!.send(c, 'two');
      },
      'she starts a chat with Carol': (d, b, c) async {
        await d.client!.open('carol-phone');
        await d.client!.send(c, 'two');
      },
      'she begins to listen': (d, b, c) async {
        await d.client!.listen();
        await d.client!.send(c, 'two');
      },
    };
    for (final MapEntry(key: what, value: op) in ops.entries) {
      test('C1 as $what, at each request in turn, and started again. Nothing '
          'hangs or is thrown to nobody, every message comes once, and '
          'Carol reads her', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          final e = phone('carol-phone', base: s.base);
          await e.start();
          await b.client!.refreshKeys(its(b, c));
          await b.client!.send(its(b, c), 'his');
          var seen = 0;
          String? hit;
          Future<void>? closing;
          d.wire.gate = (w, _) async {
            if (seen++ == at) {
              hit = w;
              closing = d.client!.close();
              closing!.ignore();
            }
          };
          final o = await outcome(() => op(d, b, its(d, c))).timeout(
            const Duration(seconds: 60),
            onTimeout: () => 'hung',
          );
          var closed = true;
          if (closing != null) {
            closed = await closing!
                .then((_) => true)
                .timeout(
                  const Duration(seconds: 45),
                  onTimeout: () => false,
                );
          }
          d.wire.gate = null;
          final sofar = [...d.got];
          await d.restart();
          final wrote =
              d.realHistory.outbox().isNotEmpty || said(d, c).contains('two');
          await bothFinish(d, b);
          final x = await outcome(() => d.client!.open('carol-phone'));
          if (x is Conversation) {
            await outcome(() => d.client!.send(x, 'carol'));
          }
          await finish(e.client!);
          await bothFinish(b, d);
          if (o == 'hung' ||
              !closed ||
              '${b.got}' != (wrote ? '[one, two]' : '[one]') ||
              said(d, c).where((t) => t == 'his').length != 1 ||
              d.got.length > 1 ||
              '${e.got}' != '[carol]' ||
              [...b.told, ...d.told, ...e.told].isNotEmpty ||
              d.client!.unsent(c.id).isNotEmpty) {
            bad.add(
              'at $at ($hit): $o closed $closed wrote $wrote, he ${b.got} '
              '${b.told}, she $sofar ${d.got} ${said(d, c)} ${d.told}, Carol '
              '${e.got} $x\n${told(d)}',
            );
          }
          await end([d, b, e]);
          return seen;
        });
        // ignore: avoid_print
        print('C1 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(5).join('\n'));
      }, timeout: long);
    }
  });

  for (var part = 0; part < 4; part++) {
    test('R1 random, part $part: three people, a chat for each two; they '
        'write, change keys, start again, die at a request, their '
        'Devices are copied, saved again and removed'
        '${part > 1 ? ', and the whole server is put back once' : ''}. Left '
        'alone, each two have one chat and read each other, nothing comes '
        'twice, and what was lost is counted or unsent', () async {
      final bad = <String>[];
      var next = part * 100;
      Future<void> round(int seed) async {
        final rnd = Random(6200 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final ps = [
          for (final n in ['dana', 'bob', 'carol'])
            phone('$n-phone', base: s.base, retry: quick)
              ..inviteWait = const Duration(seconds: 2),
        ];
        for (final p in ps) {
          await p.start();
        }
        final did = <String>[];
        // Written by one to another: text, and whether a restore excuses it.
        final wrote = <({Hers from, Hers to, String text, int at})>[];
        final tried = <String>{};
        final chats = <String, Uint8List>{};
        String two(Hers a, Hers b) => ([a.name, b.name]..sort()).join('+');
        Future<Conversation?> chat(Hers p, Hers q) async {
          final o = await outcome(() => p.client!.open(q.name));
          if (o is Conversation) {
            final k = two(p, q);
            if (chats[k] != null && '${chats[k]}' != '${o.id}') {
              bad.add('$seed: two chats for $k');
            }
            chats[k] = o.id;
            return o;
          }
          did.add('open ${p.name} ${q.name}: $o');
          return null;
        }

        List<Map<String, Object?>>? backup;
        var backupAt = -1;
        var restoredAt = -1;
        final backAt = part > 1 ? 8 + rnd.nextInt(12) : -1;
        final putAt = part > 1 ? backAt + 3 + rnd.nextInt(12) : -1;
        for (var i = 0; i < 40; i++) {
          if (i == backAt) {
            backup = [
              ...await held(s.base, 'Device'),
              ...await held(s.base, 'Communication'),
            ];
            backupAt = i;
            did.add('BACKUP');
          }
          if (i == putAt) {
            await restore(s.base, backup!);
            restoredAt = i;
            did.add('PUT BACK');
          }
          final p = ps[rnd.nextInt(3)];
          final q = [
            for (final x in ps)
              if (x != p) x,
          ][rnd.nextInt(2)];
          final who = p.name[0];
          switch (rnd.nextInt(14)) {
            case 0 || 1 || 2 || 3 || 4:
              final c = await chat(p, q);
              if (c != null) {
                final t = '$who${q.name[0]}$i';
                final o = await outcome(() => p.client!.send(c, t));
                tried.add(t);
                wrote.add((from: p, to: q, text: t, at: i));
                did.add('$t${o is List ? '' : ' $o'}');
              }
            case 5 || 6:
              final id = chats[two(p, q)];
              if (id != null) {
                final o = await outcome(
                  () => p.client!.refreshKeys(p.realKeys.conversation(id)),
                );
                did.add(
                  '$who keys with ${q.name[0]}${o == 'done' ? '' : ' $o'}',
                );
              }
            case 7:
              await p.restart();
              did.add('$who start');
            case 8:
              final f =
                  await wireFault(
                    loseAnswer: rnd.nextBool(),
                    kill: true,
                  )(p, rnd.nextInt(20), () async {
                    await outcome(p.client!.collect);
                    await settle(p.client!);
                    await p.client!.lookSettled;
                  });
              await p.restart();
              did.add('$who killed at ${f.hit}');
            case 9:
              if (!(await held(s.base, 'Device')).any(
                (r) => r['id'] == p.client!.device,
              )) {
                did.add('$who has none to copy');
                break;
              }
              await copyOf(p, base: s.base);
              p.client!.mailbox.deviceCopies = 1;
              did.add('$who copied');
            case 10:
              final mine = [
                for (final r in await held(s.base, 'Device'))
                  if (jsonEncode(r['identifier']).contains('"${p.name}"'))
                    r['id']! as String,
              ];
              if (mine.isNotEmpty) {
                final id = mine[rnd.nextInt(mine.length)];
                if (rnd.nextBool()) {
                  await touch(id, base: s.base);
                  did.add('$who touched');
                } else if (p.client!.mailbox.formerDevices.contains(id) ||
                    p.client!.device == id) {
                  // One his phone has not seen cannot be known.
                  await remove(s.base, 'Device/$id');
                  did.add('$who removed');
                }
              }
            default:
              await outcome(p.client!.collect);
              await settle(p.client!);
              await p.client!.lookSettled;
              did.add('$who reads');
          }
        }
        Future<void> all(int times) async {
          for (var i = 0; i < times; i++) {
            for (final p in ps) {
              p.client!.mailbox.deviceCopies = 1;
              await finish(p.client!, times: 1);
            }
          }
        }

        await all(4);
        for (var i = 0; i < 3; i++) {
          for (final p in ps) {
            for (final q in ps) {
              if (p == q) {
                continue;
              }
              final c = await chat(p, q);
              final t = 'end$i ${p.name[0]}${q.name[0]}';
              if (c != null) {
                await outcome(() => p.client!.send(c, t));
              }
              wrote.add((from: p, to: q, text: t, at: 1000 + i));
            }
          }
          await all(2);
        }
        await all(3);
        for (final m in wrote) {
          final id = chats[two(m.from, m.to)];
          if (id == null) {
            bad.add('$seed: no chat ${m.from.name} ${m.to.name}');
            continue;
          }
          final shown = m.to.client!.messages(id, limit: 500);
          final n = [
            for (final x in shown)
              if (x.text == m.text) x,
          ].length;
          final unsent = m.from.client!.unsent(id).any((u) => u.text == m.text);
          final excused =
              restoredAt >= 0 && m.at < restoredAt && m.at >= backupAt - 20;
          final counted = shown.any((x) => x.unreadable > 0);
          if (n > 1 ||
              m.to.got.where((t) => t == m.text).length > 1 ||
              (n == 0 && !unsent && !excused && !counted) ||
              (m.at >= 1002 && n != 1)) {
            bad.add(
              '$seed: ${m.text} shown $n, unsent $unsent, counted $counted\n'
              '${did.join(', ')}\nfrom ${told(m.from)}\nto ${told(m.to)}',
            );
            break;
          }
        }
        for (final MapEntry(:key, value: id) in chats.entries) {
          for (final p in ps.where((p) => key.contains(p.name))) {
            final n = (await p.realKeys.conversation(id).members()).length;
            if (n != 2) {
              bad.add('$seed: $n in $key');
            }
          }
        }
        await end(ps);
        await s.stop();
        servers.remove(s);
        // ignore: avoid_print
        print('R1 seed $seed ended, ${bad.length} bad so far');
      }

      await Future.wait([
        for (var w = 0; w < 4; w++)
          () async {
            while (next < part * 100 + 24) {
              await round(next++);
            }
          }(),
      ]);
      // ignore: avoid_print
      print('R1 $part: ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.take(4).join('\n\n'));
    }, timeout: long);
  }
}
