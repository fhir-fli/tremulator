// Fiftieth fresh review of F01 step 3 (2027-01-01, against r49-fixes): new
// tests against what reviews 46 to 49 did not reach (bodies that are too
// large, a store that fails as ticks are read,
// key changes by age, closing twice, a folded round that fails) and the
// forty-ninth's fixes. The harness classes are review 37's and 47's,
// imported; the helpers other reviews' main() keep to themselves are
// repeated here.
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
import 'review47_test.dart' show RPhone, SlowLink;

/// Answers 413 to what [refuse] picks, as a server or a proxy with a limit
/// on a request's size does (RFC 9110 section 15.5.14).
class _Limited extends http.BaseClient {
  _Limited(this._inner, this._p);
  final http.Client _inner;
  final ZPhone _p;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is http.Request &&
        request.method == 'POST' &&
        (_p.refuse?.call(_labelOf(request.body), request.body.length) ??
            false)) {
      _p.refusals++;
      final body = utf8.encode(
        '{"resourceType":"OperationOutcome","issue":[{"severity":"error",'
        '"code":"too-long"}]}',
      );
      return http.StreamedResponse(
        Stream.value(body),
        413,
        contentLength: body.length,
        request: request,
        headers: {'content-type': 'application/fhir+json'},
      );
    }
    final status = _p.answer?.call(request);
    if (status != null) {
      final body = utf8.encode('{"resourceType":"OperationOutcome"}');
      return http.StreamedResponse(
        Stream.value(body),
        status,
        contentLength: body.length,
        request: request,
        headers: {'content-type': 'application/fhir+json'},
      );
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

String? _labelOf(String body) {
  if (jsonDecode(body) case {
    'category': [
      {
        'coding': [{'code': final String c}, ...],
      },
      ...,
    ],
  }) {
    return c;
  }
  return null;
}

/// An [RPhone] whose key limits, sign-in source and server limits a test can
/// set, and whose stores can fail from the start.
class ZPhone extends RPhone {
  ZPhone(super.name, super.dir, super.base);

  int keyMessages = 50;
  Duration keyAge = const Duration(days: 7);

  /// Whether a post of this label and size is answered 413.
  bool Function(String? label, int size)? refuse;
  int refusals = 0;

  /// A status the server answers a request with instead of serving it.
  int? Function(http.BaseRequest request)? answer;

  /// Called with the faults before the app starts.
  void Function(Faults f)? atStart;
  TokenSource? tokens;

  /// Listens to what the app is told, from the start.
  void Function(Client c)? onClient;

  /// Called as a message of this phone's is filed as sent: no stream of the
  /// client tells of that (M1).
  void Function()? onSent;

  @override
  Future<Client> start({Duration limit = const Duration(days: 10)}) async {
    faults = Faults();
    wire = TestWire(faults, posted);
    link = SlowLink(wire);
    realKeys = await KeyStore.open(
      dbPath: '${dir.path}/keys.db',
      storageKey: storageKey,
      identity: await identity,
      now: () => DateTime.now().toUtc().add(clockOff),
    );
    realHistory = await openHistory(
      dbPath: '${dir.path}/history.db',
      storageKey: storageKey,
      account: name,
      vault: vault,
    );
    atStart?.call(faults);
    final c = client = await Client.start(
      keys: FaultyKeys(realKeys, faults),
      history: FaultyHistory(realHistory, faults),
      mailbox: Mailbox(
        base: base,
        client: _Limited(link, this),
        uptime: uptime,
        requestTimeout: requestTimeout,
        phoneClock: () => DateTime.now().toUtc().add(clockOff),
        tokens: tokens,
      ),
      report: (e) {
        log.add(e);
        if (e['event'] == 'sent-kept') {
          onSent?.call();
        }
      },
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
    onClient?.call(c);
    return c;
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review50');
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
  ZPhone phone(String name, {Uri? base, Duration retry = quiet}) {
    final p = ZPhone(
      name,
      Directory('${tmp.path}/p${dirs++}')..createSync(),
      base ?? server.base,
    )..retry = retry;
    phones.add(p);
    return p;
  }

  Future<Object> outcome(Future<Object?> Function() op) =>
      op().then<Object>((v) => v ?? 'done', onError: (Object e) => e);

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
        if (e['count'] != null) ' ${e['count']}',
        if (e['error'] != null) ' (${e['error']})',
      ].join(),
  ].join(', ');

  Future<Duration?> until(
    bool Function() when, {
    Duration most = const Duration(seconds: 10),
  }) async {
    final w = Stopwatch()..start();
    while (!when()) {
      if (w.elapsed > most) {
        return null;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return w.elapsed;
  }

  Future<(ZPhone, ZPhone, Conversation)> pair({
    Uri? base,
    Duration retry = quiet,
    Duration peerRetry = quiet,
    void Function(ZPhone d, ZPhone b)? setUp,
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

  /// What [p] shows, newest first, without the rows for what was not read.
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
      for (var w = 0; w < 6; w++)
        () async {
          while (next < n) {
            await round(next++);
          }
        }(),
    ]);
    return n;
  }

  /// A commit nobody can follow, posted by somebody outside the chat under
  /// [c]'s next epoch plus [ahead] (review 48's junk).
  Future<void> junk(Phone p, Conversation c, {int ahead = 0}) async {
    final at = await p.realKeys.conversation(c.id).epoch();
    final m = Mailbox(base: p.base);
    await m.register(deviceName: 'mallory-$ahead', publicKey: randomKey());
    final keys = await keyStore('mallory-$ahead');
    final own = await (await keys.start()).refreshKeys();
    final taken = await m.sendCommit(
      to: const [],
      conversation: c.id,
      epoch: at + BigInt.from(1 + ahead),
      commit: own.commit,
      groupInfo: own.snapshot.groupInfo,
    );
    await keys.close();
    m.close();
    expect(taken, isTrue, reason: 'the harness: the junk commit');
  }

  group('a body the server will not take (413)', () {
    test('L1 he reads four hundred messages of hers at once, and a proxy '
        'takes no more than 20 kB a request. Each of her messages is ticked '
        'read in the end, and so is the next one (D9; the plan: a tick "goes '
        'later", and "No tick is lost")', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      b.refuse = (label, size) => size > 20000;
      final ids = <Uint8List>[];
      b.wire.gate = (_, code) async {
        if (code == Label.status.code) {
          throw http.ClientException('link down');
        }
      };
      d.keyMessages = 100000;
      for (var i = 0; i < 400; i++) {
        ids.add(await d.client!.send(c, 'm$i'));
      }
      await finish(b.client!, times: 1);
      expect(b.got.length, 401, reason: 'the harness');
      b.wire.gate = null;
      await b.client!.markSeen(b.realKeys.conversation(c.id), ids);
      await until(() => b.client!.ticksWaiting == 0);
      await d.client!.send(c, 'last');
      await finish(b.client!);
      await finish(d.client!);
      final read = d.client!
          .messages(c.id, limit: 1000)
          .where((m) => m.ticks['bob-phone'] != null)
          .length;
      // ignore: avoid_print
      print('L1: ${b.refusals} refusals, $read of 402 ticked');
      expect(read, 402, reason: '${b.client!.ticksWaiting} wait');
    }, timeout: long);

    for (final label in [Label.welcome, Label.commit]) {
      test(
        'L2 a proxy takes no ${label.code} (too large, 413) for a while, '
        'and then does. What she wrote goes by itself once it does '
        '(Client.send: "after a failure ... so does [resendOutbox]")',
        () async {
          final d = phone('dana-phone', retry: quick);
          final b = phone('bob-phone', retry: quick);
          await d.start();
          await b.start();
          final Conversation c;
          if (label == Label.welcome) {
            d.refuse = (l, _) => l == label.code;
            c = await d.client!.open(b.name);
          } else {
            c = await d.client!.open(b.name);
            await finish(b.client!);
            d.refuse = (l, _) => l == label.code;
            await outcome(() => d.client!.refreshKeys(c));
          }
          final sent = await outcome(() => d.client!.send(c, 'two'));
          await Future<void>.delayed(const Duration(seconds: 2));
          d.refuse = null;
          final went = await until(
            () => d.client!.unsent(c.id).isEmpty,
            most: const Duration(seconds: 20),
          );
          await finish(b.client!);
          // ignore: avoid_print
          print('L2 ${label.code}: send gave $sent, went after $went');
          expect(b.got, ['two'], reason: told(d));
        },
      );
    }

    test('L3 a proxy never takes a key change (larger than it lets through) '
        'and takes messages. What she writes after one is due goes '
        '(Client.refreshKeys: until the offer is taken "this phone stays in '
        'the epoch the others are in, ... and writes so they can read '
        'it")', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      d.refuse = (l, _) => l == Label.commit.code;
      await outcome(() => d.client!.refreshKeys(c));
      final sent = await outcome(() => d.client!.send(c, 'two'));
      await until(() => d.client!.unsent(c.id).isEmpty);
      await finish(b.client!);
      expect(b.got, ['one', 'two'], reason: '$sent; ${told(d)}');
    });
  });

  group('a store that fails as it is read', () {
    test("S1 his phone's store cannot be read for a while (each read of a "
        'message fails) as the ticks go; then it can. She sees it read. The '
        'plan (second fresh review): a store failure is not "this phone '
        'unable to encrypt", which drops the ticks after five', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      b.wire.gate = (_, code) async {
        if (code == Label.status.code) {
          throw http.ClientException('link down');
        }
      };
      final id = await d.client!.send(c, 'two');
      await until(() => b.got.length == 2);
      await finish(b.client!, times: 1);
      await outcome(
        () => b.client!.markSeen(b.realKeys.conversation(c.id), [id]),
      );
      await settle(b.client!);
      b.faults.on = (call, _) {
        if (call == 'h:findId') {
          throw const KeysError('history: disk I/O error');
        }
      };
      b.wire.gate = null;
      // 200 ms, doubled: the five tries take 6 s.
      await Future<void>.delayed(const Duration(seconds: 12));
      b.faults.on = null;
      await finish(b.client!);
      await finish(d.client!);
      final m = d.client!.messages(c.id).first;
      expect(
        [m.text, m.ticks],
        [
          'two',
          {'bob-phone': 2},
        ],
        reason: told(b),
      );
    });

    for (final waits in [true, false]) {
      test('S2 ${waits ? 'a tick waits' : 'no tick waits (the control)'} to be '
          'written into the row of her message, and the '
          'file of one hour cannot be read: her app starts all the same. '
          'Client._writeLoadedEarly: "A start must not fail over a '
          'status"', () async {
        final (d, b, c) = await pair();
        d.wire.loseNextPostAnswer = true;
        await outcome(() => d.client!.send(c, 'two'));
        await finish(b.client!, times: 1);
        // His tick comes while it is in the outbox; the row then takes none.
        d.faults.on = (call, _) {
          if (waits && (call == 'h:update' || call == 'h:move')) {
            throw const KeysError('history: disk I/O error');
          }
        };
        await finish(d.client!, times: 2);
        await d.client!.resendOutbox();
        d.atStart = (f) => f.on = (call, _) {
          if (call == 'h:findId') {
            throw const KeysError('history: disk I/O error');
          }
        };
        final started = await outcome(d.restart);
        d.faults.on = null;
        expect(started, isA<Client>(), reason: told(d));
        await finish(d.client!);
        expect(d.client!.messages(c.id).first.ticks, {'bob-phone': 1});
      });
    }

    for (final MapEntry(:key, :value) in {
      'fails once': storeFault(isStoreCall),
      'history fails after its work': historyFailsAfterWriting(),
    }.entries) {
      test('S3 ($key) his tick for her message is here before the answer to '
          'her send is. If the message is then shown as sent, send did not '
          'say it failed. Client._fileSent: "the server has the message, so '
          'the send must not say it failed"', () async {
        final bad = <String>[];
        Future<int> one(int? at) async {
          final s = await TestServer.start();
          servers.add(s);
          final (d, b, c) = await pair(base: s.base);
          // Held: the check after the post.
          final f = await value(d, at, () async {
            var posted = false;
            var done = false;
            d.wire.gate = (what, code) async {
              if (code == Label.message.code) {
                posted = true;
              } else if (posted && !done && what.contains('by identifier')) {
                done = true;
                await finish(b.client!, times: 1);
                await d.client!.collect().timeout(
                  const Duration(seconds: 5),
                  onTimeout: () => 0,
                );
              }
            };
            await d.client!.send(c, 'two');
          });
          d.wire.gate = null;
          final sent = said(d, c).contains('two');
          final unsent = d.client!.unsent(c.id).length;
          if (f.threw != null && sent) {
            bad.add('at $at (${f.hit}): threw ${f.threw}, shown sent');
          }
          await finish(d.client!, times: 1);
          await d.client!.resendOutbox();
          await finish(b.client!, times: 1);
          await finish(d.client!, times: 1);
          // Never in the outbox, and the app told so: nothing to send.
          if (f.threw != null && !sent && unsent == 0) {
            await end([d, b]);
            await s.stop();
            servers.remove(s);
            return f.seen;
          }
          if ('${b.got}' != '[one, two]' ||
              '${said(d, c)}' != '[two, one]' ||
              '${d.client!.messages(c.id).first.ticks}' != '{bob-phone: 1}') {
            bad.add(
              'at $at (${f.hit}): his ${b.got}, hers ${said(d, c)}, unsent '
              'was $unsent, ${d.client!.messages(c.id).first.ticks}\n'
              '  ${told(d)}',
            );
          }
          await end([d, b]);
          await s.stop();
          servers.remove(s);
          return f.seen;
        }

        final n = await one(null);
        var next = 0;
        await Future.wait([
          for (var w = 0; w < 6; w++)
            () async {
              while (next < n) {
                await one(next++);
              }
            }(),
        ]);
        // ignore: avoid_print
        print('S3 $key: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('one blob that cannot be deleted', () {
    test('A1 the server refuses to delete one collected blob (500 each time); '
        'Dana, in another chat, writes. He has hers. The plan '
        '(thirty-fifth): one conversation that fails must not stop "every '
        "other conversation's messages for good\"", () async {
      final (d, b, c) = await pair(peerRetry: quick);
      final a = phone('carol-phone');
      await a.start();
      final ac = await a.client!.open(b.name);
      await finish(b.client!);
      await a.client!.send(ac, 'hers');
      String? stuck;
      b.answer = (r) {
        if (r.method != 'DELETE') {
          return null;
        }
        stuck ??= r.url.pathSegments.last;
        return r.url.pathSegments.last == stuck ? 500 : null;
      };
      await outcome(b.client!.collect);
      await d.client!.send(c, 'two');
      await finish(b.client!);
      await until(
        () => b.got.contains('two'),
        most: const Duration(seconds: 5),
      );
      expect(b.got, ['one', 'hers', 'two'], reason: told(b));
    });
  });

  test('A2 one key package waiting under his Device cannot be deleted by him '
      '(403: another account put it there), and it is stale. He still '
      'collects and writes. The plan (twelfth): a start that cannot finish '
      'registering must not stop sends', () async {
    final (d, b, c) = await pair();
    final other = await keyStore('mallory');
    final put = await http.post(
      server.base.resolve('Communication'),
      headers: {'content-type': 'application/fhir+json'},
      body: jsonEncode({
        'resourceType': 'Communication',
        'status': 'in-progress',
        'category': [
          {
            'coding': [
              {'system': labelSystem, 'code': Label.keyPackage.code},
            ],
          },
        ],
        'sender': {'reference': 'Device/${b.client!.device}'},
        'payload': [
          {
            'contentAttachment': {
              'contentType': mlsMediaType,
              'data': base64.encode(await other.makeKeyPackage()),
            },
          },
        ],
      }),
    );
    await other.close();
    expect(put.statusCode, 201, reason: 'the harness: ${put.body}');
    final id = (jsonDecode(put.body) as Map)['id'] as String;
    b.answer = (r) =>
        r.method == 'DELETE' && r.url.pathSegments.last == id ? 403 : null;
    await b.restart();
    await d.client!.send(c, 'two');
    await finish(b.client!);
    final his = await outcome(
      () => b.client!.send(b.realKeys.conversation(c.id), 'three'),
    );
    await finish(d.client!);
    expect(
      [b.got, d.got],
      [
        ['one', 'two'],
        ['three'],
      ],
      reason: '$his; ${told(b)}',
    );
  });

  group('closing', () {
    for (final beside in [false, true]) {
      test('C1 the app closes the client twice, '
          '${beside ? 'the second as the first runs' : 'one after the other'}. '
          'Client.close, "Closes everything": both end, neither throws, and '
          'the next start has everything', () async {
        final (d, b, c) = await pair();
        await b.client!.send(b.realKeys.conversation(c.id), 'his');
        unawaited(outcome(d.client!.collect));
        final sent = outcome(() => d.client!.send(c, 'hers'));
        final List<Object> ends;
        if (beside) {
          ends = await Future.wait([
            outcome(d.client!.close),
            outcome(d.client!.close),
          ]).timeout(const Duration(seconds: 20));
        } else {
          ends = [
            await outcome(d.client!.close),
            await outcome(d.client!.close),
          ];
        }
        await sent;
        await d.restart();
        await finish(d.client!);
        await d.client!.resendOutbox();
        await finish(b.client!);
        expect(ends, ['done', 'done']);
        expect(said(d, c).toSet(), {'one', 'his', 'hers'});
        expect(said(d, c), said(b, c));
      });
    }

    test('C2 her sign-in source hangs as the app closes, a message and a tick '
        'of hers waiting to go and one of his to come. Closed within the '
        'request limit (1 s here; the plan, forty-ninth, 4); the next start '
        'does all three', () async {
      var hang = false;
      final (d, b, c) = await pair(
        retry: quick,
        setUp: (d, b) => d
          ..requestTimeout = const Duration(seconds: 1)
          ..tokens = ({required fresh}) async {
            if (hang) {
              await Completer<void>().future;
            }
            return 'a token';
          },
      );
      final his = await b.client!.send(b.realKeys.conversation(c.id), 'his');
      hang = true;
      unawaited(outcome(d.client!.collect));
      final sent = outcome(() => d.client!.send(c, 'hers'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final w = Stopwatch()..start();
      await d.client!.close();
      // ignore: avoid_print
      print('C2: close took ${w.elapsed}');
      final took = w.elapsed;
      expect(await sent, isA<MailboxError>());
      hang = false;
      await d.restart();
      await finish(d.client!);
      await until(() => d.client!.unsent(c.id).isEmpty);
      await finish(b.client!);
      expect(said(d, c), said(b, c));
      expect(said(d, c).toSet(), {'one', 'his', 'hers'});
      expect(
        b.client!
            .messages(c.id)
            .singleWhere(
              (m) => conversationKey(m.id) == conversationKey(his),
            )
            .ticks,
        {'dana-phone': 1},
      );
      expect(took, lessThan(const Duration(seconds: 4)));
    });

    test('C3 she closes the app at each request of Start chat, Bob tapping it '
        'too a moment later; started again, she taps once more and writes. '
        'One chat of the two, each message once (the plan, "One chat for two '
        'phones")', () async {
      final bad = <String>[];
      final n = await eachStep((at, s) async {
        final d = phone('dana-phone', base: s.base);
        final b = phone('bob-phone', base: s.base);
        await d.start();
        await b.start();
        final f = await alsoAtRequest(() => d.client!.close())(
          d,
          at,
          () => d.client!.open(b.name),
        );
        final his = await outcome(() => b.client!.open(d.name));
        await d.restart();
        await finish(d.client!, times: 1);
        final hers = await outcome(() => d.client!.open(b.name));
        await finish(b.client!, times: 1);
        final again = await outcome(() => b.client!.open(d.name));
        if (hers is! Conversation || again is! Conversation) {
          bad.add('at $at (${f.hit}): hers $hers, his $his, $again ${told(d)}');
        } else {
          await outcome(() => d.client!.send(hers, 'hers'));
          await outcome(() => b.client!.send(again, 'his'));
          await finish(d.client!, times: 2);
          await finish(b.client!, times: 2);
          await finish(d.client!, times: 1);
          if (conversationKey(hers.id) != conversationKey(again.id) ||
              '${d.got} ${b.got}' != '[his] [hers]' ||
              (await hers.members()).length != 2) {
            bad.add(
              'at $at (${f.hit}): ${d.got} ${b.got}\n ${told(d)}\n ${told(b)}',
            );
          }
        }
        await end([d, b]);
        return f.seen;
      });
      // ignore: avoid_print
      print('C3: $n steps, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);
  });

  group('a folded round', () {
    for (final what in ['the read', 'the acknowledgement', 'a commit read']) {
      test('F1 a collect runs, a wake-up is folded into it, and in the round '
          'for it $what fails once. The message is read all the same with '
          'nobody asking again (the plan, forty-fourth, B1)', () async {
        final (d, b, c) = await pair(peerRetry: quick);
        final go = b.wire.holdNextCollectAnswer();
        final first = outcome(b.client!.collect);
        await until(() => b.wire.collectAnswersHeld == 1);
        await d.client!.send(c, 'two');
        await b.client!.collect();
        var failed = false;
        var reads = 0;
        b.wire.gate = (w, _) async {
          final read = w == 'GET Communication by recipient';
          if (read) {
            reads++;
          }
          if (!failed &&
              switch (what) {
                'the read' => read,
                'the acknowledgement' => w.startsWith('DELETE'),
                _ => reads > 0 && w == 'GET Communication by identifier',
              }) {
            failed = true;
            throw http.ClientException('link down');
          }
        };
        go();
        await first;
        final took = await until(() => b.got.length == 2);
        await settle(b.client!);
        await until(() => failed, most: const Duration(seconds: 1));
        expect(failed, isTrue, reason: 'the harness');
        expect(took, isNotNull, reason: told(b));
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(b.got, ['one', 'two']);
        expect(await b.client!.mailbox.pending(), 0);
      });
    }
  });

  group('given up', () {
    for (final MapEntry(:key, :value) in {
      'killed at each store call': storeFault(isStoreCall, kill: true),
      'each store call fails once': storeFault(isStoreCall),
      'killed after each history call': historyDiesAfterWriting(),
    }.entries) {
      test('G1 ($key) two messages had arrived, their answers lost; she gives '
          'up on both at once. His ticks come as her app starts. Both are '
          'there, sent, in one order on both phones (the plan, forty-fifth, '
          '7)', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base);
          d.wire.loseNextPostAnswer = true;
          await outcome(() => d.client!.send(c, 'two'));
          d.wire.loseNextPostAnswer = true;
          await outcome(() => d.client!.send(c, 'three'));
          b.wire.failOtherPosts = true;
          await b.client!.collect();
          await settle(b.client!);
          final f = await value(d, at, () async {
            await Future.wait([
              for (final u in d.client!.unsent(c.id))
                outcome(() => d.client!.discard(u)),
            ]);
          });
          b.wire.failOtherPosts = false;
          await finish(b.client!, times: 1);
          if (d.faults.dead) {
            await d.restart();
          }
          final w = Stopwatch()..start();
          final problems = await finish(d.client!, times: 2);
          await d.client!.resendOutbox();
          await finish(b.client!, times: 1);
          await finish(d.client!, times: 1);
          final ticks = {
            for (final m in d.client!.messages(c.id)) '${m.ticks}',
          };
          if (w.elapsed > const Duration(seconds: 30) ||
              '${said(d, c)}' != '${said(b, c)}' ||
              said(d, c).length != 3 ||
              '$ticks' != '{{bob-phone: 1}}' ||
              '${b.got}' != '[one, two, three]' ||
              d.client!.unsent(c.id).isNotEmpty) {
            bad.add(
              'at $at (${f.hit}): hers ${said(d, c)}, his ${said(b, c)}, '
              'ticks $ticks, $problems\n  ${told(d)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('G1 $key: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('key changes', () {
    test('K1 she writes without a pause, each message 150 ms on its way, and '
        'her key falls due every 3 messages (D22: a change comes after so '
        'many). Her key is changed while she writes, not only once she '
        'stops, and he has each message once, in order', () async {
      final (d, b, c) = await pair(
        retry: quick,
        peerRetry: quick,
        setUp: (d, b) => d.keyMessages = 3,
      );
      d.wire.gate = (_, code) async {
        if (code == Label.message.code) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
      };
      final running = <Future<Object>>[];
      for (var i = 0; i < 100; i++) {
        running.add(outcome(() => d.client!.send(c, 'm$i')));
        await Future<void>.delayed(const Duration(milliseconds: 60));
        if (i % 10 == 9) {
          unawaited(outcome(b.client!.collect));
        }
      }
      final during = d.log
          .where(
            (e) =>
                e['event'] == 'refreshed-keys' && e['commit-accepted'] == true,
          )
          .length;
      await Future.wait(running);
      await until(() => d.client!.unsent(c.id).isEmpty);
      await finish(b.client!);
      await finish(d.client!);
      // ignore: avoid_print
      print(
        'K1: $during changes while writing, '
        '${d.count('crossed-key-change')} crossed',
      );
      expect(during, greaterThan(0), reason: told(d));
      expect(b.got.length, 101);
      expect(b.got.toSet().length, 101);
      expect(rows(b.client!, c), isEmpty);
      expect(said(d, c), said(b, c));
    }, timeout: long);

    for (final restart in [false, true]) {
      test('J1 somebody posts commits nobody can follow for the next epoch '
          'and three after it, all at once${restart ? '; both apps are '
                    'started again' : ''}. Both go on writing (the plan, '
          'twenty-third: the conversation stays "still readable by its '
          'members at its epoch")', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await Future.wait([
          for (var i = 0; i < 4; i++) junk(d, c, ahead: i),
        ]);
        if (restart) {
          await d.restart();
          await b.restart();
        }
        final hers = d.realKeys.conversation(c.id);
        final his = b.realKeys.conversation(c.id);
        for (final t in ['a', 'b', 'c']) {
          await d.client!.send(hers, t);
          await b.client!.send(his, '${t}2');
        }
        await outcome(() => d.client!.refreshKeys(hers));
        await d.client!.send(hers, 'last');
        await finish(b.client!);
        await finish(d.client!);
        expect(b.got, ['one', 'a', 'b', 'c', 'last'], reason: told(b));
        expect(d.got, ['a2', 'b2', 'c2'], reason: told(d));
        expect(said(d, c), said(b, c));
      });

      test('J2 commits nobody can follow stand two and three epochs ahead; '
          'Bob changes his key${restart ? ', and both apps are started '
                    'again' : ''}. Both go on writing', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await junk(d, c, ahead: 1);
        await junk(d, c, ahead: 2);
        final his = b.realKeys.conversation(c.id);
        await b.client!.refreshKeys(his);
        if (restart) {
          await d.restart();
          await b.restart();
        }
        final hers = d.realKeys.conversation(c.id);
        final bobs = b.realKeys.conversation(c.id);
        for (final t in ['a', 'b']) {
          await d.client!.send(hers, t);
          await b.client!.send(bobs, '${t}2');
        }
        await finish(b.client!);
        await finish(d.client!);
        expect(b.got, ['one', 'a', 'b'], reason: told(b));
        expect(d.got, ['a2', 'b2'], reason: told(d));
        expect(rows(d.client!, c), isEmpty);
        expect(rows(b.client!, c), isEmpty);
        expect(said(d, c), said(b, c));
      });
    }
  });

  group('the server is put back', () {
    /// Every resource of [type] the server holds.
    Future<List<Map<String, Object?>>> held(String type) async {
      final r = await http.get(
        server.base.replace(
          path: '/$type',
          queryParameters: {'_count': '400'},
        ),
      );
      return [
        for (final e
            in ((jsonDecode(r.body) as Map)['entry'] as List?) ?? const [])
          (e as Map)['resource'] as Map<String, Object?>,
      ];
    }

    Future<void> remove(Map<String, Object?> r) async {
      final a = await http.delete(
        server.base.resolve('${r['resourceType']}/${r['id']}'),
      );
      expect(a.statusCode, anyOf(200, 204), reason: 'the harness');
    }

    test('B1 from a backup made before the last key change of their chat '
        '(fhirant keeps and restores backups: backup_handler.dart); both '
        'apps are started again, and Bob changes his key. What they write '
        'goes. The brief of these reviews: no message lost silently, two '
        'people end in one chat. (The plan names it as a limit, '
        'thirty-fourth, S3: "a server that has really lost the commit leaves '
        'that conversation\'s catch-up failing".)', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      final before = {for (final r in await held('Communication')) r['id']};
      await d.client!.refreshKeys(c);
      await finish(b.client!);
      for (final r in await held('Communication')) {
        if (!before.contains(r['id'])) {
          await remove(r);
        }
      }
      await d.client!.send(c, 'two');
      await finish(b.client!);
      expect(b.got, ['one', 'two'], reason: 'before a start it goes');
      await d.restart();
      final changed = await outcome(
        () => b.client!.refreshKeys(b.realKeys.conversation(c.id)),
      );
      await b.restart();
      final hers = await outcome(
        () => d.client!.send(d.realKeys.conversation(c.id), 'three'),
      );
      final his = await outcome(
        () => b.client!.send(b.realKeys.conversation(c.id), 'four'),
      );
      await until(
        () => d.client!.unsent(c.id).isEmpty && b.client!.unsent(c.id).isEmpty,
      );
      final anew = await outcome(() => d.client!.open(b.name));
      await finish(d.client!);
      await finish(b.client!);
      // ignore: avoid_print
      print(
        'B1: change $changed; hers $hers; his $his; Start chat $anew; '
        'unsent ${d.client!.unsent(c.id).length} '
        '${b.client!.unsent(c.id).length}',
      );
      expect(
        [b.got, d.got],
        [
          ['one', 'two', 'three'],
          ['four'],
        ],
        reason: told(d),
      );
    });

    // Added with the fixes.
    test('B1b from a backup made before two key changes, hers and his, with '
        'nothing written since; both apps are started again. Hers puts both '
        'back, and the chat goes on with no row', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      final before = {for (final r in await held('Communication')) r['id']};
      await d.client!.refreshKeys(c);
      await finish(b.client!);
      await b.client!.refreshKeys(b.realKeys.conversation(c.id));
      await finish(d.client!);
      for (final r in await held('Communication')) {
        if (!before.contains(r['id'])) {
          await remove(r);
        }
      }
      await d.restart();
      await b.restart();
      await d.client!.send(d.realKeys.conversation(c.id), 'two');
      await finish(b.client!);
      await b.client!.send(b.realKeys.conversation(c.id), 'three');
      await finish(d.client!);
      expect(
        [b.got, d.got],
        [
          ['one', 'two'],
          ['three'],
        ],
        reason: told(d),
      );
      expect(
        [
          for (final e in d.log)
            if (e['event'] == 'commit-put-back') e['commit-accepted'],
        ],
        [true, true],
      );
      expect(rows(d.client!, c), isEmpty);
      expect(rows(b.client!, c), isEmpty);
    });

    for (final restart in [false, true]) {
      test('B2 empty (a new one at the same address)${restart ? '; both apps '
                    'are started again' : ''}. Each phone registers again and '
          'what they write goes, in the chat they have', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        await d.client!.refreshKeys(c);
        await finish(b.client!);
        for (final type in ['Communication', 'Device']) {
          (await held(type)).forEach(remove);
        }
        await until(() => false, most: const Duration(seconds: 1));
        expect(await held('Device'), isEmpty, reason: 'the harness');
        if (restart) {
          await d.restart();
          await b.restart();
        }
        await finish(d.client!);
        await finish(b.client!);
        await outcome(
          () => d.client!.send(d.realKeys.conversation(c.id), 'two'),
        );
        await outcome(
          () => b.client!.send(b.realKeys.conversation(c.id), 'three'),
        );
        await until(
          () =>
              d.client!.unsent(c.id).isEmpty && b.client!.unsent(c.id).isEmpty,
        );
        await outcome(
          () => d.client!.refreshKeys(d.realKeys.conversation(c.id)),
        );
        await outcome(
          () => b.client!.send(b.realKeys.conversation(c.id), 'four'),
        );
        await finish(d.client!);
        await finish(b.client!);
        expect(
          [b.got, d.got],
          [
            ['one', 'two'],
            ['three', 'four'],
          ],
          reason: told(d),
        );
        expect(rows(d.client!, c), isEmpty);
        expect(rows(b.client!, c), isEmpty);
      });
    }

    test('B3 from a backup that still holds what was collected since: '
        'messages, ticks, an invitation and key packages used already. Nobody '
        'is shown anything twice, no row is made, and Carol, who is handed a '
        'used key package, reaches Bob', () async {
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone', retry: quick);
      final a = phone('carol-phone', retry: quick);
      for (final p in [d, b, a]) {
        await p.start();
      }
      final kept = [...await held('Communication')];
      final c = await d.client!.open(b.name);
      await d.client!.send(c, 'one');
      kept.addAll([
        for (final r in await held('Communication'))
          if (!kept.any((k) => k['id'] == r['id'])) r,
      ]);
      await finish(b.client!);
      await finish(d.client!);
      await d.client!.refreshKeys(c);
      await finish(b.client!);
      for (final r in kept) {
        final back = await http.put(
          server.base.resolve('Communication/${r['id']}'),
          headers: {'content-type': 'application/fhir+json'},
          body: jsonEncode(r),
        );
        expect(back.statusCode, anyOf(200, 201), reason: back.body);
      }
      final ac = await outcome(() => a.client!.open(b.name));
      expect(ac, isA<Conversation>(), reason: told(a));
      await outcome(() => a.client!.send(ac as Conversation, 'hers'));
      await finish(b.client!);
      await finish(d.client!);
      await b.client!.open(a.name);
      await a.client!.send(ac as Conversation, 'hers 2');
      await finish(b.client!);
      // ignore: avoid_print
      print('B3: ${b.got}, rows ${b.told}\n${told(b)}');
      expect(b.got.where((t) => t == 'one'), ['one']);
      expect(b.got.last, 'hers 2');
      expect(rows(b.client!, c), isEmpty);
      expect(await b.client!.mailbox.keyPackagesHeld(), 5);
    });
  });

  test(
    'N1 his app is started, listens and closes forty times, as an app on a '
    'phone is (the plan: "closing the client does not remove its '
    'Subscription"). How many stay, and what a message then costs the '
    'server. Mailbox.endWakeups: "reconnecting leaves none behind"',
    () async {
      final (d, b, c) = await pair();
      Future<int> left() async {
        final r = await http.get(
          server.base.replace(
            path: '/Subscription',
            queryParameters: {'_summary': 'count'},
          ),
        );
        return (jsonDecode(r.body) as Map)['total'] as int;
      }

      Future<Duration> cost() async {
        final w = Stopwatch()..start();
        for (var i = 0; i < 20; i++) {
          await d.client!.send(c, 'm');
        }
        return w.elapsed ~/ 20;
      }

      await cost();
      final before = await cost();
      for (var i = 0; i < 40; i++) {
        await b.restart();
        await b.client!.listen();
      }
      final n = await left();
      final after = await cost();
      // ignore: avoid_print
      print('N1: $n Subscriptions; a send took $before, now $after');
      expect(n, lessThan(5));
    },
    timeout: long,
  );

  // Added with the fixes.
  test('N2 the app is closed, not killed, with the link up: its Subscription '
      'is gone from the server', () async {
    final (_, b, _) = await pair();
    await b.client!.listen();
    Future<Object?> left() async {
      final r = await http.get(
        server.base.replace(
          path: '/Subscription',
          queryParameters: {'_summary': 'count'},
        ),
      );
      return (jsonDecode(r.body) as Map)['total'];
    }

    expect(await left(), 1);
    await b.client!.close();
    b.client = null;
    expect(await left(), 0);
  });

  for (final early in [false, true]) {
    test('M1 the answer to her message is lost and its sending again waits; '
        'the client sends it again by itself'
        '${early ? ', his tick having come before that' : ''}. Her app reads '
        'the list and the unsent ones anew each time a stream says something '
        'happened: it then shows the message as sent. Client.moved and '
        'Client.ticks are all an app has to go by: nobody asked for this '
        'send', () async {
      final (d, b, c) = await pair(retry: quick);
      await finish(d.client!);
      late String shown;
      void look() => shown =
          '${said(d, c)} unsent ${[
            for (final u in d.client!.unsent(c.id)) u.text,
          ]}';
      d.client!.incoming.listen((_) => look());
      d.client!.moved.listen((_) => look());
      d.client!.ticks.listen((_) => look());
      d.client!.unreadable.listen((_) => look());
      d.wire.loseNextPostAnswer = true;
      expect(await outcome(() => d.client!.send(c, 'two')), isNot('done'));
      look();
      expect(shown, '[one] unsent [two]', reason: 'the harness');
      d.wire.failOtherPosts = true;
      d.wire.failPosts = true;
      if (early) {
        await finish(b.client!, times: 1);
        await finish(d.client!, times: 1);
      }
      d.wire
        ..failPosts = false
        ..failOtherPosts = false;
      final took = await until(() => d.client!.unsent(c.id).isEmpty);
      expect(took, isNotNull, reason: 'it is sent again by itself');
      await settle(d.client!);
      if (!early) {
        // He is away: no tick.
        expect(b.got, ['one']);
      }
      expect(said(d, c).length, 2);
      expect(shown, '${said(d, c)} unsent []', reason: told(d));
    });
  }

  for (final faulty in [false, true]) {
    test('R1 random: two people write, collect, lose answers, give up, start '
        'again, their keys due every two messages or every second'
        '${faulty ? ', a store call failing now and then' : ''}. Their apps '
        'read the list anew only when told (incoming, moved, ticks, '
        'unreadable, a send that ended), as Client.moved says. In the end '
        'each app shows what the other does, each message once, no '
        'row', () async {
      final bad = <String>[];
      var next = 0;
      Future<void> round(int seed) async {
        final r = Random(5000 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final shown = <ZPhone, List<String>>{};
        final chat = <ZPhone, Uint8List>{};
        void look(ZPhone p) {
          final id = chat[p];
          if (id == null) {
            return;
          }
          try {
            shown[p] = [
              for (final m in p.client!.messages(id, limit: 500))
                if (m.unreadable == 0) m.text,
            ];
          } on Object {
            // The store; read again at the next word.
          }
        }

        final ps = [
          for (final n in ['dana-phone', 'bob-phone'])
            phone(n, base: s.base, retry: quick)
              ..keyMessages = r.nextBool() ? 2 : 50
              ..keyAge = r.nextBool()
                  ? const Duration(seconds: 1)
                  : const Duration(days: 7),
        ];
        for (final p in ps) {
          p.onSent = () => look(p);
          p.onClient = (c) {
            c.incoming.listen((_) => look(p));
            c.moved.listen((_) => look(p));
            c.ticks.listen((_) => look(p));
            c.unreadable.listen((_) => look(p));
          };
          await p.start();
        }
        final [d, b] = ps;
        final c = await d.client!.open(b.name);
        await finish(b.client!, times: 1);
        chat[d] = c.id;
        chat[b] = c.id;
        void wires() {
          for (final p in ps) {
            p.link.delay = () => Duration(milliseconds: r.nextInt(25));
            p.faults.on = !faulty
                ? null
                : (call, _) {
                    if (isStoreCall(call) && r.nextInt(400) == 0) {
                      throw KeysError('the store failed at $call');
                    }
                  };
          }
        }

        wires();
        final steps = <String>[];
        final gone = <String>{};
        final wrote = <String>{};
        final running = <Future<Object>>[];
        for (var i = 0; i < 50; i++) {
          final p = ps[r.nextInt(2)];
          final cl = p.client!;
          await Future<void>.delayed(Duration(milliseconds: r.nextInt(60)));
          final conv = p.realKeys.conversation(c.id);
          switch (r.nextInt(12)) {
            case < 5:
              if (r.nextInt(3) == 0) {
                p.wire.loseNextPostAnswer = true;
              }
              steps.add('${p.name} m$i');
              running.add(
                outcome(() => cl.send(conv, 'm$i')).then((o) {
                  look(p);
                  if (o is Uint8List) {
                    wrote.add('m$i');
                  }
                  return o;
                }),
              );
            case < 8:
              steps.add('${p.name} collects');
              running.add(outcome(cl.collect));
            case 8:
              p.wire.failPosts = !p.wire.failPosts;
              steps.add('${p.name} posts fail ${p.wire.failPosts}');
            case 9:
              List<UnsentMessage> u;
              try {
                u = cl.unsent(c.id);
              } on KeysError {
                u = const [];
              }
              if (u.isNotEmpty) {
                final m = u[r.nextInt(u.length)];
                steps.add('${p.name} gives up ${m.text}');
                running.add(
                  outcome(() => cl.discard(m)).then((o) {
                    if (o == true) {
                      gone.add(m.text);
                    }
                    return o;
                  }),
                );
              }
            case _:
              if (r.nextInt(3) == 0) {
                steps.add('${p.name} starts again');
                await Future.wait(running).timeout(
                  const Duration(seconds: 60),
                  onTimeout: () {
                    bad.add('seed $seed: hung');
                    return [];
                  },
                );
                p.faults.on = null;
                await p.restart();
                wires();
                look(p);
              }
          }
        }
        for (final p in ps) {
          p.wire
            ..failPosts = false
            ..loseNextPostAnswer = false;
          p.faults.on = null;
        }
        try {
          await Future.wait(running).timeout(const Duration(seconds: 90));
        } on TimeoutException {
          bad.add('seed $seed: hung at the end');
        }
        for (var i = 0; i < 4; i++) {
          for (final p in ps) {
            await finish(p.client!, times: 2);
          }
          await until(
            () => ps.every((p) => p.client!.unsent(c.id).isEmpty),
            most: const Duration(seconds: 15),
          );
        }
        final hers = said(d, c);
        final his = said(b, c);
        final lost = {
          for (final w in wrote)
            if (!hers.contains(w)) w,
        };
        if ('$hers' != '$his' ||
            hers.toSet().length != hers.length ||
            '${shown[d]}' != '$hers' ||
            '${shown[b]}' != '$his' ||
            b.got.toSet().length != b.got.length ||
            lost.difference(gone).isNotEmpty ||
            // A message given up on may have reached the server under a key
            // changed since: it is rightly counted as one not read.
            (gone.isEmpty &&
                (rows(d.client!, c).isNotEmpty ||
                    rows(b.client!, c).isNotEmpty))) {
          bad.add(
            'seed $seed: hers $hers\n  his  $his\n  her app ${shown[d]}\n'
            '  his app ${shown[b]}\n  lost $lost, rows '
            '${rows(d.client!, c).length} ${rows(b.client!, c).length}, '
            'got ${b.got}\n  ${steps.join('; ')}\n  ${told(d)}\n  ${told(b)}',
          );
        }
        // ignore: avoid_print
        print('R1 $faulty seed $seed ended, ${bad.length} bad so far');
        await end(ps);
        await s.stop();
        servers.remove(s);
      }

      // The library under the key store is loaded once, not by five at once.
      await (await keyStore('first')).close();
      await Future.wait([
        for (var w = 0; w < 5; w++)
          () async {
            while (next < 30) {
              await round(next++);
            }
          }(),
      ]);
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);
  }
}
