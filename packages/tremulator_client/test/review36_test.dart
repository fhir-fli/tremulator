// Thirty-sixth fresh review of F01 step 3 (2026-12-30, against b7d46c85):
// new tests against "one chat for two phones" (ae500b6d) and the fixes to
// the thirty-fifth review. O tests attack the one chat (both phones
// opening with a failure or a kill at every request and store call, a
// third phone, an old chat under a random id, a leftover copy); F tests a
// forged welcome with a store failure or a kill around the join; C tests
// a collect that skips a broken conversation; L tests the row for lost
// messages when the history writes and then fails. The harness is copied
// from review35_test.dart, with a history that can fail after a write and
// a wire that can kill the app at a request.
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
import 'package:tremulator_keys/file_vault.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';

/// What a test makes fail on one run of the app: a call on the phone's own
/// history ('h:keep'), key store ('k:rejoin') or a conversation
/// ('c:receive'), and whether the app is dead.
class Faults {
  bool dead = false;

  /// Called before every such call; throws to fail it.
  void Function(String call, Invocation inv)? on;

  /// Called after a history call has done its work; throws to fail it
  /// with the write made.
  void Function(String call)? after;

  void check(String call, Invocation inv) {
    if (dead) {
      throw const KeysError('dead');
    }
    on?.call(call, inv);
  }

  /// The app dies here: this call and every one after it fails.
  Never die(String where) {
    dead = true;
    throw KeysError('killed at $where');
  }
}

class FaultyHistory implements History {
  FaultyHistory(this._inner, this._f);
  final History _inner;
  final Faults _f;

  @override
  List<Queued> outbox() {
    if (_f.dead) {
      // A dead app reads nothing; an error here would be the harness's.
      return const [];
    }
    return _inner.outbox();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final name = 'h:${MirrorSystem.getName(invocation.memberName)}';
    _f.check(name, invocation);
    final dynamic r = reflect(_inner).delegate(invocation);
    if (_f.after == null) {
      return r;
    }
    if (r is Future) {
      // The same type of future, failing after the work is done.
      return r.whenComplete(() => _f.after?.call(name));
    }
    _f.after?.call(name);
    return r;
  }
}

class FaultyConv implements Conversation {
  FaultyConv(this._inner, this._f);
  final Conversation _inner;
  final Faults _f;

  @override
  Uint8List get id => _inner.id;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    _f.check('c:${MirrorSystem.getName(invocation.memberName)}', invocation);
    return reflect(_inner).delegate(invocation);
  }
}

class FaultyKeys implements KeyStore {
  FaultyKeys(this._inner, this._f);
  final KeyStore _inner;
  final Faults _f;

  Conversation _w(Conversation c) => FaultyConv(c, _f);

  void _c(String name) => _f.check(
    'k:$name',
    Invocation.method(Symbol(name), const <Object?>[]),
  );

  @override
  Future<Rejoined> rejoin(
    Snapshot snapshot, {
    required Uint8List id,
    required List<Uint8List> trusted,
  }) async {
    _c('rejoin');
    final r = await _inner.rejoin(snapshot, id: id, trusted: trusted);
    return Rejoined(conversation: _w(r.conversation), commit: r.commit);
  }

  @override
  List<Conversation> conversations() {
    _c('conversations');
    return [for (final c in _inner.conversations()) _w(c)];
  }

  @override
  Conversation conversation(Uint8List id) {
    _c('conversation');
    return _w(_inner.conversation(id));
  }

  @override
  Future<Conversation> start({Uint8List? id}) async {
    _c('start');
    final c = await _inner.start(id: id);
    // The conversation is made; the app can still die before it is used.
    _c('start:after');
    return _w(c);
  }

  @override
  Future<Conversation> join(Uint8List welcome) async {
    _c('join');
    final c = await _inner.join(welcome);
    // The join is done in openmls; the store can still fail before it
    // answers (KeyStore.join reads the key's age last).
    _c('join:after');
    return _w(c);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    _f.check('k:${MirrorSystem.getName(invocation.memberName)}', invocation);
    return reflect(_inner).delegate(invocation);
  }
}

/// A [Wire] that dies with its app, can fail or kill the app at a chosen
/// request, and notes what was posted.
class TestWire extends Wire {
  TestWire(this._f, this.posted);
  final Faults _f;

  /// The label of each Communication posted, in order.
  final List<String> posted;

  /// Every request made: method and last path segment.
  final List<String> made = [];

  /// Requests made since a test last set this to 0.
  int requests = 0;

  /// The request made when [requests] is this fails as a dead link's
  /// would; with [loseAnswer] it reaches the server first and only its
  /// answer is lost. With [killThere] the app is dead from then on.
  int? failRequestAt;
  bool loseAnswer = false;
  bool killThere = false;

  /// The request [failRequestAt] failed.
  String? failedRequest;

  /// Reads of one Device by its id (the signing key lookup) fail as a
  /// dead link's would.
  bool failDeviceGets = false;

  /// Collect reads made.
  int collectReads = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_f.dead) {
      throw http.ClientException('dead', request.url);
    }
    final q = request.url.queryParameters;
    final segments = request.url.pathSegments;
    final device =
        segments.length > 1 && segments[segments.length - 2] == 'Device';
    made.add(
      '${request.method} '
      '${device ? 'Device/id' : segments.last}'
      '${q.containsKey('identifier') ? ' by identifier' : ''}'
      '${q.containsKey('recipient') ? ' by recipient' : ''}',
    );
    if (request.method == 'GET' &&
        q.containsKey('recipient') &&
        q['status'] == 'in-progress') {
      collectReads++;
    }
    if (requests++ == failRequestAt) {
      failedRequest =
          '${made.last}${loseAnswer ? ', answer lost' : ''}'
          '${killThere ? ', killed' : ''}';
      if (!loseAnswer) {
        if (killThere) {
          _f.dead = true;
        }
        throw http.ClientException('link down', request.url);
      }
      final r = await super.send(request);
      await r.stream.drain<void>();
      if (killThere) {
        _f.dead = true;
      }
      throw http.ClientException('answer lost', request.url);
    }
    if (failDeviceGets &&
        request.method == 'GET' &&
        segments.length > 1 &&
        segments[segments.length - 2] == 'Device') {
      throw http.ClientException('link down', request.url);
    }
    if (request.method == 'POST' && request is http.Request) {
      try {
        if (jsonDecode(request.body) case {
          'category': [
            {
              'coding': [{'code': final String code}, ...],
            },
            ...,
          ],
        }) {
          posted.add(code);
        }
      } on FormatException {
        // Not JSON: not a Communication.
      }
    }
    final r = await super.send(request);
    if (_f.dead) {
      await r.stream.drain<void>();
      throw http.ClientException('dead', request.url);
    }
    return r;
  }
}

/// A phone whose app can be failed or killed at any call on its own
/// stores and started again on the same files. Its time since boot counts
/// on through an app restart, so the server's time stays confirmed.
class Phone {
  Phone(this.name, this.dir, this.base);
  final String name;
  final Directory dir;
  final Uri base;
  final Uint8List storageKey = randomKey();
  late final Future<Identity> identity = Identity.create(name);
  late final FileKeyVault vault = FileKeyVault('${dir.path}/vault');
  final List<Map<String, Object?>> log = [];

  /// Every chat text handed on, over every run of the app.
  final List<String> got = [];

  /// The count of each unreadable row told, over every run.
  final List<int> told = [];
  final List<String> posted = [];
  final Stopwatch _w = Stopwatch()..start();

  Duration uptime() => _w.elapsed + const Duration(minutes: 30);

  late Faults faults;
  late TestWire wire;
  late KeyStore realKeys;
  late History realHistory;
  Client? client;

  /// How long after a collect that failed the app collects again on its
  /// own, and how long an open waits for an invitation: short, so a sweep
  /// is not mostly waiting. A test of the wait itself passes its own.
  Duration retry = const Duration(milliseconds: 100);
  Duration? inviteWait = const Duration(milliseconds: 600);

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
    final keys = FaultyKeys(realKeys, faults);
    final history = FaultyHistory(realHistory, faults);
    final mailbox = Mailbox(base: base, client: wire, uptime: uptime);
    final wait = inviteWait;
    final c = client = wait == null
        ? await Client.start(
            keys: keys,
            history: history,
            mailbox: mailbox,
            report: log.add,
            collectRetry: retry,
            bootCount: () => 3,
            limit: limit,
          )
        : await Client.start(
            keys: keys,
            history: history,
            mailbox: mailbox,
            report: log.add,
            collectRetry: retry,
            inviteWait: wait,
            bootCount: () => 3,
            limit: limit,
          );
    c.incoming.listen((m) {
      if (m.label != Label.call) {
        got.add(m.text);
      }
    });
    c.unreadable.listen((m) => told.add(m.unreadable));
    return c;
  }

  /// The app is gone (killed already, or killed now), its files closed.
  Future<void> kill() async {
    faults.dead = true;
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

  Future<Client> restart() async {
    await kill();
    return start();
  }

  List<Object?> get events => [for (final e in log) e['event']];

  int count(String event) => events.where((e) => e == event).length;
}

List<ChatMessage> rows(Client dana, Conversation c) => [
  for (final m in dana.messages(c.id, limit: 100000))
    if (m.unreadable > 0) m,
];

Uint8List bytesOf(String s) => Uint8List.fromList(utf8.encode(s));

/// What one faulted run of [op] did: how many of the calls or requests
/// chosen were made, the one that failed, and what [op] threw.
typedef Faulted = ({int seen, String? hit, Object? threw});

/// One way to make one thing fail during a call: the [at]th of them.
typedef Inject =
    Future<Faulted> Function(
      Phone p,
      int? at,
      Future<void> Function() op,
    );

bool isKeyCall(String call) => call.startsWith('k:') || call.startsWith('c:');
bool isHistoryCall(String call) => call.startsWith('h:');
bool isStoreCall(String call) => isKeyCall(call) || isHistoryCall(call);

/// The [at]th store call [pick] chooses fails once, or with [kill] is the
/// last thing the app does.
Inject storeFault(bool Function(String call) pick, {bool kill = false}) =>
    (p, at, op) async {
      var seen = 0;
      String? hit;
      p.faults.on = (call, inv) {
        if (!pick(call)) {
          return;
        }
        if (seen++ == at) {
          hit = call;
          if (kill) {
            p.faults.die(call);
          }
          throw KeysError('the store failed once at $call');
        }
      };
      Object? threw;
      try {
        await op().timeout(const Duration(seconds: 60));
      } on Object catch (e) {
        threw = e;
      }
      p.faults.on = null;
      return (seen: seen, hit: hit, threw: threw);
    };

/// The [at]th history call has done its work when it fails, once.
Inject historyFailsAfterWriting() => (p, at, op) async {
  var seen = 0;
  String? hit;
  p.faults.after = (call) {
    if (seen++ == at) {
      hit = '$call, after its work';
      throw KeysError('the store failed once after $call');
    }
  };
  Object? threw;
  try {
    await op().timeout(const Duration(seconds: 60));
  } on Object catch (e) {
    threw = e;
  }
  p.faults.after = null;
  return (seen: seen, hit: hit, threw: threw);
};

/// The [at]th request to the server fails as a dead link's would, or with
/// [loseAnswer] reaches the server and its answer is lost; with [kill]
/// the app is dead from that moment.
Inject wireFault({required bool loseAnswer, bool kill = false}) =>
    (p, at, op) async {
      p.wire
        ..requests = 0
        ..failRequestAt = at
        ..loseAnswer = loseAnswer
        ..killThere = kill
        ..failedRequest = null;
      Object? threw;
      try {
        await op().timeout(const Duration(seconds: 60));
      } on Object catch (e) {
        threw = e;
      }
      final seen = p.wire.requests;
      p.wire.failRequestAt = null;
      return (seen: seen, hit: p.wire.failedRequest, threw: threw);
    };

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review36');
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

  Phone phone(String name, {Uri? base, String tag = ''}) {
    final p = Phone(
      name,
      Directory('${tmp.path}/$tag$name')..createSync(),
      base ?? server.base,
    );
    phones.add(p);
    return p;
  }

  /// A few collects, each with what it started: enough for anything one
  /// failure left to be finished. A collect asked for while the app's own
  /// retry runs answers 0 at once, so each is followed by a short wait.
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

  /// How many times the phone's history shows received text [t], over
  /// every conversation it holds: what the person sees, after a restart
  /// too (a message kept before a kill is not handed on again).
  int shown(Phone p, String t) {
    var n = 0;
    for (final c in p.realKeys.conversations()) {
      for (final m in p.client!.messages(c.id, limit: 100000)) {
        if (!m.outgoing && m.text == t) {
          n++;
        }
      }
    }
    return n;
  }

  /// What is wrong, after any failure, with the one chat of [a] and [b]:
  /// each person taps Start chat up to four times, and then each must
  /// hold one conversation, the same one, a message must go each way, and
  /// [aMustHave] and [bMustHave] must have been handed on.
  Future<List<String>> oneChat(
    Phone a,
    Phone b, {
    List<String> aMustHave = const [],
    List<String> bMustHave = const [],
  }) async {
    final problems = <String>[];
    final alice = a.client!;
    final bob = b.client!;
    Conversation? ca;
    Conversation? cb;
    Object? ea;
    Object? eb;
    for (var i = 0; i < 4 && (ca == null || cb == null); i++) {
      try {
        ca = await alice.open(b.name).timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        ea = e;
      }
      try {
        cb = await bob.open(a.name).timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        eb = e;
      }
      await finish(alice, times: 1);
      await finish(bob, times: 1);
    }
    if (ca == null) {
      problems.add('${a.name} cannot open the chat after 4 tries: $ea');
    }
    if (cb == null) {
      problems.add('${b.name} cannot open the chat after 4 tries: $eb');
    }
    final na = a.realKeys.conversations().length;
    final nb = b.realKeys.conversations().length;
    if (na != 1 || nb != 1) {
      problems.add('${a.name} holds $na conversations, ${b.name} $nb');
    }
    if (ca != null && cb != null) {
      if (conversationKey(ca.id) != conversationKey(cb.id)) {
        problems.add('the two opened different conversations');
      }
      try {
        await alice.send(ca, 'ping-a').timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        problems.add('${a.name} cannot send: $e');
      }
      try {
        await bob.send(cb, 'ping-b').timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        problems.add('${b.name} cannot send: $e');
      }
      await finish(alice, times: 2);
      await finish(bob, times: 2);
      for (final t in [...aMustHave, 'ping-b']) {
        if (shown(a, t) != 1 || a.got.where((x) => x == t).length > 1) {
          problems.add(
            '${a.name} shows $t ${shown(a, t)} times, was handed ${a.got}',
          );
        }
      }
      for (final t in [...bMustHave, 'ping-a']) {
        if (shown(b, t) != 1 || b.got.where((x) => x == t).length > 1) {
          problems.add(
            '${b.name} shows $t ${shown(b, t)} times, was handed ${b.got}',
          );
        }
      }
    }
    for (final p in [a, b]) {
      if (p.events.contains('undecryptable')) {
        problems.add('${p.name} reported a blob undecryptable');
      }
      if (p.told.isNotEmpty) {
        problems.add('${p.name} shows a row for unreadable messages');
      }
    }
    return problems;
  }

  /// Runs [scenario] once clean and then once for every call or request
  /// [inject] can fail on Alice's phone, each on a server and phones of
  /// its own; fails with the list of rounds that did not end in one chat.
  Future<void> sweep(
    String name,
    String scenario,
    Inject inject,
  ) async {
    final bad = <String>[];
    var n = -1;
    var round = 0;
    for (int? at; n < 0 || at! < n + 2; at = (at ?? -1) + 1) {
      final s = await TestServer.start();
      servers.add(s);
      final tag = 'r${round++}-';
      final a = phone('alice-phone', base: s.base, tag: tag);
      final b = phone('bob-phone', base: s.base, tag: tag);
      var alice = await a.start();
      final bob = await b.start();
      final aMust = <String>[];
      final bMust = <String>[];
      Object? resA;
      Object? resB;
      if (scenario == 'bob made it') {
        final cb = await bob.open(a.name);
        await bob.send(cb, 'first');
        aMust.add('first');
      }
      final f = await inject(a, at, () async {
        Future<Object>? rb;
        if (scenario == 'at once') {
          rb = bob
              .open(a.name)
              .then<Object>((c) => c, onError: (Object e) => e);
        }
        try {
          resA = await alice.open(b.name);
        } on Object catch (e) {
          resA = e;
          if (rb != null) {
            resB = await rb;
          }
          rethrow;
        }
        if (rb != null) {
          resB = await rb;
        }
      });
      if (at == null) {
        n = f.seen;
      }
      final problems = <String>[];
      // The kill may fall in the look at her own Device, which nothing waits
      // for and which can end after the open has (measured 2026-12-31: dead
      // at that read, counted as alive).
      await a.client!.lookSettled;
      if (a.faults.dead) {
        alice = await a.restart();
      } else {
        // Whoever was given the chat writes in it at once.
        if (resA is Conversation) {
          try {
            await alice.send(resA! as Conversation, 'early-a');
            bMust.add('early-a');
          } on Object catch (e) {
            problems.add('alice, given the chat, cannot send: $e');
          }
        }
      }
      if (resB is Conversation) {
        try {
          await bob.send(resB! as Conversation, 'early-b');
          aMust.add('early-b');
        } on Object catch (e) {
          problems.add('bob, given the chat, cannot send: $e');
        }
      }
      problems.addAll(await oneChat(a, b, aMustHave: aMust, bMustHave: bMust));
      if (problems.isNotEmpty) {
        bad.add(
          '$name at $at (${f.hit}; alice.open gave '
          '${resA is Conversation ? 'the chat' : resA}): '
          '${problems.join('; ')}\n'
          '    alice: ${a.events}\n    bob: ${b.events}',
        );
        // ignore: avoid_print
        print('BAD ${bad.last}');
      }
      await a.kill();
      a.client = null;
      await b.kill();
      b.client = null;
      await s.stop();
      servers.remove(s);
    }
    // ignore: avoid_print
    print('$name: $n steps, ${bad.length} bad');
    expect(bad, isEmpty, reason: bad.join('\n'));
  }

  const long = Timeout(Duration(minutes: 30));

  group('one chat, a failure at every step in turn on one phone', () {
    for (final scenario in ['alone', 'at once', 'bob made it']) {
      test('O1 ($scenario) the link fails at each request in turn', () {
        return sweep('O1 $scenario', scenario, wireFault(loseAnswer: false));
      }, timeout: long);
      test('O2 ($scenario) each request in turn reaches the server and its '
          'answer is lost', () {
        return sweep('O2 $scenario', scenario, wireFault(loseAnswer: true));
      }, timeout: long);
      test('O3 ($scenario) the app is killed as each request in turn '
          'leaves', () {
        return sweep(
          'O3 $scenario',
          scenario,
          wireFault(loseAnswer: false, kill: true),
        );
      }, timeout: long);
      test('O4 ($scenario) the app is killed once each request in turn '
          'has reached the server', () {
        return sweep(
          'O4 $scenario',
          scenario,
          wireFault(loseAnswer: true, kill: true),
        );
      }, timeout: long);
      test('O5 ($scenario) the app is killed at each call on its key '
          'store and history in turn', () {
        return sweep(
          'O5 $scenario',
          scenario,
          storeFault(isStoreCall, kill: true),
        );
      }, timeout: long);
      test('O6 ($scenario) the key store or history fails once at each '
          'call in turn', () {
        return sweep('O6 $scenario', scenario, storeFault(isStoreCall));
      }, timeout: long);
    }
  });

  group('one chat, single cases', () {
    test('O7 the app dies just after the conversation is made in the key '
        'store and before anything is offered; started again, the first '
        'open to that peer gives the chat (nothing is on the server), '
        'without waiting for an invitation nobody sent', () async {
      final a = phone('alice-phone')..inviteWait = null;
      final b = phone('bob-phone');
      var alice = await a.start();
      await b.start();
      a.faults.on = (call, inv) {
        if (call == 'k:start:after') {
          a.faults.die(call);
        }
      };
      await expectLater(alice.open(b.name), throwsA(anything));
      expect(a.realKeys.conversations(), hasLength(1));
      alice = await a.restart();
      final w = Stopwatch()..start();
      Object got;
      try {
        got = await alice.open(b.name);
      } on Object catch (e) {
        got = e;
      }
      expect(
        got,
        isA<Conversation>(),
        reason: 'after ${w.elapsed.inMilliseconds} ms; ${a.events}',
      );
    });

    test('O8 a chat made before this change, under a random id, on both '
        'phones: an open to that peer gives that chat, and neither phone '
        'gets a second one', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      var alice = await a.start();
      var bob = await b.start();
      final bobId = (await alice.mailbox.findDevice(b.name))!;
      // What open did before ae500b6d: a random id.
      final kp = (await alice.mailbox.takeKeyPackage(bobId))!;
      final old = await a.realKeys.start();
      final change = await old.add([kp]);
      expect(
        await alice.mailbox.sendCommit(
          to: [bobId],
          conversation: old.id,
          epoch: BigInt.one,
          commit: change.commit,
          groupInfo: change.snapshot.groupInfo,
        ),
        isTrue,
      );
      await old.confirm();
      await b.realKeys.join(change.welcome!);
      // The app after the upgrade, on the same files.
      alice = await a.restart();
      bob = await b.restart();
      await alice.send(alice.keys.conversation(old.id), 'before');
      await finish(bob);
      expect(b.got, ['before'], reason: 'the old chat works: ${b.events}');
      final hers = await alice.open(b.name);
      await finish(bob);
      await finish(alice);
      expect(
        [
          a.realKeys.conversations().length,
          b.realKeys.conversations().length,
        ],
        [1, 1],
        reason: 'alice: ${a.events}\nbob: ${b.events}',
      );
      expect(conversationKey(hers.id), conversationKey(old.id));
    });

    test(
      'O9 a third phone takes the first id, the two make their chat '
      'under the next, and the third then deletes what it posted: an '
      'open still gives the chat they have, and neither gets a second',
      () async {
        final a = phone('alice-phone');
        final b = phone('bob-phone');
        final m = phone('mallory-phone');
        final alice = await a.start();
        final bob = await b.start();
        final mallory = await m.start();
        final taken = pairChatId(
          alice.keys.identity.publicKey,
          bob.keys.identity.publicKey,
          0,
        );
        final fake = await m.realKeys.start(id: taken);
        final change = await fake.refreshKeys();
        expect(
          await mallory.mailbox.sendCommit(
            to: [bob.device],
            conversation: taken,
            epoch: BigInt.one,
            commit: change.commit,
            groupInfo: change.snapshot.groupInfo,
          ),
          isTrue,
        );
        final hers = await alice.open(b.name);
        await finish(bob);
        expect(
          hers.id,
          pairChatId(
            alice.keys.identity.publicKey,
            bob.keys.identity.publicKey,
            1,
          ),
        );
        await alice.send(hers, 'one');
        await finish(bob);
        expect(b.got, ['one']);
        final posted = await mallory.mailbox.commitAfter(taken, BigInt.zero);
        await mallory.mailbox.acknowledge(posted!.id);
        expect(await alice.mailbox.commitAfter(taken, BigInt.zero), isNull);
        final again = await alice.open(b.name);
        await finish(bob);
        final his = await bob.open(a.name);
        await finish(alice);
        expect(
          [
            a.realKeys.conversations().length,
            b.realKeys.conversations().length,
          ],
          [1, 1],
          reason: 'alice: ${a.events}\nbob: ${b.events}',
        );
        expect(conversationKey(again.id), conversationKey(hers.id));
        expect(conversationKey(his.id), conversationKey(hers.id));
      },
    );

    test('O10 an open to a peer one already chats with takes none of the '
        "peer's key packages and posts nothing", () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final hers = await alice.open(b.name);
      await finish(bob);
      await finish(alice);
      for (final (p, cl, peer) in [(a, alice, b), (b, bob, a)]) {
        p.wire.made.clear();
        final c = await cl.open(peer.name);
        expect(conversationKey(c.id), conversationKey(hers.id));
        final writes = [
          for (final r in p.wire.made)
            if (!r.startsWith('GET')) r,
        ];
        expect(writes, isEmpty, reason: '${p.name}: ${p.wire.made}');
      }
    });

    test('O11 an open to a peer one already chats with, the link down: '
        'the chat on the phone is given', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final hers = await alice.open(b.name);
      await finish(bob);
      a.wire.failAll = true;
      Object got;
      try {
        got = await alice.open(b.name);
      } on Object catch (e) {
        got = e;
      }
      a.wire.failAll = false;
      expect(got, isA<Conversation>(), reason: '$got');
      expect(
        conversationKey((got as Conversation).id),
        conversationKey(hers.id),
      );
    });

    test('O12 an open to this phone itself is refused and leaves no '
        'conversation behind', () async {
      final a = phone('alice-phone');
      final alice = await a.start();
      Object got;
      try {
        got = await alice.open(a.name);
      } on Object catch (e) {
        got = e;
      }
      expect(got, isNot(isA<Conversation>()));
      expect(a.realKeys.conversations(), isEmpty, reason: '${a.events}');
      // And the phone still works.
      final b = phone('bob-phone');
      final bob = await b.start();
      final c = await alice.open(b.name);
      await alice.send(c, 'one');
      await finish(bob);
      expect(b.got, ['one']);
      // Told as open tells every other failure, not as a key error.
      expect(got, isA<MailboxError>(), reason: '$got; ${a.events}');
    });

    test('O13 the app is closed while an open waits for an invitation '
        'that has not come: the open ends with "not open yet" (a '
        'MailboxError), close ends, and nothing is thrown at nobody', () async {
      final unhandled = <Object>[];
      await runZonedGuarded(() async {
        final a = phone('alice-phone');
        final b = phone('bob-phone')
          ..inviteWait = const Duration(seconds: 5)
          ..retry = const Duration(milliseconds: 200);
        final alice = await a.start();
        final bob = await b.start();
        // Alice's commit is kept; her welcome fails on the link.
        a.wire.failOtherPosts = true;
        await alice.open(b.name);
        final opening = bob
            .open(a.name)
            .then<Object>((c) => c, onError: (Object e) => e);
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final w = Stopwatch()..start();
        await bob.close().timeout(const Duration(seconds: 20));
        b.client = null;
        final got = await opening.timeout(const Duration(seconds: 20));
        expect(got, isA<MailboxError>(), reason: '${got.runtimeType}: $got');
        expect(w.elapsed, lessThan(const Duration(seconds: 3)));
        await b.realKeys.close();
        await b.realHistory.close();
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }, (e, _) => unhandled.add(e));
      expect(unhandled, isEmpty);
    });

    test('O14 one phone opens to three peers at once while each of them '
        'opens to it and it collects: one chat for each pair, a message '
        'each way in each', () async {
      final a = phone('alice-phone');
      final alice = await a.start();
      final others = [
        for (final n in ['bob-phone', 'carol-phone', 'dave-phone']) phone(n),
      ];
      final clients = [for (final o in others) await o.start()];
      Future<Object> tried(Future<Conversation> f) =>
          f.then<Object>((c) => c, onError: (Object e) => e);
      await Future.wait([
        for (final o in others) tried(alice.open(o.name)),
        for (final cl in clients) tried(cl.open(a.name)),
        alice.collect().then<Object>((n) => n, onError: (Object e) => e),
        // Asked twice at once for one peer too.
        tried(alice.open(others.first.name)),
      ]);
      final problems = <String>[];
      for (final (i, o) in others.indexed) {
        Conversation? mine;
        Conversation? theirs;
        for (var t = 0; t < 4 && (mine == null || theirs == null); t++) {
          try {
            mine = await alice.open(o.name);
            theirs = await clients[i].open(a.name);
          } on MailboxError {
            await finish(alice, times: 1);
            await finish(clients[i], times: 1);
          }
        }
        if (mine == null || theirs == null) {
          problems.add('no chat with ${o.name}');
          continue;
        }
        if (conversationKey(mine.id) != conversationKey(theirs.id)) {
          problems.add('two chats with ${o.name}');
        }
        await alice.send(mine, 'to-${o.name}');
        await clients[i].send(theirs, 'from-${o.name}');
        await finish(clients[i], times: 2);
        if (o.got.join(',') != 'to-${o.name}') {
          problems.add('${o.name} was handed ${o.got}');
        }
        if (o.realKeys.conversations().length != 1) {
          problems.add(
            '${o.name} holds ${o.realKeys.conversations().length}',
          );
        }
      }
      await finish(alice, times: 2);
      if (a.realKeys.conversations().length != 3) {
        problems.add('alice holds ${a.realKeys.conversations().length}');
      }
      for (final o in others) {
        if (a.got.where((x) => x == 'from-${o.name}').length != 1) {
          problems.add('alice was handed ${a.got}');
        }
      }
      expect(problems, isEmpty, reason: '${a.events}');
    });

    test('O15 a third phone takes the first five ids of two others: both '
        'skip them and have one chat under the sixth', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final m = phone('mallory-phone');
      final alice = await a.start();
      final bob = await b.start();
      final mallory = await m.start();
      for (var slot = 0; slot < 5; slot++) {
        final id = pairChatId(
          alice.keys.identity.publicKey,
          bob.keys.identity.publicKey,
          slot,
        );
        final fake = await m.realKeys.start(id: id);
        final change = await fake.refreshKeys();
        await mallory.mailbox.sendCommit(
          to: [bob.device],
          conversation: id,
          epoch: BigInt.one,
          commit: change.commit,
          groupInfo: change.snapshot.groupInfo,
        );
      }
      expect(await oneChat(a, b), isEmpty);
      expect(
        a.realKeys.conversations().single.id,
        pairChatId(
          alice.keys.identity.publicKey,
          bob.keys.identity.publicKey,
          5,
        ),
      );
    });

    test("O16 a third phone posts, under two others' first id, the first "
        'commit of their real chat with a third person (signed by one of '
        'the two, another id): skipped, and the chat is made under the '
        'next id', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final c = phone('carol-phone');
      final m = phone('mallory-phone');
      final alice = await a.start();
      final bob = await b.start();
      final carol = await c.start();
      final mallory = await m.start();
      final withCarol = await alice.open(c.name);
      await finish(carol);
      final real = (await mallory.mailbox.commitAfter(
        withCarol.id,
        BigInt.zero,
      ))!;
      final taken = pairChatId(
        alice.keys.identity.publicKey,
        bob.keys.identity.publicKey,
        0,
      );
      await mallory.mailbox.sendCommit(
        to: [bob.device],
        conversation: taken,
        epoch: BigInt.one,
        commit: real.bytes,
        groupInfo: real.extra[0],
      );
      final problems = await oneChat(a, b);
      // Alice holds her chat with Carol too.
      expect(problems, ['alice-phone holds 2 conversations, bob-phone 1']);
      expect(a.count('slot-skipped'), greaterThan(0));
      expect(
        b.realKeys.conversations().single.id,
        pairChatId(
          alice.keys.identity.publicKey,
          bob.keys.identity.publicKey,
          1,
        ),
      );
    });

    test('O17 the key store fails once just after it has made the '
        "conversation (reading the new key's age): the open fails, and "
        'the next open to that peer gives the chat', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      var failed = 0;
      a.faults.on = (call, inv) {
        if (call == 'k:start:after' && failed == 0) {
          failed++;
          throw const KeysError('the key store failed after the start');
        }
      };
      await expectLater(alice.open(b.name), throwsA(anything));
      expect(failed, 1);
      Object got;
      try {
        got = await alice.open(b.name);
      } on Object catch (e) {
        got = e;
      }
      expect(got, isA<Conversation>(), reason: '$got; ${a.events}');
      await alice.send(got as Conversation, 'one');
      await finish(bob);
      expect(b.got, ['one']);
    });

    test('O18 the same failure, and then the peer starts the chat and '
        'writes: this phone joins it and reads the message', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      var failed = 0;
      a.faults.on = (call, inv) {
        if (call == 'k:start:after' && failed == 0) {
          failed++;
          throw const KeysError('the key store failed after the start');
        }
      };
      await expectLater(alice.open(b.name), throwsA(anything));
      expect(failed, 1);
      final his = await bob.open(a.name);
      await bob.send(his, 'hi');
      await finish(alice);
      expect(a.got, ['hi'], reason: '${a.events}');
      expect(await alice.mailbox.pending(), 0);
    });

    test("O19 a third phone's commit lands under the first id while this "
        "phone's own first commit is on its way: the open still gives "
        'one chat, under the next id, and a message goes each way', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final m = phone('mallory-phone');
      final alice = await a.start();
      final bob = await b.start();
      final mallory = await m.start();
      final taken = pairChatId(
        alice.keys.identity.publicKey,
        bob.keys.identity.publicKey,
        0,
      );
      final fake = await m.realKeys.start(id: taken);
      final change = await fake.refreshKeys();
      final release = a.wire.hangPosts();
      final opening = alice
          .open(b.name)
          .then<Object>((c) => c, onError: (Object e) => e);
      while (a.wire.held == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(
        await mallory.mailbox.sendCommit(
          to: [bob.device],
          conversation: taken,
          epoch: BigInt.one,
          commit: change.commit,
          groupInfo: change.snapshot.groupInfo,
        ),
        isTrue,
      );
      release();
      final got = await opening;
      expect(got, isA<Conversation>(), reason: '$got; ${a.events}');
      expect(
        (got as Conversation).id,
        pairChatId(
          alice.keys.identity.publicKey,
          bob.keys.identity.publicKey,
          1,
        ),
      );
      expect(await oneChat(a, b), isEmpty, reason: '${a.events}');
    });

    test("O20 both open at once, the server keeps the other phone's "
        'commit, and the key store fails once as this phone drops its own '
        'copy: it still joins the chat that was kept and reads what was '
        'written in it', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      // Alice's offer is held on the wire while Bob's is kept.
      final release = a.wire.hangPosts();
      final opening = alice
          .open(b.name)
          .then<Object>((c) => c, onError: (Object e) => e);
      while (a.wire.held == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final his = await bob.open(a.name);
      await bob.send(his, 'early');
      var failed = 0;
      a.faults.on = (call, inv) {
        if (call == 'c:destroy' && failed == 0) {
          failed++;
          throw const KeysError('the key store failed at the destroy');
        }
      };
      release();
      await opening;
      expect(failed, 1, reason: '${a.events}');
      a.faults.on = null;
      final problems = await oneChat(a, b, aMustHave: ['early']);
      expect(problems, isEmpty, reason: 'alice: ${a.events}');
    });
  });

  group('a forged welcome and a failure around the join', () {
    /// Mallory's own group under [id] with [victim] added: the welcome.
    Future<Uint8List> forgedWelcome(
      Phone m,
      Client mallory,
      Uint8List? id,
      String victim,
    ) async {
      final kp = await mallory.mailbox.takeKeyPackage(victim);
      final fake = await m.realKeys.start(id: id);
      final change = await fake.add([kp!]);
      await fake.confirm();
      return change.welcome!;
    }

    /// Bob collects Mallory's welcome under the id of his chat with Alice
    /// (nothing of it on the server) with one failure from [inject]; then
    /// Alice opens the real chat. Bob must end with that chat alone.
    Future<void> forgedSweep(String name, Inject inject) async {
      final bad = <String>[];
      var n = -1;
      var round = 0;
      for (int? at; n < 0 || at! < n; at = (at ?? -1) + 1) {
        final s = await TestServer.start();
        servers.add(s);
        final tag = 'f${round++}-';
        final a = phone('alice-phone', base: s.base, tag: tag);
        final b = phone('bob-phone', base: s.base, tag: tag);
        final m = phone('mallory-phone', base: s.base, tag: tag);
        final alice = await a.start();
        var bob = await b.start();
        final mallory = await m.start();
        final id = pairChatId(
          alice.keys.identity.publicKey,
          bob.keys.identity.publicKey,
          0,
        );
        await mallory.mailbox.send(
          to: bob.device,
          label: Label.welcome,
          bytes: await forgedWelcome(m, mallory, id, bob.device),
        );
        final f = await inject(b, at, () => bob.collect());
        if (at == null) {
          n = f.seen;
        }
        if (b.faults.dead) {
          bob = await b.restart();
        }
        final problems = await finish(bob);
        final held = b.realKeys.conversations();
        if (held.isNotEmpty) {
          final names = [
            for (final c in held)
              for (final x in await c.members()) x.name,
          ];
          problems.add(
            "Bob holds the third phone's group (members $names)",
          );
        }
        problems.addAll(await oneChat(a, b));
        final members = [
          for (final c in b.realKeys.conversations())
            for (final x in await c.members()) x.name,
        ];
        if (members.contains('mallory-phone')) {
          problems.add('Bob ends in a conversation with the third phone');
        }
        if (problems.isNotEmpty) {
          bad.add(
            '$name at $at (${f.hit}): ${problems.join('; ')}\n'
            '    bob: ${b.events}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
        }
        for (final p in [a, b, m]) {
          await p.kill();
          p.client = null;
        }
        await s.stop();
        servers.remove(s);
      }
      // ignore: avoid_print
      print('$name: $n steps, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }

    test('F1 the key store fails once at each of its calls in turn while '
        "Bob collects a third phone's welcome under the id of his chat "
        'with Alice: he never holds its group, and the real chat opens', () {
      return forgedSweep('F1', storeFault(isKeyCall));
    }, timeout: long);

    test('F2 the app is killed at each call on its key store and history '
        'in turn during the same collect: the same after a restart', () {
      return forgedSweep('F2', storeFault(isStoreCall, kill: true));
    }, timeout: long);

    test('F3 the single case: the key store fails once just after openmls '
        "has joined a third phone's welcome under the id of Bob's chat "
        "with Alice; Bob never holds its group, and Alice's first message "
        'in the real chat is read', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final m = phone('mallory-phone');
      final alice = await a.start();
      final bob = await b.start();
      final mallory = await m.start();
      await mallory.mailbox.send(
        to: bob.device,
        label: Label.welcome,
        bytes: await forgedWelcome(
          m,
          mallory,
          pairChatId(
            alice.keys.identity.publicKey,
            bob.keys.identity.publicKey,
            0,
          ),
          bob.device,
        ),
      );
      var failed = 0;
      b.faults.on = (call, inv) {
        if (call == 'k:join:after' && failed == 0) {
          failed++;
          throw const KeysError('the key store failed after the join');
        }
      };
      await finish(bob);
      // Changed with the fix: this was 1. The welcome's id is now read
      // before it is joined, and one that is not the id of Bob's chat
      // with its sender is never joined, so the failure after the join is
      // not reached. F4 below reaches it with a welcome that passes that
      // check. Switched off here, or it would fail the join of Alice's
      // real welcome below, which is another case (review 35 has it).
      expect(failed, 0);
      b.faults.on = null;
      final held = [
        for (final c in b.realKeys.conversations())
          for (final x in await c.members()) x.name,
      ];
      final hers = await alice.open(b.name);
      await alice.send(hers, 'hello');
      await finish(bob);
      expect(b.got, ['hello'], reason: 'told ${b.told}; ${b.log}');
      expect(held, isEmpty, reason: '${b.events}');
    });

    for (final kill in [false, true]) {
      test(
        'F4 (${kill ? 'the app is killed' : 'the key store fails once'}) '
        'just after openmls has joined a welcome under the id of '
        "Bob's chat with its sender, a third member in it: Bob never "
        'keeps its group, and the real chat with that sender opens',
        () async {
          final a = phone('alice-phone');
          final b = phone('bob-phone');
          final m = phone('mallory-phone');
          final alice = await a.start();
          var bob = await b.start();
          final mallory = await m.start();
          final id = pairChatId(
            bob.keys.identity.publicKey,
            mallory.keys.identity.publicKey,
            0,
          );
          final kpB = await mallory.mailbox.takeKeyPackage(bob.device);
          final kpA = await mallory.mailbox.takeKeyPackage(alice.device);
          final fake = await m.realKeys.start(id: id);
          final change = await fake.add([kpB!, kpA!]);
          await fake.confirm();
          await mallory.mailbox.send(
            to: bob.device,
            label: Label.welcome,
            bytes: change.welcome!,
          );
          await fake.destroy();
          var failed = 0;
          b.faults.on = (call, inv) {
            if (call == 'k:join:after' && failed == 0) {
              failed++;
              if (kill) {
                b.faults.die(call);
              }
              throw const KeysError('the key store failed after the join');
            }
          };
          try {
            await bob.collect();
          } on Object {
            // The failure, or the death.
          }
          expect(failed, 1, reason: '${b.events}');
          expect(b.realKeys.conversations(), hasLength(1));
          b.faults.on = null;
          if (kill) {
            bob = await b.restart();
          }
          await finish(bob);
          expect(b.realKeys.conversations(), isEmpty, reason: '${b.events}');
          final hers = await mallory.open(b.name);
          await mallory.send(hers, 'hello');
          await finish(bob);
          expect(b.got, ['hello'], reason: '${b.events}');
        },
      );
    }
  });

  group('a collect that skips a broken conversation', () {
    /// Dana in a chat with Bob and one with Carol, a message read in each.
    Future<(Phone, Client, Phone, Client, Phone, Client)> three() async {
      final d = phone('dana-phone');
      final b = phone('bob-phone');
      final c = phone('carol-phone');
      final dana = await d.start();
      final bob = await b.start();
      final carol = await c.start();
      final withBob = await dana.open(b.name);
      final withCarol = await dana.open(c.name);
      await finish(bob, times: 1);
      await finish(carol, times: 1);
      await bob.send(bob.keys.conversation(withBob.id), 'b0');
      await carol.send(carol.keys.conversation(withCarol.id), 'c0');
      await finish(dana, times: 2);
      await finish(bob, times: 1);
      await finish(carol, times: 1);
      expect(d.got, ['b0', 'c0']);
      return (d, dana, b, bob, c, carol);
    }

    test("C1 Bob changes his key and writes three; Dana's reads of commits "
        "fail on the link: Carol's message is read meanwhile, and once the "
        "link is back Bob's three come in order, on the app's own retry, "
        'with nothing called unreadable', () async {
      final (d, dana, b, bob, c, carol) = await three();
      final withBob = bob.keys.conversations().single;
      await bob.send(withBob, 'b1');
      await bob.refreshKeys(withBob);
      await bob.send(withBob, 'b2');
      await bob.send(withBob, 'b3');
      await bob.send(withBob, 'b4');
      await carol.send(carol.keys.conversations().single, 'c1');
      d.wire.failCommitReads = true;
      await dana.collect();
      expect(d.got, ['b0', 'c0', 'b1', 'c1'], reason: '${d.events}');
      // Not a spin: the retry comes every 100 ms, a read or two each.
      final reads = d.wire.collectReads;
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(d.wire.collectReads - reads, lessThan(40));
      expect(d.wire.collectReads - reads, greaterThan(2));
      expect(d.got, ['b0', 'c0', 'b1', 'c1']);
      d.wire.failCommitReads = false;
      // No collect asked for: the retry timer alone.
      for (var i = 0; i < 50 && d.got.length < 7; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(
        d.got,
        ['b0', 'c0', 'b1', 'c1', 'b2', 'b3', 'b4'],
        reason: '${d.events}',
      );
      expect(d.events, isNot(contains('undecryptable')));
      expect(d.told, isEmpty);
      await settle(dana);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(await dana.mailbox.pending(), 0);
      // And the retries stop once nothing is broken.
      final quiet = d.wire.collectReads;
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(d.wire.collectReads - quiet, lessThan(3));
    });

    test('C2 a welcome whose sender cannot be looked up (the link fails '
        "there) waits between two other chats' messages: it stays on the "
        'server, and once the link is back the chat is joined and every '
        'message read once', () async {
      final (d, dana, b, bob, c, carol) = await three();
      final e = phone('erin-phone');
      final erin = await e.start();
      await bob.send(bob.keys.conversations().single, 'b1');
      final withDana = await erin.open(d.name);
      await erin.send(withDana, 'e1');
      await carol.send(carol.keys.conversations().single, 'c1');
      d.wire.failDeviceGets = true;
      await dana.collect();
      expect(d.got, containsAll(<String>['b0', 'c0', 'b1']));
      expect(d.got, isNot(contains('e1')));
      expect(d.realKeys.conversations(), hasLength(2));
      expect(await dana.mailbox.pending(), greaterThan(0));
      d.wire.failDeviceGets = false;
      for (var i = 0; i < 50 && d.got.length < 5; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(d.got..sort(), [
        'b0',
        'b1',
        'c0',
        'c1',
        'e1',
      ], reason: '${d.events}');
      expect(d.events, isNot(contains('undecryptable')));
      expect(d.events, isNot(contains('welcome-unmatched')));
      expect(d.realKeys.conversations(), hasLength(3));
    });

    test('C3 the app is killed at each call on its stores in turn during '
        "a collect of: Bob's message, his key change, his next message, "
        "and Carol's message: after the restart every message is handed "
        'on once and nothing is called unreadable', () async {
      final bad = <String>[];
      var n = -1;
      var round = 0;
      // Every third call: the full sweep of one conversation is K5 of the
      // thirty-fifth review; this one is for the second conversation.
      for (int? at; n < 0 || at! < n; at = at == null ? 0 : at + 3) {
        for (final p in phones) {
          if (p.client != null) {
            await p.kill();
            p.client = null;
          }
        }
        final s = await TestServer.start();
        servers.add(s);
        final tag = 'c${round++}-';
        final d = phone('dana-phone', base: s.base, tag: tag);
        final b = phone('bob-phone', base: s.base, tag: tag);
        final c = phone('carol-phone', base: s.base, tag: tag);
        var dana = await d.start();
        final bob = await b.start();
        final carol = await c.start();
        final withBob = await dana.open(b.name);
        final withCarol = await dana.open(c.name);
        await finish(bob, times: 1);
        await finish(carol, times: 1);
        final hisChat = bob.keys.conversation(withBob.id);
        await bob.send(hisChat, 'b1');
        await bob.refreshKeys(hisChat);
        await bob.send(hisChat, 'b2');
        await carol.send(carol.keys.conversation(withCarol.id), 'c1');
        final f = await storeFault(isStoreCall, kill: true)(
          d,
          at,
          () => dana.collect(),
        );
        if (at == null) {
          n = f.seen;
        }
        if (d.faults.dead) {
          dana = await d.restart();
        }
        final problems = await finish(dana);
        // What the history shows: a message kept before the kill is not
        // handed on again after it.
        final counts = [
          for (final t in ['b1', 'b2', 'c1']) shown(d, t),
        ];
        if (counts.join(',') != '1,1,1' ||
            d.got.toSet().length != d.got.length) {
          problems.add(
            'the history shows b1, b2, c1 $counts times; handed on '
            '${d.got}',
          );
        }
        if (d.events.contains('undecryptable') || d.told.isNotEmpty) {
          problems.add('a message called unreadable');
        }
        if (problems.isNotEmpty) {
          bad.add(
            'C3 killed at $at (${f.hit}): ${problems.join('; ')}\n'
            '    ${d.events}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
        }
        await s.stop();
        servers.remove(s);
      }
      // ignore: avoid_print
      print('C3: $n store calls, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: long);
  });

  group('a rejoin, cut at every step in turn', () {
    /// Dana must rejoin (her key change reached the server, its answer
    /// was lost, and her held copy is gone), and Bob has written one
    /// message in the epoch she will never be in. [inject] fails or kills
    /// during her collect. Every round must end with one row counted 1,
    /// that message never handed on, and a message read each way.
    Future<void> rejoinSweep(String name, Inject inject) async {
      final bad = <String>[];
      var n = -1;
      var round = 0;
      for (int? at; n < 0 || at! < n; at = (at ?? -1) + 1) {
        final s = await TestServer.start();
        servers.add(s);
        final tag = 'j${round++}-';
        final d = phone('dana-phone', base: s.base, tag: tag)
          ..retry = const Duration(hours: 6);
        final b = phone('bob-phone', base: s.base, tag: tag)
          ..retry = const Duration(hours: 6);
        var dana = await d.start();
        final bob = await b.start();
        final c = await dana.open(b.name);
        await bob.collect();
        await dana.send(c, 'one');
        await bob.collect();
        final his = bob.keys.conversations().single;
        await bob.send(his, 'zero');
        await dana.collect();
        await settle(dana);
        await settle(bob);
        await bob.collect();
        await dana.collect();
        await settle(dana);
        await settle(bob);
        d.wire.loseNextPostAnswer = true;
        try {
          await dana.refreshKeys(dana.keys.conversation(c.id));
        } on MailboxError {
          // The answer was lost.
        }
        await d.realKeys.conversation(c.id).discard();
        await bob.collect();
        await bob.send(his, 'lost');
        final f = await inject(d, at, () => dana.collect());
        if (at == null) {
          n = f.seen;
        }
        final killed = d.faults.dead;
        if (killed) {
          dana = await d.restart();
        } else {
          await settle(dana);
        }
        final problems = <String>[];
        for (var i = 0; i < 3; i++) {
          try {
            await dana.collect().timeout(const Duration(seconds: 60));
          } on Object catch (e) {
            problems.add('a later collect threw ${e.runtimeType}: $e');
          }
          await settle(dana);
        }
        final now = rows(dana, c);
        if (now.length != 1 || now.single.unreadable != 1) {
          problems.add(
            'rows counted ${[for (final x in now) x.unreadable]}, '
            'expected one row of 1',
          );
        }
        if (!killed && '${d.told}' != '[1]') {
          problems.add('told ${d.told}, expected [1]');
        }
        if (d.got.contains('lost')) {
          problems.add('the lost message handed on: ${d.got}');
        }
        if (d.realKeys.conversations().length != 1) {
          problems.add('the conversation is not in the key store');
        } else {
          try {
            await dana.send(dana.keys.conversation(c.id), 't');
          } on Object catch (e) {
            problems.add('send threw ${e.runtimeType}: $e');
          }
          await bob.collect();
          await settle(bob);
          await bob.collect();
          if (b.got.where((t) => t == 't').length != 1) {
            problems.add('Bob was handed ${b.got}, no t');
          }
          try {
            await bob.send(his, 'u');
          } on Object catch (e) {
            problems.add('Bob cannot send: $e');
          }
          for (var i = 0; i < 3; i++) {
            try {
              await dana.collect().timeout(const Duration(seconds: 60));
            } on Object catch (e) {
              problems.add('a later collect threw ${e.runtimeType}: $e');
            }
            await settle(dana);
          }
          if (d.got.where((t) => t == 'u').length != 1) {
            problems.add('Dana was handed ${d.got}, no u');
          }
          if (rows(dana, c).length != 1) {
            problems.add(
              '${rows(dana, c).length} rows after a message '
              'each way',
            );
          }
        }
        if (problems.isNotEmpty) {
          bad.add(
            '$name at $at (${f.hit}): ${problems.join('; ')}\n'
            '    ${d.events}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
        }
        await d.kill();
        d.client = null;
        await b.kill();
        b.client = null;
        await s.stop();
        servers.remove(s);
      }
      // ignore: avoid_print
      print('$name: $n steps, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }

    test('R1 the app is killed as each request in turn leaves, while a '
        'collect rejoins with one message waiting that cannot be read', () {
      return rejoinSweep('R1', wireFault(loseAnswer: false, kill: true));
    }, timeout: long);

    test('R2 the app is killed once each request in turn has reached the '
        'server, during the same collect', () {
      return rejoinSweep('R2', wireFault(loseAnswer: true, kill: true));
    }, timeout: long);

    test('R3 the history does each of its calls in turn and then fails, '
        'once (a state save that wrote and then failed, among them), '
        'during the same collect', () {
      return rejoinSweep('R3', historyFailsAfterWriting());
    }, timeout: long);
  });

  group('the row for lost messages, the history failing after its write', () {
    test(
      'L1 the history does each of its calls in turn and then fails, '
      'once, while two lost blobs are counted into one row: every time '
      'the row ends two higher and the app is told each count once',
      () async {
        final d = phone('dana-phone')..retry = const Duration(hours: 6);
        final b = phone('bob-phone');
        final m = phone('mallory-phone');
        final dana = await d.start();
        final bob = await b.start();
        final mallory = await m.start();
        final c = await dana.open(b.name);
        await finish(bob, times: 1);
        await dana.send(c, 'one');
        await finish(bob, times: 1);
        await finish(dana, times: 1);
        // A group of the stranger's own under the id, in Dana's epoch.
        final fake = await m.realKeys.start(id: c.id);
        final at = await d.realKeys.conversation(c.id).epoch();
        while (await fake.epoch() < at) {
          await fake.refreshKeys();
          await fake.confirm();
        }
        final bad = <String>[];
        var count = 0;
        Future<int> round(int r, int? fail) async {
          for (final t in ['p$r', 'q$r']) {
            await mallory.mailbox.send(
              to: dana.device,
              label: Label.message,
              bytes: await fake.encrypt(bytesOf(t)),
            );
          }
          final toldBefore = d.told.length;
          final from = d.log.length;
          final f = await historyFailsAfterWriting()(
            d,
            fail,
            dana.collect,
          );
          await settle(dana);
          final problems = <String>[];
          for (var i = 0; i < 3; i++) {
            try {
              await dana.collect();
            } on Object catch (e) {
              problems.add('a later collect threw $e');
            }
            await settle(dana);
          }
          final now = rows(dana, c);
          final seenCount = now.isEmpty ? 0 : now.single.unreadable;
          if (now.length != 1 || seenCount != count + 2) {
            problems.add(
              '${now.length} rows, counted $seenCount, expected ${count + 2}',
            );
          }
          final told = d.told.sublist(toldBefore);
          if ('$told' != '${[count + 1, count + 2]}') {
            problems.add('told $told, expected ${[count + 1, count + 2]}');
          }
          if (await dana.mailbox.pending() != 0) {
            problems.add('${await dana.mailbox.pending()} left on the server');
          }
          count = seenCount;
          if (problems.isNotEmpty) {
            bad.add(
              'call $fail (${f.hit}): ${problems.join('; ')}\n'
              '    ${d.events.sublist(from)}',
            );
            // ignore: avoid_print
            print('BAD ${bad.last}');
          }
          return f.seen;
        }

        final n = await round(0, null);
        expect(bad, isEmpty, reason: 'with no failure at all');
        expect(n, greaterThan(5));
        for (var i = 0; i < n; i++) {
          await round(i + 1, i);
        }
        // ignore: avoid_print
        print('L1: $n history calls in the collect, ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.join('\n'));
      },
      timeout: long,
    );

    for (final call in ['h:keep', 'h:move']) {
      test('L2 ($call) the single case: the history writes the row for a '
          'lost message and then fails, once: the app is told of every '
          'count', () async {
        final d = phone('dana-phone')..retry = const Duration(hours: 6);
        final b = phone('bob-phone');
        final m = phone('mallory-phone');
        final dana = await d.start();
        final bob = await b.start();
        final mallory = await m.start();
        final c = await dana.open(b.name);
        await finish(bob, times: 1);
        await dana.send(c, 'one');
        await finish(bob, times: 1);
        await finish(dana, times: 1);
        final fake = await m.realKeys.start(id: c.id);
        final at = await d.realKeys.conversation(c.id).epoch();
        while (await fake.epoch() < at) {
          await fake.refreshKeys();
          await fake.confirm();
        }
        Future<void> lose(String t) async => mallory.mailbox.send(
          to: dana.device,
          label: Label.message,
          bytes: await fake.encrypt(bytesOf(t)),
        );
        var failed = 0;
        d.faults.after = (name) {
          if (name == call && failed == 0) {
            failed++;
            throw KeysError('the store failed once after $name');
          }
        };
        await lose('p');
        for (var i = 0; i < 3; i++) {
          await dana.collect();
          await settle(dana);
        }
        await lose('q');
        for (var i = 0; i < 3; i++) {
          await dana.collect();
          await settle(dana);
        }
        expect(failed, 1);
        expect(rows(dana, c).single.unreadable, 2);
        expect(d.told, [1, 2], reason: '${d.events}');
      });
    }
  });
}
