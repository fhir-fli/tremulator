// Thirty-fifth fresh review of F01 step 3 (2026-12-29, against 7a69ad51):
// new tests against the fixes to the thirty-fourth review. A tests attack
// the row kept in place of messages that cannot be read (the purge, the
// marks, paging); K tests fail or kill the app at every call on its own
// stores in turn; C tests look for one blob that stops every later
// collect, and for a wrong `commit-unanswered`; W, E and G are a welcome,
// the replaced rejoin snapshot and a wrongly labelled blob. The harness is
// copied from review34_test.dart, with a key vault whose seal can be held
// and a key store that can fail after a join is done.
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
import 'package:tremulator_client/src/content.dart';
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
    _f.check('h:${MirrorSystem.getName(invocation.memberName)}', invocation);
    return reflect(_inner).delegate(invocation);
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
    return _w(await _inner.start(id: id));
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

/// The phone's key hardware, whose next seal can be held: the real one is
/// a call into the phone's keystore, and takes as long as it takes.
class GatedVault implements KeyVault {
  GatedVault(this._inner);
  final FileKeyVault _inner;
  Completer<void>? _hold;

  /// Seals held so far.
  int held = 0;

  /// Holds the next seal until the returned function is called.
  void Function() holdNextSeal() {
    final h = _hold = Completer<void>();
    return () {
      if (!h.isCompleted) {
        h.complete();
      }
    };
  }

  @override
  Future<Uint8List> seal(String name, Uint8List plain) async {
    final h = _hold;
    if (h != null) {
      _hold = null;
      held++;
      await h.future;
    }
    return _inner.seal(name, plain);
  }

  @override
  Future<void> make(String name) => _inner.make(name);

  @override
  Future<Uint8List> open(String name, Uint8List sealed) =>
      _inner.open(name, sealed);

  @override
  Future<void> delete(String name) => _inner.delete(name);

  @override
  Future<List<String>> names(String prefix) => _inner.names(prefix);
}

/// A [Wire] that dies with its app, can die at an acknowledgement, can
/// answer chosen commit reads as a server holding none would, and notes
/// the label of everything posted.
class TestWire extends Wire {
  TestWire(this._f, this.posted);
  final Faults _f;

  /// The label of each Communication posted, in order.
  final List<String> posted;

  /// The app dies as its next acknowledgement leaves, the server never
  /// seeing it.
  bool dieAtDelete = false;

  /// Commit reads whose identifier ends in one of these are answered with
  /// an empty search result.
  final Set<String> withhold = {};
  int withheld = 0;

  /// Requests made since a test last set this to 0.
  int requests = 0;

  /// The request made when [requests] is this fails as a dead link's
  /// would; with [loseAnswer] it reaches the server first and only its
  /// answer is lost.
  int? failRequestAt;
  bool loseAnswer = false;

  /// The request [failRequestAt] failed.
  String? failedRequest;

  /// The oldest blob of the next collect answer, and that same blob in
  /// every answer after, is given a stored time this much earlier.
  Duration? ageOldest;
  String? _aged;

  Future<http.StreamedResponse> _older(http.StreamedResponse r) async {
    final text = await r.stream.bytesToString();
    var out = text;
    if (text.isNotEmpty) {
      final json = jsonDecode(text) as Map<String, dynamic>;
      for (final e in (json['entry'] as List<dynamic>?) ?? const []) {
        final resource =
            (e as Map<String, dynamic>)['resource'] as Map<String, dynamic>;
        final id = resource['id'] as String;
        _aged ??= id;
        if (id == _aged) {
          final meta = resource['meta'] as Map<String, dynamic>;
          meta['lastUpdated'] = DateTime.parse(
            meta['lastUpdated'] as String,
          ).toUtc().subtract(ageOldest!).toIso8601String();
        }
      }
      out = jsonEncode(json);
    }
    final bytes = utf8.encode(out);
    return http.StreamedResponse(
      Stream.value(bytes),
      r.statusCode,
      contentLength: bytes.length,
      request: r.request,
      headers: {...r.headers, 'content-length': '${bytes.length}'},
      reasonPhrase: r.reasonPhrase,
    );
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_f.dead) {
      throw http.ClientException('dead', request.url);
    }
    if (request.method == 'DELETE' && dieAtDelete) {
      _f.dead = true;
      throw http.ClientException('dead', request.url);
    }
    if (requests++ == failRequestAt) {
      final q = request.url.queryParameters;
      failedRequest =
          '${request.method} ${request.url.pathSegments.last}'
          '${q.containsKey('identifier') ? ' by identifier' : ''}'
          '${q.containsKey('recipient') ? ' by recipient' : ''}'
          '${loseAnswer ? ', answer lost' : ''}';
      if (!loseAnswer) {
        throw http.ClientException('link down', request.url);
      }
      final r = await super.send(request);
      await r.stream.drain<void>();
      throw http.ClientException('answer lost', request.url);
    }
    final identifier = request.url.queryParameters['identifier'] ?? '';
    if (request.method == 'GET' &&
        identifier.contains(commitSystem) &&
        withhold.any(identifier.endsWith)) {
      withheld++;
      final body = utf8.encode(
        '{"resourceType":"Bundle","type":"searchset","total":0}',
      );
      return http.StreamedResponse(
        Stream.value(body),
        200,
        contentLength: body.length,
        request: request,
        headers: {
          'content-type': 'application/fhir+json',
          'date': HttpDate.format(DateTime.now()),
        },
      );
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
    if (ageOldest != null &&
        request.method == 'GET' &&
        request.url.queryParameters.containsKey('recipient') &&
        request.url.queryParameters['status'] == 'in-progress') {
      return _older(r);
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
  late final GatedVault vault = GatedVault(FileKeyVault('${dir.path}/vault'));
  final List<Map<String, Object?>> log = [];

  /// Every chat text handed on, over every run of the app.
  final List<String> got = [];
  final List<Tick> ticks = [];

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

  Future<History> openRealHistory() => openHistory(
    dbPath: '${dir.path}/history.db',
    storageKey: storageKey,
    account: name,
    vault: vault,
  );

  /// How long after a collect that failed or broke off the app collects
  /// again on its own. A sweep sets it past its own end, so the only
  /// collects are the ones it asks for and waits on: a collect asked for
  /// while one the timer started is running returns 0 at once.
  static Duration retry = const Duration(seconds: 2);

  Future<Client> start({
    Duration limit = const Duration(days: 10),
    Duration? collectRetry,
  }) async {
    faults = Faults();
    wire = TestWire(faults, posted);
    realKeys = await KeyStore.open(
      dbPath: '${dir.path}/keys.db',
      storageKey: storageKey,
      identity: await identity,
    );
    realHistory = await openRealHistory();
    final c = client = await Client.start(
      keys: FaultyKeys(realKeys, faults),
      history: FaultyHistory(realHistory, faults),
      mailbox: Mailbox(base: base, client: wire, uptime: uptime),
      report: log.add,
      collectRetry: collectRetry ?? retry,
      bootCount: () => 3,
      limit: limit,
    );
    c.incoming.listen((m) {
      if (m.label != Label.call) {
        got.add(m.text);
      }
    });
    c.ticks.listen(ticks.add);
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

  Future<Client> restart({
    Duration limit = const Duration(days: 10),
  }) async {
    await kill();
    return start(limit: limit);
  }

  List<Object?> get events => [for (final e in log) e['event']];

  int count(String event) => events.where((e) => e == event).length;
}

/// Makes [dana] need a rejoin at her next catch-up of [c]: her key change
/// reaches the server, its answer is lost, and her held copy goes.
Future<void> breakStep(Phone d, Client dana, Conversation c) async {
  d.wire.loseNextPostAnswer = true;
  await expectLater(
    dana.refreshKeys(dana.keys.conversation(c.id)),
    throwsA(isA<MailboxError>()),
  );
  await d.realKeys.conversation(c.id).discard();
}

List<ChatMessage> rows(Client dana, Conversation c) => [
  // Every message kept, not the newest 50: a sweep keeps more than that.
  for (final m in dana.messages(c.id, limit: 100000))
    if (m.unreadable > 0) m,
];

Uint8List bytesOf(String s) => Uint8List.fromList(utf8.encode(s));

/// Whether [call] is one that writes to the history through its queue (one
/// write at a time, in the order asked).
bool isHistoryWrite(String call) => const {
  'h:move',
  'h:keep',
  'h:mark',
  'h:update',
}.contains(call);

/// What one faulted run of [op] did: the store calls [pick] chose that
/// were made, the one that failed, and what [op] threw.
typedef Faulted = ({int seen, String? hit, Object? threw});

/// Runs [op] with the [at]th store call that [pick] chooses made to fail
/// once, or, with [kill], to be the last thing the app does.
Future<Faulted> faulted(
  Phone p,
  Client cl,
  int? at,
  bool Function(String call) pick,
  Future<void> Function() op, {
  bool kill = false,
}) async {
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
  if (!p.faults.dead) {
    // What the call started and nobody waits for (ticks) is part of it.
    await settle(cl);
  }
  p.faults.on = null;
  return (seen: seen, hit: hit, threw: threw);
}

void nothing() {}

/// One way to make one thing fail during a call: the [at]th of them.
typedef Inject =
    Future<Faulted> Function(
      Phone p,
      Client cl,
      int? at,
      Future<void> Function() op,
    );

/// The [at]th store call [pick] chooses fails once, or with [kill] is the
/// last thing the app does.
Inject storeFault(bool Function(String call) pick, {bool kill = false}) =>
    (p, cl, at, op) => faulted(p, cl, at, pick, op, kill: kill);

/// The [at]th request to the server fails as a dead link's would, or with
/// [loseAnswer] reaches the server and its answer is lost.
Inject wireFault({required bool loseAnswer}) => (p, cl, at, op) async {
  p.wire
    ..requests = 0
    ..failRequestAt = at
    ..loseAnswer = loseAnswer
    ..failedRequest = null;
  Object? threw;
  try {
    await op().timeout(const Duration(seconds: 60));
  } on Object catch (e) {
    threw = e;
  }
  await settle(cl);
  final seen = p.wire.requests;
  p.wire.failRequestAt = null;
  return (seen: seen, hit: p.wire.failedRequest, threw: threw);
};

bool isKeyCall(String call) => call.startsWith('k:') || call.startsWith('c:');
bool isHistoryCall(String call) => call.startsWith('h:');
bool isStoreCall(String call) => isKeyCall(call) || isHistoryCall(call);

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review35');
  });
  final servers = <TestServer>[];
  tearDown(() async {
    await server.stop();
    for (final s in servers) {
      await s.stop();
    }
    servers.clear();
    tmp.deleteSync(recursive: true);
    Phone.retry = const Duration(seconds: 2);
  });

  /// For a sweep: no collect but the ones the test asks for.
  void noCollectsOfItsOwn() => Phone.retry = const Duration(hours: 6);

  final phones = <Phone>[];
  Phone phone(String name, {Uri? base, String tag = ''}) {
    final p = Phone(
      name,
      Directory('${tmp.path}/$tag$name')..createSync(),
      base ?? server.base,
    );
    phones.add(p);
    return p;
  }

  tearDown(() async {
    for (final p in phones) {
      if (p.client != null) {
        await p.kill();
      }
    }
    phones.clear();
  });

  /// Dana and Bob in one conversation, one message each way read and
  /// reported delivered.
  Future<(Phone, Client, Phone, Client, Conversation)> pair({
    Duration limit = const Duration(days: 10),
    Uri? base,
    String tag = '',
  }) async {
    final d = phone('dana-phone', base: base, tag: tag);
    final b = phone('bob-phone', base: base, tag: tag);
    final dana = await d.start(limit: limit);
    final bob = await b.start(limit: limit);
    final c = await dana.open('bob-phone');
    await bob.collect();
    await dana.send(c, 'one');
    await bob.collect();
    await bob.send(bob.keys.conversations().single, 'zero');
    await dana.collect();
    await settle(dana);
    await settle(bob);
    await bob.collect();
    await dana.collect();
    await settle(dana);
    await settle(bob);
    expect(b.got, ['one']);
    expect(d.got, ['zero']);
    return (d, dana, b, bob, c);
  }

  var pairs = 0;

  /// [pair] on a server of its own, every phone of an earlier one stopped:
  /// a sweep starts again clean after a round that went wrong, so one bad
  /// call does not spoil the rounds after it.
  Future<(Phone, Client, Phone, Client, Conversation)> freshPair() async {
    for (final p in phones) {
      if (p.client != null) {
        await p.kill();
        p.client = null;
      }
    }
    final s = await TestServer.start();
    servers.add(s);
    return pair(base: s.base, tag: 'p${pairs++}-');
  }

  var strangers = 0;

  /// Someone who is in no conversation of Dana's, with a group of their
  /// own under [c]'s id, moved to the epoch Dana is in: what they encrypt
  /// names her conversation and epoch and cannot be read by her.
  Future<(Client, Conversation, String)> stranger(
    Phone d,
    Conversation c,
  ) async {
    final m = phone('mallory-phone', base: d.base, tag: 'x${strangers++}-');
    final mallory = await m.start();
    final fake = await m.realKeys.start(id: c.id);
    final at = await d.realKeys.conversation(c.id).epoch();
    while (await fake.epoch() < at) {
      await fake.refreshKeys();
      await fake.confirm();
    }
    final to = await mallory.mailbox.findDevice('dana-phone');
    return (mallory, fake, to!);
  }

  /// Three collects, each with what it started: enough for anything one
  /// failure left to be finished.
  Future<List<String>> finish(Client cl) async {
    final problems = <String>[];
    for (var i = 0; i < 3; i++) {
      try {
        await cl.collect().timeout(const Duration(seconds: 60));
      } on Object catch (e) {
        problems.add('a later collect threw ${e.runtimeType}: $e');
      }
      await settle(cl);
    }
    return problems;
  }

  group('the row and the purge', () {
    /// A row due within the hour (its one lost blob stored 9 days 23 hours
    /// ago, the limit 10 days), then, three hours on by the server's
    /// clock, a second blob lost in the same epoch, stored just now.
    /// [holdSeal]: the purge that the collect's own answer starts is held
    /// at the key hardware until the collect asks the history for its
    /// first write.
    Future<void> secondLossAsTheHourEnds({required bool holdSeal}) async {
      final (d, dana, _, _, c) = await pair();
      final (mallory, fake, to) = await stranger(d, c);
      await mallory.mailbox.send(
        to: to,
        label: Label.message,
        bytes: await fake.encrypt(bytesOf('lost-old')),
      );
      d.wire.ageOldest = const Duration(days: 9, hours: 23);
      await dana.collect();
      d.wire.ageOldest = null;
      final first = rows(dana, c);
      expect(first, hasLength(1), reason: '${d.events}');
      expect(first.single.unreadable, 1);
      await mallory.mailbox.send(
        to: to,
        label: Label.message,
        bytes: await fake.encrypt(bytesOf('lost-new')),
      );
      d.wire.dateShift = const Duration(hours: 3);
      final writes = <String>[];
      var release = nothing;
      if (holdSeal) {
        release = d.vault.holdNextSeal();
      }
      d.faults.on = (call, inv) {
        if (isHistoryWrite(call)) {
          writes.add(call);
          release();
        }
      };
      try {
        await dana.collect().timeout(const Duration(seconds: 40));
      } finally {
        release();
      }
      d.faults.on = null;
      await dana.purgesSettled;
      await dana.collect();
      await dana.purgesSettled;
      final now = rows(dana, c);
      expect(
        now,
        hasLength(1),
        reason:
            'the second blob was stored seconds ago and no row stands '
            'for it; the app was told counts ${d.told}; the first row was '
            'due ${first.single.due}; history writes asked during the '
            'collect $writes; seals held ${d.vault.held}\n${d.events}',
      );
      expect(now.single.unreadable, inInclusiveRange(1, 2));
      expect(
        now.single.due.isAfter(
          DateTime.now().toUtc().add(
            const Duration(days: 9),
          ),
        ),
        isTrue,
        reason: 'due ${now.single.due}',
      );
    }

    test(
      'A1 a second message lost in an epoch whose row is in an hour '
      'that has just ended, the purge of that hour still at the key '
      'hardware when the row is looked up: a row still stands for the '
      'second',
      () => secondLossAsTheHourEnds(holdSeal: true),
    );

    test('A2 the same with nothing held (the timing as it falls on this '
        'machine): a row still stands for the second', () {
      return secondLossAsTheHourEnds(holdSeal: false);
    });

    test('A3 a blob counted in a row, its acknowledgement failing until '
        'the row has been purged: collected again it makes no new row, '
        'the app is told nothing more, and it leaves the server', () async {
      const limit = Duration(hours: 1);
      final (d, dana, _, _, c) = await pair(limit: limit);
      final (mallory, fake, to) = await stranger(d, c);
      await mallory.mailbox.send(
        to: to,
        label: Label.message,
        bytes: await fake.encrypt(bytesOf('lost')),
      );
      d.wire.failDeletes = true;
      await expectLater(dana.collect(), throwsA(isA<MailboxError>()));
      expect(rows(dana, c).single.unreadable, 1, reason: '${d.events}');
      expect(d.told, [1]);
      // Three hours on: the row's hour has ended and is purged.
      d.wire.dateShift = const Duration(hours: 3);
      await expectLater(dana.collect(), throwsA(isA<MailboxError>()));
      await dana.purgesSettled;
      expect(d.events, contains('purged'));
      expect(rows(dana, c), isEmpty);
      d.wire.failDeletes = false;
      await dana.collect();
      await dana.collect();
      expect(rows(dana, c), isEmpty, reason: '${d.events}');
      expect(d.told, [1]);
      expect(await dana.mailbox.pending(), 0);
    });

    test('A4 two rows, each with a copy left in an earlier hour by a move '
        'a death cut short, among real messages: paging through '
        'messages() by every page size shows each row once, in the order '
        'of one read of them all', () async {
      final (d, dana, _, bob, c) = await pair();
      final (mallory, fake, to) = await stranger(d, c);
      Future<void> lose(String text) async {
        await mallory.mailbox.send(
          to: to,
          label: Label.message,
          bytes: await fake.encrypt(bytesOf(text)),
        );
        await dana.collect();
      }

      await lose('x1');
      await bob.send(bob.keys.conversations().single, 'between');
      await dana.collect();
      await dana.refreshKeys(dana.keys.conversation(c.id));
      await bob.collect();
      await fake.refreshKeys();
      await fake.confirm();
      await lose('x2');
      await lose('x3');
      await bob.send(bob.keys.conversations().single, 'after');
      await dana.collect();
      final r = rows(dana, c);
      expect(
        [for (final x in r) x.unreadable]..sort(),
        [1, 2],
        reason: '${d.events}',
      );
      final all = dana.messages(c.id);
      final held = d.realHistory.messages(c.id).length;
      expect(all, hasLength(held));
      // The copies a death would leave: the same ids, earlier hours.
      for (final (i, row) in r.indexed) {
        final back = Duration(hours: 5 + 2 * i, minutes: 7 * i);
        expect(
          await d.realHistory.keep(
            conversation: c.id,
            id: row.id,
            time: row.time.subtract(back),
            due: row.due.subtract(back),
            record: row.record,
          ),
          isTrue,
        );
      }
      expect(d.realHistory.messages(c.id), hasLength(held + 2));
      expect(
        [for (final x in dana.messages(c.id)) hexOf(x.id)],
        [for (final x in all) hexOf(x.id)],
      );
      for (var n = 1; n <= all.length + 1; n++) {
        final paged = <ChatMessage>[];
        Place? from;
        while (true) {
          final page = dana.messages(c.id, olderThan: from, limit: n);
          if (page.isEmpty) {
            break;
          }
          expect(page.length, lessThanOrEqualTo(n));
          paged.addAll(page);
          from = page.last.place;
          expect(paged.length, lessThanOrEqualTo(all.length), reason: 'n=$n');
        }
        expect(
          [for (final x in paged) hexOf(x.id)],
          [for (final x in all) hexOf(x.id)],
          reason: 'pages of $n',
        );
        expect(
          [for (final x in paged) x.unreadable],
          [for (final x in all) x.unreadable],
          reason: 'pages of $n',
        );
      }
      // The next loss in each epoch removes its copy.
      await lose('x4');
      expect(d.realHistory.messages(c.id), hasLength(held + 1));
    });

    test('A5 the history fails once at each of its calls in turn while '
        'two lost blobs are counted into one row: every time the row '
        'ends two higher and the app is told each count once', () async {
      noCollectsOfItsOwn();
      final (d, dana, b, bob, c) = await pair();
      final (mallory, fake, to) = await stranger(d, c);
      final bad = <String>[];
      var count = 0;
      Future<int> round(int r, int? at) async {
        for (final t in ['p$r', 'q$r']) {
          await mallory.mailbox.send(
            to: to,
            label: Label.message,
            bytes: await fake.encrypt(bytesOf(t)),
          );
        }
        final toldBefore = d.told.length;
        final from = d.log.length;
        final f = await faulted(d, dana, at, isHistoryCall, dana.collect);
        final problems = await finish(dana);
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
            'call $at (${f.hit}): ${problems.join('; ')}\n'
            '    ${d.events.sublist(from)}',
          );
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
      print('A5: $n history calls in the collect, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
      // And the conversation is as it was.
      await bob.send(bob.keys.conversations().single, 'still');
      await dana.collect();
      expect(d.got.last, 'still');
      expect(b.got, ['one']);
    }, timeout: const Timeout(Duration(minutes: 20)));

    test('A6 the app is killed at each call on its history in turn while '
        'two lost blobs are counted into one row: after each restart the '
        'row is two higher, shown once', () async {
      noCollectsOfItsOwn();
      late Phone d;
      late Client dana;
      late Conversation c;
      late Client mallory;
      late Conversation fake;
      late String to;
      final bad = <String>[];
      var count = 0;
      Future<void> again() async {
        (d, dana, _, _, c) = await freshPair();
        (mallory, fake, to) = await stranger(d, c);
        count = 0;
      }

      await again();
      Future<Faulted> round(int r, int? at) async {
        final from = d.log.length;
        for (final t in ['p$r', 'q$r']) {
          await mallory.mailbox.send(
            to: to,
            label: Label.message,
            bytes: await fake.encrypt(bytesOf(t)),
          );
        }
        final f = await faulted(
          d,
          dana,
          at,
          isHistoryCall,
          dana.collect,
          kill: true,
        );
        if (d.faults.dead) {
          dana = await d.restart();
        }
        final problems = await finish(dana);
        final now = rows(dana, c);
        final seenCount = now.isEmpty ? 0 : now.single.unreadable;
        if (now.length != 1 || seenCount != count + 2) {
          problems.add(
            '${now.length} rows shown, counted $seenCount, expected '
            '${count + 2}',
          );
        }
        if (await dana.mailbox.pending() != 0) {
          problems.add('${await dana.mailbox.pending()} left on the server');
        }
        count = seenCount;
        if (problems.isNotEmpty) {
          bad.add(
            'killed at call $at (${f.hit}): ${problems.join('; ')}\n'
            '    ${d.events.sublist(from)}',
          );
          await again();
        }
        return f;
      }

      final n = (await round(0, null)).seen;
      expect(bad, isEmpty, reason: 'with no kill at all');
      for (var i = 0; i < n; i++) {
        await round(i + 1, i);
      }
      // ignore: avoid_print
      print('A6: $n history calls in the collect, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: const Timeout(Duration(minutes: 30)));
  });

  group('one store failure, at every call in turn', () {
    /// Bob writes in the epoch Dana is in, changes his key, and writes in
    /// the new epoch; [op] is what Dana's app does next, with the [at]th
    /// call [pick] chooses failing once. Every round must end with both
    /// messages handed on once, in order, no row, nothing undecryptable,
    /// no rejoin, and both phones in one epoch.
    Future<void> readSweep(Inject inject, {required bool bySend}) async {
      noCollectsOfItsOwn();
      late Phone d;
      late Client dana;
      late Phone b;
      late Client bob;
      late Conversation c;
      final bad = <String>[];
      var expected = <String>[];
      var bobExpected = <String>[];
      Future<void> again() async {
        (d, dana, b, bob, c) = await freshPair();
        expected = [...d.got];
        bobExpected = [...b.got];
      }

      await again();
      Future<int> round(int r, int? at) async {
        final from = d.log.length;
        final conv = bob.keys.conversations().single;
        await bob.collect();
        await settle(bob);
        await bob.send(conv, 'a$r');
        await bob.refreshKeys(conv);
        await bob.send(conv, 'b$r');
        final undecryptable = d.count('undecryptable');
        final rejoined = d.count('rejoined');
        final f = await inject(d, dana, at, () async {
          if (bySend) {
            await dana.send(dana.keys.conversation(c.id), 's$r');
          } else {
            await dana.collect();
          }
        });
        // A send that throws with nothing in the outbox did not happen,
        // and the app was told: the person presses send again. One that
        // throws with the message in the outbox is sent later, by the
        // client. Either way Bob is handed it once.
        if (bySend && f.threw != null && d.realHistory.outbox().isEmpty) {
          try {
            await dana.send(dana.keys.conversation(c.id), 's$r');
          } on MailboxError {
            // In the outbox.
          }
        }
        final problems = await finish(dana);
        await bob.collect();
        await settle(bob);
        await bob.collect();
        expected = [...expected, 'a$r', 'b$r'];
        if (d.got.join(',') != expected.join(',')) {
          problems.add(
            'handed on ${d.got.skip(expected.length - 2).toList()}, '
            'expected [a$r, b$r]',
          );
          expected = [...d.got];
        }
        if (bySend) {
          bobExpected = [...bobExpected, 's$r'];
          if (b.got.join(',') != bobExpected.join(',')) {
            problems.add(
              'Bob was handed ${b.got.skip(bobExpected.length - 1).toList()}'
              ', expected [s$r]; the send threw ${f.threw}',
            );
            bobExpected = [...b.got];
          }
        } else if (f.threw != null) {
          problems.add('the collect threw ${f.threw.runtimeType}: ${f.threw}');
        }
        if (rows(dana, c).isNotEmpty) {
          problems.add('a row for ${rows(dana, c).length} epochs');
        }
        if (d.count('undecryptable') != undecryptable) {
          problems.add('a blob reported undecryptable');
        }
        if (d.count('rejoined') != rejoined) {
          problems.add('rejoined');
        }
        final mine = await d.realKeys.conversation(c.id).epoch();
        final his = await b.realKeys.conversation(c.id).epoch();
        if (mine != his) {
          problems.add('Dana in epoch $mine, Bob in $his');
        }
        // After a send Bob's report on it is still on its way to her.
        if (!bySend && await dana.mailbox.pending() != 0) {
          problems.add('${await dana.mailbox.pending()} left on the server');
        }
        if (problems.isNotEmpty) {
          bad.add(
            'call $at (${f.hit}): ${problems.join('; ')}\n'
            '    ${d.events.sublist(from)}',
          );
          await again();
        }
        return f.seen;
      }

      final n = await round(0, null);
      expect(bad, isEmpty, reason: 'with no failure at all');
      expect(n, greaterThan(3));
      for (var i = 0; i < n; i++) {
        await round(i + 1, i);
      }
      // ignore: avoid_print
      print('read sweep (bySend $bySend): $n calls, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }

    test(
      'K1 the key store fails once at each of its calls in turn while a '
      "collect reads a message, applies the peer's key change and reads "
      'a message after it: nothing lost, no row, no rejoin',
      () => readSweep(storeFault(isKeyCall), bySend: false),
      timeout: const Timeout(Duration(minutes: 20)),
    );

    test(
      'K2 the history fails once at each of its calls in turn during the '
      'same collect: nothing lost, nothing twice, no row, no rejoin',
      () => readSweep(storeFault(isHistoryCall), bySend: false),
      timeout: const Timeout(Duration(minutes: 30)),
    );

    test(
      'K3 the key store fails once at each of its calls in turn while '
      "the app sends with the peer's message, key change and message "
      'waiting: what Dana sent reaches Bob once, and she reads both',
      () => readSweep(storeFault(isKeyCall), bySend: true),
      timeout: const Timeout(Duration(minutes: 20)),
    );

    /// Dana must rejoin, and Bob has written one message in the epoch she
    /// will never be in. The [at]th call [pick] chooses fails once during
    /// her collect, or with [kill] is the last thing her app does. Every
    /// round must end with one more row counted 1, that message never
    /// handed on, and a message read each way.
    Future<void> rejoinSweep(Inject inject, {bool kill = false}) async {
      noCollectsOfItsOwn();
      late Phone d;
      late Client dana;
      late Phone b;
      late Client bob;
      late Conversation c;
      final bad = <String>[];
      var rowsExpected = 0;
      Future<void> again() async {
        (d, dana, b, bob, c) = await freshPair();
        rowsExpected = 0;
      }

      await again();
      Future<int> round(int r, int? at) async {
        final from = d.log.length;
        await bob.collect();
        await settle(bob);
        await breakStep(d, dana, c);
        await bob.collect();
        await bob.send(bob.keys.conversations().single, 'lost$r');
        final toldBefore = d.told.length;
        final f = await inject(d, dana, at, dana.collect);
        if (d.faults.dead) {
          dana = await d.restart();
        }
        final problems = await finish(dana);
        rowsExpected++;
        final now = rows(dana, c);
        if (now.length != rowsExpected || now.any((x) => x.unreadable != 1)) {
          problems.add(
            'rows counted ${[for (final x in now) x.unreadable]}, '
            'expected $rowsExpected rows of 1',
          );
          rowsExpected = now.length;
        }
        if (!kill && '${d.told.sublist(toldBefore)}' != '[1]') {
          problems.add('told ${d.told.sublist(toldBefore)}, expected [1]');
        }
        if (d.got.any((t) => t.startsWith('lost'))) {
          problems.add('a lost message handed on: ${d.got}');
        }
        if (d.realKeys.conversations().length != 1) {
          problems.add('the conversation is not in the key store');
        } else {
          try {
            await dana.send(dana.keys.conversation(c.id), 't$r');
          } on Object catch (e) {
            problems.add('send threw ${e.runtimeType}: $e');
          }
          await bob.collect();
          await settle(bob);
          await bob.collect();
          if (b.got.where((t) => t == 't$r').length != 1) {
            problems.add('Bob was handed ${b.got.skip(1).toList()}, no t$r');
          }
          await bob.send(bob.keys.conversations().single, 'u$r');
          problems.addAll(await finish(dana));
          if (d.got.where((t) => t == 'u$r').length != 1) {
            problems.add('Dana was handed ${d.got.skip(1).toList()}, no u$r');
          }
          final after = rows(dana, c);
          if (after.length != rowsExpected) {
            problems.add('${after.length} rows after a message each way');
            rowsExpected = after.length;
          }
        }
        if (problems.isNotEmpty) {
          bad.add(
            '${kill ? 'killed at' : 'failed at'} call $at (${f.hit}): '
            '${problems.join('; ')}\n    ${d.events.sublist(from)}',
          );
          await again();
        }
        return f.seen;
      }

      final n = await round(0, null);
      expect(bad, isEmpty, reason: 'with no failure at all');
      expect(n, greaterThan(5));
      for (var i = 0; i < n; i++) {
        // No more than a round every 13 s: the test server answers 429
        // past 600 requests a minute, and a quick machine got there (at
        // round 56 of 75 in one run, round 9 in the next).
        final pace = Stopwatch()..start();
        await round(i + 1, i);
        final rest = const Duration(seconds: 13) - pace.elapsed;
        if (rest > Duration.zero) {
          await Future<void>.delayed(rest);
        }
      }
      // ignore: avoid_print
      print('rejoin sweep (kill $kill): $n calls, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }

    test(
      'K4 the key store fails once at each of its calls in turn while a '
      'collect rejoins, one message waiting that cannot be read: one row '
      'counted 1, told once, and the conversation works',
      () => rejoinSweep(storeFault(isKeyCall)),
      timeout: const Timeout(Duration(minutes: 30)),
    );

    test(
      'K5 the app is killed at each call on its key store and history in '
      'turn during the same collect: after the restart one row counted '
      '1, and the conversation works',
      () => rejoinSweep(storeFault(isStoreCall, kill: true), kill: true),
      timeout: const Timeout(Duration(minutes: 60)),
    );

    /// Dana must rejoin; her key store fails once at [call], made after
    /// openmls has joined and before the join's commit is kept to offer.
    /// With [restart] the app is then started again.
    Future<void> failsAfterTheJoin(
      String call, {
      bool restart = false,
      bool peerChangesKey = false,
    }) async {
      final (d, first, b, bob, c) = await pair();
      var dana = first;
      await bob.collect();
      await breakStep(d, dana, c);
      await bob.collect();
      var joined = false;
      var failed = 0;
      d.faults.on = (name, inv) {
        if (name == 'k:rejoin') {
          joined = true;
        } else if (joined && name == call && failed == 0) {
          failed++;
          throw const KeysError('the key store failed once');
        }
      };
      await dana.collect();
      await settle(dana);
      d.faults.on = null;
      expect(failed, 1, reason: '${d.events}');
      if (restart) {
        // The app goes on for a while first: it collects, and the person
        // writes, which saves the client's state again.
        await bob.send(bob.keys.conversations().single, 'unread');
        await dana.collect();
        await settle(dana);
        try {
          await dana.send(dana.keys.conversation(c.id), 'before');
        } on MailboxError {
          // In the outbox.
        }
        await settle(dana);
        dana = await d.restart();
      }
      for (var i = 0; i < 4; i++) {
        try {
          await dana.collect().timeout(const Duration(seconds: 30));
        } on MailboxError {
          // Tried again.
        }
        await settle(dana);
      }
      final unanswered = d.count('commit-unanswered');
      await bob.collect();
      if (peerChangesKey) {
        await bob.refreshKeys(bob.keys.conversations().single);
        for (var i = 0; i < 3; i++) {
          try {
            await dana.collect().timeout(const Duration(seconds: 30));
          } on MailboxError {
            // Tried again.
          }
          await settle(dana);
        }
        await bob.collect();
      }
      try {
        await dana.send(dana.keys.conversation(c.id), 'two');
      } on MailboxError {
        // In the outbox.
      }
      await bob.collect();
      await settle(bob);
      await bob.collect();
      await bob.send(bob.keys.conversations().single, 'three');
      for (var i = 0; i < 3; i++) {
        try {
          await dana.collect().timeout(const Duration(seconds: 30));
        } on MailboxError {
          // Tried again.
        }
        await settle(dana);
      }
      expect(
        'bob ${b.got.where((t) => t == 'two').length} '
            'dana ${d.got.where((t) => t == 'three').length}',
        'bob 1 dana 1',
        reason:
            'Bob was handed ${b.got}, Dana ${d.got}; commit-unanswered '
            'reported $unanswered times before the messages, '
            "${d.count('commit-unanswered')} in all; Dana's rows "
            '${[for (final r in rows(dana, c)) r.unreadable]}\n'
            'dana ${d.events}\nbob ${b.events}',
      );
    }

    test(
      'K6 the key store fails once reading the snapshot to post beside a '
      "rejoin's commit (openmls has joined, the commit is not yet kept): "
      'the next collects finish the rejoin, and a message is read each way',
      () => failsAfterTheJoin('c:snapshot'),
    );

    test(
      'K7 the same, the app started again after one more collect: a '
      'message is read each way',
      () => failsAfterTheJoin('c:snapshot', restart: true),
    );

    test(
      "K8 the key store fails once reading the epoch a rejoin's commit "
      'leads to (the next call): a message is read each way',
      () => failsAfterTheJoin('c:epoch'),
    );

    test(
      'K14 the same as K6, and then the peer changes his key: a message '
      'is read each way (how long K6 lasts)',
      () => failsAfterTheJoin('c:snapshot', peerChangesKey: true),
    );

    test('K15 the key store fails once while a message already in the '
        'outbox is sealed: the send says "not sent yet" as it does on a '
        'dead link (a MailboxError), not that it failed, and the peer is '
        'handed the message once', () async {
      final (d, dana, b, bob, c) = await pair();
      await bob.collect();
      await settle(bob);
      var queued = false;
      var failed = 0;
      d.faults.on = (name, inv) {
        if (name == 'h:queue') {
          queued = true;
        } else if (queued && name == 'c:encrypt' && failed == 0) {
          failed++;
          throw const KeysError('the key store failed once');
        }
      };
      Object? threw;
      try {
        await dana.send(dana.keys.conversation(c.id), 'two');
      } on Object catch (e) {
        threw = e;
      }
      d.faults.on = null;
      final kept = d.realHistory.outbox().length;
      await finish(dana);
      await bob.collect();
      await settle(bob);
      await bob.collect();
      expect(
        (
          failed,
          kept,
          threw is MailboxError,
          b.got.where((t) => t == 'two').length,
        ),
        (1, 1, true, 1),
        reason:
            '(failures made, messages in the outbox after the send, '
            'whether the send threw a MailboxError, times Bob was handed '
            'it); the send threw ${threw.runtimeType}: $threw',
      );
    });

    test(
      'K9 the history fails once at each of its calls in turn while a '
      'collect rejoins, one message waiting that cannot be read: one row '
      'counted 1, told once, and the conversation works',
      () => rejoinSweep(storeFault(isHistoryCall)),
      timeout: const Timeout(Duration(minutes: 40)),
    );

    test(
      'K10 the link fails at each request in turn during the same '
      'collect: one row counted 1, told once, and the conversation works',
      () => rejoinSweep(wireFault(loseAnswer: false)),
      timeout: const Timeout(Duration(minutes: 40)),
    );

    test(
      'K11 each request in turn during the same collect reaches the '
      'server and its answer is lost: one row counted 1, told once, and '
      'the conversation works',
      () => rejoinSweep(wireFault(loseAnswer: true)),
      timeout: const Timeout(Duration(minutes: 40)),
    );

    /// Bob has written in the epoch both are in; Dana changes her key,
    /// with one thing failing on the way. Every round must end with his
    /// message read once, both phones in one epoch, no row on either, no
    /// rejoin, and a message read each way.
    Future<void> ownChangeSweep(Inject inject) async {
      noCollectsOfItsOwn();
      late Phone d;
      late Client dana;
      late Phone b;
      late Client bob;
      late Conversation c;
      final bad = <String>[];
      Future<void> again() async {
        (d, dana, b, bob, c) = await freshPair();
      }

      await again();
      Future<int> round(int r, int? at) async {
        final from = d.log.length;
        final bobFrom = b.log.length;
        await bob.collect();
        await settle(bob);
        await bob.send(bob.keys.conversations().single, 'a$r');
        final f = await inject(
          d,
          dana,
          at,
          () => dana.refreshKeys(dana.keys.conversation(c.id)),
        );
        final problems = await finish(dana);
        await bob.collect();
        await settle(bob);
        try {
          await dana.send(dana.keys.conversation(c.id), 't$r');
        } on Object catch (e) {
          problems.add('send threw ${e.runtimeType}: $e');
        }
        await bob.collect();
        await settle(bob);
        await bob.collect();
        await bob.send(bob.keys.conversations().single, 'u$r');
        problems.addAll(await finish(dana));
        for (final t in ['a$r', 'u$r']) {
          if (d.got.where((x) => x == t).length != 1) {
            problems.add(
              'Dana was handed $t ${d.got.where((x) => x == t).length} times',
            );
          }
        }
        if (b.got.where((x) => x == 't$r').length != 1) {
          problems.add(
            'Bob was handed t$r ${b.got.where((x) => x == 't$r').length} times',
          );
        }
        if (rows(dana, c).isNotEmpty || rows(bob, c).isNotEmpty) {
          problems.add(
            "rows: Dana's ${[for (final x in rows(dana, c)) x.unreadable]}, "
            "Bob's ${[for (final x in rows(bob, c)) x.unreadable]}",
          );
        }
        if (d.events.sublist(from).contains('rejoined') ||
            b.events.sublist(bobFrom).contains('rejoined')) {
          problems.add('rejoined');
        }
        final mine = await d.realKeys.conversation(c.id).epoch();
        final his = await b.realKeys.conversation(c.id).epoch();
        if (mine != his) {
          problems.add('Dana in epoch $mine, Bob in $his');
        }
        if (problems.isNotEmpty) {
          bad.add(
            'call $at (${f.hit}): ${problems.join('; ')}\n'
            '    dana ${d.events.sublist(from)}\n'
            '    bob ${b.events.sublist(bobFrom)}',
          );
          await again();
        }
        return f.seen;
      }

      final n = await round(0, null);
      expect(bad, isEmpty, reason: 'with no failure at all');
      expect(n, greaterThan(3));
      for (var i = 0; i < n; i++) {
        await round(i + 1, i);
      }
      // ignore: avoid_print
      print('own change sweep: $n calls, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }

    test(
      'K12 the key store fails once at each of its calls in turn while '
      'the app changes its own key, a message waiting in the epoch: the '
      'message is read, nobody rejoins, and a message is read each way',
      () => ownChangeSweep(storeFault(isKeyCall)),
      timeout: const Timeout(Duration(minutes: 30)),
    );

    test(
      'K13 each request in turn during the same key change reaches the '
      'server and its answer is lost: the same',
      () => ownChangeSweep(wireFault(loseAnswer: true)),
      timeout: const Timeout(Duration(minutes: 30)),
    );
  });

  group('one blob or one answer that stops the rest', () {
    test("C1 the server no longer gives the commit into Dana's epoch in "
        'her conversation with Bob (lost, as the plan allows), and Bob '
        'writes in the next epoch: what Carol sends her afterwards, in '
        'another conversation, is still read', () async {
      final (d, dana, _, bob, c) = await pair();
      final cp = phone('carol-phone');
      final carol = await cp.start();
      final y = await dana.open('carol-phone');
      await carol.collect();
      await dana.send(y, 'hello carol');
      await carol.collect();
      expect(cp.got, ['hello carol']);
      final bobs = bob.keys.conversations().single;
      await bob.refreshKeys(bobs);
      await dana.collect();
      await settle(dana);
      expect(await d.realKeys.conversation(c.id).epoch(), BigInt.two);
      // From here on the server answers Dana's read of the commit into
      // epoch 2 of her conversation with Bob as if it held none.
      d.wire.withhold.add('${conversationKey(c.id)}:2');
      await bob.collect();
      await bob.refreshKeys(bobs);
      await bob.send(bobs, 'from bob, epoch 3');
      await carol.send(carol.keys.conversations().single, 'from carol');
      for (var i = 0; i < 4; i++) {
        try {
          await dana.collect().timeout(const Duration(seconds: 30));
        } on MailboxError {
          // A collect that fails is tried again.
        }
        await settle(dana);
      }
      expect(d.wire.withheld, greaterThan(0));
      expect(
        d.got,
        contains('from carol'),
        reason:
            "Carol's message waits behind Bob's on the server "
            '(${await dana.mailbox.pending()} waiting) and is never '
            'read\n${d.events}',
      );
    });

    test('C2 a stranger posts a blob that names the conversation and an '
        'epoch five past it: collects end, nobody rejoins, no commit is '
        "called unanswered, and the peer's key change and messages are "
        'read', () async {
      final (d, dana, b, bob, c) = await pair();
      final (mallory, fake, to) = await stranger(d, c);
      for (var i = 0; i < 5; i++) {
        await fake.refreshKeys();
        await fake.confirm();
      }
      final blob = await fake.encrypt(bytesOf('from nowhere'));
      expect(peekEpoch(blob), BigInt.from(6));
      await mallory.mailbox.send(to: to, label: Label.message, bytes: blob);
      for (var i = 0; i < 2; i++) {
        await dana.collect().timeout(const Duration(seconds: 30));
      }
      expect(await dana.mailbox.pending(), 0);
      expect(d.events, isNot(contains('commit-unanswered')));
      expect(d.events, isNot(contains('rejoined')));
      expect(rows(dana, c).single.unreadable, 1);
      final bobs = bob.keys.conversations().single;
      await bob.refreshKeys(bobs);
      await bob.send(bobs, 'after the change');
      await dana.collect();
      expect(d.got, ['zero', 'after the change'], reason: '${d.events}');
      await dana.send(dana.keys.conversation(c.id), 'back');
      await bob.collect();
      expect(b.got, ['one', 'back'], reason: '${b.events}');
      expect(d.events, isNot(contains('rejoined')));
    });

    test("C3 a rejoin's commit that could not be posted is kept, the app "
        'restarts, and meanwhile the peer has changed his key into the '
        'same epoch: Dana rejoins again from his, nothing is called '
        'unanswered, and the conversation works', () async {
      final (d, dana, b, bob, c) = await pair();
      await bob.collect();
      await breakStep(d, dana, c);
      await bob.collect();
      d.wire.failCommitPosts = true;
      await dana.collect();
      await settle(dana);
      expect(d.realKeys.conversations(), hasLength(1), reason: '${d.events}');
      final bobs = bob.keys.conversations().single;
      await bob.refreshKeys(bobs);
      await bob.send(bobs, 'in the epoch she is not in');
      final again = await d.restart();
      for (var i = 0; i < 3; i++) {
        try {
          await again.collect().timeout(const Duration(seconds: 30));
        } on MailboxError {
          // Tried again.
        }
        await settle(again);
      }
      expect(d.events, isNot(contains('commit-unanswered')));
      expect(rows(again, c).single.unreadable, 1, reason: '${d.events}');
      await bob.collect();
      await again.send(again.keys.conversation(c.id), 'two');
      await bob.collect();
      expect(b.got, [
        'one',
        'two',
      ], reason: 'dana ${d.events}\nbob ${b.events}');
      await bob.send(bob.keys.conversations().single, 'three');
      await again.collect();
      expect(d.got, ['zero', 'three'], reason: '${d.events}');
    });

    test('C4 the app dies after a rejoin has joined and before its commit '
        'is kept, and the peer writes meanwhile: after the restart the '
        'phone rejoins from what the server holds, one row stands for '
        'the message it could not read, and the conversation works', () async {
      final (d, dana, b, bob, c) = await pair();
      await bob.collect();
      await breakStep(d, dana, c);
      await bob.collect();
      // Killed at the first save of the client's state after the join.
      var joined = false;
      d.faults.on = (call, inv) {
        if (call == 'k:rejoin') {
          joined = true;
        } else if (joined && call == 'h:setState') {
          d.faults.die('the save that keeps the commit');
        }
      };
      try {
        await dana.collect().timeout(const Duration(seconds: 30));
      } on Object {
        // Dead.
      }
      expect(d.faults.dead, isTrue, reason: '${d.events}');
      await bob.send(bob.keys.conversations().single, 'meanwhile');
      final again = await d.restart();
      for (var i = 0; i < 3; i++) {
        try {
          await again.collect().timeout(const Duration(seconds: 30));
        } on MailboxError {
          // Tried again.
        }
        await settle(again);
      }
      expect(d.realKeys.conversations(), hasLength(1), reason: '${d.events}');
      expect(d.events, isNot(contains('commit-unanswered')));
      expect(rows(again, c).single.unreadable, 1, reason: '${d.events}');
      await bob.collect();
      await again.send(again.keys.conversation(c.id), 'two');
      await bob.collect();
      expect(
        b.got,
        ['one', 'two'],
        reason: 'dana ${d.events}\nbob ${b.events}',
      );
      await bob.send(bob.keys.conversations().single, 'three');
      await again.collect();
      expect(d.got, ['zero', 'three'], reason: '${d.events}');
      expect(rows(again, c).single.unreadable, 1);
    });
  });

  group('a stranger and the next epoch', () {
    test('C5 a stranger posts two commits under the next epoch of '
        "Dana's conversation with Bob, plainly, and a blob that names "
        'that epoch; Dana then changes her key: what Carol sends her '
        'afterwards, in another conversation, is still read', () async {
      final (d, dana, _, _, c) = await pair();
      final cp = phone('carol-phone');
      final carol = await cp.start();
      final y = await dana.open('carol-phone');
      await carol.collect();
      await dana.send(y, 'hello carol');
      await carol.collect();
      expect(cp.got, ['hello carol']);
      final (mallory, fake, to) = await stranger(d, c);
      final hex = conversationKey(c.id);
      // Bytes the server takes for MLS: the conversation's own first
      // commit and its snapshot, which anyone can read from the server.
      final opening = (await mallory.mailbox.commitAfter(c.id, BigInt.zero))!;
      final statuses = <int>[];
      var lastBody = '';
      for (var i = 0; i < 2; i++) {
        final posted = await http.post(
          server.base.replace(path: '${server.base.path}/Communication'),
          headers: {'content-type': 'application/fhir+json'},
          body: jsonEncode({
            'resourceType': 'Communication',
            'status': 'in-progress',
            'category': [
              {
                'coding': [
                  {'system': labelSystem, 'code': Label.commit.code},
                ],
              },
            ],
            'identifier': [
              {'system': commitSystem, 'value': '$hex:2'},
            ],
            'payload': [
              {
                'contentAttachment': {
                  'contentType': mlsMediaType,
                  'data': base64.encode(opening.bytes),
                },
              },
              {
                'contentAttachment': {
                  'contentType': mlsMediaType,
                  'data': base64.encode(opening.extra[0]),
                },
              },
            ],
          }),
        );
        statuses.add(posted.statusCode);
        lastBody = posted.body;
      }
      expect(statuses, [201, 201], reason: lastBody);
      Object? change;
      try {
        await dana.refreshKeys(dana.keys.conversation(c.id));
      } on MailboxError catch (e) {
        change = e;
      }
      await fake.refreshKeys();
      await fake.confirm();
      final blob = await fake.encrypt(bytesOf('from nowhere'));
      expect(peekEpoch(blob), BigInt.two);
      await mallory.mailbox.send(to: to, label: Label.message, bytes: blob);
      await carol.send(carol.keys.conversations().single, 'from carol');
      for (var i = 0; i < 4; i++) {
        try {
          await dana.collect().timeout(const Duration(seconds: 30));
        } on MailboxError {
          // A collect that fails is tried again.
        }
        await settle(dana);
      }
      expect(
        d.got,
        contains('from carol'),
        reason:
            "Carol's message waits behind the stranger's blob "
            '(${await dana.mailbox.pending()} waiting); the key change '
            'threw $change\n${d.log.skip(6).toList()}',
      );
    });
  });

  group('a welcome', () {
    test('W1 the key store fails once after openmls has joined (reading '
        "the new key's age): the welcome does not stay on the server, "
        'and the first messages are read both ways', () async {
      final d = phone('dana-phone');
      final b = phone('bob-phone');
      final dana = await d.start();
      final bob = await b.start();
      var failed = 0;
      b.faults.on = (call, inv) {
        if (call == 'k:join:after' && failed == 0) {
          failed++;
          throw const KeysError('the key store failed after the join');
        }
      };
      final c = await dana.open('bob-phone');
      await dana.send(c, 'one');
      for (var i = 0; i < 3; i++) {
        try {
          await bob.collect().timeout(const Duration(seconds: 30));
        } on MailboxError {
          // Tried again.
        }
        await settle(bob);
      }
      expect(failed, 1, reason: '${b.events}');
      expect(b.got, ['one'], reason: '${b.events}');
      expect(await bob.mailbox.pending(), 0);
      expect(b.events, isNot(contains('undecryptable')));
      await bob.send(bob.keys.conversations().single, 'zero');
      await dana.collect();
      expect(d.got, ['zero'], reason: '${d.events}');
      // And a catch-up of it finds it in step.
      await bob.refreshKeys(bob.keys.conversations().single);
      await dana.collect();
      await dana.send(c, 'two');
      await bob.collect();
      expect(b.got, ['one', 'two'], reason: '${b.events}');
      expect(b.events, isNot(contains('rejoined')));
    });
  });

  group('a welcome, one failure at every call in turn', () {
    test('W2 the key store fails once at each of its calls in turn while '
        'a collect takes a welcome and the first message: the message is '
        'read, nothing stays on the server, and the reply is read', () async {
      noCollectsOfItsOwn();
      final bad = <String>[];
      var calls = -1;
      for (var i = -1; calls < 0 || i < calls; i++) {
        final s = await TestServer.start();
        servers.add(s);
        final d = phone('dana-phone', base: s.base, tag: 'w$i-');
        final b = phone('bob-phone', base: s.base, tag: 'w$i-');
        final dana = await d.start();
        final bob = await b.start();
        final c = await dana.open('bob-phone');
        await dana.send(c, 'one');
        final f = await faulted(
          b,
          bob,
          i < 0 ? null : i,
          isKeyCall,
          bob.collect,
        );
        if (i < 0) {
          calls = f.seen;
        }
        final problems = await finish(bob);
        if (b.got.join(',') != 'one') {
          problems.add('Bob was handed ${b.got}');
        }
        if (await bob.mailbox.pending() != 0) {
          problems.add('${await bob.mailbox.pending()} left on the server');
        }
        if (b.events.contains('undecryptable')) {
          problems.add('a blob reported undecryptable');
        }
        if (b.realKeys.conversations().length != 1) {
          problems.add('${b.realKeys.conversations().length} conversations');
        } else {
          try {
            await bob.send(bob.keys.conversations().single, 'zero');
          } on Object catch (e) {
            problems.add('send threw ${e.runtimeType}: $e');
          }
          problems.addAll(await finish(dana));
          if (d.got.join(',') != 'zero') {
            problems.add('Dana was handed ${d.got}');
          }
        }
        if (problems.isNotEmpty) {
          bad.add(
            'call $i (${f.hit}): ${problems.join('; ')}\n    ${b.events}',
          );
        }
        await d.kill();
        d.client = null;
        await b.kill();
        b.client = null;
      }
      // ignore: avoid_print
      print('W2: $calls key calls in the collect, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: const Timeout(Duration(minutes: 20)));
  });

  group('the kept rejoin snapshot, refused', () {
    test('E1 the kept snapshot is damaged, and the app is killed at each '
        'call on its key store and each save of its state in turn while '
        "it is replaced by the server's: after the restart the "
        'conversation comes back and works', () async {
      noCollectsOfItsOwn();
      final bad = <String>[];
      var calls = -1;
      for (var i = 0; calls < 0 || i < calls; i++) {
        final s = await TestServer.start();
        try {
          final (d, dana, b, bob, c) = await pair(base: s.base, tag: 'e$i-');
          await bob.collect();
          await breakStep(d, dana, c);
          var failed = 0;
          d.faults.on = (call, inv) {
            if (call == 'k:rejoin' && failed == 0) {
              failed++;
              throw const KeysError('the key store failed once');
            }
          };
          await dana.collect();
          await settle(dana);
          expect(failed, 1, reason: '${d.events}');
          await d.kill();
          final h = await d.openRealHistory();
          final state =
              jsonDecode(utf8.decode(h.state('client-state')!))
                  as Map<String, Object?>;
          final rejoining = state['rejoining']! as Map<String, Object?>;
          final entry = rejoining.values.single! as Map<String, Object?>;
          final gi = bytesOfHex(entry['groupInfo']! as String);
          gi[gi.length - 3] ^= 0xff;
          entry['groupInfo'] = hexOf(gi);
          h.setState('client-state', bytesOf(jsonEncode(state)));
          await h.close();
          final again = await d.start();
          final f = await faulted(
            d,
            again,
            i,
            (call) => isKeyCall(call) || call == 'h:setState',
            again.collect,
            kill: true,
          );
          if (f.hit == null) {
            // Fewer calls than this: every one has been tried.
            calls = i;
            continue;
          }
          final third = await d.restart();
          final problems = await finish(third);
          if (d.realKeys.conversations().length != 1) {
            problems.add('the conversation is not in the key store');
          } else {
            await bob.collect();
            try {
              await third.send(third.keys.conversation(c.id), 'two');
            } on Object catch (e) {
              problems.add('send threw ${e.runtimeType}: $e');
            }
            await bob.collect();
            await settle(bob);
            await bob.collect();
            if (b.got.join(',') != 'one,two') {
              problems.add('Bob was handed ${b.got}');
            }
            await bob.send(bob.keys.conversations().single, 'three');
            problems.addAll(await finish(third));
            if (d.got.join(',') != 'zero,three') {
              problems.add('Dana was handed ${d.got}');
            }
          }
          if (problems.isNotEmpty) {
            bad.add(
              'killed at call $i (${f.hit}): ${problems.join('; ')}\n'
              '  ${d.events}',
            );
          }
          // Grow the bound while kills still land.
          if (i + 1 >= calls) {
            calls = i + 2;
          }
        } finally {
          for (final p in phones) {
            if (p.client != null) {
              await p.kill();
            }
          }
          phones.clear();
          await s.stop();
        }
      }
      // ignore: avoid_print
      print('E1: killed at each of $calls calls, ${bad.length} bad');
      expect(bad, isEmpty, reason: bad.join('\n'));
    }, timeout: const Timeout(Duration(minutes: 30)));
  });

  group('a blob under the wrong label', () {
    test(
      'G1 a chat message posted under the call label (a sender that '
      'labels wrongly, as U15b; its bytes are MIMI content, not text): '
      'the collect ends without throwing a FormatException at the app, '
      'and a message the peer sends next is read by the same collect',
      () async {
        final (d, dana, _, bob, _) = await pair();
        final conv = bob.keys.conversations().single;
        final late = await bob.prepare(conv, 'text');
        await bob.mailbox.send(
          to: late.recipients.single,
          label: Label.call,
          bytes: late.blob,
        );
        await bob.send(conv, 'next');
        Object? threw;
        try {
          await dana.collect();
        } on Object catch (e) {
          threw = e;
        }
        // Compared one by one: as a record, (threw, d.got) never equals
        // (null, [...]), since two lists are equal only if identical, and
        // the test failed with "Expected" and "Actual" printed alike.
        expect(threw, isNull, reason: '${d.events}');
        expect(d.got, ['zero', 'next'], reason: '${d.events}');
      },
    );

    test('G2 the same blob, then the same bytes under the message label: '
        'no row says a message could not be read', () async {
      final (d, dana, _, bob, c) = await pair();
      final late = await bob.prepare(bob.keys.conversations().single, 'text');
      await bob.mailbox.send(
        to: late.recipients.single,
        label: Label.call,
        bytes: late.blob,
      );
      try {
        await dana.collect();
      } on FormatException {
        // G1.
      }
      await dana.collect();
      await bob.mailbox.send(
        to: late.recipients.single,
        label: Label.message,
        bytes: late.blob,
      );
      await dana.collect();
      await dana.collect();
      expect(
        rows(dana, c),
        isEmpty,
        reason:
            'the blob was opened under the call label, and its second '
            'copy is counted as a message that could not be read\n'
            '${d.events}',
      );
    });
  });
}
