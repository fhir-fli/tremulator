// Forty-fifth fresh review of F01 step 3 (2026-12-31, against b1202729): new
// tests against what the forty-fourth review's fixes changed (giving up on a
// message asks the server first, key packages are topped up, each chat's
// tries of its own, names kept as b64) and against the wake-up connection
// and the key packages' lifetime, which no recent review had reached. The
// harness classes are review 37's and 44's, imported; the helpers other
// reviews' main() keep to themselves are repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
// The wrappers forward every member but a few to the real store.
// ignore: deprecated_member_use
import 'dart:mirrors';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'review37_test.dart' hide main;

/// The store openmls's key packages come from, which a test can have make
/// them good for [lifetime] only, so that 90 days need not pass.
class ShortKeys extends FaultyKeys {
  // The names are the parent's private ones, which no subclass can use.
  // ignore: matching_super_parameters
  ShortKeys(super.inner, super.f, this.lifetime) : _real = inner;
  final KeyStore _real;
  final Duration? Function() lifetime;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final short = lifetime();
    if (invocation.memberName != #makeKeyPackage || short == null) {
      return super.noSuchMethod(invocation);
    }
    return _short(short);
  }

  /// KeyStore.makeKeyPackage's own call with another lifetimeSeconds; the
  /// engine and its option class are reached by mirrors, since only
  /// tremulator_keys may import openmls (its library comment).
  Future<Uint8List> _short(Duration d) async {
    final store = reflect(_real);
    final lib = store.type.owner! as LibraryMirror;
    final engine = store.getField(MirrorSystem.getSymbol('_engine', lib));
    ClassMirror? options;
    for (final l in currentMirrorSystem().libraries.values) {
      final c = l.declarations[#KeyPackageOptions];
      if (c is ClassMirror) {
        options = c;
      }
    }
    final made = engine.invoke(
      #createKeyPackageWithOptions,
      const <Object?>[],
      {
        #ciphersuite: _suite(),
        #signerBytes: _real.identity.secret,
        #credentialIdentity: _real.identity.credentialIdentity,
        #signerPublicKey: _real.identity.publicKey,
        #options: options!.newInstance(Symbol.empty, const <Object?>[], {
          #lifetimeSeconds: BigInt.from(d.inSeconds),
          #lastResort: false,
          #capabilities: lib.getField(#ourCapabilities).reflectee,
        }).reflectee,
      },
    );
    final dynamic r = await (made.reflectee as Future<dynamic>);
    final bytes = reflect(r).getField(#keyPackageBytes).reflectee as Uint8List;
    // RFC 9420 section 6: version mls10 (1), wire format mls_key_package (5).
    return Uint8List.fromList([0, 1, 0, 5, ...bytes]);
  }

  static Object? _suite() {
    for (final l in currentMirrorSystem().libraries.values) {
      if (l.uri.toString().endsWith('tremulator_keys/src/identity.dart')) {
        return l.getField(#suite).reflectee;
      }
    }
    return null;
  }
}

/// A [Phone] whose link, sign-in, wake-up socket and key packages a test
/// can change.
class VPhone extends Phone {
  VPhone(super.name, super.dir, super.base);

  Duration deviceCheck = const Duration(hours: 1);
  bool signIn = false;
  bool refused = false;
  int asked = 0;
  Duration? packagesLast;

  @override
  Future<Client> start({Duration limit = const Duration(days: 10)}) async {
    faults = Faults();
    wire = TestWire(faults, posted);
    realKeys = await KeyStore.open(
      dbPath: '${dir.path}/keys.db',
      storageKey: storageKey,
      identity: await identity,
    );
    realHistory = await openHistory(
      dbPath: '${dir.path}/history.db',
      storageKey: storageKey,
      account: name,
      vault: vault,
    );
    final c = client = await Client.start(
      keys: ShortKeys(realKeys, faults, () => packagesLast),
      history: FaultyHistory(realHistory, faults),
      mailbox: Mailbox(
        base: base,
        client: wire,
        uptime: uptime,
        tokens: !signIn
            ? null
            : ({required fresh}) async {
                asked++;
                if (refused) {
                  throw const TokenRefused('signed out');
                }
                return 'a token';
              },
      ),
      report: log.add,
      collectRetry: retry,
      inviteWait: inviteWait ?? const Duration(seconds: 10),
      bootCount: () => 3,
      limit: limit,
      deviceCheck: deviceCheck,
    );
    c.incoming.listen((m) {
      if (m.label != Label.call) {
        got.add(m.text);
      }
    });
    c.unreadable.listen((m) => told.add(m.unreadable));
    return c;
  }
}

/// A router between a phone and the server. [forget] drops, without a word
/// to either end, what the connections now open carry, as a phone that
/// walks from Wi-Fi to the mobile network leaves them; new ones work.
class Router {
  Router._(this._server, this._to) {
    _server.listen((a) async {
      final gen = _gen;
      final b = await Socket.connect('127.0.0.1', _to);
      open++;
      for (final (from, to) in [(a, b), (b, a)]) {
        from.listen(
          (d) {
            if (gen == _gen) {
              to.add(d);
            }
          },
          onDone: () {
            if (gen == _gen) {
              to.destroy();
            }
          },
          onError: (Object _) {},
        );
        unawaited(from.done.then((_) {}, onError: (Object _) {}));
      }
      _all.addAll([a, b]);
    });
  }

  static Future<Router> start(int to) async =>
      Router._(await ServerSocket.bind('127.0.0.1', 0), to);

  final ServerSocket _server;
  final int _to;
  final List<Socket> _all = [];
  int _gen = 0;
  int open = 0;

  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}');

  void forget() => _gen++;

  Future<void> stop() async {
    await _server.close();
    for (final s in _all) {
      s.destroy();
    }
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review45');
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
  VPhone phone(String name, {Uri? base, Duration retry = quiet}) {
    final p = VPhone(
      name,
      Directory('${tmp.path}/p${dirs++}')..createSync(),
      base ?? server.base,
    )..retry = retry;
    phones.add(p);
    return p;
  }

  /// [op]'s answer, or its error.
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
      await Future<void>.delayed(const Duration(milliseconds: 150));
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

  Future<void> removeDevice(Uri base, String id) async {
    final r = await http.delete(base.resolve('Device/$id'));
    expect(r.statusCode, anyOf(200, 204), reason: 'the harness');
  }

  Future<(VPhone, VPhone, Conversation)> pair({
    Uri? base,
    Duration retry = quiet,
    Duration peerRetry = quiet,
    Duration limit = const Duration(days: 10),
  }) async {
    final d = phone('dana-phone', base: base, retry: retry);
    final b = phone('bob-phone', base: base, retry: peerRetry);
    final dana = await d.start(limit: limit);
    final bob = await b.start(limit: limit);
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

  Future<void> end(List<Phone> ps) async {
    for (final p in ps) {
      await p.kill();
      p.client = null;
    }
  }

  /// [p] taps Start chat with [q] once a second until it opens or [most]
  /// has gone by: the last error, or null.
  Future<Object?> taps(
    Phone p,
    Phone q, {
    Duration most = const Duration(seconds: 15),
  }) async {
    final w = Stopwatch()..start();
    while (true) {
      final r = await outcome(() => p.client!.open(q.name));
      if (r is Conversation) {
        return null;
      }
      if (w.elapsed > most) {
        return r;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
  }

  group('the stock of key packages', () {
    test('S1 the answers to five of her taps on Start chat are lost where her '
        'phone takes one of his key packages; then her link is good. '
        'DECISIONS.md: "each device\'s stock of key packages, so someone '
        'can be added while offline"; the plan (forty-fourth, 1) tops it '
        'up. His app is open, looks each second and collects what Carol '
        'writes: her chat opens within 15 s', () async {
      final b = phone('bob-phone', retry: quick)
        ..deviceCheck = const Duration(seconds: 1);
      final a = phone('alice-phone', retry: quick);
      final c = phone('carol-phone', retry: quick);
      await b.start();
      await b.client!.listen();
      await c.start();
      final cc = await c.client!.open(b.name);
      await c.client!.send(cc, 'hello');
      expect(await until(() => b.got.contains('hello')), isNotNull);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(await b.client!.mailbox.keyPackagesHeld(), 5);
      await a.start();
      var lost = 0;
      a.wire.gate = (what, _) async {
        if (what.startsWith('DELETE') && lost < 5) {
          lost++;
          a.wire
            ..failRequestAt = a.wire.requests
            ..loseAnswer = true;
        }
      };
      for (var i = 0; i < 5; i++) {
        expect(
          await outcome(() => a.client!.open(b.name)),
          isA<MailboxError>(),
          reason: 'the harness',
        );
      }
      a.wire
        ..gate = null
        ..failRequestAt = null;
      expect(lost, 5, reason: 'the harness');
      await c.client!.send(cc, 'again');
      expect(await until(() => b.got.contains('again')), isNotNull);
      final gave = await taps(a, b);
      expect(
        gave,
        isNull,
        reason:
            'the server holds ${await b.client!.mailbox.keyPackagesHeld()}\n'
            'bob: ${told(b)}',
      );
    });

    for (final fails in ['the count', 'the publishing']) {
      test('S2 five people have started chats with him and $fails fails '
          'as they come in; then his link is good. Client._look: "the '
          'next one asks again", and his phone looks hourly, since nobody '
          'new can wake it. A sixth taps Start chat for 20 s and gets the '
          'chat', () async {
        final b = phone('bob-phone', retry: quick);
        await b.start();
        await b.client!.listen();
        // His link is down for what the look asks, until all five are in.
        var failed = 0;
        var on = true;
        final five = [
          for (var i = 0; i < 5; i++) phone('p$i-phone', retry: quick),
        ];
        for (final p in five) {
          await p.start();
        }
        final sixth = phone('sixth-phone', retry: quick);
        await sixth.start();
        b.wire.gate = (what, code) async {
          final hit = fails == 'the count'
              ? what == 'GET Communication'
              : code == Label.keyPackage.code;
          if (on && hit) {
            failed++;
            throw http.ClientException('link down');
          }
        };
        await Future.wait([for (final p in five) p.client!.open(b.name)]);
        expect(
          await until(() => b.realKeys.conversations().length == 5),
          isNotNull,
          reason: 'the harness',
        );
        await until(() => failed > 0);
        await Future<void>.delayed(const Duration(seconds: 2));
        on = false;
        final n = failed;
        final gave = await taps(
          sixth,
          b,
          most: const Duration(seconds: 20),
        );
        expect(
          gave,
          isNull,
          reason:
              '$n requests failed; the server holds '
              '${await b.client!.mailbox.keyPackagesHeld()}\nbob: ${told(b)}',
        );
      });
    }

    test('S3 his first five key packages have passed their lifetime, unused, '
        'and five made since are good (KeyStore.keyPackageLifetime, 90 days: '
        '"chosen so a stock refilled monthly never runs stale"; 1 s here). '
        'rfc9420.txt section 7.3, read: a client that sends one "MUST verify '
        'that the current time is within the range of the lifetime field". '
        'She taps Start chat once: she has the chat', () async {
      final b = phone('bob-phone')..packagesLast = const Duration(seconds: 1);
      await b.start();
      await Future<void>.delayed(const Duration(seconds: 3));
      b.packagesLast = null;
      await b.restart();
      final a = phone('alice-phone');
      await a.start();
      final gave = [
        for (var i = 0; i < 6; i++) await outcome(() => a.client!.open(b.name)),
      ];
      expect(
        gave.first,
        isA<Conversation>(),
        reason: [for (final g in gave) '$g'].join('\n'),
      );
    });

    test('S4 his app is started ten times. Client.start "tops the key package '
        'stock up to [stock]", five: the server holds five', () async {
      final b = phone('bob-phone');
      await b.start();
      for (var i = 0; i < 9; i++) {
        await b.restart();
      }
      expect(await b.client!.mailbox.keyPackagesHeld(), 5);
    });

    test('S5 nine people tap Start chat with him at the same moment, and '
        'again until it opens: all are in within 30 s, each chat of two, '
        'and five packages wait again', () async {
      final b = phone('bob-phone', retry: quick);
      await b.start();
      await b.client!.listen();
      final nine = [
        for (var i = 0; i < 9; i++) phone('p$i-phone', retry: quick),
      ];
      for (final p in nine) {
        await p.start();
      }
      final gave = await Future.wait([
        for (final p in nine) taps(p, b, most: const Duration(seconds: 30)),
      ]);
      expect(gave, everyElement(isNull), reason: told(b));
      for (final p in nine) {
        await p.client!.send(
          p.realKeys.conversations().single,
          'from ${p.name}',
        );
      }
      expect(
        await until(() => b.got.length == 9),
        isNotNull,
        reason: '${b.got}',
      );
      expect(b.got.toSet(), hasLength(9));
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(await b.client!.mailbox.keyPackagesHeld(), greaterThan(4));
    }, timeout: long);

    test('S6 his app closes at each request of the collect that joins her '
        'chat and of the look after it: close ends, and after the next '
        'start he has her message once and can be reached', () async {
      final bad = <String>[];
      final n = await eachStep((at, s) async {
        final b = phone('bob-phone', base: s.base, retry: quick);
        final a = phone('alice-phone', base: s.base, retry: quick);
        final c = phone('carol-phone', base: s.base, retry: quick);
        await b.start();
        await a.start();
        await c.start();
        final ca = await a.client!.open(b.name);
        await a.client!.send(ca, 'hi');
        Future<void>? closing;
        var seen = 0;
        b.wire.gate = (what, _) async {
          if (seen++ == at) {
            closing = b.client!.close();
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
        };
        final gave = await outcome(b.client!.collect);
        await Future<void>.delayed(const Duration(milliseconds: 600));
        b.wire.gate = null;
        if (at != null) {
          final ended = await closing!
              .then((_) => 'closed', onError: (Object e) => '$e')
              .timeout(const Duration(seconds: 20), onTimeout: () => 'hung');
          if (ended != 'closed') {
            bad.add('at $at: close $ended');
          }
        }
        await b.restart();
        await finish(b.client!);
        final again = await taps(c, b, most: const Duration(seconds: 5));
        final kept = [
          for (final m in b.client!.messages(ca.id))
            if (m.text == 'hi') m,
        ].length;
        if (kept != 1 || again != null || b.told.isNotEmpty) {
          bad.add(
            'at $at: collect gave $gave, kept $kept, rows ${b.told}, carol '
            '$again\n  ${told(b)}',
          );
        }
        await end([a, b, c]);
        return seen;
      });
      // ignore: avoid_print
      print('S6: $n steps, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);
  });

  group('giving up on a message', () {
    for (final MapEntry(:key, :value) in {
      'each request fails once': wireFault(loseAnswer: false),
      'each answer is lost': wireFault(loseAnswer: true),
      'each store call fails once': storeFault(isStoreCall),
      'each history call fails after its work': historyFailsAfterWriting(),
    }.entries) {
      for (final state in ['never sent', 'waits for Bob', 'read and ticked']) {
        test('G1 ($key; $state) as she gives up on a message shown not sent. '
            'The plan (forty-fourth, 5): "removed" only for one not on the '
            'server nor ticked, unless nothing answered; kept, it is sent '
            'on its own and Bob has it once', () async {
          final bad = <String>[];
          final n = await eachStep((at, s) async {
            final (d, b, c) = await pair(base: s.base, retry: quick);
            final dana = d.client!;
            await dana.purgesSettled;
            if (state == 'never sent') {
              d.wire.failAll = true;
            } else {
              d.wire
                ..loseNextPostAnswer = true
                ..failPostsAfterLoss = true;
            }
            await outcome(() => dana.send(c, 'two'));
            if (state == 'read and ticked') {
              await finish(b.client!, times: 2);
              expect(b.got, ['one', 'two'], reason: 'the harness');
            }
            final u = dana.unsent(c.id).single;
            d.log.clear();
            // Given up on as the link comes back; the timer runs on.
            d.wire
              ..failAll = false
              ..failPosts = false;
            Object? answer;
            final f = await value(d, at, () async {
              answer = await dana.discard(u);
            });
            await until(
              () => dana.unsent(c.id).isEmpty,
              most: const Duration(seconds: 8),
            );
            await finish(b.client!, times: 2);
            final times = b.got.where((t) => t == 'two').length;
            final left = dana.unsent(c.id).length;
            final hers = dana
                .messages(c.id)
                .where((m) => m.outgoing && m.text == 'two')
                .length;
            final asked = !d.events.contains('discard-unasked');
            final problem =
                left != 0 ||
                times > 1 ||
                (answer == true && hers != 0) ||
                (answer == true && asked && times != 0) ||
                (answer == false && (times != 1 || hers != 1)) ||
                (answer == null && hers != times);
            if (problem) {
              bad.add(
                'at $at (${f.hit}; threw ${f.threw}) answered $answer: Bob has '
                'it $times times, unsent $left, hers $hers\n    ${told(d)}',
              );
            }
            await end([d, b]);
            return f.seen;
          });
          // ignore: avoid_print
          print('G1 $key, $state: $n steps, ${bad.length} bad');
          expect(bad, isEmpty, reason: bad.join('\n'));
        }, timeout: long);
      }
    }

    test('G2 her send was taken, its answer lost, and her phone was then away '
        'for longer than a message is kept (10 days; 6 s here). Bob read it '
        'and his tick has come. SPEC.md: "deleted 10 days after sending ... '
        'The same limit applies on phones": it is not shown as unsent for '
        'good, or she can at least remove it', () async {
      const limit = Duration(seconds: 6);
      final (d, b, c) = await pair(retry: quick, limit: limit);
      final dana = d.client!;
      d.wire
        ..loseNextPostAnswer = true
        ..failPostsAfterLoss = true;
      await outcome(() => dana.send(c, 'two'));
      d.wire.failAll = true;
      await finish(b.client!, times: 2);
      expect(b.got, ['one', 'two'], reason: 'the harness');
      await Future<void>.delayed(limit + const Duration(seconds: 3));
      d.wire
        ..failAll = false
        ..failPosts = false;
      await finish(dana);
      await Future<void>.delayed(const Duration(seconds: 3));
      final answers = <Object>[];
      for (var i = 0; i < 3; i++) {
        final u = dana.unsent(c.id);
        if (u.isNotEmpty) {
          answers.add(await outcome(() => dana.discard(u.single)));
        }
        await finish(dana, times: 1);
      }
      expect(
        dana.unsent(c.id),
        isEmpty,
        reason: 'giving up answered $answers\n${told(d)}',
      );
    });

    test("G3 her send was taken, its answer lost, and Bob's Device was then "
        'removed from the server (he has left): her phone shows the message '
        'not sent and cannot send it. Client.discard: "the person gave up '
        'on it": she can remove it', () async {
      final (d, b, c) = await pair(retry: quick);
      final dana = d.client!;
      d.wire
        ..loseNextPostAnswer = true
        ..failPostsAfterLoss = true;
      await outcome(() => dana.send(c, 'two'));
      final gone = b.client!.device;
      await end([b]);
      await removeDevice(server.base, gone);
      d.wire.failPosts = false;
      await finish(dana);
      final answers = <Object>[];
      for (var i = 0; i < 3; i++) {
        final u = dana.unsent(c.id);
        if (u.isNotEmpty) {
          answers.add(await outcome(() => dana.discard(u.single)));
        }
        await finish(dana, times: 1);
      }
      expect(
        dana.unsent(c.id),
        isEmpty,
        reason: 'giving up answered $answers\n${told(d)}',
      );
    });

    test('G4 her send was taken, its answer lost; her own Device was then '
        'removed and her phone registered again. The plan (forty-fourth, '
        '5): discard "looks ... for a copy on the server first": it does '
        'not answer "removed" for one Bob then reads', () async {
      final (d, b, c) = await pair();
      final dana = d.client!;
      d.wire
        ..loseNextPostAnswer = true
        ..failPostsAfterLoss = true;
      await outcome(() => dana.send(c, 'two'));
      await removeDevice(server.base, dana.device);
      final was = dana.device;
      await finish(dana, times: 1);
      d.wire.failPosts = false;
      // Found gone by the look; registered by the round that follows.
      for (var i = 0; i < 20 && dana.device == was; i++) {
        d.wire.failOtherPosts = true;
        // Only the Device's own POST goes: the message must not be sent
        // again before she gives up on it.
        d.wire.gate = (what, code) async {
          d.wire.failOtherPosts = code == Label.message.code;
        };
        await finish(dana, times: 1);
      }
      expect(dana.device, isNot(was), reason: 'the harness: ${told(d)}');
      final u = dana.unsent(c.id);
      expect(u, hasLength(1), reason: 'the harness');
      final gave = await outcome(() => dana.discard(u.single));
      d.wire
        ..gate = null
        ..failOtherPosts = false;
      await finish(b.client!);
      expect(
        [gave, b.got.where((t) => t == 'two').length],
        anyOf(equals([false, 1]), equals([true, 0])),
        reason: told(d),
      );
    });

    test('G5 a hundred and fifty of her messages wait on the server, hers to '
        'Bob whose answer was lost the last. As she gives up on it, others '
        'collect sixty between two pages of the list. The plan '
        '(forty-fourth, 5), as G4; Mailbox.collectPage: "a blob deleted '
        'meanwhile cannot shift it past one not yet read"', () async {
      final (d, b, c) = await pair();
      final dana = d.client!;
      final ids = <String>[
        for (var i = 0; i < 149; i++)
          await dana.mailbox.send(
            to: 'somebody-else',
            label: Label.message,
            bytes: await d.realKeys
                .conversation(c.id)
                .encrypt(bytesOf('blob $i')),
          ),
      ];
      d.wire
        ..loseNextPostAnswer = true
        ..failPostsAfterLoss = true;
      await outcome(() => dana.send(c, 'two'));
      var pages = 0;
      d.wire.gate = (what, _) async {
        if (what == 'GET Communication' && pages++ == 1) {
          for (final id in ids.take(60)) {
            await http.delete(server.base.resolve('Communication/$id'));
          }
        }
      };
      final gave = await outcome(
        () => dana.discard(dana.unsent(c.id).single),
      );
      d.wire
        ..gate = null
        ..failPosts = false;
      expect(pages, greaterThan(1), reason: 'the harness');
      await finish(b.client!);
      expect(
        [gave, b.got.where((t) => t == 'two').length],
        anyOf(equals([false, 1]), equals([true, 0])),
        reason: told(d),
      );
    });

    test('G6 her app closes at each request of giving up: close ends within '
        '15 s, nothing is thrown uncaught, and after the next start Bob has '
        'the message once or, if "removed" was answered, never', () async {
      final bad = <String>[];
      final n = await eachStep((at, s) async {
        final (d, b, c) = await pair(base: s.base);
        final dana = d.client!;
        d.wire.failAll = true;
        await outcome(() => dana.send(c, 'two'));
        d.wire.failAll = false;
        // Bob writes, so that the collect inside has something to hand on.
        await b.client!.send(b.realKeys.conversations().single, 'bob');
        final u = dana.unsent(c.id).single;
        var seen = 0;
        Future<void>? closing;
        d.wire.gate = (what, _) async {
          if (seen++ == at) {
            closing = dana.close();
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        };
        final gave = await outcome(() => dana.discard(u));
        d.wire.gate = null;
        final w = Stopwatch()..start();
        final ended = await (closing ?? Future<void>.value())
            .then((_) => 'closed', onError: (Object e) => '$e')
            .timeout(const Duration(seconds: 15), onTimeout: () => 'hung');
        final took = w.elapsed;
        final again = await d.restart();
        await finish(again);
        await finish(b.client!);
        final times = b.got.where((t) => t == 'two').length;
        final kept = again
            .messages(c.id)
            .where((m) => !m.outgoing && m.text == 'bob')
            .length;
        if (ended != 'closed' ||
            kept != 1 ||
            d.told.isNotEmpty ||
            again.unsent(c.id).isNotEmpty ||
            times != (gave == true ? 0 : 1)) {
          bad.add(
            'at $at: gave $gave, close $ended in $took, Bob has it $times, '
            "Bob's kept $kept, rows ${d.told}\n    ${told(d)}",
          );
        }
        await end([d, b]);
        return seen;
      });
      // ignore: avoid_print
      print('G6: $n steps, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);

    test('G7 the server hangs as she gives up on two messages and writes a '
        'third: each answers within 15 s, and with the link back Bob has '
        'what was not removed, once', () async {
      final (d, b, c) = await pair(retry: quick);
      final dana = d.client!;
      d.wire.failAll = true;
      for (final t in ['two', 'three']) {
        await outcome(() => dana.send(c, t));
      }
      d.wire.failAll = false;
      final hang = Completer<void>();
      d.wire.gate = (_, _) => hang.future;
      final us = dana.unsent(c.id);
      final w = Stopwatch()..start();
      final third = outcome(() => dana.send(c, 'four'));
      final gave = await Future.wait([
        for (final u in [us[0], us[0], us[1]]) outcome(() => dana.discard(u)),
      ]).timeout(const Duration(seconds: 15));
      final took = w.elapsed;
      d.wire.gate = null;
      hang.complete();
      await third;
      await until(() => dana.unsent(c.id).isEmpty);
      await finish(b.client!);
      final want = {
        'one',
        'four',
        if (gave[0] != true && gave[1] != true) 'two',
        if (gave[2] != true) 'three',
      };
      expect(b.got.toSet(), want, reason: 'gave $gave in $took\n${told(d)}');
      expect(b.got, hasLength(want.length));
      expect(dana.unsent(c.id), isEmpty);
    });
  });

  group('giving up, and the clock', () {
    test('G8 her send was taken, its answer lost. Bob has read it, and his '
        'slow link still holds his tick as she gives up on it. Ruled '
        '2026-12-31 (the plan, forty-fifth, 7): nobody can know yet, so it '
        'is removed; when his tick comes it is back, as sent', () async {
      final (d, b, c) = await pair();
      final dana = d.client!;
      d.wire
        ..loseNextPostAnswer = true
        ..failPostsAfterLoss = true;
      await outcome(() => dana.send(c, 'two'));
      final hold = Completer<void>();
      b.wire.gate = (_, code) async {
        if (code == Label.status.code) {
          await hold.future;
        }
      };
      await b.client!.collect();
      expect(b.got, ['one', 'two'], reason: 'the harness');
      final gave = await outcome(
        () => dana.discard(dana.unsent(c.id).single),
      );
      expect(gave, true, reason: told(d));
      expect(dana.messages(c.id).where((m) => m.text == 'two'), isEmpty);
      hold.complete();
      await finish(b.client!);
      await finish(dana);
      expect(
        [
          for (final m in dana.messages(c.id))
            if (m.text == 'two') m.ticks,
        ],
        [
          {'bob-phone': 1},
        ],
        reason: told(d),
      );
      expect(dana.unsent(c.id), isEmpty);
    });

    test('C1 her message waits, and for 3 s the server gives a time eleven '
        'days ahead; then the time is right, the link good, and nobody '
        'touches her phone. The plan (forty-third, 3): "the phone sends '
        'what waits again on its own": Bob has it within 20 s', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      await b.client!.listen();
      d.wire
        ..failOtherPosts = true
        ..dateShift = const Duration(days: 11);
      await outcome(() => d.client!.send(c, 'two'));
      await Future<void>.delayed(const Duration(seconds: 3));
      d.wire
        ..dateShift = Duration.zero
        ..failOtherPosts = false;
      final took = await until(
        () => b.got.contains('two'),
        most: const Duration(seconds: 20),
      );
      expect(
        took,
        isNotNull,
        reason: 'unsent ${d.client!.unsent(c.id).length}; ${told(d)}',
      );
    });
  });

  group('the wake-up connection', () {
    test('W1 his phone walks from Wi-Fi to the mobile network: the open '
        'connection is dead and nobody says so; new ones work. Dana writes. '
        'DECISIONS.md D13: "the app\'s own kept-open connection" is what '
        'wakes an Android phone. rfc6455.txt section 5.5.2, read: a Ping '
        'serves "to verify that the remote endpoint is still responsive". '
        'He has the message within 90 s, his phone looking at its Device '
        'every second (an hour in the app)', () async {
      final router = await Router.start(server.base.port);
      addTearDown(router.stop);
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone', base: router.base, retry: quick)
        ..deviceCheck = const Duration(seconds: 1);
      final dana = await d.start();
      final bob = await b.start();
      await bob.listen();
      final c = await dana.open(b.name);
      await dana.send(c, 'one');
      expect(
        await until(() => b.got.contains('one')),
        isNotNull,
        reason: 'the harness: woken through the router',
      );
      // Nothing of his phone's under way: a request cut off is tried again,
      // and that would bring the message with no wake-up.
      await Future<void>.delayed(const Duration(seconds: 3));
      await settle(bob);
      router.forget();
      await dana.send(c, 'two');
      final took = await until(
        () => b.got.contains('two'),
        most: const Duration(seconds: 90),
      );
      // The control: nothing but the wake-up was missing.
      await bob.collect();
      expect(b.got, ['one', 'two'], reason: 'the harness');
      expect(took, isNotNull, reason: 'bob: ${told(b)}');
    });
  });

  group('the sign-in', () {
    test('R1 he is signed out at the main server while his app is open and '
        'quiet; the hourly look (1 s here) is what asks. Client._refused: '
        '"no more retries, since none can succeed ... Reported once as '
        'sign-in-refused": the app is told, and the asking stops', () async {
      final b = phone('bob-phone', retry: quick)
        ..signIn = true
        ..deviceCheck = const Duration(seconds: 1);
      final bob = await b.start();
      await bob.listen();
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      b.refused = true;
      await Future<void>.delayed(const Duration(seconds: 4));
      final asked = b.asked;
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(
        [bob.signInRefused, b.count('sign-in-refused'), b.asked - asked],
        [true, 1, 0],
        reason: told(b),
      );
    });
  });

  group('the outbox', () {
    test('O1 with no link she wrote a message the server will not take (longer '
        'than the largest body it accepts, 413) and then a short one. The '
        'link is back. The plan: "the phone sends what waits again on its '
        'own": Bob has the short one within 20 s', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      final dana = d.client!;
      await b.client!.listen();
      d.wire.failAll = true;
      await outcome(() => dana.send(c, 'x' * (17 * 1024 * 1024)));
      await outcome(() => dana.send(c, 'short'));
      d.wire.failAll = false;
      final took = await until(
        () => b.got.contains('short'),
        most: const Duration(seconds: 20),
      );
      final said = told(d);
      expect(
        took,
        isNotNull,
        reason: said.length > 3000 ? said.substring(said.length - 3000) : said,
      );
    });

    test('O2 twelve people she wrote to have left (their Devices removed) and '
        'Bob has not. Each request takes 30 ms. The plan (forty-third, 3): '
        '"each wait twice the last up to 32 times collectRetry" (200 ms '
        'here): after 20 s the tries have thinned out, and a message to Bob '
        'goes within 5 s', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      final dana = d.client!;
      await b.client!.listen();
      final gone = <Conversation>[];
      for (var i = 0; i < 12; i++) {
        final p = phone('left$i-phone');
        await p.start();
        gone.add(await dana.open(p.name));
        await p.client!.collect();
        final id = p.client!.device;
        await end([p]);
        await removeDevice(server.base, id);
      }
      await finish(dana, times: 1);
      d.wire.gate = (_, _) =>
          Future<void>.delayed(const Duration(milliseconds: 30));
      for (final g in gone) {
        await outcome(() => dana.send(g, 'gone'));
      }
      await Future<void>.delayed(const Duration(seconds: 20));
      d.wire.requests = 0;
      await Future<void>.delayed(const Duration(seconds: 10));
      final ten = d.wire.requests;
      await outcome(() => dana.send(c, 'here'));
      final took = await until(
        () => b.got.contains('here'),
        most: const Duration(seconds: 5),
      );
      // ignore: avoid_print
      print('O2: $ten requests in 10 s, Bob after $took');
      // 12 chats, one try each 6.4 s, some 4 requests a try: about 75.
      expect(ten, lessThan(200));
      expect(took, isNotNull);
      final w = Stopwatch()..start();
      await dana.close();
      expect(w.elapsed, lessThan(const Duration(seconds: 10)));
      d.wire.requests = 0;
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(d.wire.requests, 0);
    }, timeout: long);
  });

  group('names', () {
    test('N1 names no person types and a copy and paste gives: each phone is '
        'one Device after two starts, found by its name, sent its own '
        'message', () async {
      final names = [
        'b64.R3JhY2Ug',
        'Grace ',
        'b64.',
        'b64.Grace',
        'B64.Grace',
        'Grace\nNambi',
        'Grace\tNambi',
        'Grace  Nambi',
        'Grace Nambi',
        'grace nambi',
        'Grace\u00a0Nambi',
        'Grace\u200b',
        'Grace',
        'Jos\u00e9',
        'Jose\u0301',
        'ward %2C 3',
        'a&b=c#d?e',
        'x;y:z/"\'<>',
        '\u{1F469}\u200d\u2695\ufe0f',
        'n' * 120,
      ];
      final d = phone('dana-phone');
      await d.start();
      final bad = <String>[];
      final ids = <String>{};
      for (final (i, n) in names.indexed) {
        final shown = jsonEncode(n.length > 40 ? n.substring(0, 40) : n);
        final p = phone(n);
        final r = await outcome(() async {
          await p.start();
          final id = p.client!.device;
          ids.add(id);
          await p.restart();
          if (p.client!.device != id) {
            bad.add('$shown: another Device after a restart');
          }
          final c = await d.client!.open(n);
          await p.client!.collect();
          await d.client!.send(c, 'to $i');
          await finish(p.client!, times: 1);
          return 'ok';
        });
        if (r != 'ok' || p.got.join() != 'to $i' || p.told.isNotEmpty) {
          bad.add('$shown: $r, got ${p.got}, rows ${p.told}');
        }
      }
      if (ids.length != names.length) {
        bad.add('${names.length} names, ${ids.length} Devices');
      }
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);
  });
}
