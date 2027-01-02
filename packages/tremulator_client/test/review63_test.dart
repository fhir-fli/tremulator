// Sixty-third fresh review of F01 step 3 (2027-01-01, against r62-fixes): new
// tests of `next` links, of copies of a Device found while the phone is
// binding its wake-ups, of a junk commit under a phone's own epoch, of gaps
// wider than what a phone keeps, and random runs in which the phones only
// listen. The harness classes are review 37's and 51's, imported; the helpers
// other reviews' main() keep to themselves are repeated here.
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

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  // The MLS library is loaded once, before phones start side by side.
  setUpAll(() => Identity.create('first'));
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review63');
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

  group('`next` links (the brief of this review: "a `next` on the last page '
      'for good"; the plan, sixty-second, 7: "the server\'s `next` link says '
      'so")', () {
    for (final what in ['collect', 'count', 'take']) {
      test('N1 each page has a next link, an empty one too: $what '
          'ends', () async {
        final f = await _Front.start(server.base);
        addTearDown(f.stop);
        final d = phone('dana-phone', base: what == 'take' ? f.base : null);
        final b = phone('bob-phone', base: what == 'take' ? null : f.base);
        await d.start();
        await b.start();
        final c = what == 'take' ? null : await d.client!.open(b.name);
        if (c != null) {
          await b.client!.collect();
          await d.client!.send(c, 'one');
        }
        await settle(b.client!);
        await b.client!.lookSettled;
        f
          ..taken = 0
          ..change = (r, body) {
            final q = r.uri.queryParameters;
            final mine = switch (what) {
              'collect' => collects(r),
              _ => '${q['category']}'.endsWith(Label.keyPackage.code),
            };
            if (!mine || body['resourceType'] != 'Bundle') {
              return null;
            }
            final at = int.parse(q['_offset'] ?? '0') + int.parse(q['_count']!);
            return withNext(
              body,
              '${r.uri.replace(queryParameters: {...q, '_offset': '$at'})}',
            );
          };
        final o =
            await outcome(
              () => switch (what) {
                'collect' => b.client!.collect(),
                'count' => b.client!.mailbox.ownKeyPackages(),
                _ => d.client!.open(b.name),
              },
            ).timeout(
              const Duration(seconds: 15),
              onTimeout: () => 'did not end',
            );
        final asked = f.taken;
        f.change = null;
        // ignore: avoid_print
        print('N1 $what: $o after $asked requests, ${b.got}');
        expect(o, isNot('did not end'));
        if (what == 'collect') {
          expect(b.got, ['one']);
        }
        expect(o, isNot(isA<Error>()));
      });
    }

    for (final what in ['count', 'take']) {
      test('N2 the first page of his key packages is empty, or holds only the '
          "server's remarks, and has a next link (the plan, fifty-ninth, 6: "
          '"The link is followed"; sixtieth, 5: "It counts as empty"): '
          '$what', () async {
        for (final remark in [false, true]) {
          final f = await _Front.start(server.base);
          addTearDown(f.stop);
          final b = phone('bob$remark-phone', base: f.base)
            ..deviceCheck = quick;
          final d = phone('dana$remark-phone', base: f.base);
          await b.start();
          await d.start();
          f.change = (r, body) {
            final q = r.uri.queryParameters;
            if (!'${q['category']}'.endsWith(Label.keyPackage.code) ||
                q.containsKey('_offset') ||
                q.containsKey('_summary') ||
                q.containsKey('page') ||
                body['resourceType'] != 'Bundle') {
              return null;
            }
            return withNext(
              {
                ...body,
                'entry': [
                  if (remark)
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
          if (what == 'count') {
            final had = <int>[];
            for (var i = 0; i < 4; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 250));
              await finish(b.client!, times: 1);
              had.add(await b.client!.mailbox.keyPackagesHeld());
            }
            // ignore: avoid_print
            print('N2 remark $remark: $had');
            expect(had, everyElement(5));
          } else {
            final o = await outcome(() => d.client!.open(b.name));
            // ignore: avoid_print
            print('N2 remark $remark: $o');
            expect(o, isA<Conversation>());
          }
        }
      });
    }

    for (final form in ['Communication?', '/fhir/Communication?', 'whole']) {
      test('N3 the server is under /fhir, the first page of a collect is '
          'empty and its next link is "$form" (the plan, sixty-second, 7: "a '
          'relative `next` link keeps the base\'s own path (no test)"). He '
          'reads her', () async {
        final f = await _Front.start(server.base, prefix: '/fhir');
        addTearDown(f.stop);
        final (d, b, c) = await pair(base: f.base);
        for (final t in ['two', 'three']) {
          await d.client!.send(c, t);
        }
        var given = 0;
        f.change = (r, body) {
          if (!collects(r) ||
              r.uri.queryParameters.containsKey('page') ||
              r.uri.queryParameters.containsKey('_lastUpdated')) {
            return null;
          }
          given++;
          final q = '${r.uri.query}&page=2';
          return withNext(
            {...body, 'entry': <Object?>[]},
            form == 'whole' ? '${f.base}/Communication?$q' : '$form$q',
          );
        };
        final problems = await finish(b.client!);
        // ignore: avoid_print
        print('N3 $form: given $given, ${b.got}, $problems');
        expect(given, isPositive, reason: 'the harness');
        expect(b.got, ['one', 'two', 'three']);
      });
    }

    for (final most in [1, 2, 3]) {
      test('N4 $most to a page, and between each two pages one of those '
          'waiting, read or not, is deleted. He reads the rest in '
          'order', () async {
        final f = await _Front.start(server.base);
        addTearDown(f.stop);
        final (d, b, c) = await pair(base: f.base);
        for (var i = 0; i < 15; i++) {
          await d.client!.send(its(d, c), 'm$i');
        }
        final ids =
            [
              for (final r in await held(server.base, 'Communication'))
                if (jsonEncode(r['category']).contains(Label.message.code)) r,
            ]..sort(
              (x, y) => '${(x['meta']! as Map)['lastUpdated']}'.compareTo(
                '${(y['meta']! as Map)['lastUpdated']}',
              ),
            );
        expect(ids, hasLength(15), reason: 'the harness');
        f.most = most;
        var page = 0;
        final gone = <int>{};
        f.before = (r) async {
          if (collects(r)) {
            // The one last read, then one further on, by turns.
            final i = page.isEven ? page - 1 : page + most;
            page++;
            if (i >= 0 && i < 12 && gone.add(i)) {
              await http.delete(
                server.base.resolve('Communication/${ids[i]['id']}'),
              );
            }
          }
        };
        await b.client!.collect();
        f.before = null;
        final problems = await finish(b.client!);
        final texts = b.got.skip(1).toList();
        // ignore: avoid_print
        print('N4 $most: pages $page, deleted $gone, $texts, $problems');
        final order = [for (final t in texts) int.parse(t.substring(1))];
        expect(order, [...order]..sort());
        expect(order.toSet().length, order.length);
        for (var i = 0; i < 15; i++) {
          expect(gone.contains(i) || order.contains(i), isTrue, reason: 'm$i');
        }
        expect(b.told, isEmpty);
      });
    }

    for (final call in [false, true]) {
      test('N5 a server that gives three to a page (R4B search.html, as '
          'mailbox.dart cites it), and a stranger posted two more under the '
          'id of the change he is in. She has changed her key. He '
          '${call ? 'calls her: it rings' : 'writes: it goes'} at the first '
          'try, as with long pages', () async {
        final f = await _Front.start(server.base);
        addTearDown(f.stop);
        final (d, b, c) = await pair(base: f.base);
        final at = (await commits(server.base, c)).last;
        await post(at, {});
        await post(at, {});
        await d.client!.refreshKeys(its(d, c));
        f.most = 3;
        final o = await outcome(
          () => call
              ? b.client!.sendCall(its(b, c), 'ring')
              : b.client!.send(its(b, c), 'his'),
        );
        await bothFinish(d, b);
        // ignore: avoid_print
        print(
          'N5 call $call: $o, she ${d.got} ${d.calls} ${d.told}\n'
          'his ${told(b)}\nhers ${told(d)}',
        );
        expect(o, isNot(isA<MailboxError>()));
        expect(call ? d.calls : d.got, [if (call) 'ring' else 'his']);
      });
    }
  });

  group('copies of his Device', () {
    for (final binding in [false, true]) {
      test(
        'D1 his phone finds the copy ${binding ? 'while' : 'after'} it '
        'binds its wake-ups again. His own record is saved again, she '
        'writes, the copy is removed. He reads her by himself (the plan, '
        'sixty-second, 5: "collects at once and listens for both")',
        () async {
          final f = await _Front.start(server.base);
          addTearDown(f.stop);
          final d = phone('dana-phone');
          final b = phone('bob-phone', base: f.base, retry: quick)
            ..deviceCheck = const Duration(seconds: 3);
          await d.start();
          await b.start();
          final c = await d.client!.open(b.name);
          await b.client!.listen();
          await d.client!.send(c, 'one');
          expect(await until(() => b.got.contains('one')), isTrue);
          final bound = b.count('listening');
          final hold = Completer<void>();
          var waiting = false;
          if (binding) {
            f.bind = () {
              waiting = true;
              return hold.future;
            };
          }
          for (final s in f.sockets.toList()) {
            await s.close();
          }
          expect(
            await until(() => binding ? waiting : b.count('listening') > bound),
            isTrue,
            reason: 'the harness',
          );
          final copy = await copyOf(b);
          final found = await until(
            () => b.client!.mailbox.formerDevices.contains(copy),
            most: const Duration(seconds: 8),
          );
          expect(found, isTrue, reason: 'the harness: found while binding');
          final before = b.count('listening');
          f.bind = null;
          if (binding) {
            hold.complete();
          }
          expect(await until(() => b.count('listening') > before), isTrue);
          await Future<void>.delayed(const Duration(milliseconds: 700));
          await b.client!.lookSettled;
          final was = b.client!.device;
          await touch(was);
          await d.client!.send(c, 'two');
          await remove(server.base, 'Device/$copy');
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
            'D1 binding $binding: for the copy $to, read $read after '
            '${w.elapsed}, switched ${b.client!.device != was}\n${told(b)}',
          );
          expect(read, isTrue, reason: 'eight looks later');
        },
      );
    }

    test('D2 forty copies of his Device were there once and are gone. One '
        'more comes, his own record is saved again, she writes, and it is '
        'removed. He reads her (the plan, sixty-first, 1: "Every look now '
        'keeps the ids it finds")', () async {
      final d = phone('dana-phone');
      final b = phone('bob-phone');
      await d.start();
      await b.start();
      final c = await d.client!.open(b.name);
      await d.client!.send(c, 'one');
      await bothFinish(b, d);
      final ids = [for (var j = 0; j < 40; j++) await copyOf(b)];
      b.client!.mailbox.deviceCopies = 1;
      await finish(b.client!, times: 1);
      for (final id in ids) {
        await remove(server.base, 'Device/$id');
      }
      await finish(b.client!, times: 2);
      final copy = await copyOf(b);
      b.client!.mailbox.deviceCopies = 1;
      await finish(b.client!, times: 2);
      await touch(b.client!.device);
      await d.client!.send(c, 'two');
      await remove(server.base, 'Device/$copy');
      await finish(b.client!);
      // ignore: avoid_print
      print(
        'D2 ${b.got} kept ${b.client!.mailbox.formerDevices.length}, the last '
        '${b.client!.mailbox.formerDevices.contains(copy)}, unsent '
        '${d.client!.unsent(c.id).length}',
      );
      expect(b.got, ['one', 'two']);
    });

    test('D3 a server that gives three to a page, and three copies of his '
        'Device are older than his own, saved again. Carol finds him and '
        'starts a chat (the plan, sixtieth, 3: "It asks which is the '
        'oldest")', () async {
      final f = await _Front.start(server.base);
      addTearDown(f.stop);
      final b = phone('bob-phone', base: f.base);
      await b.start();
      for (var i = 0; i < 3; i++) {
        await copyOf(b);
      }
      await touch(b.client!.device);
      f.most = 3;
      b.client!.mailbox.deviceCopies = 1;
      await finish(b.client!);
      final e = phone('carol-phone');
      await e.start();
      final o = await outcome(() => e.client!.open(b.name));
      // ignore: avoid_print
      print('D3 $o\n${told(b)}');
      expect(o, isA<Conversation>());
    });
  });

  group('the wake-up connection', () {
    for (final (what, lasts) in [
      ('lasts 300 ms, three retries', [300]),
      ('lasts 300 and 1000 ms by turns', [300, 1000]),
      ('lasts 150, 150 and 500 ms by turns', [150, 150, 500]),
    ]) {
      for (final bad in [false, true]) {
        test('W1 ${bad ? 'six connections are cut at once; after that ' : ''}'
            'each $what (retry 100 ms; at the 2 s of the app, 20 times as '
            'long). She writes every half second. How late he reads her does '
            'not depend on the bad spell (the plan, sixty-second, 1: "never '
            'got back")', () async {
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
          void next(int i) => f.dropAfter = Duration(
            milliseconds: bad && i < 6 ? 20 : lasts[i % lasts.length],
          );
          next(0);
          f.bind = () async => next(f.opened);
          await outcome(b.client!.listen);
          await until(() => f.opened >= (bad ? 7 : 1));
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
            'W1 $lasts bad $bad: ${waits.length} came, $late after more than '
            '1 s, longest ${waits.reduce(max)} ms, opened ${f.opened}',
          );
          expect(b.got, [for (var i = 0; i < 60; i++) 'm$i']);
          expect(late, lessThan(6), reason: 'of 60');
        }, timeout: long);
      }
    }

    test('W2 the server does not answer for 20 s, and comes back. She writes '
        'by another way meanwhile. He reads her and the '
        'next one within the longest wait', () async {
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
      await b.client!.listen();
      f.down = true;
      for (final s in f.sockets.toList()) {
        await s.close();
      }
      await d.client!.send(its(d, c), 'meanwhile');
      await Future<void>.delayed(const Duration(seconds: 20));
      final asked = f.taken;
      f.down = false;
      final w = Stopwatch()..start();
      final read = await until(() => b.got.contains('meanwhile'));
      final after = w.elapsed;
      w.reset();
      await d.client!.send(its(d, c), 'next');
      await until(() => b.got.contains('next'));
      // ignore: avoid_print
      print('W2 asked $asked, read $read after $after, next ${w.elapsed}');
      expect(b.got, ['meanwhile', 'next']);
      expect(after, lessThan(const Duration(milliseconds: 4500)));
      expect(w.elapsed, lessThan(const Duration(milliseconds: 4500)));
    });
  });

  group('junk', () {
    for (final junk in [false, true]) {
      test('J2 the server lost his last change and his phone has not kept it'
          '${junk ? ', a stranger posted an old one as the next' : ''}. A '
          'stranger has also posted a message of hers with a later epoch '
          'written on it. She wrote after. He reads her (the plan, '
          'fifty-second, A1: "once only, and what comes after it is read '
          'meanwhile")', () async {
        final (d, b, c) = await pair();
        await b.client!.refreshKeys(its(b, c));
        await d.client!.collect();
        await settle(d.client!);
        final all = await commits(server.base, c);
        await d.client!.send(its(d, c), 'first');
        final hers = (await held(server.base, 'Communication')).firstWhere(
          (r) => jsonEncode(r['category']).contains(Label.message.code),
        );
        await remove(server.base, 'Communication/${hers['id']}');
        final att =
            ((hers['payload']! as List).first as Map).values.first as Map;
        final bytes = base64.decode(att['data'] as String);
        // RFC 9420 section 6: version, wire_format, group_id<V>, epoch.
        ByteData.sublistView(bytes).setUint64(4 + 1 + c.id.length, 99);
        expect(peekEpoch(bytes), BigInt.from(99), reason: 'the harness');
        await post(
          hers,
          {
            'identifier': null,
            'payload': [
              {
                'contentAttachment': {
                  'contentType': att['contentType'],
                  'data': base64.encode(bytes),
                },
              },
            ],
          }..removeWhere((_, v) => v == null),
        );
        await d.client!.send(its(d, c), 'two');
        await remove(server.base, 'Communication/${all.last['id']}');
        forgetCommits(b, c);
        forgetCommits(d, c);
        if (junk) {
          await post(all.first, {
            'identifier': [
              {
                'system': commitSystem,
                'value': '${conversationKey(c.id)}:${epochOf(all.last) + 1}',
              },
            ],
          });
        }
        final problems = await finish(b.client!, times: 5);
        // ignore: avoid_print
        print('J2 junk $junk: ${b.got} ${b.told} $problems\n${told(b)}');
        expect(b.got, contains('two'));
      });
    }
  });

  group('a gap', () {
    for (final away in [20, 40]) {
      test('G1 he is away for $away of her key changes, more than a phone '
          'keeps, and the server loses one just after his epoch, one in the '
          'middle, or all but the last. She has written. Both start at once '
          'and write at once. Each reads what the other writes from then '
          'on', () async {
        for (final lose in ['next', 'middle', 'most']) {
          final s = await TestServer.start();
          servers.add(s);
          final (d, b, c) = await pair(base: s.base);
          for (var i = 0; i < away; i++) {
            await d.client!.refreshKeys(its(d, c));
          }
          final all = await commits(s.base, c);
          final gone = switch (lose) {
            'next' => [all[all.length - away]],
            'middle' => [all[all.length - away ~/ 2]],
            _ => all.sublist(all.length - away, all.length - 1),
          };
          for (final r in gone) {
            await remove(s.base, 'Communication/${r['id']}');
          }
          await outcome(() => d.client!.send(its(d, c), 'over'));
          await Future.wait([d.restart(), b.restart()]);
          final o = await Future.wait([
            outcome(() => d.client!.send(its(d, c), 'hers')),
            outcome(() => b.client!.send(its(b, c), 'his')),
          ]);
          await bothFinish(b, d);
          await outcome(() => d.client!.send(its(d, c), 'hers 2'));
          await outcome(() => b.client!.send(its(b, c), 'his 2'));
          await bothFinish(b, d);
          final at = [await its(d, c).epoch(), await its(b, c).epoch()];
          final counted = [
            for (final p in [b, d])
              rows(p.client!, c).fold(0, (n, m) => n + m.unreadable),
          ];
          // ignore: avoid_print
          print(
            'G1 $away $lose: $o he ${b.got} she ${d.got}, rows $counted, at '
            '$at, unsent ${d.client!.unsent(c.id).length} '
            '${b.client!.unsent(c.id).length}',
          );
          expect(at[0], at[1], reason: '$lose\n${told(b)}\n${told(d)}');
          expect(b.got, contains('hers 2'), reason: lose);
          expect(d.got, contains('his 2'), reason: lose);
          expect(
            b.got.where((t) => t.startsWith('hers') || t == 'over').length +
                counted[0],
            3,
            reason: '$lose: nothing lost silently',
          );
          expect(
            d.got.where((t) => t.startsWith('his')).length + counted[1],
            2,
            reason: lose,
          );
        }
      }, timeout: long);
    }
  });

  group('what nobody listed', () {
    for (final (one, other) in [
      ('ana', 'Ana'),
      ('Jose', 'Jos\u00e9'),
      ('Jos\u00e9', 'Jose\u0301'),
      ('dr  who', 'dr who'),
      ('a\tb', 'a b'),
      ('ward 3 \u{1F9D1}\u{200D}\u{2695}\u{FE0F}', 'ward 3'),
      ('\u0645\u0631\u064a\u0645', '\u0645\u0631\u064a\u0645 2'),
      ('a+b', 'a b'),
      ('a%20b', 'a b'),
      ('a&b=c', 'a'),
      ('x' * 120, 'x' * 119),
    ]) {
      test('O1 ${jsonEncode(one.length > 40 ? '120 and 119 x' : [one, other])} '
          'are two people. Carol writes to each, and each reads only what is '
          'theirs (the brief: "nobody but the two is ever in it")', () async {
        final a = phone(one);
        final b = phone(other);
        final e = phone('carol-phone');
        await a.start();
        await b.start();
        await e.start();
        final ca = await e.client!.open(one);
        await e.client!.send(ca, 'for one');
        final cb = await e.client!.open(other);
        await e.client!.send(cb, 'for other');
        await bothFinish(a, b);
        // ignore: avoid_print
        print('O1 ${jsonEncode([one, other])}: ${a.got} ${b.got}');
        expect(a.client!.device, isNot(b.client!.device));
        expect(a.got, ['for one']);
        expect(b.got, ['for other']);
      });
    }

    test('O2 texts of every kind stand the same on both phones, after a start '
        'too, and pages of any length give them all in one order', () async {
      final (d, b, c) = await pair();
      final texts = [
        '',
        ' ',
        '\n',
        '\u0000',
        'a\r\nb\tc',
        '\u202Eabc\u202C',
        '\u{1F9D1}\u{200D}\u{2695}\u{FE0F}' * 2000,
        '{"unreadable": 3}',
        '</script>&amp;%00',
        'x' * 200000,
      ];
      for (final (i, t) in texts.indexed) {
        final p = i.isEven ? d : b;
        await p.client!.send(its(p, c), t);
      }
      await bothFinish(b, d);
      await d.restart();
      await b.restart();
      for (final p in [d, b]) {
        final all = p.client!.messages(c.id, limit: 500);
        expect(
          [for (final m in all.reversed) m.text],
          ['one', ...texts],
          reason: p.name,
        );
        for (var n = 1; n < 13; n++) {
          final paged = <String>[];
          Place? after;
          while (true) {
            final page = p.client!.messages(c.id, olderThan: after, limit: n);
            if (page.isEmpty) {
              break;
            }
            paged.addAll(page.map((m) => m.text));
            after = page.last.place;
          }
          expect(paged, [for (final m in all) m.text], reason: '$n');
        }
      }
    });

    test('O3 random: her phone loses answers, she gives messages up, both '
        'change keys and start again, and both only listen. At the end what '
        'she sees as sent is what he sees (the plan, forty-fifth, 7: one '
        'given up on "comes back as sent when a tick for it does")', () async {
      final bad = <String>[];
      var next = 0;
      var gave = 0;
      Future<void> round(int seed) async {
        final rnd = Random(63900 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final (d, b, c) = await pair(
          base: s.base,
          retry: quick,
          peerRetry: quick,
        );
        await d.client!.listen();
        await b.client!.listen();
        final did = <String>[];
        final sends = <Future<void>>[];
        for (var i = 0; i < 40; i++) {
          switch (rnd.nextInt(10)) {
            case 0 || 1 || 2 || 3:
              did.add('m$i');
              sends.add(outcome(() => d.client!.send(its(d, c), 'm$i')));
              if (rnd.nextBool()) {
                await sends.last;
              }
            case 4:
              did.add('lose');
              d.wire.loseNextPostAnswer = true;
            case 5:
              final on = !d.wire.failOtherPosts;
              d.wire.failOtherPosts = on;
              did.add('posts fail $on');
            case 6 || 7:
              final m = d.client!.unsent(c.id).lastOrNull;
              if (m != null) {
                final o = await outcome(() => d.client!.discard(m));
                did.add('give up ${m.text} $o');
                if (o == true) {
                  gave++;
                }
              }
            case 8:
              final p = rnd.nextBool() ? d : b;
              await outcome(() => p.client!.refreshKeys(its(p, c)));
              did.add('keys ${p.name[0]}');
            default:
              final p = rnd.nextBool() ? d : b;
              await Future.wait(sends);
              await p.restart();
              await outcome(p.client!.listen);
              did.add('start ${p.name[0]}');
          }
          await Future<void>.delayed(Duration(milliseconds: rnd.nextInt(60)));
        }
        await Future.wait(sends);
        d.wire
          ..failOtherPosts = false
          ..loseNextPostAnswer = false;
        await until(
          () =>
              d.client!.unsent(c.id).isEmpty &&
              '${said(d, c)}' == '${said(b, c)}',
        );
        final hers = said(d, c);
        final his = said(b, c);
        final counted = rows(b.client!, c).fold(0, (n, m) => n + m.unreadable);
        if ('$hers' != '$his' ||
            his.length != his.toSet().length ||
            counted > 0 ||
            d.client!.unsent(c.id).isNotEmpty) {
          bad.add(
            '$seed: she $hers\nhe $his counted $counted\n${did.join(', ')}\n'
            '${told(d)}\n${told(b)}',
          );
        }
        await end([d, b]);
        await s.stop();
        servers.remove(s);
      }

      await Future.wait([
        for (var w = 0; w < 4; w++)
          () async {
            while (next < 48) {
              await round(next++);
            }
          }(),
      ]);
      // ignore: avoid_print
      print('O3 ${bad.length} bad of 48, gave up $gave');
      expect(bad, isEmpty, reason: bad.take(5).join('\n\n'));
    }, timeout: long);
  });

  for (var part = 0; part < 3; part++) {
    test('R1 random, part $part: three people whose phones only listen. They '
        'write, call, change keys, lose their sockets and links, close the '
        'app${part == 2 ? ' or are killed' : ''} and start again'
        '${part == 1 ? ', Devices are copied, saved again, removed' : ''}'
        ', at once. Nobody collects by hand. Each message comes once, no row '
        'stays, and each call rings or is refused (one sent again after a '
        'key change may come twice: calls.dart)', () async {
      final bad = <String>[];
      var next = part * 100;
      var messages = 0;
      var calls = 0;
      Future<void> round(int seed) async {
        final rnd = Random(6300 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final fronts = <_Front>[];
        final ps = <Hers>[];
        for (final n in ['dana', 'bob', 'carol']) {
          final f = await _Front.start(s.base);
          fronts.add(f);
          ps.add(
            phone('$n-phone', base: f.base, retry: quick)
              ..keyMessages = 4
              ..deviceCheck = part == 1
                  ? const Duration(milliseconds: 600)
                  : const Duration(hours: 1)
              ..inviteWait = const Duration(seconds: 5),
          );
        }
        for (final p in ps) {
          await p.start();
          await p.client!.listen();
        }
        final did = <String>[];
        final wrote = <({int from, int to, String text})>[];
        final rang = <({int from, int to, String text})>[];
        final killed = <int>{};
        final chats = <String, Uint8List>{};
        String two(int a, int b) => a < b ? '$a$b' : '$b$a';
        final busy = <int>{};
        Future<void> step(int p, int i) async {
          final q = (p + 1 + rnd.nextInt(2)) % 3;
          final cl = ps[p].client!;
          switch (rnd.nextInt(12)) {
            case 0 || 1 || 2 || 3 || 4 || 5:
              final o = await outcome(() => cl.open(ps[q].name));
              if (o is! Conversation) {
                did.add('$i open $p$q: $o');
                return;
              }
              final had = chats[two(p, q)];
              if (had != null && '$had' != '${o.id}') {
                bad.add('$seed two chats $p$q');
              }
              chats[two(p, q)] = o.id;
              final t = '$p$q-$i';
              if (rnd.nextInt(4) == 0) {
                final r = await outcome(() => cl.sendCall(o, 'call $t'));
                did.add('$i call $t $r');
                if (r == 'done') {
                  rang.add((from: p, to: q, text: 'call $t'));
                }
              } else {
                final r = await outcome(() => cl.send(o, t));
                did.add('$i $t ${r is List ? 'sent' : r}');
                wrote.add((from: p, to: q, text: t));
              }
            case 6 || 7:
              final id = chats[two(p, q)];
              if (id != null) {
                final r = await outcome(
                  () => cl.refreshKeys(ps[p].realKeys.conversation(id)),
                );
                did.add('$i keys $p$q $r');
              }
            case 8 || 9 || 10 when part == 1 && rnd.nextInt(3) > 0:
              final mine = [
                for (final r in await held(s.base, 'Device'))
                  if (jsonEncode(r['identifier']).contains('"${ps[p].name}"'))
                    r['id']! as String,
              ];
              if (mine.isEmpty) {
                return;
              }
              final id = mine[rnd.nextInt(mine.length)];
              switch (rnd.nextInt(3)) {
                case 0 when mine.contains(cl.device):
                  await copyOf(ps[p], base: s.base);
                  did.add('$i copied $p');
                case 1:
                  await touch(id, base: s.base);
                  did.add('$i saved again $p');
                // One his phone has not seen cannot be known.
                case 2
                    when cl.device == id ||
                        cl.mailbox.formerDevices.contains(id):
                  await remove(s.base, 'Device/$id');
                  did.add('$i removed $p');
              }
            case 8 || 9:
              did.add('$i sockets $p');
              for (final x in fronts[p].sockets.toList()) {
                x.close().ignore();
              }
            case 10:
              did.add('$i link $p');
              fronts[p].down = true;
              await Future<void>.delayed(
                Duration(milliseconds: rnd.nextInt(800)),
              );
              fronts[p].down = false;
            default:
              final kill = part == 2 && rnd.nextBool();
              did.add('$i ${kill ? 'kill' : 'close'} $p');
              if (kill) {
                killed.add(p);
              } else {
                await cl.close();
              }
              await ps[p].restart();
              await outcome(ps[p].client!.listen);
          }
        }

        final running = <Future<void>>[];
        for (var i = 0; i < 45; i++) {
          final free = [
            for (var p = 0; p < 3; p++)
              if (!busy.contains(p)) p,
          ];
          if (free.isEmpty) {
            await Future.any(running);
            i--;
            await Future<void>.delayed(const Duration(milliseconds: 5));
            continue;
          }
          final p = free[rnd.nextInt(free.length)];
          busy.add(p);
          late final Future<void> f;
          f = step(p, i).whenComplete(() {
            busy.remove(p);
            running.remove(f);
          });
          running.add(f);
          await Future<void>.delayed(Duration(milliseconds: rnd.nextInt(150)));
        }
        await Future.wait(running.toList());
        int shown(int p, int q, String t) => chats[two(p, q)] == null
            ? 0
            : said(
                ps[q],
                ps[q].realKeys.conversation(chats[two(p, q)]!),
              ).where((x) => x == t).length;
        bool all() =>
            wrote.every((m) => shown(m.from, m.to, m.text) > 0) &&
            rang.every(
              (m) => killed.contains(m.to) || ps[m.to].calls.contains(m.text),
            );
        final done = await until(all, most: const Duration(seconds: 45));
        await Future<void>.delayed(const Duration(milliseconds: 500));
        messages += wrote.length;
        calls += rang.length;
        final wrong = <String>[];
        for (final m in wrote) {
          final n = shown(m.from, m.to, m.text);
          final g = ps[m.to].got.where((t) => t == m.text).length;
          if (n != 1 || g > 1 || (g == 0 && !killed.contains(m.to))) {
            final id = chats[two(m.from, m.to)]!;
            wrong.add(
              '${m.text} shown $n handed on $g unsent '
              '${ps[m.from].client!.unsent(id).any((u) => u.text == m.text)}',
            );
          }
        }
        for (final m in rang) {
          final n = ps[m.to].calls.where((t) => t == m.text).length;
          if (n > 2 || (n == 0 && !killed.contains(m.to))) {
            wrong.add('${m.text} rang $n');
          }
        }
        for (var p = 0; p < 3; p++) {
          // One may stand until the copy written again comes (D9).
          for (final id in chats.entries.where((e) => e.key.contains('$p'))) {
            final n = rows(
              ps[p].client!,
              ps[p].realKeys.conversation(id.value),
            ).length;
            if (n > 0) {
              wrong.add('$p has $n rows in ${id.key}');
            }
          }
        }
        if (wrong.isNotEmpty) {
          bad.add(
            '$seed (done $done): $wrong\n${did.join(', ')}\n'
            '${[for (final p in ps) told(p)].join('\n')}',
          );
        }
        await end(ps);
        for (final f in fronts) {
          await f.stop();
        }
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
      print('R1 $part: $messages messages, $calls calls, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.take(4).join('\n\n'));
    }, timeout: long);
  }
}
