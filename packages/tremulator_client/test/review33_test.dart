// Thirty-third fresh review of F01 step 3 (2026-12-28, against cbe68c8f).
// Attacks on the two changes of the last two commits (one open at a time
// per peer; a rejoin's intent kept before the stale conversation goes),
// then on the rest of the core. Each test says what it shows; the ones
// that fail at cbe68c8f are named in the review's report.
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
import 'package:tremulator_keys/file_vault.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'kept_test.dart' show Device;

/// One run of the app: where it dies, and what fails once without dying.
class Life {
  /// The named point at which the app dies (everything after it fails).
  String? dieAt;

  /// Named points that fail once as the store would, the app living on.
  final List<String> failOnce = [];

  /// Dies at this state save, counted from 1 since [saves] was last zeroed.
  int? dieAtSave;

  /// This state save fails once as the store would.
  int? failSave;
  int saves = 0;
  bool dead = false;
  final List<String> passed = [];

  /// Called at every point passed.
  void Function(String point)? onPoint;

  void point(String name) {
    if (dead) {
      throw const KeysError('dead');
    }
    passed.add(name);
    onPoint?.call(name);
    if (dieAt == name) {
      dead = true;
      throw KeysError('killed at $name');
    }
    if (failOnce.remove(name)) {
      throw KeysError('the store failed at $name');
    }
  }

  void alive() {
    if (dead) {
      throw const KeysError('dead');
    }
  }
}

final LibraryMirror _convLib =
    reflectClass(Conversation).owner! as LibraryMirror;
final LibraryMirror _keysLib = reflectClass(KeyStore).owner! as LibraryMirror;

dynamic _engineOf(Conversation c) => reflect(
  c,
).getField(MirrorSystem.getSymbol('_engine', _convLib)).reflectee;

dynamic _agesOf(KeyStore k) =>
    reflect(k).getField(MirrorSystem.getSymbol('_ages', _keysLib)).reflectee;

class _Conv implements Conversation {
  _Conv(this._inner, this._life);
  final Conversation _inner;
  final Life _life;

  @override
  Uint8List get id => _inner.id;

  @override
  Future<void> destroy() async {
    _life.point('destroy-before');
    if (_life.dieAt == 'destroy-mid' ||
        _life.failOnce.contains('destroy-mid')) {
      // openmls has deleted the group; the list of conversations still
      // names it (Conversation.destroy writes the two one after the other).
      // The engine's own call, reached by reflection: no seam for a test.
      // ignore: avoid_dynamic_calls
      await _engineOf(_inner).deleteGroup(groupIdBytes: _inner.id);
      _life.point('destroy-mid');
    }
    await _inner.destroy();
    _life.point('destroy-after');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    _life.alive();
    return reflect(_inner).delegate(invocation);
  }
}

class FailingKeys implements KeyStore {
  FailingKeys(this._inner, this._life);
  final KeyStore _inner;
  final Life _life;

  /// Every rejoin fails as the store would, for good.
  bool rejoinNever = false;
  int rejoins = 0;

  Conversation _w(Conversation c) => _Conv(c, _life);

  @override
  Future<Rejoined> rejoin(
    Snapshot snapshot, {
    required Uint8List id,
    required List<Uint8List> trusted,
  }) async {
    rejoins++;
    _life.point('rejoin-before');
    if (rejoinNever) {
      throw const KeysError('the key store refuses every rejoin');
    }
    if (_life.dieAt == 'rejoin-listed') {
      // Listed, not yet joined (KeyStore.rejoin notes it first).
      // ignore: avoid_dynamic_calls
      _agesOf(_inner).noteConversation(id);
      _life.point('rejoin-listed');
    }
    final r = await _inner.rejoin(snapshot, id: id, trusted: trusted);
    _life.point('rejoin-after');
    return Rejoined(conversation: _w(r.conversation), commit: r.commit);
  }

  @override
  List<Conversation> conversations() {
    _life.alive();
    return [for (final c in _inner.conversations()) _w(c)];
  }

  @override
  Conversation conversation(Uint8List id) {
    _life.alive();
    return _w(_inner.conversation(id));
  }

  @override
  Future<Conversation> start({Uint8List? id}) async {
    _life.alive();
    return _w(await _inner.start(id: id));
  }

  @override
  Future<Conversation> join(Uint8List welcome) async {
    _life.alive();
    return _w(await _inner.join(welcome));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    _life.alive();
    return reflect(_inner).delegate(invocation);
  }
}

class FailingHistory implements History {
  FailingHistory(this._inner, this._life);
  final History _inner;
  final Life _life;

  @override
  void setState(String key, Uint8List? value) {
    _life.alive();
    final n = ++_life.saves;
    if (_life.dieAtSave == n) {
      _life.dead = true;
      throw KeysError('killed at save $n');
    }
    if (_life.failSave == n) {
      throw KeysError('the store failed at save $n');
    }
    _inner.setState(key, value);
  }

  /// Outbox reads fail as the store would while this is set.
  bool outboxFailing = false;

  @override
  List<Queued> outbox() {
    if (_life.dead) {
      // A dead app reads nothing; an error here would be the harness's.
      return const [];
    }
    if (outboxFailing) {
      throw const KeysError('the store failed reading the outbox');
    }
    return _inner.outbox();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    _life.alive();
    return reflect(_inner).delegate(invocation);
  }
}

/// A [Wire] that dies with its app, and can die at a commit offer.
class LifeWire extends Wire {
  LifeWire(this._life);
  final Life _life;

  /// 'before': the app dies as the next commit offer leaves, the server
  /// never seeing it. 'after': the server takes it and the app dies before
  /// the answer.
  String? dieAtCommitPost;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_life.dead) {
      throw http.ClientException('dead', request.url);
    }
    final commitPost =
        request.method == 'POST' &&
        (request.headers['If-None-Exist'] ?? '').contains(commitSystem);
    if (commitPost && dieAtCommitPost == 'before') {
      _life.dead = true;
      throw http.ClientException('dead', request.url);
    }
    final r = await super.send(request);
    if (commitPost && dieAtCommitPost == 'after') {
      await r.stream.drain<void>();
      _life.dead = true;
      throw http.ClientException('dead', request.url);
    }
    if (_life.dead) {
      await r.stream.drain<void>();
      throw http.ClientException('dead', request.url);
    }
    return r;
  }
}

/// A phone whose app can be killed at a named point and started again on
/// the same files.
class Rig {
  Rig(this.name, this.dir, this.base);
  final String name;
  final Directory dir;
  final Uri base;
  final Uint8List storageKey = randomKey();
  late final Future<Identity> identity = Identity.create(name);
  late final FileKeyVault vault = FileKeyVault('${dir.path}/vault');
  final List<Map<String, Object?>> log = [];
  final List<String> got = [];
  final List<Tick> ticks = [];

  late Life life;
  late LifeWire wire;
  late KeyStore realKeys;
  late History realHistory;
  late FailingKeys keys;
  late FailingHistory hist;
  Client? client;

  Future<Client> start({
    Duration collectRetry = const Duration(seconds: 2),
  }) async {
    life = Life();
    wire = LifeWire(life);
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
    keys = FailingKeys(realKeys, life);
    hist = FailingHistory(realHistory, life);
    final c = client = await Client.start(
      keys: keys,
      history: hist,
      mailbox: Mailbox(base: base, client: wire),
      report: log.add,
      collectRetry: collectRetry,
    );
    c.incoming.listen((m) => got.add(m.text));
    c.ticks.listen(ticks.add);
    return c;
  }

  /// The app is gone (killed already, or killed now), its files closed.
  Future<void> kill() async {
    life.dead = true;
    try {
      await client!.close().timeout(const Duration(seconds: 10));
    } on Object {
      // Dead: nothing it does lands.
    }
    try {
      await realKeys.close();
    } on Object {
      // Closed already.
    }
    try {
      await realHistory.close();
    } on Object {
      // Closed already.
    }
  }

  Future<Client> restart({
    Duration collectRetry = const Duration(seconds: 2),
  }) async {
    await kill();
    return start(collectRetry: collectRetry);
  }

  List<Object?> get events => [for (final e in log) e['event']];

  /// The saved client state's 'rejoining' part.
  Map<String, Object?> get savedRejoining {
    final s = realHistory.state('client-state');
    if (s == null) {
      return const {};
    }
    final m = jsonDecode(utf8.decode(s)) as Map<String, Object?>;
    return (m['rejoining'] as Map<String, Object?>?) ?? const {};
  }
}

/// Makes [dana] need a rejoin at her next catch-up of [c]: her key change
/// reaches the server, its answer is lost, and her held copy goes.
Future<void> breakStep(Rig d, Client dana, Conversation c) async {
  d.wire.loseNextPostAnswer = true;
  await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
  await d.realKeys.conversation(c.id).discard();
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review33');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);
  Rig rig(String name) =>
      Rig(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  /// Dana and Bob in one conversation, one message each way read.
  Future<(Rig, Client, Device, Client, Conversation, List<String>)>
  pair() async {
    final d = rig('dana-phone');
    final b = device('bob-phone');
    final dana = await d.start();
    final bob = await b.start();
    final bobGot = <String>[];
    bob.incoming.listen((m) => bobGot.add(m.text));
    final c = await dana.open('bob-phone');
    await bob.collect();
    await dana.send(c, 'one');
    await bob.collect();
    await bob.send(bob.keys.conversations().single, 'zero');
    await dana.collect();
    await settle(dana);
    await settle(bob);
    expect(bobGot, ['one']);
    expect(d.got, ['zero']);
    return (d, dana, b, bob, c, bobGot);
  }

  /// Both phones read each other in [c] from here on, Dana first.
  Future<void> flows(
    Rig d,
    Client dana,
    Client bob,
    Conversation c,
    List<String> bobGot, {
    required String why,
  }) async {
    final danaGotBefore = d.got.length;
    await dana.collect();
    await dana.collect();
    expect(
      [
        for (final x in d.realKeys.conversations())
          if (conversationKey(x.id) == conversationKey(c.id)) 1,
      ],
      hasLength(1),
      reason: '$why\nthe key store holds the conversation\n${d.events}',
    );
    await dana.send(dana.keys.conversation(c.id), 'two');
    await bob.collect();
    expect(bobGot.last, 'two', reason: '$why\ndana ${d.events}');
    await bob.send(bob.keys.conversations().single, 'three');
    await dana.collect();
    expect(
      d.got.sublist(danaGotBefore).where((t) => t == 'three'),
      ['three'],
      reason: '$why\ndana ${d.events}',
    );
    await dana.purgesSettled;
    expect(d.savedRejoining, isEmpty, reason: '$why: an entry left behind');
  }

  group('a rejoin killed part way', () {
    for (final at in [
      'destroy-before',
      'destroy-mid',
      'destroy-after',
      'rejoin-before',
      'rejoin-listed',
      'rejoin-after',
      'commit-post-before',
      'commit-post-after',
    ]) {
      for (final moved in [false, true]) {
        test(
          'K1 killed at $at${moved ? ', Bob changing his key meanwhile' : ''}: '
          'after the restart both phones read each other',
          () async {
            final (d, dana0, _, bob, c, bobGot) = await pair();
            await breakStep(d, dana0, c);
            if (at.startsWith('commit-post')) {
              // Armed once the rejoin has joined: the re-offer of the lost
              // change, which comes first, must pass.
              final which = at.endsWith('before') ? 'before' : 'after';
              d.life.onPoint = (p) {
                if (p == 'rejoin-after') {
                  d.wire.dieAtCommitPost = which;
                }
              };
            } else {
              d.life.dieAt = at;
            }
            try {
              await dana0.collect();
            } on Object {
              // Dead.
            }
            expect(
              d.life.dead,
              isTrue,
              reason: 'never reached $at: ${d.events}',
            );
            if (moved) {
              await bob.collect();
              await bob.refreshKeys(bob.keys.conversations().single);
            }
            final dana = await d.restart();
            await flows(d, dana, bob, c, bobGot, why: 'killed at $at');
          },
        );
      }
    }

    for (var n = 1; n <= 6; n++) {
      test('K2 killed at state save $n of the collect that rejoins: after '
          'the restart both phones read each other', () async {
        final (d, dana0, _, bob, c, bobGot) = await pair();
        await breakStep(d, dana0, c);
        d.life
          ..saves = 0
          ..dieAtSave = n;
        try {
          await dana0.collect();
        } on Object {
          // Dead.
        }
        await settle(dana0);
        final died = d.life.dead;
        final dana = await d.restart();
        await flows(
          d,
          dana,
          bob,
          c,
          bobGot,
          why: 'save $n (died: $died, passed ${d.life.passed})',
        );
      });

      test('K3 state save $n of the collect that rejoins fails as the store '
          'would: the next collects finish it, both phones read each '
          'other', () async {
        final (d, dana, _, bob, c, bobGot) = await pair();
        await breakStep(d, dana, c);
        d.life
          ..saves = 0
          ..failSave = n;
        try {
          await dana.collect();
        } on Object {
          // The store failed; the app lives on.
        }
        await settle(dana);
        await flows(d, dana, bob, c, bobGot, why: 'save $n failed');
      });
    }

    for (final at in ['destroy-before', 'destroy-mid', 'rejoin-after']) {
      test('K4 the key store fails once at $at, the app living on: the next '
          'collects finish the rejoin, both phones read each other', () async {
        final (d, dana, _, bob, c, bobGot) = await pair();
        await breakStep(d, dana, c);
        d.life.failOnce.add(at);
        await dana.collect();
        await settle(dana);
        expect(d.life.passed, contains(at));
        await flows(d, dana, bob, c, bobGot, why: 'store failed at $at');
      });
    }
  });

  test('K5 the key store fails once between deleting the group and '
      'forgetting it (the app living on), a collect, then a restart: both '
      'phones read each other', () async {
    final (d, dana0, _, bob, c, bobGot) = await pair();
    await breakStep(d, dana0, c);
    d.life.failOnce.add('destroy-mid');
    await dana0.collect();
    await settle(dana0);
    final savedAfterFailure = d.savedRejoining.length;
    await dana0.collect();
    await settle(dana0);
    final savedAfterCollect = d.savedRejoining.length;
    final dana = await d.restart();
    await flows(
      d,
      dana,
      bob,
      c,
      bobGot,
      why:
          'entries saved after the failure $savedAfterFailure, after the '
          'next collect $savedAfterCollect',
    );
  });

  test('K6 as K5, the person reading a message before the restart (one '
      'state save): both phones read each other', () async {
    final (d, dana0, _, bob, c, bobGot) = await pair();
    await breakStep(d, dana0, c);
    d.life.failOnce.add('destroy-mid');
    await dana0.collect();
    await settle(dana0);
    await dana0.collect();
    await settle(dana0);
    final savedBefore = d.savedRejoining.length;
    final zero = dana0.messages(c.id).firstWhere((m) => m.text == 'zero');
    await dana0.markSeen(dana0.keys.conversation(c.id), [zero.id]);
    await settle(dana0);
    final savedAfter = d.savedRejoining.length;
    final dana = await d.restart();
    await flows(
      d,
      dana,
      bob,
      c,
      bobGot,
      why: 'entries saved before the read $savedBefore, after it $savedAfter',
    );
  });

  group('while a rejoin waits to be finished', () {
    /// Dana's rejoin has failed after the delete: the entry is kept and
    /// the key store holds no conversation.
    Future<(Rig, Client, Device, Client, Conversation, List<String>)> waiting({
      Duration collectRetry = const Duration(seconds: 2),
    }) async {
      final d = rig('dana-phone');
      final b = device('bob-phone');
      final dana = await d.start(collectRetry: collectRetry);
      final bob = await b.start();
      final bobGot = <String>[];
      bob.incoming.listen((m) => bobGot.add(m.text));
      final c = await dana.open('bob-phone');
      await bob.collect();
      await dana.send(c, 'one');
      await bob.collect();
      await bob.send(bob.keys.conversations().single, 'zero');
      await dana.collect();
      await settle(dana);
      await settle(bob);
      await bob.collect();
      await breakStep(d, dana, c);
      d.life.failOnce.add('rejoin-before');
      await dana.collect();
      await settle(dana);
      expect(d.realKeys.conversations(), isEmpty);
      expect(d.savedRejoining, hasLength(1));
      return (d, dana, b, bob, c, bobGot);
    }

    test('W1 a read tick queued then is not dropped: the sender sees read '
        'once the rejoin is finished', () async {
      final (d, dana, b, bob, c, _) = await waiting(
        collectRetry: const Duration(milliseconds: 100),
      );
      final bobTicks = <int>[];
      bob.ticks.listen((t) => bobTicks.add(t.status));
      final zero = dana.messages(c.id).firstWhere((m) => m.text == 'zero');
      // The person reads Bob's message on a phone that is, for the moment,
      // between the delete and the join.
      // It finishes the rejoin itself now, so the tick may go at once.
      await dana.markSeen(dana.keys.conversation(c.id), [zero.id]);
      // No collect for a second: the tick retries on its own.
      await Future<void>.delayed(const Duration(seconds: 1));
      await settle(dana);
      await dana.collect();
      await dana.flushTicks();
      await bob.collect();
      await settle(bob);
      expect(
        d.events.where((e) => e == 'ticks-dropped'),
        isEmpty,
        reason: 'dana ${d.events}',
      );
      expect(
        bobTicks,
        contains(2),
        reason: 'bob ${b.log.map((e) => e['event'])}',
      );
    });

    test('W2 a read tick queued at an offline start, the app killed '
        'between the delete and the join, is not dropped', () async {
      final (d, dana0, _, bob, c, _) = await waiting();
      final bobTicks = <int>[];
      bob.ticks.listen((t) => bobTicks.add(t.status));
      final zero = dana0.messages(c.id).firstWhere((m) => m.text == 'zero');
      await d.kill();
      final dana = await d.start(
        collectRetry: const Duration(milliseconds: 100),
      );
      d.wire.failAll = true;
      final went = await dana.markSeen(dana.keys.conversation(c.id), [zero.id]);
      expect(went, isFalse);
      await Future<void>.delayed(const Duration(seconds: 1));
      await settle(dana);
      d.wire.failAll = false;
      await dana.collect();
      await dana.flushTicks();
      await bob.collect();
      await settle(bob);
      expect(
        d.events.where((e) => e == 'ticks-dropped'),
        isEmpty,
        reason: 'dana ${d.events}',
      );
      expect(bobTicks, contains(2));
    });

    test('W3 a send then reaches the peer once, whatever it answered, and '
        'does not throw a key error at the app', () async {
      final (d, dana, _, bob, c, bobGot) = await waiting();
      Object? error;
      try {
        await dana.send(dana.keys.conversation(c.id), 'while-waiting');
      } on Object catch (e) {
        error = e;
      }
      final unsentAfterSend = dana.unsent(c.id).map((m) => m.text).toList();
      await dana.collect();
      await dana.resendOutbox();
      await dana.collect();
      await dana.resendOutbox();
      await bob.collect();
      expect(
        bobGot.where((t) => t == 'while-waiting'),
        ['while-waiting'],
        reason: 'error $error, unsent after send $unsentAfterSend\n${d.events}',
      );
      expect(
        error,
        isNot(isA<KeysError>()),
        reason: 'unsent after send $unsentAfterSend',
      );
    });

    test('W4 a send with no collect after it finishes the rejoin by '
        'itself', () async {
      final (d, dana, _, bob, c, bobGot) = await waiting();
      for (var i = 0; i < 2; i++) {
        try {
          await dana.send(dana.keys.conversation(c.id), 'alone-$i');
        } on Object {
          // Measured below.
        }
      }
      await dana.resendOutbox();
      await bob.collect();
      expect(
        d.realKeys.conversations(),
        hasLength(1),
        reason: 'the sends did not finish the rejoin\n${d.events}',
      );
      expect(bobGot.where((t) => t.startsWith('alone')), [
        'alone-0',
        'alone-1',
      ]);
    });

    test('W5 a call setup then goes once the rejoin is finished, with no '
        'collect', () async {
      final (d, dana, _, bob, c, _) = await waiting();
      final calls = <String>[];
      bob.incoming.listen((m) {
        if (m.label == Label.call) {
          calls.add(m.text);
        }
      });
      Object? error;
      try {
        await dana.sendCall(dana.keys.conversation(c.id), 'offer');
      } on Object catch (e) {
        error = e;
      }
      await bob.collect();
      expect(calls, ['offer'], reason: 'error $error\n${d.events}');
    });

    test('W6 refreshKeys, open to another peer and the purge all work, '
        'and none throws past its caller', () async {
      final (d, dana, _, bob, c, bobGot) = await waiting();
      final e = device('erin-phone');
      final erin = await e.start();
      final other = await dana.open('erin-phone');
      await erin.collect();
      await dana.send(other, 'to-erin');
      final erinGot = <String>[];
      erin.incoming.listen((m) => erinGot.add(m.text));
      await erin.collect();
      expect(erinGot, ['to-erin']);
      await dana.wake();
      await dana.refreshKeys(dana.keys.conversation(c.id));
      await flows(d, dana, bob, c, bobGot, why: 'after refreshKeys');
    });

    test('W7 the key store refusing every rejoin: collects still end, '
        'another conversation still works, and once it stops refusing the '
        'rejoin is finished', () async {
      final (d, dana, _, bob, c, bobGot) = await waiting();
      d.keys.rejoinNever = true;
      final e = device('erin-phone');
      final erin = await e.start();
      final erinGot = <String>[];
      erin.incoming.listen((m) => erinGot.add(m.text));
      final other = await dana.open('erin-phone');
      await erin.collect();
      for (var i = 0; i < 3; i++) {
        await dana.collect().timeout(const Duration(seconds: 20));
      }
      await dana.send(other, 'to-erin');
      await erin.collect();
      expect(erinGot, ['to-erin']);
      expect(d.savedRejoining, hasLength(1));
      d.keys.rejoinNever = false;
      await flows(d, dana, bob, c, bobGot, why: 'refusals over');
    });

    // W8 and W9 first asserted that the message is shown. It cannot be:
    // the phone joins a later epoch and the keys of the one the message
    // was written in are gone (RFC 9750 section 6.6). The rule since
    // (Grey 2026-12-28): a row stands in its place. Both failed before
    // the row was built.
    List<ChatMessage> rows(Client dana, Conversation c) => [
      for (final m in dana.messages(c.id))
        if (m.unreadable > 0) m,
    ];

    test('W8 a message the peer sends meanwhile is not read, and a row '
        'stands in its place', () async {
      final (d, dana, _, bob, c, _) = await waiting();
      final told = <int>[];
      dana.unreadable.listen((m) => told.add(m.unreadable));
      await bob.send(bob.keys.conversations().single, 'meanwhile');
      await dana.collect();
      await dana.collect();
      expect(d.got, isNot(contains('meanwhile')));
      expect(d.realKeys.conversations(), hasLength(1));
      final r = rows(dana, c);
      expect(r, hasLength(1), reason: '${d.events}');
      expect(r.single.unreadable, 1);
      expect(r.single.text, isEmpty);
      expect(r.single.senderName, isEmpty);
      expect(told, [1]);
    });

    test('W9 a message sent to a phone that must rejoin, no failure '
        'anywhere, is not read, and a row stands in its place', () async {
      final (d, dana, _, bob, c, _) = await pair();
      await bob.collect();
      await breakStep(d, dana, c);
      await bob.collect();
      await bob.send(bob.keys.conversations().single, 'meanwhile');
      await dana.collect();
      await dana.collect();
      expect(d.got, isNot(contains('meanwhile')));
      final r = rows(dana, c);
      expect(r, hasLength(1), reason: '${d.events}');
      expect(r.single.unreadable, 1);
      // Still there after a restart, and the conversation works.
      final again = await d.restart();
      expect(rows(again, c), hasLength(1));
    });

    test('L1 two lost messages of one epoch: one row, counted 2; the '
        'same blob collected again is not counted again', () async {
      final (d, dana, _, bob, c, _) = await pair();
      await bob.collect();
      await breakStep(d, dana, c);
      await bob.collect();
      final told = <int>[];
      dana.unreadable.listen((m) => told.add(m.unreadable));
      final conv = bob.keys.conversations().single;
      final first = await bob.prepare(conv, 'lost-1');
      await bob.deliver(first);
      await bob.send(conv, 'lost-2');
      await dana.collect();
      await dana.collect();
      final r = rows(dana, c);
      expect(r, hasLength(1), reason: '${d.events}');
      expect(r.single.unreadable, 2);
      expect(told, [1, 2]);
      // The same bytes under another server id.
      await bob.mailbox.send(
        to: first.recipients.single,
        label: Label.message,
        bytes: first.blob,
      );
      await dana.collect();
      expect(rows(dana, c).single.unreadable, 2, reason: '${d.events}');
      expect(
        d.events.where((e) => e == 'undecryptable'),
        hasLength(3),
        reason: 'the copy was collected and refused',
      );
    });

    test('L2 a lost delivered or read report makes no row', () async {
      final (d, dana, _, bob, c, _) = await pair();
      await bob.collect();
      await dana.send(c, 'question');
      await breakStep(d, dana, c);
      // Bob reads it and reports delivered and read, in an epoch Dana
      // will not be in.
      final seen = <Uint8List>[];
      bob.incoming.listen((m) => seen.add(m.messageId!));
      await bob.collect();
      await bob.flushTicks();
      await bob.markSeen(bob.keys.conversations().single, seen);
      await settle(bob);
      await dana.collect();
      await dana.collect();
      final lost = [
        for (final e in d.log)
          if (e['event'] == 'undecryptable') e['label'],
      ];
      expect(lost, isNotEmpty, reason: 'no report was lost: ${d.events}');
      expect(lost.toSet(), {'status'});
      expect(rows(dana, c), isEmpty, reason: '${d.events}');
    });

    test('L3 a second copy of a message already read, met after the '
        'epoch moved, makes no row', () async {
      final (d, dana, _, bob, c, _) = await pair();
      final conv = bob.keys.conversations().single;
      final o = await bob.prepare(conv, 'read-once');
      await bob.deliver(o);
      await dana.collect();
      expect(d.got, contains('read-once'));
      await dana.refreshKeys(dana.keys.conversation(c.id));
      await bob.mailbox.send(
        to: o.recipients.single,
        label: Label.message,
        bytes: o.blob,
      );
      await dana.collect();
      expect(d.events, contains('undecryptable'));
      expect(rows(dana, c), isEmpty, reason: '${d.events}');
    });

    test('L4 a second copy in the same epoch makes no row (bytes that '
        'are no MLS message the server refuses, 422)', () async {
      final (d, dana, _, bob, c, _) = await pair();
      final conv = bob.keys.conversations().single;
      final o = await bob.prepare(conv, 'read-once');
      await bob.deliver(o);
      await dana.collect();
      await bob.mailbox.send(
        to: o.recipients.single,
        label: Label.message,
        bytes: o.blob,
      );
      await expectLater(
        bob.mailbox.send(
          to: o.recipients.single,
          label: Label.message,
          bytes: Uint8List.fromList(List.filled(40, 7)),
        ),
        throwsA(isA<MailboxError>()),
      );
      await dana.collect();
      expect(d.events, contains('undecryptable'));
      expect(rows(dana, c), isEmpty, reason: '${d.events}');
    });

    test("L6 a blob under the conversation's id and the phone's own "
        'epoch number, from someone not in it, makes a row: nothing '
        'readable without the keys proves who wrote it', () async {
      final (d, dana, _, _, c, _) = await pair();
      final mallory = await device('mallory-phone').start();
      final fake = await mallory.keys.start(id: c.id);
      final at = await dana.keys.conversation(c.id).epoch();
      while (await fake.epoch() < at) {
        await fake.refreshKeys();
        await fake.confirm();
      }
      final to = await mallory.mailbox.findDevice('dana-phone');
      await mallory.mailbox.send(
        to: to!,
        label: Label.message,
        bytes: await fake.encrypt(Uint8List.fromList(utf8.encode('x'))),
      );
      await dana.collect();
      expect(d.got, ['zero']);
      final r = rows(dana, c);
      expect(r, hasLength(1), reason: '${d.events}');
      expect(r.single.senderName, isEmpty);
    });

    test('L7 a blob for a conversation this phone is not in makes no '
        'row', () async {
      final (d, dana, _, _, c, _) = await pair();
      final mallory = await device('mallory-phone').start();
      final other = await mallory.keys.start();
      final to = await mallory.mailbox.findDevice('dana-phone');
      await mallory.mailbox.send(
        to: to!,
        label: Label.message,
        bytes: await other.encrypt(Uint8List.fromList(utf8.encode('x'))),
      );
      await dana.collect();
      expect(d.events, contains('undecryptable'));
      expect(rows(dana, c), isEmpty);
      expect(dana.messages(other.id), isEmpty);
    });

    test('L5 marking the row read tells the sender nothing', () async {
      final (d, dana, _, bob, c, _) = await pair();
      await bob.collect();
      await breakStep(d, dana, c);
      await bob.collect();
      await bob.send(bob.keys.conversations().single, 'meanwhile');
      await dana.collect();
      await dana.collect();
      await settle(dana);
      await bob.collect();
      await settle(bob);
      final row = rows(dana, c).single;
      expect(
        await dana.markSeen(dana.keys.conversation(c.id), [row.id]),
        isTrue,
      );
      await settle(dana);
      expect(await bob.collect(), 0, reason: 'a blob went to Bob');
    });

    test('W10 two conversations each waiting for a rejoin are both '
        'finished', () async {
      final d = rig('dana-phone');
      final b = device('bob-phone');
      final e = device('erin-phone');
      final dana = await d.start();
      final bob = await b.start();
      final erin = await e.start();
      final c1 = await dana.open('bob-phone');
      final c2 = await dana.open('erin-phone');
      await bob.collect();
      await erin.collect();
      await dana.send(c1, 'b1');
      await dana.send(c2, 'e1');
      await bob.collect();
      await erin.collect();
      await breakStep(d, dana, c1);
      await breakStep(d, dana, c2);
      d.life.failOnce.addAll(['rejoin-before', 'rejoin-before']);
      await dana.collect();
      await settle(dana);
      // ignore: avoid_print
      print(
        'W10 waiting: ${d.savedRejoining.length}, key store '
        '${d.realKeys.conversations().length}',
      );
      final dana2 = await d.restart();
      await dana2.collect();
      await dana2.collect();
      expect(d.realKeys.conversations(), hasLength(2), reason: '${d.events}');
      final bobGot = <String>[];
      bob.incoming.listen((m) => bobGot.add(m.text));
      final erinGot = <String>[];
      erin.incoming.listen((m) => erinGot.add(m.text));
      await dana2.send(dana2.keys.conversation(c1.id), 'b2');
      await dana2.send(dana2.keys.conversation(c2.id), 'e2');
      await bob.collect();
      await erin.collect();
      expect(bobGot, ['b2']);
      expect(erinGot, ['e2']);
      expect(d.savedRejoining, isEmpty);
    });
  });

  group('one open at a time for a peer', () {
    test('P1 a first open that fails before its add is sent fails both '
        'callers and leaves nothing: the next open works', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      a.wire.failCommitPosts = true;
      final results = await Future.wait([
        alice
            .open('bob-phone')
            .then<Object>((c) => c, onError: (Object e) => e),
        alice
            .open('bob-phone')
            .then<Object>((c) => c, onError: (Object e) => e),
      ]);
      expect(results[0], isA<MailboxError>());
      expect(results[1], isA<MailboxError>());
      a.wire.failCommitPosts = false;
      final c = await alice.open('bob-phone');
      await alice.collect();
      expect(
        alice.keys.conversations().map((x) => conversationKey(x.id)),
        [conversationKey(c.id)],
        reason: '${a.log.map((e) => e['event'])}',
      );
      final got = <String>[];
      bob.incoming.listen((m) => got.add(m.text));
      await bob.collect();
      await alice.send(c, 'hello');
      await bob.collect();
      expect(got, ['hello']);
      expect(bob.keys.conversations(), hasLength(1));
    });

    test('P2 a first open whose answer is lost fails both callers; two '
        'more opens at once then give the one conversation', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      a.wire.loseNextPostAnswer = true;
      final results = await Future.wait([
        alice
            .open('bob-phone')
            .then<Object>((c) => c, onError: (Object e) => e),
        alice
            .open('bob-phone')
            .then<Object>((c) => c, onError: (Object e) => e),
      ]);
      // ignore: avoid_print
      print('P2 first results: ${results.map((r) => r.runtimeType)}');
      final again = await Future.wait([
        alice.open('bob-phone'),
        alice.open('bob-phone'),
        alice.open('bob-phone'),
      ]);
      expect({for (final c in again) conversationKey(c.id)}, hasLength(1));
      await alice.collect();
      expect(alice.keys.conversations(), hasLength(1));
      final got = <String>[];
      bob.incoming.listen((m) => got.add(m.text));
      await bob.collect();
      await alice.send(again.first, 'hello');
      await bob.collect();
      expect(got, ['hello']);
      expect(bob.keys.conversations(), hasLength(1));
    });

    test('P3 both phones open to each other at once: measured', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final aliceGot = <String>[];
      final bobGot = <String>[];
      alice.incoming.listen((m) => aliceGot.add(m.text));
      bob.incoming.listen((m) => bobGot.add(m.text));
      final both = await Future.wait([
        alice.open('bob-phone'),
        bob.open('alice-phone'),
      ]);
      await alice.collect();
      await bob.collect();
      await alice.collect();
      // ignore: avoid_print
      print(
        'P3 conversations: alice ${alice.keys.conversations().length}, '
        'bob ${bob.keys.conversations().length}',
      );
      // Messages flow both ways in each.
      for (final (i, c) in both.indexed) {
        await alice.send(alice.keys.conversation(c.id), 'a$i');
        await bob.collect();
        await bob.send(bob.keys.conversation(c.id), 'b$i');
        await alice.collect();
      }
      expect(bobGot, ['a0', 'a1']);
      expect(aliceGot, ['b0', 'b1']);
      expect(
        [
          alice.keys.conversations().length,
          bob.keys.conversations().length,
        ],
        [1, 1],
        reason: 'two people who each tapped Start chat have two chats',
      );
    });

    test('P4 an open to a peer whose welcome waits uncollected: '
        'measured', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      await alice.open('bob-phone');
      // Bob has not collected Alice's welcome when he taps Start chat.
      await bob.open('alice-phone');
      await bob.collect();
      await alice.collect();
      // ignore: avoid_print
      print(
        'P4 conversations: alice ${alice.keys.conversations().length}, '
        'bob ${bob.keys.conversations().length}',
      );
      expect(
        [
          alice.keys.conversations().length,
          bob.keys.conversations().length,
        ],
        [1, 1],
      );
    });

    test('P5 an open racing a collect and a second open, the add held on '
        'the wire: one conversation, and it works', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final release = a.wire.hangPosts();
      final first = alice.open('bob-phone');
      while (a.wire.held == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final collecting = alice.collect();
      final second = alice.open('bob-phone');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      release();
      final c1 = await first;
      final c2 = await second;
      await collecting;
      expect(conversationKey(c1.id), conversationKey(c2.id));
      expect(alice.keys.conversations(), hasLength(1));
      final got = <String>[];
      bob.incoming.listen((m) => got.add(m.text));
      await bob.collect();
      await alice.send(c1, 'hello');
      await bob.collect();
      expect(got, ['hello']);
    });

    for (final how in ['closed', 'killed before', 'killed after']) {
      test('P6 the app $how the add reaches the server (closed: while it '
          'waits on the wire), then started again and the open tapped '
          'again: one conversation on each phone, and it works', () async {
        final d = rig('dana-phone');
        final b = device('bob-phone');
        final dana0 = await d.start();
        final bob = await b.start();
        if (how == 'closed') {
          final release = d.wire.hangPosts();
          final first = dana0
              .open('bob-phone')
              .then<Object>((c) => c, onError: (Object e) => e);
          while (d.wire.held == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          final closing = dana0.close().then<Object?>(
            (_) => null,
            onError: (Object e) => e,
          );
          await Future<void>.delayed(const Duration(milliseconds: 100));
          release();
          final closeError = await closing.timeout(
            const Duration(seconds: 20),
          );
          final r = await first.timeout(const Duration(seconds: 20));
          // ignore: avoid_print
          print('P6 open answered ${r.runtimeType}, close $closeError');
        } else {
          d.wire.dieAtCommitPost = how.endsWith('before') ? 'before' : 'after';
          try {
            await dana0.open('bob-phone');
          } on Object {
            // Dead.
          }
          expect(d.life.dead, isTrue);
          await d.kill();
        }
        final dana = await d.start();
        final c = await dana.open('bob-phone');
        final got = <String>[];
        bob.incoming.listen((m) => got.add(m.text));
        for (var i = 0; i < 2; i++) {
          await dana.collect();
          await bob.collect();
        }
        await dana.send(dana.keys.conversation(c.id), 'hello');
        await bob.collect();
        expect(got, ['hello']);
        expect(
          [d.realKeys.conversations().length, bob.keys.conversations().length],
          [1, 1],
          reason: '${d.events}',
        );
      });
    }

    test('P7 two spellings of one device name at once: measured', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final real = await alice.mailbox.findDevice('bob-phone');
      final upper = await alice.mailbox.findDevice('BOB-PHONE');
      final spaced = await alice.mailbox.findDevice('bob-phone ');
      // ignore: avoid_print
      print('P7 findDevice: real $real, upper $upper, spaced $spaced');
      final names = [
        'bob-phone',
        if (upper == real) 'BOB-PHONE',
        if (spaced == real) 'bob-phone ',
      ];
      if (names.length > 1) {
        final got = await Future.wait([for (final n in names) alice.open(n)]);
        expect({for (final c in got) conversationKey(c.id)}, hasLength(1));
        await bob.collect();
        expect(bob.keys.conversations(), hasLength(1));
      }
    });
  });

  test('N1 a store that fails reading the outbox during a collect leaves '
      'no error uncaught (the resend a collect starts on its own)', () async {
    final uncaught = <Object>[];
    final done = Completer<void>();
    unawaited(
      runZonedGuarded(
        () async {
          try {
            final d = rig('dana-phone');
            final b = device('bob-phone');
            final dana = await d.start();
            await b.start();
            await dana.open('bob-phone');
            d.hist.outboxFailing = true;
            await dana.collect();
            await Future<void>.delayed(const Duration(milliseconds: 300));
            d.hist.outboxFailing = false;
            await dana.collect();
          } finally {
            done.complete();
          }
        },
        (e, _) => uncaught.add(e),
      ),
    );
    await done.future;
    expect(uncaught, isEmpty);
  });

  group('a third registered device', () {
    Future<int> postDevice(String name) async {
      final r = await http.post(
        server.base.replace(path: '/Device'),
        headers: {'content-type': 'application/fhir+json'},
        body: jsonEncode({
          'resourceType': 'Device',
          'status': 'active',
          'identifier': [
            {'system': deviceNameSystem, 'value': name},
            {'system': signingKeySystem, 'value': 'AAAA'},
          ],
        }),
      );
      return r.statusCode;
    }

    test("D1 a second Device posted under a phone's name does not lock "
        'that phone out at its next start', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      var bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      final keys = bob.keys;
      final history = bob.history;
      expect(await postDevice('bob-phone'), 201);
      // Bob's app starts again on the same stores.
      final log = <Map<String, Object?>>[];
      bob = await Client.start(
        keys: keys,
        history: history,
        mailbox: Mailbox(base: server.base),
        report: log.add,
      );
      addTearDown(bob.mailbox.close);
      final got = <String>[];
      bob.incoming.listen((m) => got.add(m.text));
      await alice.send(c, 'after');
      Object? error;
      try {
        await bob.collect();
      } on Object catch (e) {
        error = e;
      }
      expect(
        got,
        ['after'],
        reason:
            'registered ${bob.registered}, collect error $error\n'
            '${log.map((e) => e['event'])}',
      );
    });

    test("D2 second Devices posted under the peer's name do not take the "
        'messages meant for the peer', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      var alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      final got = <String>[];
      bob.incoming.listen((m) => got.add(m.text));
      await alice.send(c, 'before');
      await bob.collect();
      for (var i = 0; i < 8; i++) {
        expect(await postDevice('bob-phone'), 201);
      }
      final real = bob.device;
      final found = await alice.mailbox.findDevice('bob-phone');
      // Alice's app starts again: it looks the peer's Device up afresh.
      final keys = alice.keys;
      final history = alice.history;
      alice = await Client.start(
        keys: keys,
        history: history,
        mailbox: Mailbox(base: server.base),
        report: a.log.add,
      );
      addTearDown(alice.mailbox.close);
      Object? error;
      try {
        await alice.send(alice.keys.conversation(c.id), 'after');
      } on Object catch (e) {
        error = e;
      }
      await bob.collect();
      expect(
        got,
        ['before', 'after'],
        reason:
            'findDevice gave $found, the real one is $real; send error '
            '$error; alice unsent '
            '${alice.unsent(c.id).map((m) => m.text).toList()}',
      );
    });

    test("D3 a third phone that takes the peer's key packages does not "
        'stop a chat being started with the peer', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final m = device('mallory-phone');
      final alice = await a.start();
      final bob = await b.start();
      final mallory = await m.start();
      var taken = 0;
      while (await mallory.mailbox.takeKeyPackage(bob.device) != null) {
        taken++;
      }
      // Bob's phone is open and collecting.
      await bob.collect();
      Object? error;
      try {
        await alice.open('bob-phone');
      } on Object catch (e) {
        error = e;
      }
      expect(error, isNull, reason: 'mallory took $taken key packages');
    });
  });
}
