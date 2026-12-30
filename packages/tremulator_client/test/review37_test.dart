// Thirty-seventh fresh review of F01 step 3 (2026-12-30, against 2109a368):
// new tests against the "unsettled" list (29e634f5) and what review 36 did
// not reach. The harness (Faults, FaultyHistory, FaultyKeys, TestWire,
// Phone, storeFault, wireFault) is copied from review36_test.dart; TestWire
// gains a gate a test can hold a request at.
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

  /// Called before each request leaves, with what [made] names it and the
  /// label posted, if any; the request waits for it. Requests made while
  /// [inGate] is set pass without it.
  Future<void> Function(String what, String? posted)? gate;
  bool inGate = false;

  /// Changes the body of each POST before it leaves: what a phone that is
  /// not this client could post.
  String Function(String body)? rewrite;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest original) async {
    var request = original;
    if (_f.dead) {
      throw http.ClientException('dead', request.url);
    }
    final change = rewrite;
    if (change != null &&
        original is http.Request &&
        original.method == 'POST') {
      request = http.Request(original.method, original.url)
        ..headers.addAll(original.headers)
        ..body = change(original.body);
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
    final hold = gate;
    if (hold != null && !inGate) {
      String? code;
      if (request.method == 'POST' && request is http.Request) {
        try {
          if (jsonDecode(request.body) case {
            'category': [
              {
                'coding': [{'code': final String c}, ...],
              },
              ...,
            ],
          }) {
            code = c;
          }
        } on FormatException {
          // Not JSON.
        }
      }
      await hold(made.last, code);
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
  Duration? inviteWait = const Duration(seconds: 3);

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

/// A wake-up collect starts on the phone at the [at]th call the open makes
/// on its own stores. Nothing fails.
Inject collectAtStoreCall() => (p, at, op) async {
  var seen = 0;
  String? hit;
  Future<void>? extra;
  p.faults.on = (call, inv) {
    if (hit != null || !isStoreCall(call)) {
      return;
    }
    if (seen++ == at) {
      hit = call;
      extra = p.client!.collect().then<void>((_) {}, onError: (Object _) {});
    }
  };
  Object? threw;
  try {
    await op().timeout(const Duration(seconds: 60));
  } on Object catch (e) {
    threw = e;
  }
  p.faults.on = null;
  await extra?.timeout(const Duration(seconds: 30), onTimeout: () {});
  return (seen: seen, hit: hit, threw: threw);
};

/// A wake-up collect runs on the phone as the [at]th request of the open
/// leaves: the request waits for the collect (2 s at most). Nothing fails.
Inject collectAtRequest() => (p, at, op) async {
  var seen = 0;
  String? hit;
  p.wire.gate = (what, code) async {
    if (hit != null) {
      return;
    }
    if (seen++ == at) {
      hit = what;
      try {
        await p.client!.collect().timeout(const Duration(seconds: 2));
      } on Object {
        // The open's own result is what is judged.
      }
    }
  };
  Object? threw;
  try {
    await op().timeout(const Duration(seconds: 60));
  } on Object catch (e) {
    threw = e;
  }
  p.wire.gate = null;
  return (seen: seen, hit: hit, threw: threw);
};

/// The [at]th history call does its work and then fails, and the app is
/// dead from then on.
Inject historyDiesAfterWriting() => (p, at, op) async {
  var seen = 0;
  String? hit;
  p.faults.after = (call) {
    if (p.faults.dead) {
      throw const KeysError('dead');
    }
    if (seen++ == at) {
      hit = '$call, after its work, killed';
      p.faults.die(call);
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

/// [extra] starts on the phone at the [at]th call [op] makes on its own
/// stores, beside it. Nothing fails.
Inject alsoAtStoreCall(Future<void> Function() extra) => (p, at, op) async {
  var seen = 0;
  String? hit;
  Future<void>? running;
  p.faults.on = (call, inv) {
    if (hit != null || !isStoreCall(call)) {
      return;
    }
    if (seen++ == at) {
      hit = call;
      running = extra().then<void>((_) {}, onError: (Object _) {});
    }
  };
  Object? threw;
  try {
    await op().timeout(const Duration(seconds: 60));
  } on Object catch (e) {
    threw = e;
  }
  p.faults.on = null;
  await running?.timeout(const Duration(seconds: 30), onTimeout: () {});
  return (seen: seen, hit: hit, threw: threw);
};

/// [extra] runs on the phone as the [at]th request of [op] leaves: the
/// request waits for it, 2 s at most. Nothing fails.
Inject alsoAtRequest(Future<void> Function() extra) => (p, at, op) async {
  var seen = 0;
  String? hit;
  Future<void>? running;
  p.wire.gate = (what, code) async {
    if (hit != null) {
      return;
    }
    if (seen++ == at) {
      hit = what;
      final r = running = extra().then<void>((_) {}, onError: (Object _) {});
      await r.timeout(const Duration(seconds: 2), onTimeout: () {});
    }
  };
  Object? threw;
  try {
    await op().timeout(const Duration(seconds: 60));
  } on Object catch (e) {
    threw = e;
  }
  p.wire.gate = null;
  await running?.timeout(const Duration(seconds: 30), onTimeout: () {});
  return (seen: seen, hit: hit, threw: threw);
};

void main() {
  late TestServer server;
  late Directory tmp;
  final servers = <TestServer>[];
  final phones = <Phone>[];
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review37');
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

  /// What is wrong, after anything, with the one chat of [a] and [b]: each
  /// person taps Start chat up to four times, and then each must hold
  /// [aHolds] and [bHolds] conversations, the two must have the same one,
  /// a message must go each way, and [aMustHave] and [bMustHave] must
  /// have been handed on, each once.
  Future<List<String>> oneChat(
    Phone a,
    Phone b, {
    List<String> aMustHave = const [],
    List<String> bMustHave = const [],
    int aHolds = 1,
    int bHolds = 1,
    String ping = 'ping',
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
    if (na != aHolds || nb != bHolds) {
      problems.add('${a.name} holds $na conversations, ${b.name} $nb');
    }
    if (ca != null && cb != null) {
      if (conversationKey(ca.id) != conversationKey(cb.id)) {
        problems.add('the two opened different conversations');
      }
      try {
        await alice.send(ca, '$ping-a').timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        problems.add('${a.name} cannot send: $e');
      }
      try {
        await bob.send(cb, '$ping-b').timeout(const Duration(seconds: 30));
      } on Object catch (e) {
        problems.add('${b.name} cannot send: $e');
      }
      await finish(alice, times: 2);
      await finish(bob, times: 2);
      for (final t in [...aMustHave, '$ping-b']) {
        if (shown(a, t) != 1 || a.got.where((x) => x == t).length > 1) {
          problems.add(
            '${a.name} shows $t ${shown(a, t)} times, was handed ${a.got}',
          );
        }
      }
      for (final t in [...bMustHave, '$ping-a']) {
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

  /// Runs [scenario] once clean and then once for every step [inject] can
  /// act at on Alice's phone, each on a server and phones of its own;
  /// fails with the list of rounds that did not end in one chat. With
  /// [mustOpen], nothing fails in a round, so Alice's open itself must
  /// give the chat. [onBob] sets a fault on Bob's phone for the round.
  Future<void> sweep(
    String name,
    String scenario,
    Inject inject, {
    bool mustOpen = false,
    void Function(Phone b, int? at)? onBob,
  }) async {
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
      var bob = await b.start();
      final aMust = <String>[];
      final bMust = <String>[];
      Object? resA;
      Object? resB;
      if (scenario == 'bob made it') {
        final cb = await bob.open(a.name);
        await bob.send(cb, 'first');
        aMust.add('first');
      }
      onBob?.call(b, at);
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
      b.faults.on = null;
      if (at == null) {
        n = f.seen;
      }
      final problems = <String>[];
      if (mustOpen && resA is! Conversation) {
        problems.add('nothing failed and alice.open threw: $resA');
      }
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
      if (b.faults.dead) {
        bob = await b.restart();
      } else if (resB is Conversation) {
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

  group('an open while a wake-up collect runs', () {
    test("W1 both tap Start chat; Bob's commit is kept and his invitation "
        "and first message arrive while Alice's own offer is still on its "
        'way; a wake-up collect on Alice reads them then. The plan: "An '
        "invitation that arrives for the id while this phone's own copy "
        'is still unsettled is left on the server until it is settled": '
        'the two end in one chat and the message is read', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final held = Completer<void>();
      final release = Completer<void>();
      a.wire.gate = (what, code) async {
        if (code == Label.commit.code && !held.isCompleted) {
          held.complete();
          await release.future;
        }
      };
      final fa = alice
          .open(b.name)
          .then<Object>((c) => c, onError: (Object e) => e);
      await held.future.timeout(const Duration(seconds: 20));
      final cb = await bob.open(a.name);
      await bob.send(cb, 'first');
      Object? collectThrew;
      try {
        await alice.collect().timeout(const Duration(seconds: 10));
      } on Object catch (e) {
        collectThrew = e;
      }
      release.complete();
      final resA = await fa.timeout(const Duration(seconds: 30));
      final problems = await oneChat(a, b, aMustHave: ['first']);
      expect(
        problems,
        isEmpty,
        reason:
            'alice.open gave ${resA is Conversation ? 'the chat' : resA}; '
            'the collect threw $collectThrew\n'
            '${problems.join('\n')}\n'
            'alice: ${a.events}\nbob: ${b.events}',
      );
    });

    for (final scenario in ['alone', 'at once', 'bob made it']) {
      test('W2 ($scenario) a wake-up collect starts at each call the open '
          'makes on its stores in turn: the open gives the chat', () {
        return sweep(
          'W2 $scenario',
          scenario,
          collectAtStoreCall(),
          mustOpen: true,
        );
      }, timeout: long);
      test('W3 ($scenario) a wake-up collect runs as each request of the '
          'open in turn leaves: the open gives the chat', () {
        return sweep(
          'W3 $scenario',
          scenario,
          collectAtRequest(),
          mustOpen: true,
        );
      }, timeout: long);
    }
  });

  group('one chat, the state save writing and then failing', () {
    for (final scenario in ['alone', 'at once', 'bob made it']) {
      test('S1 ($scenario) each history call of the open in turn does its '
          'work and then fails, once', () {
        return sweep('S1 $scenario', scenario, historyFailsAfterWriting());
      }, timeout: long);
      test('S2 ($scenario) each history call of the open in turn does its '
          'work and the app is killed', () {
        return sweep('S2 $scenario', scenario, historyDiesAfterWriting());
      }, timeout: long);
    }
  });

  group('faults on both phones in one round', () {
    void failOnce(Phone b, int? at) {
      var seen = 0;
      b.faults.on = (call, inv) {
        if (isStoreCall(call) && seen++ == at) {
          throw KeysError('the store failed once at $call');
        }
      };
    }

    void dieThere(Phone b, int? at) {
      var seen = 0;
      b.faults.on = (call, inv) {
        if (isStoreCall(call) && seen++ == at) {
          b.faults.die(call);
        }
      };
    }

    test('B1 both open at once and the same store call in turn fails once '
        'on each phone', () {
      return sweep(
        'B1',
        'at once',
        storeFault(isStoreCall),
        onBob: failOnce,
      );
    }, timeout: long);
    test('B2 both open at once and both apps are killed at the same store '
        'call in turn', () {
      return sweep(
        'B2',
        'at once',
        storeFault(isStoreCall, kill: true),
        onBob: dieThere,
      );
    }, timeout: long);
    test('B3 both open at once; the link of one fails at each request in '
        'turn (answer lost) and the other is killed at the same store '
        'call', () {
      return sweep(
        'B3',
        'at once',
        wireFault(loseAnswer: true),
        onBob: dieThere,
      );
    }, timeout: long);
  });

  group('an open to one peer beside work for another', () {
    /// Alice does [scenario] with Bob ('open': she starts the chat;
    /// 'join': she collects his invitation and first message), and at
    /// each step in turn she also taps Start chat with Carol. Nothing
    /// fails, so both must work: one chat with each, a message each way.
    Future<void> carolSweep(
      String name,
      String scenario, {
      required bool atRequest,
    }) async {
      final bad = <String>[];
      var n = -1;
      var round = 0;
      for (int? at; n < 0 || at! < n + 1; at = (at ?? -1) + 1) {
        final s = await TestServer.start();
        servers.add(s);
        final tag = 'x${round++}-';
        final a = phone('alice-phone', base: s.base, tag: tag);
        final b = phone('bob-phone', base: s.base, tag: tag);
        final c = phone('carol-phone', base: s.base, tag: tag);
        final alice = await a.start();
        final bob = await b.start();
        await c.start();
        final aMust = <String>[];
        if (scenario == 'join') {
          final cb = await bob.open(a.name);
          await bob.send(cb, 'first');
          aMust.add('first');
        }
        Object? resC;
        Object? resB;
        Future<void> extra() async {
          try {
            resC = await alice.open(c.name);
          } on Object catch (e) {
            resC = e;
          }
        }

        final inject = atRequest
            ? alsoAtRequest(extra)
            : alsoAtStoreCall(extra);
        final f = await inject(a, at, () async {
          if (scenario == 'join') {
            await alice.collect();
          } else {
            try {
              resB = await alice.open(b.name);
            } on Object catch (e) {
              resB = e;
            }
          }
        });
        if (at == null) {
          n = f.seen;
        }
        final problems = <String>[];
        if (f.hit != null && resC is! Conversation) {
          problems.add('nothing failed and open(carol) threw: $resC');
        }
        if (scenario == 'open' && resB is! Conversation) {
          problems.add('nothing failed and open(bob) threw: $resB');
        }
        if (f.threw != null) {
          problems.add('the collect threw: ${f.threw}');
        }
        problems
          ..addAll(await oneChat(a, c, aHolds: 2, ping: 'pong'))
          ..addAll(await oneChat(a, b, aMustHave: aMust, aHolds: 2));
        if (problems.isNotEmpty) {
          bad.add(
            '$name at $at (${f.hit}): ${problems.join('; ')}\n'
            '    alice: ${a.events}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
        }
        for (final p in [a, b, c]) {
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

    for (final scenario in ['open', 'join']) {
      test('X1 ($scenario with Bob) Start chat with Carol at each call on '
          'the stores in turn: both chats work', () {
        return carolSweep('X1 $scenario', scenario, atRequest: false);
      }, timeout: long);
      test('X2 ($scenario with Bob) Start chat with Carol as each request '
          'in turn leaves: both chats work', () {
        return carolSweep('X2 $scenario', scenario, atRequest: true);
      }, timeout: long);
    }
  });

  group('rejoins', () {
    /// Dana and Bob in one chat, a message read each way, nothing waiting.
    Future<(Client, Client, Conversation, Conversation)> chat(
      Phone d,
      Phone b,
    ) async {
      final dana = await d.start();
      final bob = await b.start();
      final c = await dana.open(b.name);
      await bob.collect();
      await dana.send(c, 'one');
      await bob.collect();
      final his = bob.keys.conversations().single;
      await bob.send(his, 'zero');
      for (var i = 0; i < 2; i++) {
        await dana.collect();
        await settle(dana);
        await settle(bob);
        await bob.collect();
      }
      await settle(dana);
      await settle(bob);
      return (dana, bob, c, his);
    }

    /// The phone's key change reaches the server, its answer is lost and
    /// its held copy is gone: it must rejoin.
    Future<void> mustRejoin(Phone p, Client cl, Uint8List id) async {
      p.wire.loseNextPostAnswer = true;
      try {
        await cl.refreshKeys(cl.keys.conversation(id));
      } on MailboxError {
        // The answer was lost.
      }
      await p.realKeys.conversation(id).discard();
    }

    Future<List<String>> talk(
      Phone d,
      Phone b,
      Uint8List id,
      String tag,
    ) async {
      final problems = <String>[];
      final dana = d.client!;
      final bob = b.client!;
      for (var i = 0; i < 4; i++) {
        problems
          ..addAll(await finish(dana, times: 1))
          ..addAll(await finish(bob, times: 1));
      }
      try {
        await dana.send(dana.keys.conversation(id), 't$tag');
      } on Object catch (e) {
        problems.add('Dana cannot send: $e');
      }
      await finish(bob, times: 2);
      try {
        await bob.send(bob.keys.conversation(id), 'u$tag');
      } on Object catch (e) {
        problems.add('Bob cannot send: $e');
      }
      await finish(dana, times: 2);
      await finish(bob, times: 1);
      if (b.got.where((t) => t == 't$tag').length != 1) {
        problems.add('Bob was handed ${b.got}, not t$tag once');
      }
      if (d.got.where((t) => t == 'u$tag').length != 1) {
        problems.add('Dana was handed ${d.got}, not u$tag once');
      }
      for (final p in [d, b]) {
        if (p.realKeys.conversations().length != 1) {
          problems.add(
            '${p.name} holds ${p.realKeys.conversations().length} '
            'conversations',
          );
        }
        if (p.told.isNotEmpty) {
          problems.add('${p.name} shows a row for unreadable messages');
        }
      }
      return problems;
    }

    test('R5 both phones must rejoin and collect at once: nothing was '
        'written meanwhile, so nothing is lost and a message is read each '
        'way', () async {
      final d = phone('dana-phone');
      final b = phone('bob-phone');
      final (dana, bob, c, _) = await chat(d, b);
      await mustRejoin(d, dana, c.id);
      await bob.collect();
      await settle(bob);
      await mustRejoin(b, bob, c.id);
      await Future.wait([
        dana.collect().then<void>((_) {}, onError: (Object _) {}),
        bob.collect().then<void>((_) {}, onError: (Object _) {}),
      ]);
      final problems = await talk(d, b, c.id, '');
      expect(
        problems,
        isEmpty,
        reason: '${problems.join('\n')}\ndana: ${d.events}\nbob: ${b.events}',
      );
    });

    /// Dana must rejoin; at each step of her collect she also taps the
    /// chat with Bob open. She must be given that chat, and never a
    /// second one.
    Future<void> openInRejoin(String name, {required bool atRequest}) async {
      final bad = <String>[];
      var n = -1;
      var round = 0;
      for (int? at; n < 0 || at! < n; at = (at ?? -1) + 1) {
        final s = await TestServer.start();
        servers.add(s);
        final tag = 'q${round++}-';
        final d = phone('dana-phone', base: s.base, tag: tag);
        final b = phone('bob-phone', base: s.base, tag: tag);
        final (dana, _, c, _) = await chat(d, b);
        await mustRejoin(d, dana, c.id);
        Object? res;
        Future<void> extra() async {
          try {
            res = await dana.open(b.name);
          } on Object catch (e) {
            res = e;
          }
        }

        final inject = atRequest
            ? alsoAtRequest(extra)
            : alsoAtStoreCall(extra);
        final f = await inject(d, at, dana.collect);
        if (at == null) {
          n = f.seen;
        }
        final problems = <String>[];
        if (f.hit != null) {
          final r = res;
          if (r is! Conversation) {
            problems.add('nothing failed and open threw: $r');
          } else if (conversationKey(r.id) != conversationKey(c.id)) {
            problems.add('open gave another conversation');
          }
        }
        problems.addAll(await talk(d, b, c.id, ''));
        if (problems.isNotEmpty) {
          bad.add(
            '$name at $at (${f.hit}): ${problems.join('; ')}\n'
            '    dana: ${d.events}\n    bob: ${b.events}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
        }
        for (final p in [d, b]) {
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

    test('R6 Dana taps the chat open at each call on her stores in turn '
        'while her collect rejoins it: she is given that chat', () {
      return openInRejoin('R6', atRequest: false);
    }, timeout: long);
    test('R7 the same as each request in turn leaves', () {
      return openInRejoin('R7', atRequest: true);
    }, timeout: long);
  });

  group('the chat already held', () {
    test('H1 two chats made before ids were worked out, one by each phone '
        '(both tapped Start chat at once, P3): after the upgrade each '
        'taps Start chat, and the two are given the same chat', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      var alice = await a.start();
      var bob = await b.start();
      // What open did before ae500b6d, on each phone: a random id; each
      // then joined the other's by its welcome.
      final kpB = (await alice.mailbox.takeKeyPackage(bob.device))!;
      final kpA = (await bob.mailbox.takeKeyPackage(alice.device))!;
      final x = await a.realKeys.start();
      final y = await b.realKeys.start();
      final cx = await x.add([kpB]);
      final cy = await y.add([kpA]);
      expect(
        await alice.mailbox.sendCommit(
          to: [bob.device],
          conversation: x.id,
          epoch: BigInt.one,
          commit: cx.commit,
          groupInfo: cx.snapshot.groupInfo,
        ),
        isTrue,
      );
      expect(
        await bob.mailbox.sendCommit(
          to: [alice.device],
          conversation: y.id,
          epoch: BigInt.one,
          commit: cy.commit,
          groupInfo: cy.snapshot.groupInfo,
        ),
        isTrue,
      );
      await x.confirm();
      await y.confirm();
      await b.realKeys.join(cx.welcome!);
      await a.realKeys.join(cy.welcome!);
      alice = await a.restart();
      bob = await b.restart();
      // Both old chats work, as they did.
      await alice.send(alice.keys.conversation(x.id), 'in-x');
      await alice.send(alice.keys.conversation(y.id), 'in-y');
      await finish(bob);
      expect(b.got.toSet(), {'in-x', 'in-y'}, reason: '${b.events}');
      final hers = await alice.open(b.name);
      final his = await bob.open(a.name);
      expect(
        conversationKey(his.id),
        conversationKey(hers.id),
        reason:
            'x ${conversationKey(x.id)} y ${conversationKey(y.id)}\n'
            'alice: ${a.events}\nbob: ${b.events}',
      );
    });
  });

  group('a welcome whose sender cannot be found', () {
    Future<Uint8List> welcomeFrom(Phone m, Client mallory, String to) async {
      final kp = await mallory.mailbox.takeKeyPackage(to);
      final fake = await m.realKeys.start();
      final change = await fake.add([kp!]);
      await fake.confirm();
      return change.welcome!;
    }

    test('D1 a third phone posts Bob a welcome naming as its sender a '
        'Device the server does not hold; Alice then writes to Bob in '
        'their chat: Bob reads her message', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final m = phone('mallory-phone');
      final alice = await a.start();
      final bob = await b.start();
      final mallory = await m.start();
      final c = await alice.open(b.name);
      await finish(bob, times: 1);
      await alice.send(c, 'one');
      await finish(bob, times: 1);
      expect(b.got, ['one']);
      final bytes = await welcomeFrom(m, mallory, bob.device);
      m.wire.rewrite = (body) => body.replaceAll(
        'Device/${mallory.device}',
        'Device/no-such-device-37',
      );
      await mallory.mailbox.send(
        to: bob.device,
        label: Label.welcome,
        bytes: bytes,
      );
      m.wire.rewrite = null;
      await alice.send(c, 'two');
      final problems = await finish(bob, times: 4);
      expect(
        b.got,
        ['one', 'two'],
        reason: '${problems.join('\n')}\nbob: ${b.events}',
      );
    });

    test('D2 a third phone sends Bob a welcome and then removes its own '
        'Device from the server; Alice then writes to Bob in their chat: '
        'Bob reads her message', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final m = phone('mallory-phone');
      final alice = await a.start();
      final bob = await b.start();
      final mallory = await m.start();
      final c = await alice.open(b.name);
      await finish(bob, times: 1);
      await alice.send(c, 'one');
      await finish(bob, times: 1);
      expect(b.got, ['one']);
      await mallory.mailbox.send(
        to: bob.device,
        label: Label.welcome,
        bytes: await welcomeFrom(m, mallory, bob.device),
      );
      final gone = await http.delete(
        server.base.resolve('Device/${mallory.device}'),
      );
      // ignore: avoid_print
      print('D2: DELETE Device answered ${gone.statusCode}');
      expect(
        await bob.mailbox
            .signingKeyOf(mallory.device)
            .then<Object?>(
              (k) => k,
              onError: (Object e) => 'threw',
            ),
        // Null since the fix: the server's 410 for a deleted Device is
        // read as "no such Device". The review wrote 'threw' here, the
        // fault itself (a missing Device thrown like a dead link).
        isNull,
        reason: 'the harness: the Device is still on the server',
      );
      await alice.send(c, 'two');
      final problems = await finish(bob, times: 4);
      expect(
        b.got,
        ['one', 'two'],
        reason: '${problems.join('\n')}\nbob: ${b.events}',
      );
    });
  });

  group('an open while a wake-up collect runs, single cases', () {
    for (final call in ['k:start', 'k:start:after', 'c:add']) {
      test('W4 ($call) Alice taps Start chat with Bob, nobody else '
          'involved, and a wake-up collect starts on her phone as her '
          'open reaches $call on the key store. Nothing fails: she is '
          'given the chat, her phone holds it, and a message goes each '
          'way', () async {
        final a = phone('alice-phone');
        final b = phone('bob-phone');
        final alice = await a.start();
        await b.start();
        var fired = false;
        Future<void>? extra;
        a.faults.on = (c, inv) {
          if (c == call && !fired) {
            fired = true;
            extra = alice.collect().then<void>((_) {}, onError: (Object _) {});
          }
        };
        Object? res;
        try {
          res = await alice.open(b.name);
        } on Object catch (e) {
          res = e;
        }
        a.faults.on = null;
        await extra;
        expect(fired, isTrue, reason: 'the harness: $call was not reached');
        final problems = [
          if (res is! Conversation) 'nothing failed and alice.open threw: $res',
          ...await oneChat(a, b),
        ];
        expect(
          problems,
          isEmpty,
          reason:
              '${problems.join('\n')}\n'
              'alice: ${a.events}\nbob: ${b.events}',
        );
      });
    }
  });

  group('an unchecked join whose sender cannot be found', () {
    test('D3 Bob joins the invitation of a third phone into their own '
        'chat and his app is killed just after the join; the third phone '
        'then removes its Device from the server. Bob starts again and '
        'Alice writes to him in their chat: Bob reads her message, and '
        'can open his chat with Alice', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      final m = phone('mallory-phone');
      final alice = await a.start();
      var bob = await b.start();
      final mallory = await m.start();
      final c = await alice.open(b.name);
      await finish(bob, times: 1);
      await alice.send(c, 'one');
      await finish(bob, times: 1);
      expect(b.got, ['one']);
      await mallory.open(b.name);
      var died = false;
      b.faults.on = (call, inv) {
        if (call == 'k:join:after') {
          died = true;
          b.faults.die(call);
        }
      };
      try {
        await bob.collect();
      } on Object {
        // Killed.
      }
      expect(died, isTrue, reason: 'the harness: no join was reached');
      final gone = await http.delete(
        server.base.resolve('Device/${mallory.device}'),
      );
      expect(gone.statusCode, 204, reason: 'the harness: Device not removed');
      bob = await b.restart();
      await alice.send(c, 'two');
      final problems = await finish(bob, times: 4);
      Object? opened;
      try {
        opened = await bob.open(a.name);
      } on Object catch (e) {
        opened = e;
      }
      expect(
        [b.got, opened is Conversation],
        [
          ['one', 'two'],
          true,
        ],
        reason: 'open gave $opened\n${problems.join('\n')}\nbob: ${b.events}',
      );
    });
  });

  group('Start chat tapped while the invitation is being collected', () {
    /// Bob made the chat and wrote in it. Alice's collect reads his
    /// invitation, and at each step in turn she also taps Start chat with
    /// Bob. Nothing fails: she is given the chat, and reads his message.
    Future<void> sameSweep(String name, {required bool atRequest}) async {
      final bad = <String>[];
      var n = -1;
      var round = 0;
      for (int? at; n < 0 || at! < n + 1; at = (at ?? -1) + 1) {
        final s = await TestServer.start();
        servers.add(s);
        final tag = 'y${round++}-';
        final a = phone('alice-phone', base: s.base, tag: tag);
        final b = phone('bob-phone', base: s.base, tag: tag);
        final alice = await a.start();
        final bob = await b.start();
        final cb = await bob.open(a.name);
        await bob.send(cb, 'first');
        Object? res;
        Future<void> extra() async {
          try {
            res = await alice.open(b.name);
          } on Object catch (e) {
            res = e;
          }
        }

        final inject = atRequest
            ? alsoAtRequest(extra)
            : alsoAtStoreCall(extra);
        final f = await inject(a, at, alice.collect);
        if (at == null) {
          n = f.seen;
        }
        final problems = <String>[];
        if (f.hit != null) {
          final r = res;
          if (r is! Conversation) {
            problems.add('nothing failed and alice.open threw: $r');
          } else if (conversationKey(r.id) != conversationKey(cb.id)) {
            problems.add('alice.open gave another conversation');
          }
        }
        if (f.threw != null) {
          problems.add('the collect threw: ${f.threw}');
        }
        problems.addAll(await oneChat(a, b, aMustHave: ['first']));
        if (problems.isNotEmpty) {
          bad.add(
            '$name at $at (${f.hit}): ${problems.join('; ')}\n'
            '    alice: ${a.events}\n    bob: ${b.events}',
          );
          // ignore: avoid_print
          print('BAD ${bad.last}');
        }
        for (final p in [a, b]) {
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

    test('Y1 at each call on her stores in turn', () {
      return sameSweep('Y1', atRequest: false);
    }, timeout: long);
    test('Y2 as each request in turn leaves', () {
      return sameSweep('Y2', atRequest: true);
    }, timeout: long);
  });

  group('an open while a wake-up collect runs, then a restart', () {
    test('W5 a wake-up collect starts on Alice as her open to Bob reaches '
        'the key store (k:start); she is given the chat and writes in it. '
        'Her app is then closed and started again, and Bob writes: she '
        'reads his message, and Start chat gives the same chat', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      var alice = await a.start();
      final bob = await b.start();
      var fired = false;
      Future<void>? extra;
      a.faults.on = (c, inv) {
        if (c == 'k:start' && !fired) {
          fired = true;
          extra = alice.collect().then<void>((_) {}, onError: (Object _) {});
        }
      };
      final c = await alice.open(b.name);
      a.faults.on = null;
      await extra;
      expect(fired, isTrue, reason: 'the harness: k:start was not reached');
      await alice.send(c, 'hello');
      await finish(bob, times: 2);
      expect(b.got, ['hello'], reason: 'bob: ${b.events}');
      await finish(alice, times: 1);
      alice = await a.restart();
      final cb = await bob.open(a.name);
      expect(conversationKey(cb.id), conversationKey(c.id));
      await bob.send(cb, 'after');
      final problems = await finish(alice);
      Object? again;
      try {
        again = await alice.open(b.name);
      } on Object catch (e) {
        again = e;
      }
      expect(
        [
          a.got,
          if (again is Conversation) conversationKey(again.id) else '$again',
        ],
        [
          ['after'],
          conversationKey(c.id),
        ],
        reason: '${problems.join('\n')}\nalice: ${a.events}',
      );
    });
  });

  group('an open while a wake-up collect runs, then a restart, nothing '
      'from the peer', () {
    test('W6 a wake-up collect starts on Alice as her open to Bob reaches '
        'the key store (k:start); she is given the chat and writes in it, '
        'and Bob reads it. Her app is closed and started again: the phone '
        'still lists the chat, Start chat gives it, and she can write in '
        'it', () async {
      final a = phone('alice-phone');
      final b = phone('bob-phone');
      var alice = await a.start();
      final bob = await b.start();
      var fired = false;
      Future<void>? extra;
      a.faults.on = (c, inv) {
        if (c == 'k:start' && !fired) {
          fired = true;
          extra = alice.collect().then<void>((_) {}, onError: (Object _) {});
        }
      };
      final c = await alice.open(b.name);
      a.faults.on = null;
      await extra;
      expect(fired, isTrue, reason: 'the harness: k:start was not reached');
      await alice.send(c, 'hello');
      await finish(bob, times: 2);
      expect(b.got, ['hello'], reason: 'bob: ${b.events}');
      await finish(alice, times: 1);
      alice = await a.restart();
      final listed = [
        for (final x in alice.keys.conversations()) conversationKey(x.id),
      ];
      Object? again;
      try {
        again = await alice.open(b.name);
      } on Object catch (e) {
        again = e;
      }
      Object? sent;
      if (again is Conversation) {
        try {
          await alice.send(again, 'again');
          sent = 'sent';
        } on Object catch (e) {
          sent = e;
        }
        await finish(bob, times: 2);
      }
      expect(
        [
          listed,
          if (again is Conversation) conversationKey(again.id) else '$again',
          '$sent',
          b.got,
        ],
        [
          [conversationKey(c.id)],
          conversationKey(c.id),
          'sent',
          ['hello', 'again'],
        ],
        reason: 'alice: ${a.events}\nbob: ${b.events}',
      );
    });
  });
}
