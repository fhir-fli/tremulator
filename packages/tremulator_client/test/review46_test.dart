// Forty-sixth fresh review of F01 step 3 (2026-12-31, against 7bf40d4e): new
// tests against what the forty-fifth review's fixes changed (the stock of key
// packages counted and renewed, a message given up on that comes back with
// its tick, copies taken back from the server, messages too large, the
// pinged wake-up connection) and a few parts no recent review had reached.
// The harness classes are review 37's and 45's, imported; the helpers other
// reviews' main() keep to themselves are repeated here.
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
// The wrappers forward every member but a few to the real store.
// ignore: deprecated_member_use
import 'dart:mirrors';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/file_vault.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'review37_test.dart' hide main;
import 'review45_test.dart' hide main;

/// A history one call of which a test can hold before it does its work.
class SlowHistory extends FaultyHistory {
  // The names are the parent's private ones, which no subclass can use.
  // ignore: matching_super_parameters
  SlowHistory(super.inner, super.f, this.before);
  final Future<void>? Function(String call) before;

  @override
  Future<void> dropQueued(int row, Uint8List id) async {
    await before('dropQueued');
    await (super.noSuchMethod(
          Invocation.method(#dropQueued, <Object?>[row, id]),
        )
        as Future<void>);
  }
}

/// Key packages made while the phone's clock was wrong: outside their
/// lifetime by everybody else's. openmls reads the system clock, which a
/// test cannot move, so they are made good for 1 s ([ShortKeys]), and
/// noted in the store as KeyStore.makeKeyPackage notes its own, by the
/// clock the store was given.
class WrongClockKeys extends ShortKeys {
  WrongClockKeys(super.inner, super.f, super.lifetime) : _store = inner;
  final KeyStore _store;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final dynamic r = super.noSuchMethod(invocation);
    if (invocation.memberName != #makeKeyPackage || lifetime() == null) {
      return r;
    }
    return (r as Future<Uint8List>).then((kp) {
      Object? call(Symbol name, Uint8List given) {
        for (final l in currentMirrorSystem().libraries.values) {
          if (l.declarations[name] is MethodMirror) {
            return l.invoke(name, [given]).reflectee;
          }
        }
        return null;
      }

      final store = reflect(_store);
      final lib = store.type.owner! as LibraryMirror;
      final bare = call(#unwrapKeyPackage, kp)! as Uint8List;
      store.getField(MirrorSystem.getSymbol('_ages', lib)).invoke(
        #notePackage,
        [call(#leafKeyOfPackage, bare), _store.now()],
      );
      return kp;
    });
  }
}

/// Key hardware that takes its time.
class SlowVault extends FileKeyVault {
  SlowVault(super.folder);
  Duration sealTakes = Duration.zero;

  @override
  Future<Uint8List> seal(String name, Uint8List plain) async {
    await Future<void>.delayed(sealTakes);
    return super.seal(name, plain);
  }
}

/// A [VPhone] whose own clock and history a test can also change.
class WPhone extends VPhone {
  WPhone(super.name, super.dir, super.base);

  /// How far this phone's own clock is off.
  Duration clockOff = Duration.zero;
  Future<void>? Function(String call)? beforeHistory;
  final List<(String, int)> ticked = [];

  @override
  // The parent's is replaced whole, before anything reads it.
  // ignore: overridden_fields
  late final SlowVault vault = SlowVault('${dir.path}/vault');

  @override
  Future<Client> start({Duration limit = const Duration(days: 10)}) async {
    faults = Faults();
    wire = TestWire(faults, posted);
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
    final c = client = await Client.start(
      keys: WrongClockKeys(realKeys, faults, () => packagesLast),
      history: SlowHistory(realHistory, faults, (c) => beforeHistory?.call(c)),
      mailbox: Mailbox(
        base: base,
        client: wire,
        uptime: uptime,
        phoneClock: () => DateTime.now().toUtc().add(clockOff),
      ),
      report: log.add,
      collectRetry: retry,
      inviteWait: inviteWait ?? const Duration(seconds: 10),
      bootCount: () => 3,
      limit: limit,
      deviceCheck: deviceCheck,
    );
    c.incoming.listen((m) => got.add(m.text));
    c.unreadable.listen((m) => told.add(m.unreadable));
    c.ticks.listen((t) => ticked.add((conversationKey(t.messageId), t.status)));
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
    tmp = Directory.systemTemp.createTempSync('review46');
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
  WPhone phone(String name, {Uri? base, Duration retry = quiet}) {
    final p = WPhone(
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

  Future<(WPhone, WPhone, Conversation)> pair({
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

  /// A Communication put on the server by somebody else, in [p]'s name.
  Future<http.Response> plant(Phone p, Object? payload) => http.post(
    p.base.resolve('Communication'),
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
      'sender': {'reference': 'Device/${p.client!.device}'},
      'payload': ?payload,
    }),
  );

  /// Dana's 'two' is taken by the server, its answer lost; Bob has read it
  /// and holds his ticks back; Dana has given it up. Returns what lets his
  /// ticks go.
  Future<Uint8List> givenUpAfterAll(
    WPhone d,
    WPhone b,
    Conversation c, {
    bool seen = false,
  }) async {
    final dana = d.client!;
    d.wire
      ..loseNextPostAnswer = true
      ..failPostsAfterLoss = true;
    await outcome(() => dana.send(c, 'two'));
    b.wire.failOtherPosts = true;
    await b.client!.collect();
    await settle(b.client!);
    expect(b.got.last, 'two', reason: 'the harness');
    final u = dana.unsent(c.id).single;
    if (seen) {
      await b.client!.markSeen(b.realKeys.conversations().single, [u.id]);
    }
    // False while the timer's own try of it is under way.
    Object gave = false;
    for (var i = 0; i < 50 && gave == false; i++) {
      gave = await outcome(() => dana.discard(u));
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(gave, true, reason: told(d));
    d.wire.failPosts = false;
    b.wire.failOtherPosts = false;
    return u.id;
  }

  group('the stock of key packages', () {
    for (final later in [false, true]) {
      test(
        'K1${later ? 'b' : ''} two people start chats with him, and '
        'while his phone makes the two that are missing (a slow link) three '
        'more do; their invitations come in meanwhile. The plan '
        '(forty-fourth, 1): "Topped up after a chat is joined". '
        '${later ? 'One of them then writes to him' : 'Half a minute of quiet'}'
        ', no hourly look yet: five wait again',
        () async {
          final b = phone('bob-phone', retry: quick);
          await b.start();
          await b.client!.listen();
          final five = [
            for (var i = 0; i < 5; i++) phone('p$i-phone', retry: quick),
          ];
          for (final p in five) {
            await p.start();
          }
          final hold = Completer<void>();
          var holding = 0;
          b.wire.gate = (what, code) async {
            if (code == Label.keyPackage.code && !hold.isCompleted) {
              holding++;
              await hold.future;
            }
          };
          for (final p in five.take(2)) {
            await p.client!.open(b.name);
          }
          expect(await until(() => holding > 0), isNotNull, reason: told(b));
          for (final p in five.skip(2)) {
            await p.client!.open(b.name);
          }
          expect(
            await until(() => b.realKeys.conversations().length == 5),
            isNotNull,
            reason: 'the harness: ${told(b)}',
          );
          await Future<void>.delayed(const Duration(seconds: 1));
          hold.complete();
          if (later) {
            await Future<void>.delayed(const Duration(seconds: 1));
            await five.first.client!.send(
              five.first.realKeys.conversations().single,
              'hello',
            );
            expect(await until(() => b.got.contains('hello')), isNotNull);
          }
          var held = 0;
          final w = Stopwatch()..start();
          while (held < 5 && w.elapsed < const Duration(seconds: 30)) {
            await Future<void>.delayed(const Duration(seconds: 1));
            held = await b.client!.mailbox.keyPackagesHeld();
          }
          expect(held, 5, reason: told(b));
        },
        timeout: long,
      );
    }

    for (final days in [100, -100]) {
      test('K2 his phone was started once with its clock $days days off; it '
          'is right again, and his app is started again and is open. '
          'rfc9420.txt section 7.3: the time must be "within the range of '
          'the lifetime field"; the plan (forty-fifth, 3): the stock is '
          'counted and what is no use replaced. She taps Start chat once '
          'and has the chat', () async {
        final b = phone('bob-phone')
          ..deviceCheck = const Duration(seconds: 1)
          ..clockOff = Duration(days: days)
          ..packagesLast = const Duration(seconds: 1);
        await b.start();
        await Future<void>.delayed(const Duration(seconds: 3));
        b
          ..clockOff = Duration.zero
          ..packagesLast = null;
        await b.restart();
        await b.client!.listen();
        // Three hourly looks.
        await Future<void>.delayed(const Duration(milliseconds: 3500));
        final a = phone('alice-phone');
        await a.start();
        final gave = [
          for (var i = 0; i < 6; i++)
            await outcome(() => a.client!.open(b.name)),
        ];
        expect(
          gave.first,
          isA<Conversation>(),
          reason: [for (final g in gave) '$g'].join('\n'),
        );
      });
    }

    for (final MapEntry(:key, :value) in <String, Object?>{
      'no payload': null,
      'an empty payload': [
        {
          'contentAttachment': {'contentType': 'message/mls'},
        },
      ],
      'bytes that are no key package': [
        {
          'contentAttachment': {
            'contentType': 'message/mls',
            'data': base64.encode([0, 1, 0, 5, 9, 9]),
          },
        },
      ],
      'data that is not base64': [
        {
          'contentAttachment': {'contentType': 'message/mls', 'data': '%%%'},
        },
      ],
      'base64 a character short': [
        {
          'contentAttachment': {'contentType': 'message/mls', 'data': 'AAE'},
        },
      ],
      'text in place of an attachment': [
        {'contentString': 'hello'},
      ],
    }.entries) {
      test('K3 somebody has put a key package on the server in his name with '
          '$key. Client._topUp: those "not of this key store, are taken '
          'away": after his next start his phone is registered, he can '
          'write, and somebody new can write to him', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final r = await plant(b, value);
        if (r.statusCode != 201) {
          markTestSkipped('the server refuses it: ${r.statusCode}');
          return;
        }
        await b.restart();
        await finish(b.client!, times: 2);
        final wrote = await outcome(
          () => b.client!.send(b.realKeys.conversations().single, 'back'),
        );
        await finish(d.client!, times: 2);
        final a = phone('alice-phone', retry: quick);
        await a.start();
        final opened = await outcome(() => a.client!.open(b.name));
        expect(
          [b.client!.registered, wrote is Uint8List, d.got, opened is! Error],
          [
            true,
            true,
            ['back'],
            true,
          ],
          reason: '$wrote, $opened\n${told(b)}',
        );
        expect(opened, isA<Conversation>(), reason: told(b));
        expect(c.id, isNotEmpty);
      });
    }

    for (final MapEntry(:key, :value) in {
      'each request fails once': wireFault(loseAnswer: false),
      'each answer is lost': wireFault(loseAnswer: true),
      'killed at each request': wireFault(loseAnswer: false, kill: true),
      'killed at each answer': wireFault(loseAnswer: true, kill: true),
      'each store call fails once': storeFault(isStoreCall),
      'killed at each store call': storeFault(isStoreCall, kill: true),
    }.entries) {
      test('K4 ($key) at the start that renews two key packages of his five '
          '(not of his key store). Client._topUp: "one can be taken all '
          'along"; after the next start or look five wait, all good, and '
          'she has the chat at the first tap', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final b = phone('bob-phone', base: s.base, retry: quick);
          await b.start();
          final box = b.client!.mailbox;
          for (final e in (await box.ownKeyPackages()).take(2)) {
            await box.acknowledge(e.id);
          }
          for (var i = 0; i < 2; i++) {
            await plant(b, [
              {
                'contentAttachment': {
                  'contentType': 'message/mls',
                  'data': base64.encode([0, 1, 0, 5, i, 9]),
                },
              },
            ]);
          }
          await b.restart();
          // The start ran with nothing failing; take it back and do it
          // again under the fault, by the look after a Device gone.
          for (final e in (await b.client!.mailbox.ownKeyPackages()).take(
            2,
          )) {
            await b.client!.mailbox.acknowledge(e.id);
          }
          await http.delete(s.base.resolve('Device/${b.client!.device}'));
          final f = await value(b, at, () async {
            await b.client!.collect();
            await b.client!.lookSettled;
            await b.client!.collect();
            await b.client!.lookSettled;
          });
          final wasDead = b.faults.dead;
          if (wasDead) {
            await b.restart();
          }
          await finish(b.client!, times: 2);
          await until(() => b.client!.registered);
          final held = await b.client!.mailbox.ownKeyPackages();
          var good = 0;
          for (final p in held) {
            if (await b.realKeys.packageFresh(p.bytes)) {
              good++;
            }
          }
          final a = phone('alice-phone', base: s.base, retry: quick);
          await a.start();
          final gave = await outcome(() => a.client!.open(b.name));
          if (good < 5 || good != held.length || gave is! Conversation) {
            bad.add(
              'at $at (${f.hit}; threw ${f.threw}): ${held.length} held, '
              '$good good, alice $gave\n  ${told(b)}',
            );
          }
          await end([a, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('K4 $key: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    test('K5 an older version of the app left 230 of his key packages on the '
        'server, all of his key store and good: after a start he is '
        'registered, and she has the chat', () async {
      final b = phone('bob-phone', retry: quick);
      await b.start();
      await b.client!.mailbox.publishKeyPackages([
        for (var i = 0; i < 225; i++) await b.realKeys.makeKeyPackage(),
      ]);
      await b.restart();
      expect(await b.client!.mailbox.ownKeyPackages(), hasLength(230));
      final a = phone('alice-phone', retry: quick);
      await a.start();
      expect(await a.client!.open(b.name), isA<Conversation>());
    });
  });

  group('a message given up on that had gone', () {
    test('G1 he had it, and he has read it; his two ticks come after she gave '
        'up, in one report or two, and after a restart of her app. Ruled '
        '(the plan, forty-fifth, 7): "if a tick for it comes it is filed as '
        'sent". It is there once, read, in its place, and is not sent '
        'again', () async {
      for (final restart in [false, true]) {
        for (final two in [false, true]) {
          final s = await TestServer.start();
          servers.add(s);
          final (d, b, c) = await pair(base: s.base);
          // The server's time is known to a second (G1b).
          await Future<void>.delayed(const Duration(milliseconds: 2200));
          final id = await givenUpAfterAll(d, b, c, seen: !two);
          await Future<void>.delayed(const Duration(milliseconds: 2200));
          if (restart) {
            await d.restart();
          }
          final dana = d.client!;
          final after = await dana.send(
            d.realKeys.conversation(c.id),
            'three',
          );
          d.posted.clear();
          await finish(b.client!);
          await finish(dana);
          if (two) {
            await b.client!.markSeen(b.realKeys.conversations().single, [id]);
            await finish(b.client!);
            await finish(dana);
          }
          final why = 'restart $restart, two $two: ${told(d)}';
          expect(
            [
              for (final m in dana.messages(c.id)) (m.text, m.ticks.values),
            ].map((e) => '$e'),
            ['(three, (1))', '(two, (2))', '(one, (1))'],
            reason: why,
          );
          expect(conversationKey(after), isNot(conversationKey(id)));
          expect(dana.unsent(c.id), isEmpty, reason: why);
          expect(
            [
              for (final t in d.ticked)
                if (t.$1 == conversationKey(id)) t.$2,
            ],
            two ? [1, 2] : anyOf(equals([2]), equals([1, 2])),
            reason: why,
          );
          expect(d.posted, isNot(contains('message')), reason: why);
          expect(b.got, ['one', 'two', 'three'], reason: why);
          await end([d, b]);
        }
      }
    });

    test('G1b the same, her message written a moment after the one before it: '
        'it is back where it was written, after it', () async {
      final (d, b, c) = await pair();
      // Late in a second: the server's Date is cut to whole seconds.
      final now = DateTime.now().millisecond;
      await Future<void>.delayed(Duration(milliseconds: (1700 - now) % 1000));
      await d.client!.send(c, 'next');
      await givenUpAfterAll(d, b, c);
      await finish(b.client!);
      await finish(d.client!);
      expect(
        [for (final m in d.client!.messages(c.id)) m.text],
        ['two', 'next', 'one'],
        reason: [
          for (final m in d.client!.messages(c.id)) '${m.text} ${m.time}',
        ].join(', '),
      );
    });

    for (final MapEntry(:key, :value) in {
      'each request fails once': wireFault(loseAnswer: false),
      'killed at each answer': wireFault(loseAnswer: true, kill: true),
      'each store call fails once': storeFault(isStoreCall),
      'killed at each store call': storeFault(isStoreCall, kill: true),
      'each history call fails after its work': historyFailsAfterWriting(),
      'killed after each history call': historyDiesAfterWriting(),
    }.entries) {
      test('G2 ($key) as the collect brings the ticks for a message she gave '
          'up on. Ruled, as G1: after the next tries it is there once, '
          'read, nothing is unsent, and Bob has it once', () async {
        final bad = <String>[];
        final n = await eachStep((at, s) async {
          final (d, b, c) = await pair(base: s.base, retry: quick);
          final id = await givenUpAfterAll(d, b, c, seen: true);
          await finish(b.client!, times: 2);
          final f = await value(d, at, () async {
            await d.client!.collect();
            await d.client!.purgesSettled;
          });
          await Future<void>.delayed(const Duration(milliseconds: 300));
          if (d.faults.dead) {
            await d.restart();
          }
          final dana = d.client!;
          await finish(dana);
          await finish(b.client!, times: 2);
          final hers = [
            for (final m in dana.messages(c.id))
              if (m.text == 'two') '${m.ticks}',
          ];
          await d.restart();
          await finish(d.client!, times: 1);
          final later = [
            for (final m in d.client!.messages(c.id))
              if (m.text == 'two') '${m.ticks}',
          ];
          final left = d.client!.unsent(c.id).length;
          final events = [
            for (final t in d.ticked)
              if (t.$1 == conversationKey(id)) t.$2,
          ];
          if (hers.join() != '{bob-phone: 2}' ||
              later.join() != '{bob-phone: 2}' ||
              left != 0 ||
              b.got.where((t) => t == 'two').length != 1 ||
              (events.isEmpty && !key.contains('kill')) ||
              events.where((e) => e == 2).length > 1 ||
              d.told.isNotEmpty) {
            bad.add(
              'at $at (${f.hit}; threw ${f.threw}): hers $hers, then $later, '
              'unsent $left, Bob ${b.got}, ticks $events, rows ${d.told}\n'
              '    ${told(d)}',
            );
          }
          await end([d, b]);
          return f.seen;
        });
        // ignore: avoid_print
        print('G2 $key: $n steps, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }

    test("G3 his tick arrives while her phone's store is removing the message "
        '(held 1 s here). Ruled, as G1: he has read it, so it is there, as '
        'sent', () async {
      final (d, b, c) = await pair();
      final dana = d.client!;
      d.wire
        ..loseNextPostAnswer = true
        ..failPostsAfterLoss = true;
      await outcome(() => dana.send(c, 'two'));
      b.wire.failOtherPosts = true;
      await b.client!.collect();
      await settle(b.client!);
      d.beforeHistory = (_) async {
        d.beforeHistory = null;
        b.wire.failOtherPosts = false;
        await finish(b.client!, times: 1);
        await dana.collect().timeout(
          const Duration(seconds: 3),
          onTimeout: () => 0,
        );
      };
      final gave = await outcome(
        () => dana.discard(dana.unsent(c.id).single),
      );
      await finish(b.client!);
      await finish(dana);
      expect(
        [
          for (final m in dana.messages(c.id))
            if (m.text == 'two') '${m.ticks}',
        ],
        ['{bob-phone: 1}'],
        reason: 'gave $gave, Bob ${b.got}\n${told(d)}',
      );
    });

    test('G3b the same, the removal waiting its turn in her store behind an '
        'hour key being sealed (2 s here, by the key hardware) as his '
        'tick is read', () async {
      final (d, b, c) = await pair();
      final dana = d.client!;
      d.wire
        ..loseNextPostAnswer = true
        ..failPostsAfterLoss = true;
      await outcome(() => dana.send(c, 'two'));
      b.wire.failOtherPosts = true;
      await b.client!.collect();
      await settle(b.client!);
      Future<void>? other;
      Future<void>? collecting;
      d.beforeHistory = (_) async {
        d.beforeHistory = null;
        b.wire.failOtherPosts = false;
        await finish(b.client!, times: 1);
        d.vault.sealTakes = const Duration(seconds: 2);
        other = d.realHistory.mark(
          MarkKind.blob,
          Uint8List(32),
          DateTime.now().toUtc().add(const Duration(days: 300)),
        );
        // After the removal is queued, in the time the key takes.
        collecting = Future<void>.delayed(
          const Duration(milliseconds: 100),
          () async => dana.collect(),
        );
      };
      final gave = await outcome(
        () => dana.discard(dana.unsent(c.id).single),
      );
      d.vault.sealTakes = Duration.zero;
      await other;
      await collecting;
      await finish(b.client!);
      await finish(dana);
      expect(
        [
          for (final m in dana.messages(c.id))
            if (m.text == 'two') '${m.ticks}',
        ],
        ['{bob-phone: 1}'],
        reason: 'gave $gave, Bob ${b.got}\n${told(d)}',
      );
    });

    test('G4 his phone has the list with her message in it, and she gives up '
        'on it: the copy is taken back as he reads it. Ruled, as G1: Bob '
        'has it once, and it comes back to her, as sent', () async {
      final (d, b, c) = await pair();
      final dana = d.client!;
      d.wire
        ..loseNextPostAnswer = true
        ..failPostsAfterLoss = true;
      await outcome(() => dana.send(c, 'two'));
      final go = b.wire.holdNextCollectAnswer();
      final reading = b.client!.collect();
      await until(() => b.wire.collectAnswersHeld > 0);
      final gave = await outcome(
        () => dana.discard(dana.unsent(c.id).single),
      );
      go();
      await reading;
      await finish(b.client!);
      d.wire.failPosts = false;
      await finish(dana);
      expect(gave, true);
      expect(b.got, ['one', 'two']);
      expect(
        [
          for (final m in dana.messages(c.id))
            if (m.text == 'two') '${m.ticks}',
        ],
        ['{bob-phone: 1}'],
        reason: told(d),
      );
    });

    test('G5 the server hangs 7 s as she gives up on a message, and her store '
        'then fails to remove it: she is told so, and it is sent again on '
        'its own. Client._fileSent: "the server has the message": Bob has '
        'every message her phone shows as sent', () async {
      final (d, b, c) = await pair(retry: quick);
      final dana = d.client!;
      d.wire.failAll = true;
      await outcome(() => dana.send(c, 'two'));
      d.wire.failAll = false;
      final u = dana.unsent(c.id).single;
      var held = false;
      d.wire.gate = (what, _) async {
        if (what == 'GET Communication' && !held) {
          held = true;
          await Future<void>.delayed(const Duration(seconds: 7));
        }
      };
      d.faults.on = (call, _) {
        if (call == 'h:dropQueued') {
          d.faults.on = null;
          throw const KeysError('the store failed once');
        }
      };
      final gave = await outcome(() => dana.discard(u));
      expect(held, isTrue, reason: 'the harness');
      await until(() => dana.unsent(c.id).isEmpty);
      await Future<void>.delayed(const Duration(seconds: 4));
      await finish(b.client!);
      await finish(dana);
      final hers = dana.messages(c.id).where((m) => m.text == 'two').length;
      expect(
        [hers, b.got.where((t) => t == 'two').length],
        [1, 1],
        reason: 'gave $gave\n${told(d)}',
      );
    });

    test('G6 thirty rounds: she writes, the answer is lost or the post fails, '
        'she gives up at once or later, his ticks are late or not: her '
        'phone shows exactly what Bob has, and he has nothing '
        'twice', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      var dana = d.client!;
      for (var i = 0; i < 30; i++) {
        final lost = i.isEven;
        if (lost) {
          d.wire
            ..loseNextPostAnswer = true
            ..failPostsAfterLoss = true;
        } else {
          d.wire.failPosts = true;
        }
        await outcome(() => dana.send(c, 'm$i'));
        if (i % 3 == 0) {
          b.wire.failOtherPosts = i.isEven;
          await finish(b.client!, times: 1);
        }
        if (i % 4 != 3) {
          final u = dana.unsent(c.id).where((u) => u.text == 'm$i');
          if (u.isNotEmpty) {
            await outcome(() => dana.discard(u.single));
          }
        }
        d.wire.failPosts = false;
        b.wire.failOtherPosts = false;
        if (i % 7 == 6) {
          await d.restart();
          dana = d.client!;
        }
      }
      await until(() => dana.unsent(c.id).isEmpty);
      for (var i = 0; i < 2; i++) {
        await finish(b.client!);
        await finish(dana);
      }
      final hers = [
        for (final m in dana.messages(c.id, limit: 200)) m.text,
      ]..sort();
      expect(hers, [...b.got]..sort(), reason: told(d));
      expect(b.got.toSet(), hasLength(b.got.length));
      expect(d.told, isEmpty);
      expect(b.told, isEmpty);
    }, timeout: long);

    test('G7 she gives up on a message the server will not take for its size '
        '(17 MB of text). It cannot have arrived (rfc9110 section 15.5.14, '
        '413), so nothing of it need be kept; what she writes next goes as '
        'fast as before', () async {
      final (d, b, c) = await pair();
      final dana = d.client!;
      Future<Duration> time() async {
        final w = Stopwatch()..start();
        for (var i = 0; i < 5; i++) {
          await dana.send(c, 'short $i');
        }
        return w.elapsed;
      }

      await time();
      final before = await time();
      await outcome(() => dana.send(c, 'x' * (17 * 1024 * 1024)));
      await dana.resendOutbox();
      final waiting = await time();
      final gave = await outcome(
        () => dana.discard(dana.unsent(c.id).single),
      );
      final after = await time();
      final kept = d.realHistory.outboxState('client-state')!.length;
      // ignore: avoid_print
      print(
        'G7: gave $gave; $before before, $waiting while it '
        'waits, $after after; state $kept B',
      );
      expect(after, lessThan(before * 5 + const Duration(seconds: 1)));
      expect(b.got, ['one']);
    }, timeout: long);
  });

  group('given up, and the limit', () {
    test('E1 she gave up on a message that had gone; it is older than the '
        'limit (6 s here) when his tick comes. SPEC.md: "deleted 10 days '
        'after sending": it does not come back, and nothing of it is left '
        'in the state of her phone', () async {
      const limit = Duration(seconds: 6);
      final (d, b, c) = await pair(limit: limit);
      await givenUpAfterAll(d, b, c);
      bool keptAside() => utf8
          .decode(d.realHistory.outboxState('client-state')!)
          .contains('"record"');
      expect(keptAside(), isTrue, reason: 'the harness');
      await Future<void>.delayed(limit + const Duration(seconds: 2));
      await finish(d.client!, times: 1);
      expect(keptAside(), isFalse);
      await finish(b.client!);
      await finish(d.client!);
      expect(
        d.client!.messages(c.id).where((m) => m.text == 'two'),
        isEmpty,
        reason: told(d),
      );
      expect(d.client!.unsent(c.id), isEmpty);
    });

    for (final faulty in [false, true]) {
      test('E2 random${faulty ? ', a store call failing now and then' : ''}: '
          'she writes, loses answers, gives up, restarts; he reads late. In '
          'the end her phone shows as sent exactly what he has, nothing '
          'waits, nothing came twice and no row was made', () async {
        final bad = <String>[];
        var next = 0;
        Future<void> round(int seed) async {
          final r = Random(seed);
          final s = await TestServer.start();
          servers.add(s);
          final (d, b, c) = await pair(base: s.base, retry: quick);
          final steps = <String>[];
          for (var i = 0; i < 25; i++) {
            final dana = d.client!;
            if (faulty && r.nextInt(3) == 0) {
              var left = r.nextInt(25);
              d.faults.on = (call, _) {
                if (isStoreCall(call) && left-- == 0) {
                  steps.add('fault $call');
                  throw KeysError('the store failed once at $call');
                }
              };
            }
            switch (r.nextInt(9)) {
              case 0 || 1 || 2:
                final how = r.nextInt(3);
                steps.add('send m$i ($how)');
                if (how == 0) {
                  d.wire
                    ..loseNextPostAnswer = true
                    ..failPostsAfterLoss = true;
                } else if (how == 1) {
                  d.wire.failPosts = true;
                }
                await outcome(() => dana.send(c, 'm$i'));
              case 3 || 4:
                final u = d.faults.on == null || !faulty
                    ? dana.unsent(c.id)
                    : <UnsentMessage>[];
                if (u.isNotEmpty) {
                  final one = u[r.nextInt(u.length)];
                  final g = await outcome(() => dana.discard(one));
                  steps.add('give up ${one.text}: $g');
                }
              case 5:
                steps.add('link back');
                d.wire
                  ..loseNextPostAnswer = false
                  ..failPosts = false;
              case 6:
                final late = r.nextBool();
                steps.add('bob reads, ticks ${late ? 'late' : 'go'}');
                b.wire.failOtherPosts = late;
                await outcome(b.client!.collect);
                await settle(b.client!);
              case 7:
                steps.add('dana collects');
                await outcome(dana.collect);
              case 8:
                steps.add('restart');
                d.faults.on = null;
                d.wire
                  ..loseNextPostAnswer = false
                  ..failPosts = false;
                await d.restart();
            }
            d.faults.on = null;
          }
          d.wire
            ..loseNextPostAnswer = false
            ..failPosts = false;
          b.wire.failOtherPosts = false;
          final dana = d.client!;
          await until(
            () => dana.unsent(c.id).isEmpty,
            most: const Duration(seconds: 15),
          );
          for (var i = 0; i < 2; i++) {
            await finish(b.client!);
            await finish(dana);
          }
          final hers = [
            for (final m in dana.messages(c.id, limit: 200)) m.text,
          ]..sort();
          final his = [...b.got]..sort();
          if ('$hers' != '$his' ||
              his.toSet().length != his.length ||
              dana.unsent(c.id).isNotEmpty ||
              d.told.isNotEmpty ||
              b.told.isNotEmpty) {
            bad.add(
              'seed $seed: hers $hers\n  his $his\n  unsent '
              '${dana.unsent(c.id).length}, rows ${d.told} ${b.told}\n  '
              '${steps.join('; ')}\n  ${told(d)}',
            );
          }
          await end([d, b]);
          await s.stop();
          servers.remove(s);
        }

        // The first alone: the library is loaded once.
        await round(next++);
        await Future.wait([
          for (var w = 0; w < 4; w++)
            () async {
              while (next < 40) {
                await round(next++);
              }
            }(),
        ]);
        // ignore: avoid_print
        print('E2 $faulty: 40 seeds, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      }, timeout: long);
    }
  });

  group('given up, beside other work', () {
    for (final what in ['message', 'tick', 'call setup']) {
      test('X ($what) Bob changes his key as hers is on its way, and the '
          'server has his change first. Added with the fix (the plan, '
          'forty-sixth, 8): he has it once, and no row is left', () async {
        final (d, b, c) = await pair(retry: quick, peerRetry: quick);
        final dana = d.client!;
        final bob = b.client!;
        final bobs = b.realKeys.conversation(c.id);
        final label = switch (what) {
          'message' => Label.message.code,
          'tick' => Label.status.code,
          _ => Label.call.code,
        };
        final there = Completer<void>();
        final go = Completer<void>();
        d.wire.gate = (_, code) async {
          if (code == label && !there.isCompleted) {
            there.complete();
            await go.future;
          }
        };
        late final Future<Object?> hers;
        switch (what) {
          case 'message':
            hers = outcome(() => dana.send(c, 'two'));
          case 'tick':
            await bob.send(bobs, 'from Bob');
            hers = outcome(dana.collect);
          default:
            hers = outcome(() => dana.sendCall(c, 'ring'));
        }
        await there.future;
        await bob.refreshKeys(bobs);
        go.complete();
        await hers;
        await finish(bob);
        await finish(dana);
        await finish(bob);
        switch (what) {
          case 'message':
            expect(b.got, ['one', 'two'], reason: told(b));
            expect(bob.messages(c.id).where((m) => m.unreadable > 0), isEmpty);
            expect(dana.unsent(c.id), isEmpty);
          case 'tick':
            expect(
              bob.messages(c.id).singleWhere((m) => m.text == 'from Bob').ticks,
              {'dana-phone': 1},
              reason: told(b),
            );
          default:
            expect(b.got, ['one', 'ring'], reason: told(b));
        }
        expect(
          d.events.where((e) => e == 'crossed-key-change'),
          hasLength(1),
          reason: 'the harness: ${told(d)}',
        );
      }, timeout: long);
    }

    test('E3 random: as E2, and he writes too, both change their keys, and '
        'either Device is removed from the server and made again. In the '
        'end each has what the other shows as sent, once, and no row is '
        'left', () async {
      // It said no row was made. One is, for the moment until the message a
      // key change got in front of comes again (the plan, forty-sixth, 8),
      // and is taken down then (U11, thirty-fourth).
      final bad = <String>[];
      var next = 0;
      Future<void> round(int seed) async {
        final r = Random(1000 + seed);
        final s = await TestServer.start();
        servers.add(s);
        final (d, b, c) = await pair(
          base: s.base,
          retry: quick,
          peerRetry: quick,
        );
        final steps = <String>[];
        for (var i = 0; i < 30; i++) {
          final p = r.nextBool() ? d : b;
          final cl = p.client!;
          final chat = p.realKeys.conversation(c.id);
          switch (r.nextInt(9)) {
            case 0 || 1 || 2:
              final how = r.nextInt(3);
              steps.add('${p.name} sends m$i ($how)');
              if (how == 0) {
                p.wire
                  ..loseNextPostAnswer = true
                  ..failPostsAfterLoss = true;
              } else if (how == 1) {
                p.wire.failPosts = true;
              }
              await outcome(() => cl.send(chat, 'm$i'));
            case 3 || 4:
              final u = cl.unsent(c.id);
              if (u.isNotEmpty) {
                final one = u[r.nextInt(u.length)];
                final g = await outcome(() => cl.discard(one));
                steps.add('${p.name} gives up ${one.text}: $g');
              }
            case 5:
              steps.add('${p.name} link back');
              p.wire
                ..loseNextPostAnswer = false
                ..failPosts = false;
            case 6:
              steps.add('${p.name} collects');
              await outcome(cl.collect);
            case 7:
              steps.add('${p.name} changes key');
              await outcome(() => cl.refreshKeys(chat));
            case 8:
              if (r.nextInt(3) == 0) {
                steps.add('${p.name} Device removed');
                await http.delete(s.base.resolve('Device/${cl.device}'));
              } else {
                steps.add('${p.name} restarts');
                await p.restart();
              }
          }
        }
        for (final p in [d, b]) {
          p.wire
            ..loseNextPostAnswer = false
            ..failPosts = false;
        }
        for (var i = 0; i < 4; i++) {
          await finish(d.client!, times: 2);
          await finish(b.client!, times: 2);
        }
        await until(
          () =>
              d.client!.unsent(c.id).isEmpty && b.client!.unsent(c.id).isEmpty,
          most: const Duration(seconds: 20),
        );
        for (var i = 0; i < 2; i++) {
          await finish(d.client!);
          await finish(b.client!);
        }
        for (final (p, q) in [(d, b), (b, d)]) {
          final sent = [
            for (final m in p.client!.messages(c.id, limit: 200))
              if (m.outgoing) m.text,
          ]..sort();
          final had = [...q.got]..sort();
          if ('$sent' != '$had' ||
              p.client!.unsent(c.id).isNotEmpty ||
              p.client!
                  .messages(c.id, limit: 200)
                  .any((m) => m.unreadable > 0)) {
            bad.add(
              'seed $seed: ${p.name} sent $sent\n  the other has $had\n  '
              'unsent ${p.client!.unsent(c.id).length}, rows ${p.told}\n  '
              '${steps.join('; ')}\n  ${told(p)}',
            );
          }
        }
        await end([d, b]);
        await s.stop();
        servers.remove(s);
      }

      // The first alone: the library is loaded once.
      await round(next++);
      await Future.wait([
        for (var w = 0; w < 4; w++)
          () async {
            while (next < 40) {
              await round(next++);
            }
          }(),
      ]);
      // ignore: avoid_print
      print('E3: 40 seeds, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);

    test('E4 she opens a chat and its invitation does not go; she writes, '
        'gives up on that, and writes again. With the link back Bob has the '
        'second only, and nothing he cannot read', () async {
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone');
      await d.start();
      await b.start();
      d.wire.failOtherPosts = true;
      final c = await d.client!.open(b.name);
      await outcome(() => d.client!.send(c, 'no'));
      Object gave = false;
      for (var i = 0; i < 50 && gave == false; i++) {
        gave = await outcome(
          () => d.client!.discard(d.client!.unsent(c.id).single),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(gave, true, reason: told(d));
      await outcome(() => d.client!.send(c, 'yes'));
      d.wire.failOtherPosts = false;
      await until(() => d.client!.unsent(c.id).isEmpty);
      await finish(b.client!);
      expect(
        [b.got, b.told],
        [
          ['yes'],
          isEmpty,
        ],
        reason: told(d),
      );
    });
  });

  group('a message and its limit', () {
    for (final ahead in [Duration.zero, const Duration(hours: 1)]) {
      test('Q1 she writes with no way to send as the server gives a time '
          '$ahead ahead; its time is then right, and the link is back after '
          'longer than a message is kept (6 s here). The plan, "Deleting": '
          'one older than the limit "is no longer resent by itself", its age '
          '"is never understated": Bob does not get it', () async {
        final (d, b, c) = await pair(
          retry: quick,
          peerRetry: quick,
          limit: const Duration(seconds: 6),
        );
        await b.client!.listen();
        d.wire
          ..dateShift = ahead
          ..failOtherPosts = true;
        await outcome(() => d.client!.collect());
        await outcome(() => d.client!.send(c, 'two'));
        d.wire.dateShift = Duration.zero;
        await Future<void>.delayed(const Duration(seconds: 10));
        expect(b.got, ['one'], reason: 'the harness');
        d.wire.failOtherPosts = false;
        await Future<void>.delayed(const Duration(seconds: 8));
        await finish(d.client!);
        await finish(b.client!);
        expect(b.got, ['one'], reason: told(d));
      });
    }
  });

  group('too large, and the look', () {
    test('T1 a message too large waits, shown not sent, and the app is '
        'started three times with short ones written between. The plan '
        '(forty-fifth, 14): "It stays, shown not sent, and they go"; '
        'Client._resendNow: "Tried once more after a restart"', () async {
      final (d, b, c) = await pair(retry: quick, peerRetry: quick);
      await outcome(() => d.client!.send(c, 'x' * (17 * 1024 * 1024)));
      await d.client!.resendOutbox();
      for (var i = 0; i < 3; i++) {
        d.log.clear();
        await d.restart();
        await outcome(() => d.client!.send(c, 'short $i'));
        await until(
          () => d.client!.unsent(c.id).length == 1,
          most: const Duration(seconds: 60),
        );
        await Future<void>.delayed(const Duration(seconds: 3));
        await finish(b.client!, times: 1);
        expect(d.count('resend-refused'), lessThan(2), reason: told(d));
        expect(d.client!.unsent(c.id), hasLength(1));
      }
      expect(b.got, ['one', 'short 0', 'short 1', 'short 2']);
    }, timeout: long);

    test('L1 every read of his own Device fails for 6 s (200 ms between '
        'tries at first), and he closes the app in the middle of it. '
        'Client._backOff: each wait twice the last; after close '
        'nothing is asked', () async {
      final b = phone('bob-phone', retry: quick);
      await b.start();
      await b.client!.listen();
      b.wire.failDeviceGets = true;
      await b.client!.collect();
      await Future<void>.delayed(const Duration(seconds: 6));
      final tries = b.count('look-failed');
      expect(tries, inInclusiveRange(3, 7), reason: told(b));
      await b.client!.close();
      b.wire.requests = 0;
      await Future<void>.delayed(const Duration(seconds: 8));
      expect(b.wire.requests, 0);
    });
  });

  group('the wake-up connection', () {
    test('W1 the connection is dead as she closes the app: close ends within '
        '15 s', () async {
      final router = await Router.start(server.base.port);
      addTearDown(router.stop);
      final b = phone('bob-phone', base: router.base, retry: quick);
      await b.start();
      await b.client!.listen();
      await Future<void>.delayed(const Duration(seconds: 1));
      router.forget();
      final w = Stopwatch()..start();
      await b.client!.close().timeout(
        const Duration(seconds: 60),
        onTimeout: () {},
      );
      expect(w.elapsed, lessThan(const Duration(seconds: 15)));
    });

    test('W2 the network changes three times, each time leaving the open '
        'connection dead. Client._listenNow: "Its Subscription is removed, '
        'or each drop left one on the server": one is left, and each '
        'message comes once', () async {
      final router = await Router.start(server.base.port);
      addTearDown(router.stop);
      final d = phone('dana-phone', retry: quick);
      final b = phone('bob-phone', base: router.base, retry: quick);
      final dana = await d.start();
      await b.start();
      await b.client!.listen();
      final c = await dana.open(b.name);
      for (var i = 0; i < 3; i++) {
        await Future<void>.delayed(const Duration(seconds: 2));
        router.forget();
        await dana.send(c, 'm$i');
        expect(
          await until(
            () => b.got.contains('m$i'),
            most: const Duration(seconds: 100),
          ),
          isNotNull,
          reason: told(b),
        );
      }
      await Future<void>.delayed(const Duration(seconds: 3));
      final r = await http.get(
        server.base.resolve('Subscription?_summary=count'),
      );
      expect((jsonDecode(r.body) as Map)['total'], 1, reason: told(b));
      expect(b.got, ['m0', 'm1', 'm2']);
    }, timeout: long);
  });

  group('the retry interval', () {
    for (final every in [
      const Duration(milliseconds: 3),
      const Duration(hours: 1),
    ]) {
      test('R1 collectRetry is $every. Both tap Start chat at once, she '
          'writes as one send fails, he answers, and the apps close: one '
          'chat, each message once, and at most a few requests a second '
          'once quiet', () async {
        final d = phone('dana-phone', retry: every);
        final b = phone('bob-phone', retry: every);
        await d.start();
        await b.start();
        await d.client!.listen();
        await b.client!.listen();
        final gave = await Future.wait([
          outcome(() => d.client!.open(b.name)),
          outcome(() => b.client!.open(d.name)),
        ]);
        expect(gave, everyElement(isA<Conversation>()), reason: '$gave');
        final c = gave.first as Conversation;
        expect(
          conversationKey((gave.last as Conversation).id),
          conversationKey(c.id),
        );
        d.wire.failRequestAt = d.wire.requests;
        await outcome(() => d.client!.send(c, 'hi'));
        d.wire.failRequestAt = null;
        await finish(d.client!);
        await until(() => b.got.isNotEmpty);
        await b.client!.send(gave.last as Conversation, 'yes');
        await until(() => d.got.isNotEmpty);
        await finish(b.client!);
        await finish(d.client!);
        expect(
          [d.got, b.got],
          [
            ['yes'],
            ['hi'],
          ],
        );
        d.wire.requests = 0;
        await Future<void>.delayed(const Duration(seconds: 3));
        expect(d.wire.requests, lessThan(10), reason: told(d));
      });
    }
  });
}
