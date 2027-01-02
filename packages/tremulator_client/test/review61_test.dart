// Sixty-first fresh review of F01 step 3 (2027-01-01, against r60-fixes): new
// tests of copies of a Device found while the app runs, a Device put back, a
// gap in the commits crossed, uploads answered 412, key packages refused by
// turns, wake-up connections that are dropped at once, pages with the
// server's own remarks first, and a server under a path. The harness classes
// are review 37's and 51's, imported; the helpers other reviews' main() keep
// to themselves are repeated here.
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
import 'review51_test.dart' show QPhone;

const _outcome = '{"resourceType":"OperationOutcome"}';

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
    final to = _to.replace(
      path: r.uri.path.substring(_prefix.length),
      query: r.uri.hasQuery ? r.uri.query : null,
    );
    if (WebSocketTransformer.isUpgradeRequest(r)) {
      final far = await WebSocket.connect('${to.replace(scheme: 'ws')}');
      final near = await WebSocketTransformer.upgrade(r);
      opened++;
      sockets.add(near);
      near.listen(far.add, onDone: far.close, onError: (_) => far.close());
      far.listen(
        (m) {
          near.add(m);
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
    tmp = Directory.systemTemp.createTempSync('review61');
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

  group('a copy of his Device found while his app runs (the plan, sixtieth, '
      "2: \"The copies' ids are saved with the phone's own\")", () {
    for (final closed in [true, false]) {
      test('A1 his phone has looked and seen the copy. '
          '${closed ? 'His app is closed; his' : 'His'} own record is saved '
          'again, she writes, and the copy is removed as one too many'
          '${closed ? ', and his app starts' : ''}. He reads it, or a row '
          'says he cannot', () async {
        final d = phone('dana-phone');
        final b = phone('bob-phone')..deviceCheck = quick;
        await d.start();
        await b.start();
        final c = await d.client!.open(b.name);
        await d.client!.send(c, 'one');
        await bothFinish(b, d);
        // A record like his comes, and his phone looks at its Devices.
        final copy = await copyOf(b);
        await Future<void>.delayed(const Duration(seconds: 1));
        await finish(b.client!, times: 2);
        expect(b.client!.mailbox.deviceCopies, 1, reason: 'the harness');
        final was = b.client!.device;
        if (closed) {
          await b.kill();
        }
        await touch(was);
        await d.client!.send(c, 'two');
        await remove(server.base, 'Device/$copy');
        if (closed) {
          await b.start();
        }
        await finish(b.client!);
        await bothFinish(d, b);
        final left = [
          for (final r in await held(server.base, 'Communication'))
            if (jsonEncode(r['recipient']).contains(copy)) r['id'],
        ];
        // ignore: avoid_print
        print(
          'A1 closed $closed: he ${b.got} ${b.told}, left $left, hers unsent '
          '${d.client!.unsent(c.id).length}\n${told(b)}',
        );
        expect(b.got, ['one', 'two'], reason: 'left for the copy: $left');
      });
    }

    test('A2 his Device is removed, his phone has a new one, and the old is '
        'put back; then each in turn is saved again, his app running. He '
        'reads each message once, and five people one after another get a '
        'chat with him and are read', () async {
      final (d, b, c) = await pair();
      final was = b.client!.device;
      final record = await http.get(server.base.resolve('Device/$was'));
      await remove(server.base, 'Device/$was');
      await finish(b.client!);
      final now = b.client!.device;
      expect(now, isNot(was), reason: 'the harness');
      final a = await http.put(
        server.base.resolve('Device/$was'),
        headers: {'content-type': 'application/fhir+json'},
        body: record.body,
      );
      expect(a.statusCode, anyOf(200, 201), reason: 'the harness');
      final want = ['one'];
      final gave = <Object>[];
      for (var i = 0; i < 5; i++) {
        await touch(i.isEven ? now : was);
        await d.client!.send(c, 'm$i');
        want.add('m$i');
        // As the hourly look finds it.
        b.client!.mailbox.deviceCopies = 1;
        await finish(b.client!);
        final e = phone('p$i-phone');
        await e.start();
        final o = await outcome(() => e.client!.open(b.name));
        gave.add(o is Conversation ? 'chat' : o);
        if (o is Conversation) {
          await outcome(() => e.client!.send(o, 'new$i'));
          want.add('new$i');
        }
        await finish(b.client!);
      }
      final there = {
        for (final r in await held(server.base, 'Communication'))
          if (jsonEncode(r['category']).contains(Label.keyPackage.code))
            (r['sender']! as Map)['reference'],
      };
      // ignore: avoid_print
      print(
        'A2 $gave, ${b.got}, key packages under $there, registered '
        '${b.count('registered')}',
      );
      expect(gave, everyElement('chat'));
      expect(b.got, want);
      expect(b.told, isEmpty);
      expect(b.count('registered'), lessThan(12));
    });

    test('A3 four copies written in one transaction, his own then removed: '
        'his phone takes one and stays with it', () async {
      final (d, b, c) = await pair();
      final mine = (await held(
        server.base,
        'Device',
      )).firstWhere((r) => r['id'] == b.client!.device);
      final a = await http.post(
        server.base,
        headers: {'content-type': 'application/fhir+json'},
        body: jsonEncode({
          'resourceType': 'Bundle',
          'type': 'transaction',
          'entry': [
            for (var i = 0; i < 4; i++)
              {
                'resource': {...mine}..remove('id'),
                'request': {'method': 'POST', 'url': 'Device'},
              },
          ],
        }),
      );
      expect(a.statusCode, 200, reason: 'the harness ${a.body}');
      await remove(server.base, 'Device/${mine['id']}');
      await finish(b.client!, times: 2);
      final n = b.count('registered');
      final want = ['one'];
      for (var i = 0; i < 8; i++) {
        await d.client!.send(c, 'm$i');
        want.add('m$i');
        await finish(b.client!, times: 2);
      }
      expect(b.got, want);
      expect(b.count('registered'), n, reason: told(b));
    });

    for (final (what, inject) in [
      ('fails', wireFault(loseAnswer: false)),
      ('loses its answer', wireFault(loseAnswer: true)),
      (
        'is the last thing his app does',
        wireFault(
          loseAnswer: false,
          kill: true,
        ),
      ),
      (
        'is answered and his app dies',
        wireFault(
          loseAnswer: true,
          kill: true,
        ),
      ),
    ]) {
      test('A4 the copy is the oldest and she has written. His phone looks, '
          'and each request in turn $what. He reads her, once, Carol can '
          'start a chat with him, and five key packages wait', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          await copyOf(b, base: s.base);
          await touch(b.client!.device, base: s.base);
          await d.client!.send(c, 'two');
          b.client!.mailbox.deviceCopies = 1;
          final f = await inject(b, at, () async {
            for (var i = 0; i < 2; i++) {
              await outcome(b.client!.collect);
              await settle(b.client!);
              // The look starts once the ticks have gone.
              await Future<void>.delayed(const Duration(milliseconds: 50));
              await b.client!.lookSettled;
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
          });
          // Since the sixty-second's fixes his phone collects once more when
          // it finds a copy, and the app may die in that, a moment later.
          final dies = '${f.hit}'.contains('killed');
          await until(() => b.faults.dead || !dies);
          if (b.faults.dead) {
            await b.restart();
          }
          b.client!.mailbox.deviceCopies = 1;
          await finish(b.client!);
          await d.client!.send(c, 'three');
          await bothFinish(b, d);
          final e = phone('carol-phone', base: s.base);
          await e.start();
          final o = await outcome(() => e.client!.open(b.name));
          if (o is Conversation) {
            await e.client!.send(o, 'carol');
          }
          await finish(b.client!);
          final there = await b.client!.mailbox.keyPackagesHeld();
          if ('${b.got}' != '[one, two, three, carol]' ||
              b.told.isNotEmpty ||
              there != 5) {
            bad.add('at $at (${f.hit}): ${b.got} ${b.told} $there $o');
          }
          await end([d, b, e]);
          return f.seen;
        });
        // ignore: avoid_print
        print('A4 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('a gap in the commits that nobody can fill (the plan, after the '
      'sixtieth, 2)', () {
    /// The change under the newest is gone, neither has it; Bob is before
    /// it, Dana past it.
    Future<(Hers, Hers, Conversation)> gap(Uri base, {int lost = 1}) async {
      final (d, b, c) = await pair(base: base);
      for (var i = 0; i <= lost; i++) {
        await d.client!.refreshKeys(its(d, c));
      }
      final all = await commits(base, c);
      for (final r in all.sublist(all.length - 1 - lost, all.length - 1)) {
        await remove(base, 'Communication/${r['id']}');
      }
      forgetCommits(d, c);
      return (d, b, c);
    }

    for (final (what, inject) in [
      ('request fails', wireFault(loseAnswer: false)),
      ('answer is lost', wireFault(loseAnswer: true)),
      ('request is his last', wireFault(loseAnswer: false, kill: true)),
      ('answer comes to a dead app', wireFault(loseAnswer: true, kill: true)),
      ('store call fails', storeFault(isStoreCall)),
      ('store call is his last', storeFault(isStoreCall, kill: true)),
    ]) {
      test('G1 she has written past it. As his phone crosses, each $what. '
          'Each then reads the other, hers of before read or counted, '
          'nothing twice', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await gap(s.base);
          await d.client!.send(its(d, c), 'hers');
          // Left for one more collect first (the plan, fifty-first, 3).
          await outcome(b.client!.collect);
          final f = await inject(b, at, () async {
            await outcome(b.client!.collect);
            await settle(b.client!);
            await Future<void>.delayed(const Duration(milliseconds: 50));
            await b.client!.lookSettled;
            await Future<void>.delayed(const Duration(milliseconds: 50));
          });
          if (b.faults.dead) {
            await b.restart();
          }
          await bothFinish(b, d, rounds: 4);
          final h = await outcome(() => b.client!.send(its(b, c), 'his'));
          await bothFinish(d, b);
          final g = await outcome(() => d.client!.send(its(d, c), 'hers 2'));
          await bothFinish(b, d);
          final counted = rows(b.client!, c).fold(
            0,
            (n, m) => n + m.unreadable,
          );
          if (b.got.last != 'hers 2' ||
              '${d.got}' != '[his]' ||
              (b.got.contains('hers') ? counted != 0 : counted != 1) ||
              b.got.length != b.got.toSet().length ||
              d.told.isNotEmpty) {
            bad.add(
              'at $at (${f.hit}): he ${b.got} counted $counted, she ${d.got} '
              '${d.told}; ${h is List ? 'sent' : h} ${g is List ? 'sent' : g}\n'
              '${told(b)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('G1 $what: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(6).join('\n'));
      }, timeout: long);
    }

    for (final lost in [1, 3]) {
      test(
        'G2 $lost gone. Both write at once, call, and change keys at the '
        'same time, by themselves after. Each then reads the other',
        () async {
          final (d, b, c) = await gap(server.base, lost: lost);
          await Future.wait([
            outcome(() => d.client!.send(its(d, c), 'd1')),
            outcome(() => b.client!.send(its(b, c), 'b1')),
            outcome(() => b.client!.refreshKeys(its(b, c))),
            outcome(() => d.client!.sendCall(its(d, c), 'ring')),
            outcome(() => d.client!.refreshKeys(its(d, c))),
          ]);
          await bothFinish(b, d, rounds: 4);
          await outcome(() => b.client!.send(its(b, c), 'b2'));
          await outcome(() => d.client!.send(its(d, c), 'd2'));
          await bothFinish(d, b, rounds: 4);
          // ignore: avoid_print
          print('G2 $lost: he ${b.got} ${b.told} she ${d.got} ${d.told}');
          expect([b.got.last, d.got.last], ['d2', 'b2'], reason: told(b));
          expect(b.got.contains('d1') || b.told.isNotEmpty, isTrue);
          expect(d.got.contains('b1') || d.told.isNotEmpty, isTrue);
        },
      );
    }

    test('G3 nothing is gone. He was away for two changes of hers, a message '
        'in each epoch, and one look at the commits, each in turn, is '
        'answered with none. He reads all, no row (the plan, fifty-first, '
        '3)', () async {
      final bad = <String>[];
      final n = await eachStep((at, s) async {
        final (d, b, c) = await pair(base: s.base, peerRetry: quick);
        final want = ['one'];
        for (var i = 0; i < 3; i++) {
          await d.client!.send(its(d, c), 'm$i');
          want.add('m$i');
          if (i < 2) {
            await d.client!.refreshKeys(its(d, c));
          }
        }
        var n = 0;
        b.reply = (r) =>
            r.method == 'GET' &&
                (r.url.queryParameters['identifier'] ?? '').contains(
                  commitSystem,
                ) &&
                n++ == at
            ? (
                200,
                '{"resourceType":"Bundle","type":"searchset","total":0}',
              )
            : null;
        await finish(b.client!);
        await Future<void>.delayed(const Duration(seconds: 1));
        await bothFinish(b, d);
        await outcome(() => b.client!.send(its(b, c), 'his'));
        await bothFinish(d, b);
        if ('${b.got}' != '$want' ||
            b.told.isNotEmpty ||
            '${d.got}' != '[his]') {
          bad.add('at $at: ${b.got} ${b.told}, she ${d.got}\n${told(b)}');
        }
        await end([d, b]);
        return n;
      });
      // ignore: avoid_print
      print('G3 $n looks, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.take(4).join('\n'));
    }, timeout: long);

    test('G4 a stranger posts messages naming epochs far ahead and a commit '
        'for each with a real snapshot of the chat beside it. He stays in '
        'his epoch, and each reads the other', () async {
      final (d, b, c) = await pair();
      await d.client!.refreshKeys(its(d, c));
      await bothFinish(b, d);
      final at = await its(b, c).epoch();
      final real = (await commits(server.base, c)).last;
      await d.client!.send(its(d, c), 'two');
      final hers = [
        for (final r in await held(server.base, 'Communication'))
          if (jsonEncode(r['category']).contains('"${Label.message.code}"')) r,
      ].last;
      await bothFinish(b, d);
      final data =
          (((hers['payload']! as List).first as Map)['contentAttachment']
                  as Map)['data']
              as String;
      final bytes = base64.decode(data);
      // MLSMessage: version, wire format, group id with its length, epoch
      // (RFC 9420 section 6.3.1).
      final epochAt = 4 + 1 + bytes[4];
      for (var ahead = 2; ahead < 7; ahead++) {
        final forged = Uint8List.fromList(bytes)
          ..buffer.asByteData().setUint64(epochAt, at.toInt() + ahead);
        for (final body in [
          {...hers}
            ..remove('id')
            ..remove('identifier')
            ..['payload'] = [
              {
                'contentAttachment': {
                  'contentType': mlsMediaType,
                  'data': base64.encode(forged),
                },
              },
            ],
          {...real}
            ..remove('id')
            ..['identifier'] = [
              {
                'system': commitSystem,
                'value': '${conversationKey(c.id)}:${at + BigInt.from(ahead)}',
              },
            ],
        ]) {
          final a = await http.post(
            server.base.resolve('Communication'),
            headers: {'content-type': 'application/fhir+json'},
            body: jsonEncode(body),
          );
          expect(a.statusCode, 201, reason: 'the harness ${a.body}');
        }
      }
      await finish(b.client!, times: 4);
      expect(b.count('gap-crossed'), isPositive, reason: 'the harness');
      expect(await its(b, c).epoch(), at);
      await b.client!.send(its(b, c), 'his');
      await d.client!.send(its(d, c), 'three');
      await bothFinish(b, d);
      expect(
        [b.got, d.got],
        [
          ['one', 'two', 'three'],
          ['his'],
        ],
        reason: told(b),
      );
    });

    for (final (who, forget) in [
      ('only he forgot it', false),
      ('neither has it', true),
    ]) {
      for (final again in [false, true]) {
        test('R2 the change that led to the epoch he is in is gone from the '
            'server, $who, and she has changed hers since and written'
            '${again ? '; both start again' : ''}. Each then reads the other '
            '(as D6 of review56_test.dart, one change later)', () async {
          final (d, b, c) = await pair();
          await d.client!.refreshKeys(its(d, c));
          await bothFinish(b, d);
          expect(await its(b, c).epoch(), BigInt.two, reason: 'the harness');
          await d.client!.refreshKeys(its(d, c));
          final all = await commits(server.base, c);
          await remove(
            server.base,
            'Communication/${all[all.length - 2]['id']}',
          );
          forgetCommits(b, c);
          if (forget) {
            forgetCommits(d, c);
          }
          await outcome(() => d.client!.send(its(d, c), 'hers'));
          if (again) {
            await d.restart();
            await b.restart();
          }
          await bothFinish(b, d, rounds: 4);
          final h = await outcome(() => b.client!.send(its(b, c), 'his'));
          await bothFinish(d, b, rounds: 2);
          // He taps Start chat.
          final o = await outcome(() => b.client!.open(d.name));
          await bothFinish(d, b, rounds: 2);
          await outcome(() => d.client!.send(its(d, c), 'hers 2'));
          await bothFinish(b, d, rounds: 2);
          // ignore: avoid_print
          print(
            'R2 $who again $again: he ${b.got} ${b.told}, she ${d.got}; his '
            '${h is List ? 'sent' : h}, Start chat $o, unsent '
            '${d.client!.unsent(c.id).length} ${b.client!.unsent(c.id).length}',
          );
          expect(b.got.last, 'hers 2', reason: told(b));
          expect(d.got, ['his']);
          expect(b.got.contains('hers') || b.told.isNotEmpty, isTrue);
        });
      }
    }

    for (final (part, forgets) in [
      (0, 'neither phone forgets'),
      (1, 'neither phone forgets'),
      (2, 'one phone forgets'),
      (3, 'both phones forget'),
    ]) {
      test('R1 random, part $part: both write, read, change keys and start '
          'again, while changes under the newest go from the server and '
          '$forgets the changes it kept. Left alone, each then reads the '
          'other, and each message of before is read once, unsent, or '
          'counted in a row', () async {
        final bad = <String>[];
        var crossed = 0;
        for (var seed = part * 100; seed < part * 100 + 12; seed++) {
          final rnd = Random(6100 + seed);
          final s = await TestServer.start();
          servers.add(s);
          final (d, b, c) = await pair(
            base: s.base,
            retry: quick,
            peerRetry: quick,
          );
          final want = {
            d: <String>[],
            b: <String>['one'],
          };
          final did = <String>[];
          for (var i = 0; i < 30; i++) {
            final p = rnd.nextBool() ? d : b;
            final q = p == d ? b : d;
            final who = p == d ? 'd' : 'b';
            switch (rnd.nextInt(11)) {
              case 0 || 1:
                final all = await commits(s.base, c);
                final gone = [
                  for (final r in all)
                    if (epochOf(r) > 1 && r != all.last) r,
                ];
                if (gone.isNotEmpty) {
                  final r =
                      gone[gone.length -
                          1 -
                          rnd.nextInt(
                            gone.length > 2 ? 2 : gone.length,
                          )];
                  await http.delete(
                    s.base.resolve('Communication/${r['id']}'),
                  );
                  did.add('gone ${epochOf(r)}');
                }
              case 2:
                if (part == 3 || part == 2 && p == b) {
                  forgetCommits(p, c);
                  did.add('$who forgets');
                }
              case 3:
                await p.restart();
                did.add('$who start');
              case 4 || 5:
                final o = await outcome(
                  () => p.client!.refreshKeys(its(p, c)),
                );
                did.add('$who keys${o == 'done' ? '' : ' $o'}');
              case 6 || 7 || 8:
                final t = '$who$i';
                want[q]!.add(t);
                final o = await outcome(() => p.client!.send(its(p, c), t));
                did.add('$who writes $t${o is List ? '' : ' $o'}');
              default:
                await outcome(p.client!.collect);
                did.add('$who reads');
            }
          }
          await bothFinish(d, b, rounds: 5);
          for (var i = 0; i < 3; i++) {
            for (final (p, q) in [(d, b), (b, d)]) {
              final t = 'end$i';
              want[q]!.add(t);
              await outcome(() => p.client!.send(its(p, c), t));
            }
            await bothFinish(d, b);
          }
          crossed += d.count('gap-crossed') + b.count('gap-crossed');
          for (final (p, q) in [(d, b), (b, d)]) {
            final counted = rows(p.client!, c).fold(
              0,
              (n, m) => n + m.unreadable,
            );
            final unsent = [for (final m in q.client!.unsent(c.id)) m.text];
            final missing = [
              for (final t in want[p]!)
                if (!p.got.contains(t) && !unsent.contains(t)) t,
            ];
            if (p.got.length != p.got.toSet().length ||
                !p.got.contains('end2') ||
                missing.length != counted) {
              bad.add(
                '$seed: ${p.name} read ${p.got} of ${want[p]}, missing '
                '$missing, counted $counted, unsent $unsent\n'
                '${did.join(', ')}\n${told(p)}',
              );
            }
          }
          await end([d, b]);
          await s.stop();
          servers.remove(s);
        }
        // ignore: avoid_print
        print('R1 $part: crossed $crossed, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('an upload answered 412 (R4B http.html, conditional create)', () {
    for (final what in [Label.message, Label.welcome]) {
      test('U1 two copies of her ${what.code} are there, and Bob collects '
          'both between the 412 and her question which there are. He reads '
          'all once, she sees it sent and read', () async {
        final d = phone(
          'dana-phone',
          retry: what == Label.message ? quiet : quick,
        );
        final b = phone('bob-phone');
        await d.start();
        await b.start();
        Conversation? c;
        if (what == Label.message) {
          c = await d.client!.open(b.name);
          await b.client!.collect();
        }
        // Her first try reaches the server and its answer is lost; the server
        // then holds a second copy; Bob collects both as she asks.
        var lost = false;
        var copied = false;
        var asked = 0;
        Future<List<Map<String, Object?>>> there() async => [
          for (final r in await held(server.base, 'Communication'))
            if (r['identifier'] != null &&
                jsonEncode(r['category']).contains('"${what.code}"'))
              r,
        ];
        // Asked which there are: only after a 412 ([Mailbox.sendAnswer]).
        d.reply = (r) {
          if ((r.url.queryParameters['identifier'] ?? '').startsWith(
            uploadSystem,
          )) {
            asked++;
          }
          return null;
        };
        d.wire.gate = (w, posted) async {
          if (posted == what.code && !lost) {
            lost = true;
            d.wire.loseNextPostAnswer = true;
          } else if (lost && !copied) {
            copied = true;
            final a = await http.post(
              server.base.resolve('Communication'),
              headers: {'content-type': 'application/fhir+json'},
              body: jsonEncode({...(await there()).single}..remove('id')),
            );
            expect(a.statusCode, 201, reason: 'the harness');
          }
          if (asked == 1 && w == 'GET Communication by identifier') {
            asked++;
            await b.client!.collect();
          }
        };
        if (what == Label.message) {
          // Given to the app to deliver again: the same bytes each time. What
          // the phone sends again by itself is encrypted anew.
          final o = await d.client!.prepare(c!, 'two');
          expect(
            await outcome(() => d.client!.deliver(o)),
            isA<MailboxError>(),
            reason: 'the harness',
          );
          await outcome(() => d.client!.deliver(o));
        } else {
          c = await outcome(() => d.client!.open(b.name)) as Conversation;
        }
        await outcome(() => d.client!.send(c!, 'three'));
        await Future<void>.delayed(const Duration(seconds: 3));
        await bothFinish(b, d);
        // ignore: avoid_print
        print('U1 ${what.code}: asked $asked, ${b.got}\n${told(d)}');
        expect(asked, 2, reason: 'the harness');
        expect(b.got, [if (what == Label.message) 'two', 'three']);
        expect(b.told, isEmpty);
        expect(d.client!.unsent(c.id), isEmpty);
        expect(said(d, c), said(b, c));
      });
    }

    test('U2 the answer to her key change is lost and the server holds two '
        'copies of it. Each reads the other (the same)', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      d.wire.loseNextPostAnswer = true;
      await outcome(() => d.client!.refreshKeys(its(d, c)));
      final last = (await commits(server.base, c)).last;
      final a = await http.post(
        server.base.resolve('Communication'),
        headers: {'content-type': 'application/fhir+json'},
        body: jsonEncode({...last}..remove('id')),
      );
      expect(a.statusCode, 201, reason: 'the harness');
      await outcome(() => d.client!.send(its(d, c), 'two'));
      await bothFinish(b, d);
      await outcome(() => b.client!.send(its(b, c), 'his'));
      await d.client!.refreshKeys(its(d, c));
      await outcome(() => d.client!.send(its(d, c), 'three'));
      await bothFinish(d, b);
      expect(
        [b.got, d.got],
        [
          ['one', 'two', 'three'],
          ['his'],
        ],
        reason: told(d),
      );
      expect([b.told, d.told], [isEmpty, isEmpty]);
    });
  });

  for (final (what, copyRead) in [
    ('his phone goes over to a copy of its Device', true),
    ('both change keys, twice each', false),
  ]) {
    test('C1 a call is being set up, 40 parts each way over live wake-ups, '
        'while $what. Each part comes (calls.dart: "one sent again can come '
        'twice")', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      await d.client!.listen();
      await b.client!.listen();
      if (copyRead) {
        await copyOf(b);
        await touch(b.client!.device);
        // The look that finds the copy is asked for here, as the calls go:
        // what is sent to the copy wakes him only once he knows of it.
        // Left to the look after listen()'s own collect, it had ended
        // before the count was set and he never went over (whole suite
        // 2027-01-02, and measured 2 of 2 with that look waited for).
        await b.client!.lookSettled;
        b.client!.mailbox.deviceCopies = 1;
        b.client!.collect().ignore();
      }
      final was = b.client!.device;
      final hers = <Future<Object?>>[];
      for (var i = 0; i < 40; i++) {
        hers
          ..add(outcome(() => d.client!.sendCall(its(d, c), 'd$i')))
          ..add(outcome(() => b.client!.sendCall(its(b, c), 'b$i')));
        if (!copyRead && (i == 10 || i == 25)) {
          hers
            ..add(outcome(() => d.client!.refreshKeys(its(d, c))))
            ..add(outcome(() => b.client!.refreshKeys(its(b, c))));
        }
        await Future<void>.delayed(const Duration(milliseconds: 60));
      }
      final went = await Future.wait(hers);
      await until(
        () => b.calls.toSet().length >= 40 && d.calls.toSet().length >= 40,
      );
      // ignore: avoid_print
      print(
        'C1 $what: ${d.calls.length} ${b.calls.length}, switched '
        '${b.client!.device != was}, failed '
        '${[for (final o in went)
          if (o is Exception || o is Error) o]}',
      );
      expect(b.client!.device != was, copyRead, reason: 'the harness');
      expect(
        [for (var i = 0; i < 40; i++) 'd$i']..sort(),
        b.calls.toSet().toList()..sort(),
      );
      expect(
        [for (var i = 0; i < 40; i++) 'b$i']..sort(),
        d.calls.toSet().toList()..sort(),
      );
    });
  }

  test('K1 the server meets his key packages in turn with a 403, a 429, an '
      'answer lost after storing, a 422, and a yes. Once it takes them, no '
      'package is there twice, and eight people after another get a chat with '
      'him and are read (RFC 9420 section 16.8: a key package is used '
      'once)', () async {
    final b = phone('bob-phone', retry: quick);
    final all = <String>[];
    var n = 0;
    var on = true;
    b.reply = (r) {
      if (!on ||
          r is! http.Request ||
          r.method != 'POST' ||
          !r.body.contains('"${Label.keyPackage.code}"')) {
        return null;
      }
      switch (n++ % 5) {
        case 0:
          return (403, _outcome);
        case 1:
          return (429, _outcome);
        case 2:
          b.wire.loseNextPostAnswer = true;
          return null;
        case 3:
          return (422, _outcome);
        default:
          return null;
      }
    };
    await b.start();
    await Future<void>.delayed(const Duration(seconds: 6));
    on = false;
    await finish(b.client!);
    final gave = <Object>[];
    final want = <String>[];
    for (var i = 0; i < 8; i++) {
      for (final r in await held(server.base, 'Communication')) {
        if (jsonEncode(r['category']).contains(Label.keyPackage.code) &&
            jsonEncode(r['sender']).contains('/${b.client!.device}"')) {
          final payload = (r['payload']! as List).first as Map;
          all.add(
            '${r['id']} ${(payload['contentAttachment'] as Map)['data']}',
          );
        }
      }
      final e = phone('p$i-phone');
      await e.start();
      final o = await outcome(() => e.client!.open(b.name));
      gave.add(o is Conversation ? 'chat' : o);
      if (o is Conversation) {
        await e.client!.send(o, 'm$i');
        want.add('m$i');
      }
      await finish(b.client!, times: 2);
    }
    final seen = all.toSet().map((s) => s.split(' ').last).toList();
    // ignore: avoid_print
    print('K1 $n posts, ${seen.length} packages seen, $gave');
    expect(seen.length, seen.toSet().length);
    expect(gave, everyElement('chat'));
    expect(b.got, want);
  });

  group('the wake-up connection', () {
    test('W1 each one is dropped as soon as it is made, for 12 s (retry 100 '
        'ms). What the phone asks does not go on at full pace (the plan, '
        'forty-eighth, 13: "Each wait is twice the last, up to 32 times the '
        'first"), and once they hold he hears her', () async {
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
      f.dropAfter = const Duration(milliseconds: 50);
      b.wire.requests = 0;
      await outcome(b.client!.listen);
      final pace = <int>[];
      for (var i = 0; i < 4; i++) {
        final from = b.wire.requests;
        await Future<void>.delayed(const Duration(seconds: 3));
        pace.add(b.wire.requests - from);
      }
      final listened = b.count('listening');
      f.dropAfter = null;
      await Future<void>.delayed(const Duration(seconds: 1));
      await d.client!.send(c, 'hers');
      final heard = await until(() => b.got.contains('hers'));
      // ignore: avoid_print
      print(
        'W1 opened ${f.opened}, listening $listened, requests each 3 s '
        '$pace, heard $heard',
      );
      expect(heard, isTrue);
      expect(pace.last, lessThan(pace.first ~/ 2 + 5), reason: '$pace');
    });
  });

  group('a page with a remark of the server before its matches '
      '(hl7.fhir.r4b.core 4.3.0, CodeSystem-search-entry-mode, outcome)', () {
    for (final (what, of) in <(String, bool Function(Uri))>[
      ('Devices by name', (u) => u.path.endsWith('/Device')),
      (
        'commits',
        (u) => (u.queryParameters['identifier'] ?? '').contains(commitSystem),
      ),
      ('key packages', (u) => u.queryParameters.containsKey('sender')),
      ('what waits', (u) => u.queryParameters.containsKey('recipient')),
    ]) {
      test('O1 in the answers on $what. Two people start a chat, write, '
          'change keys and start again, each read once', () async {
        final f = await _Front.start(server.base);
        addTearDown(f.stop);
        var n = 0;
        f.change = (r, body) {
          if (r.method != 'GET' ||
              body['resourceType'] != 'Bundle' ||
              !of(r.uri)) {
            return null;
          }
          n++;
          return {
            ...body,
            'entry': [
              {
                'resource': {
                  'resourceType': 'OperationOutcome',
                  'issue': [
                    {'severity': 'warning', 'code': 'not-supported'},
                  ],
                },
                'search': {'mode': 'outcome'},
              },
              ...?(body['entry'] as List?),
            ],
          };
        };
        final d = phone('dana-phone', base: f.base);
        final b = phone('bob-phone', base: f.base);
        await d.start();
        await b.start();
        final o = await outcome(() => d.client!.open(b.name));
        expect(o, isA<Conversation>(), reason: '$o');
        final c = o as Conversation;
        for (var i = 0; i < 3; i++) {
          final x = await outcome(() => d.client!.send(its(d, c), 'd$i'));
          expect(x, isA<List<int>>(), reason: '$x');
          await bothFinish(b, d, rounds: 2);
          await outcome(() => b.client!.send(its(b, c), 'b$i'));
          await outcome(() => b.client!.refreshKeys(its(b, c)));
          await bothFinish(d, b, rounds: 2);
          await b.restart();
        }
        // ignore: avoid_print
        print('O1 $what: $n answers, ${b.got}, ${d.got}');
        expect(n, isPositive, reason: 'the harness');
        expect(
          [b.got, d.got],
          [
            ['d0', 'd1', 'd2'],
            ['b0', 'b1', 'b2'],
          ],
        );
      });
    }
  });

  for (final (what, inject) in [
    ('fails', wireFault(loseAnswer: false)),
    ('loses its answer', wireFault(loseAnswer: true)),
    ('is answered and her app dies', wireFault(loseAnswer: true, kill: true)),
    ('is her last', wireFault(loseAnswer: false, kill: true)),
  ]) {
    test('N1 she taps Start chat and writes, and each request in turn $what. '
        'Before she taps again his Device has gone and his phone has a new '
        'one. He reads what she writes, one chat (the plan, thirty-ninth: '
        'ids by the signing keys)', () async {
      final bad = <String>[];
      final n = await eachStep((at, s) async {
        final d = phone('dana-phone', base: s.base);
        final b = phone('bob-phone', base: s.base);
        await d.start();
        await b.start();
        await d.client!.lookSettled;
        final f = await inject(d, at, () async {
          final c = await d.client!.open(b.name);
          await outcome(() => d.client!.send(c, 'one'));
          await settle(d.client!);
        });
        if (d.faults.dead) {
          await d.restart();
        }
        await remove(s.base, 'Device/${b.client!.device}');
        await finish(b.client!, times: 2);
        final o = await outcome(() => d.client!.open(b.name));
        if (o is Conversation) {
          await outcome(() => d.client!.send(o, 'two'));
        }
        await bothFinish(b, d);
        final h = await outcome(() => b.client!.open(d.name));
        if (h is Conversation) {
          await outcome(() => b.client!.send(h, 'his'));
        }
        await bothFinish(d, b);
        if (o is! Conversation ||
            h is! Conversation ||
            '${o.id}' != '${h.id}' ||
            !b.got.contains('two') ||
            b.got.length != b.got.toSet().length ||
            '${d.got}' != '[his]' ||
            b.told.isNotEmpty ||
            d.client!.unsent(o.id).isNotEmpty) {
          bad.add('at $at (${f.hit}): $o $h ${b.got} ${b.told} ${d.got}');
        }
        await end([d, b]);
        return f.seen;
      });
      // ignore: avoid_print
      print('N1 $what: $n steps, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.take(6).join('\n'));
    }, timeout: long);
  }

  // The last two typed with a slash at the end (ours).
  for (final prefix in ['/fhir', '/a/b', '/fhir/', '/']) {
    test('P1 the server is at $prefix of its address (R4B http.html 3.1.0.1, '
        'Service Base URL: http{s}://server{/path}). Two people register, start a chat, listen, '
        'write, and a long backlog is read in pages', () async {
      final f = await _Front.start(
        server.base,
        prefix: prefix.replaceFirst(RegExp(r'/$'), ''),
      );
      addTearDown(f.stop);
      final at = Uri.parse(
        'http://127.0.0.1:${f.base.port}$prefix',
      );
      final d = phone('dana-phone', base: at, retry: quick);
      final b = phone('bob-phone', base: at, retry: quick)..drainPage = 7;
      await d.start();
      await b.start();
      final o = await outcome(() => d.client!.open(b.name));
      expect(o, isA<Conversation>(), reason: '$o\n${told(d)}');
      final c = o as Conversation;
      final want = [for (var i = 0; i < 20; i++) 'm$i'];
      for (final t in want) {
        await d.client!.send(c, t);
      }
      await bothFinish(b, d);
      expect(b.got, want);
      await b.client!.listen();
      await d.client!.send(c, 'rung');
      expect(await until(() => b.got.contains('rung')), isTrue);
    });
  }
}
