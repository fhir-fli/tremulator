// Thirty-fourth fresh review of F01 step 3 (2026-12-28, against 6f6db71d):
// attacks on the row kept in place of a message that cannot be read
// (U tests), on three suspicions the thirty-third review could not test
// (S tests), and on areas no review had reached (N tests). Each test says
// what it shows; the ones that fail at 6f6db71d are named in the review's
// report.
@Timeout(Duration(seconds: 120))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
// The wrappers forward every member but a few to the real store.
// ignore: deprecated_member_use
import 'dart:mirrors';
import 'dart:typed_data';

import 'package:cbor/cbor.dart';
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
    return _w(await _inner.join(welcome));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    _f.check('k:${MirrorSystem.getName(invocation.memberName)}', invocation);
    return reflect(_inner).delegate(invocation);
  }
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

  /// Commit reads whose identifier ends in one of these (':2' is the
  /// commit into epoch 2) are answered with an empty search result.
  final Set<String> withhold = {};
  int withheld = 0;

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
  late final FileKeyVault vault = FileKeyVault('${dir.path}/vault');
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

  Future<Client> start({
    Duration limit = const Duration(days: 10),
    Duration collectRetry = const Duration(seconds: 2),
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
      collectRetry: collectRetry,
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
  await expectLater(dana.refreshKeys(c), throwsA(isA<MailboxError>()));
  await d.realKeys.conversation(c.id).discard();
}

List<ChatMessage> rows(Client dana, Conversation c) => [
  for (final m in dana.messages(c.id))
    if (m.unreadable > 0) m,
];

bool isBlobMark(String call, Invocation inv) =>
    call == 'h:mark' && inv.positionalArguments.first == MarkKind.blob;

Uint8List bytesOf(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review34');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  final phones = <Phone>[];
  Phone phone(String name) {
    final p = Phone(
      name,
      Directory('${tmp.path}/$name')..createSync(),
      server.base,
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
  }) async {
    final d = phone('dana-phone');
    final b = phone('bob-phone');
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

  /// Dana must rejoin, and Bob has sent [text] in the epoch she will
  /// never be in: her next collect cannot read it.
  Future<void> loseOne(
    Phone d,
    Client dana,
    Client bob,
    Conversation c, {
    String text = 'meanwhile',
  }) async {
    await bob.collect();
    await breakStep(d, dana, c);
    await bob.collect();
    await bob.send(bob.keys.conversations().single, text);
  }

  /// Both phones read each other in [c] from here on.
  Future<void> flows(
    Phone d,
    Client dana,
    Phone b,
    Client bob,
    Conversation c, {
    required String why,
  }) async {
    await dana.collect();
    await dana.collect();
    await bob.collect();
    final danaBefore = d.got.length;
    final bobBefore = b.got.length;
    await dana.send(dana.keys.conversation(c.id), 'two');
    await bob.collect();
    expect(
      b.got.sublist(bobBefore),
      ['two'],
      reason: '$why\ndana ${d.events}\nbob ${b.events}',
    );
    await bob.send(bob.keys.conversations().single, 'three');
    await dana.collect();
    expect(
      d.got.sublist(danaBefore),
      ['three'],
      reason: '$why\ndana ${d.events}\nbob ${b.events}',
    );
  }

  group('the row kept in place of a message that cannot be read', () {
    test('U1 the store fails once keeping the row: the blob stays, and '
        'the next collect keeps one row counted 1', () async {
      final (d, dana, _, bob, c) = await pair();
      await loseOne(d, dana, bob, c);
      var failed = 0;
      d.faults.on = (call, inv) {
        if (call == 'h:keep' && failed == 0) {
          failed++;
          throw const KeysError('the store failed keeping the row');
        }
      };
      await dana.collect();
      expect(failed, 1, reason: '${d.events}');
      expect(rows(dana, c), isEmpty);
      await dana.collect();
      await dana.collect();
      final r = rows(dana, c);
      expect(r, hasLength(1), reason: '${d.events}');
      expect(r.single.unreadable, 1);
      expect(d.told, [1]);
      expect(d.got, ['zero']);
    });

    test('U2 the store fails once noting the blob counted, the app living '
        'on: one message lost is counted 1, not 2', () async {
      final (d, dana, _, bob, c) = await pair();
      await loseOne(d, dana, bob, c);
      var failed = 0;
      d.faults.on = (call, inv) {
        if (isBlobMark(call, inv) && failed == 0) {
          failed++;
          throw const KeysError('the store failed marking the blob');
        }
      };
      await dana.collect();
      expect(failed, 1, reason: '${d.events}');
      await dana.collect();
      await dana.collect();
      final r = rows(dana, c);
      expect(r, hasLength(1), reason: '${d.events}');
      expect(
        r.single.unreadable,
        1,
        reason: 'one blob, the app never died\ntold ${d.told}\n${d.events}',
      );
      expect(d.told, [1]);
    });

    test('U2b the store refuses to note the blob counted for five '
        'collects in a row (a vault that refuses while the phone is '
        'locked), the app living on: one message lost is counted 1', () async {
      final (d, dana, _, bob, c) = await pair();
      await loseOne(d, dana, bob, c);
      var failed = 0;
      d.faults.on = (call, inv) {
        if (isBlobMark(call, inv) && failed < 5) {
          failed++;
          throw const KeysError('the vault refused');
        }
      };
      for (var i = 0; i < 6; i++) {
        await dana.collect();
      }
      expect(failed, 5, reason: '${d.events}');
      final r = rows(dana, c);
      expect(r, hasLength(1), reason: '${d.events}');
      expect(
        r.single.unreadable,
        1,
        reason: 'one blob, the app never died\ntold ${d.told}',
      );
    });

    test('U17 two messages lost in one epoch, the first stored 9 days 23 '
        'hours ago and the second now, the limit 10 days: two hours on, a '
        'row still stands for the second', () async {
      final (d, dana, _, bob, c) = await pair();
      await bob.collect();
      await breakStep(d, dana, c);
      await bob.collect();
      final conv = bob.keys.conversations().single;
      await bob.send(conv, 'lost-old');
      await bob.send(conv, 'lost-new');
      d.wire.ageOldest = const Duration(days: 9, hours: 23);
      await dana.collect();
      await dana.collect();
      d.wire.ageOldest = null;
      final r = rows(dana, c);
      expect(r, hasLength(1), reason: '${d.events}');
      expect(r.single.unreadable, 2);
      d.wire.dateShift = const Duration(hours: 2);
      await dana.collect();
      await dana.purgesSettled;
      expect(
        rows(dana, c),
        hasLength(1),
        reason:
            'the row was due ${r.single.due}, the limit after the first; '
            'the second was stored two hours ago\n${d.events}',
      );
    });

    test('U21 the store fails once moving the row for a second lost '
        'message: the blob stays, and the next collect counts 2, told '
        'once each', () async {
      final (d, dana, _, bob, c) = await pair();
      await bob.collect();
      await breakStep(d, dana, c);
      await bob.collect();
      final conv = bob.keys.conversations().single;
      await bob.send(conv, 'lost-1');
      await bob.send(conv, 'lost-2');
      var failed = 0;
      d.faults.on = (call, inv) {
        if (call == 'h:move' && failed == 0) {
          failed++;
          throw const KeysError('the store failed moving the row');
        }
      };
      await dana.collect();
      expect(failed, 1, reason: '${d.events}');
      expect(rows(dana, c).single.unreadable, 1);
      await dana.collect();
      await dana.collect();
      expect(rows(dana, c).single.unreadable, 2, reason: '${d.events}');
      expect(d.told, [1, 2]);
    });

    test(
      'U22 a copy of the row left in the hour it was moved out of (the '
      'app died between the two writes of the move) is not shown, a '
      'page is still full, and the next loss in the epoch removes it',
      () async {
        final (d, dana, b, bob, c) = await pair();
        await bob.collect();
        await breakStep(d, dana, c);
        await bob.collect();
        final conv = bob.keys.conversations().single;
        await bob.send(conv, 'lost-1');
        final late = await bob.prepare(conv, 'lost-2');
        await dana.collect();
        await dana.collect();
        final row = rows(dana, c).single;
        final shown = dana.messages(c.id).length;
        final held = d.realHistory.messages(c.id).length;
        expect(shown, held);
        // The copy a death would leave: the same id, an earlier hour.
        await d.realHistory.keep(
          conversation: c.id,
          id: row.id,
          time: row.time.subtract(const Duration(hours: 5)),
          due: row.due.subtract(const Duration(hours: 5)),
          record: row.record,
        );
        expect(d.realHistory.messages(c.id), hasLength(held + 1));
        expect(rows(dana, c), hasLength(1));
        expect(dana.messages(c.id), hasLength(shown));
        // A page is filled with what is shown: the hidden copy takes no
        // place in it.
        for (var n = 1; n <= shown; n++) {
          final page = dana.messages(c.id, limit: n);
          expect(page, hasLength(n));
          expect({for (final m in page) hexOf(m.id)}, hasLength(n));
        }
        await bob.mailbox.send(
          to: late.recipients.single,
          label: Label.message,
          bytes: late.blob,
        );
        await dana.collect();
        expect(rows(dana, c).single.unreadable, 2, reason: '${d.events}');
        expect(d.realHistory.messages(c.id), hasLength(held));
        expect(b.got, ['one']);
      },
    );

    test('U3 killed between the row and noting the blob counted: one row '
        'after the restart, counted 1 or 2 (as documented), and the '
        'conversation works', () async {
      final (d, dana, b, bob, c) = await pair();
      await loseOne(d, dana, bob, c);
      d.faults.on = (call, inv) {
        if (isBlobMark(call, inv)) {
          d.faults.die('the blob mark');
        }
      };
      try {
        await dana.collect();
      } on Object {
        // Dead.
      }
      final again = await d.restart();
      await again.collect();
      await again.collect();
      final r = rows(again, c);
      expect(r, hasLength(1), reason: '${d.events}');
      expect(r.single.unreadable, inInclusiveRange(1, 2));
      await again.collect();
      expect(rows(again, c).single.unreadable, r.single.unreadable);
      await flows(d, again, b, bob, c, why: 'after the kill');
      expect(d.got, isNot(contains('meanwhile')));
    });

    test('U4 the acknowledgement fails after the row is kept: the next '
        'collect acknowledges it and counts nothing more', () async {
      final (d, dana, _, bob, c) = await pair();
      await loseOne(d, dana, bob, c);
      d.wire.failDeletes = true;
      await expectLater(dana.collect(), throwsA(isA<MailboxError>()));
      d.wire.failDeletes = false;
      await dana.collect();
      await dana.collect();
      final r = rows(dana, c);
      expect(r, hasLength(1), reason: '${d.events}');
      expect(r.single.unreadable, 1);
      expect(d.told, [1]);
      expect(await dana.mailbox.pending(), 0);
    });

    test('U5 killed after the blob is noted counted and before the '
        'acknowledgement: counted 1 after the restart', () async {
      final (d, dana, b, bob, c) = await pair();
      await loseOne(d, dana, bob, c);
      d.faults.on = (call, inv) {
        if (isBlobMark(call, inv)) {
          // The mark is written; the app dies at the acknowledgement.
          d.wire.dieAtDelete = true;
        }
      };
      try {
        await dana.collect();
      } on Object {
        // Dead.
      }
      expect(d.faults.dead, isTrue, reason: '${d.events}');
      final again = await d.restart();
      await again.collect();
      await again.collect();
      final r = rows(again, c);
      expect(r, hasLength(1), reason: '${d.events}');
      expect(r.single.unreadable, 1);
      expect(await again.mailbox.pending(), 0);
      await flows(d, again, b, bob, c, why: 'after the kill');
    });

    test('U6 three collects at once, two lost messages and a second copy '
        'of the first: one row counted 2, told [1, 2]', () async {
      final (d, dana, _, bob, c) = await pair();
      await bob.collect();
      await breakStep(d, dana, c);
      await bob.collect();
      final conv = bob.keys.conversations().single;
      final first = await bob.prepare(conv, 'lost-1');
      await bob.deliver(first);
      await bob.send(conv, 'lost-2');
      await bob.mailbox.send(
        to: first.recipients.single,
        label: Label.message,
        bytes: first.blob,
      );
      await Future.wait([dana.collect(), dana.collect(), dana.collect()]);
      await dana.collect();
      final r = rows(dana, c);
      expect(r, hasLength(1), reason: '${d.events}');
      expect(r.single.unreadable, 2);
      expect(d.told, [1, 2]);
      expect(d.got, ['zero']);
    });

    for (final collectFirst in [false, true]) {
      test('U7 a key change (its drain) and a collect meet the same '
          'unreadable blob, ${collectFirst ? 'the collect' : 'the drain'} '
          'started first: one row counted 1', () async {
        final (d, dana, b, bob, c) = await pair();
        final m = phone('mallory-phone');
        final mallory = await m.start();
        final fake = await m.realKeys.start(id: c.id);
        final at = await d.realKeys.conversation(c.id).epoch();
        while (await fake.epoch() < at) {
          await fake.refreshKeys();
          await fake.confirm();
        }
        final to = await mallory.mailbox.findDevice('dana-phone');
        await mallory.mailbox.send(
          to: to!,
          label: Label.message,
          bytes: await fake.encrypt(bytesOf('x')),
        );
        final conv = dana.keys.conversation(c.id);
        await Future.wait(
          collectFirst
              ? [dana.collect(), dana.refreshKeys(conv)]
              : [dana.refreshKeys(conv), dana.collect()],
        );
        await dana.collect();
        final r = rows(dana, c);
        expect(r, hasLength(1), reason: '${d.events}');
        expect(r.single.unreadable, 1);
        expect(d.told, [1]);
        expect(d.count('undecryptable'), 1);
        await flows(d, dana, b, bob, c, why: 'after the forged blob');
      });
    }

    test('U8 paging through messages() two at a time, four unreadable '
        'rows among real messages: every row once, in the same order as '
        'one read of them all', () async {
      final (d, dana, _, bob, c) = await pair();
      for (var i = 0; i < 3; i++) {
        await dana.refreshKeys(dana.keys.conversation(c.id));
        await bob.collect();
        await bob.send(bob.keys.conversations().single, 'r$i');
        await dana.collect();
      }
      final m = phone('mallory-phone');
      final mallory = await m.start();
      final fake = await m.realKeys.start(id: c.id);
      final at = await d.realKeys.conversation(c.id).epoch();
      expect(at, BigInt.from(4));
      final to = await mallory.mailbox.findDevice('dana-phone');
      while (await fake.epoch() < at) {
        await fake.refreshKeys();
        await fake.confirm();
        await mallory.mailbox.send(
          to: to!,
          label: Label.message,
          bytes: await fake.encrypt(bytesOf('x')),
        );
        await dana.collect();
      }
      await bob.send(bob.keys.conversations().single, 'last');
      await dana.collect();
      final all = dana.messages(c.id);
      expect(
        [for (final x in all) x.unreadable],
        hasLength(10),
        reason: '${d.events}',
      );
      expect(rows(dana, c), hasLength(4));
      final paged = <ChatMessage>[];
      Place? from;
      while (true) {
        final page = dana.messages(c.id, olderThan: from, limit: 2);
        if (page.isEmpty) {
          break;
        }
        paged.addAll(page);
        from = page.last.place;
      }
      expect(
        [for (final x in paged) hexOf(x.id)],
        [for (final x in all) hexOf(x.id)],
      );
      // A count that grows between two pages moves nothing.
      final rowId = rows(dana, c).last.id;
      expect(
        [for (final x in dana.messages(c.id)) hexOf(x.id)],
        contains(hexOf(rowId)),
      );
    });

    test('U9 the purge deletes the row once its hour has ended, and the '
        'row is due the limit after the server stored the blob', () async {
      const limit = Duration(hours: 1);
      final (d, dana, _, bob, c) = await pair(limit: limit);
      final before = DateTime.now().toUtc();
      await loseOne(d, dana, bob, c);
      await dana.collect();
      await dana.collect();
      final r = rows(dana, c);
      expect(r, hasLength(1), reason: '${d.events}');
      final row = r.single;
      expect(row.due.difference(row.time), limit);
      expect(
        row.time.isAfter(before.subtract(const Duration(seconds: 2))) &&
            row.time.isBefore(DateTime.now().toUtc()),
        isTrue,
        reason: 'stored ${row.time}',
      );
      expect(dana.purgeScheduled, isTrue);
      // Not yet due: a purge now leaves it.
      await dana.wake();
      expect(rows(dana, c), hasLength(1));
      // Three hours on, on the server's clock.
      d.wire.dateShift = const Duration(hours: 3);
      await dana.collect();
      await dana.purgesSettled;
      expect(d.events, contains('purged'));
      expect(rows(dana, c), isEmpty);
      expect(d.realHistory.findId(row.id), isNull);
    });

    test('U10 a blob the server gives no stored time: a row dated by the '
        "collect answer's Date", () async {
      final (d, dana, _, bob, c) = await pair();
      await loseOne(d, dana, bob, c);
      final before = DateTime.now().toUtc();
      d.wire.stripCollected = true;
      await dana.collect();
      await dana.collect();
      d.wire.stripCollected = false;
      final r = rows(dana, c);
      expect(r, hasLength(1), reason: '${d.events}');
      expect(r.single.unreadable, 1);
      expect(r.single.due.difference(r.single.time), dana.limit);
      expect(
        r.single.time.difference(before).abs() < const Duration(seconds: 30),
        isTrue,
        reason: 'dated ${r.single.time}, collected about $before',
      );
    });

    test('U11 a message lost to a rejoin, then sent again by its '
        "sender's outbox and read: shown once, and no row still says a "
        'message could not be read', () async {
      final (d, dana, b, bob, c) = await pair();
      await bob.collect();
      await breakStep(d, dana, c);
      await bob.collect();
      // The server takes Bob's message; the answer never reaches Bob.
      b.wire.loseNextPostAnswer = true;
      await expectLater(
        bob.send(bob.keys.conversations().single, 'meanwhile'),
        throwsA(isA<MailboxError>()),
      );
      await dana.collect();
      await dana.collect();
      expect(d.got, ['zero']);
      expect(rows(dana, c), hasLength(1), reason: '${d.events}');
      // Bob catches up with Dana's rejoin and his outbox sends it again.
      await bob.collect();
      await bob.resendOutbox();
      await dana.collect();
      expect(d.got, ['zero', 'meanwhile'], reason: '${d.events}');
      expect(
        [
          for (final x in dana.messages(c.id))
            if (x.text == 'meanwhile') 1,
        ],
        hasLength(1),
      );
      expect(
        rows(dana, c),
        isEmpty,
        reason:
            'the message is shown, and a row beside it still says one '
            'could not be read\n${d.events}',
      );
    });

    // Added 2026-12-30 with the fix of U11: a message carries its
    // franking tag in the clear (draft-ietf-mimi-protocol-05 section
    // 5.4.1.1), the same on every copy, so a copy that could not be read
    // is known for the message once the message is read.
    test('U11b the app is told of the row, and then that it counts '
        'nothing', () async {
      final (d, dana, b, bob, c) = await pair();
      await bob.collect();
      await breakStep(d, dana, c);
      await bob.collect();
      b.wire.loseNextPostAnswer = true;
      await expectLater(
        bob.send(bob.keys.conversations().single, 'meanwhile'),
        throwsA(isA<MailboxError>()),
      );
      await dana.collect();
      await dana.collect();
      await bob.collect();
      await bob.resendOutbox();
      await dana.collect();
      await pumpEventQueue();
      expect(d.got, ['zero', 'meanwhile'], reason: '${d.events}');
      expect(d.told, [1, 0], reason: '${d.events}');
    });

    test('U11c two messages lost in one epoch, one of them sent again '
        'and read: the row still counts the other', () async {
      final (d, dana, b, bob, c) = await pair();
      await loseOne(d, dana, bob, c, text: 'lost for good');
      b.wire.loseNextPostAnswer = true;
      await expectLater(
        bob.send(bob.keys.conversations().single, 'meanwhile'),
        throwsA(isA<MailboxError>()),
      );
      await dana.collect();
      await dana.collect();
      expect(rows(dana, c).single.unreadable, 2, reason: '${d.events}');
      await bob.collect();
      await bob.resendOutbox();
      await dana.collect();
      await pumpEventQueue();
      expect(d.got, ['zero', 'meanwhile'], reason: '${d.events}');
      expect(rows(dana, c).single.unreadable, 1, reason: '${d.events}');
      expect(d.told, [1, 2, 1]);
    });

    test('U11d the app is closed and started between the loss and the '
        'copy sent again: the row is still taken down', () async {
      final (d, dana0, b, bob, c) = await pair();
      await bob.collect();
      await breakStep(d, dana0, c);
      await bob.collect();
      b.wire.loseNextPostAnswer = true;
      await expectLater(
        bob.send(bob.keys.conversations().single, 'meanwhile'),
        throwsA(isA<MailboxError>()),
      );
      await dana0.collect();
      await dana0.collect();
      expect(rows(dana0, c), hasLength(1), reason: '${d.events}');
      final dana = await d.restart();
      expect(rows(dana, c), hasLength(1), reason: '${d.events}');
      await bob.collect();
      await bob.resendOutbox();
      await dana.collect();
      expect(d.got.last, 'meanwhile', reason: '${d.events}');
      expect(rows(dana, c), isEmpty, reason: '${d.events}');
    });

    test('U11e a copy written before the rejoin reaches the server after '
        'the copy sent again was read: no row is made for it', () async {
      final (d, dana, _, bob, c) = await pair();
      await bob.collect();
      await breakStep(d, dana, c);
      await bob.collect();
      final late = await bob.prepare(
        bob.keys.conversations().single,
        'slow',
      );
      final old = Uint8List.fromList(late.blob);
      final to = late.recipients.single;
      await dana.collect();
      await dana.collect();
      await bob.collect();
      await bob.deliver(late);
      expect(late.resealed, 1);
      await dana.collect();
      expect(d.got, ['zero', 'slow'], reason: '${d.events}');
      await bob.mailbox.send(to: to, label: Label.message, bytes: old);
      await dana.collect();
      expect(rows(dana, c), isEmpty, reason: '${d.events}');
      expect(d.told, isEmpty);
      expect(
        [
          for (final x in dana.messages(c.id))
            if (x.text == 'slow') 1,
        ],
        hasLength(1),
      );
    });

    test('U12 a second message lost in an epoch whose row is older than '
        'a message read since: the row that grew is the newest thing '
        'shown', () async {
      final (d, dana, _, bob, c) = await pair();
      await bob.collect();
      await breakStep(d, dana, c);
      await bob.collect();
      final conv = bob.keys.conversations().single;
      await bob.send(conv, 'lost-1');
      // Written in the same epoch, and still on its way.
      final late = await bob.prepare(conv, 'lost-2');
      await dana.collect();
      await dana.collect();
      expect(rows(dana, c).single.unreadable, 1, reason: '${d.events}');
      await bob.collect();
      await bob.send(bob.keys.conversations().single, 'read-since');
      await dana.collect();
      expect(d.got, ['zero', 'read-since'], reason: '${d.events}');
      await bob.mailbox.send(
        to: late.recipients.single,
        label: Label.message,
        bytes: late.blob,
      );
      await dana.collect();
      expect(rows(dana, c).single.unreadable, 2, reason: '${d.events}');
      expect(d.told, [1, 2]);
      final shown = dana.messages(c.id);
      String label(ChatMessage x) =>
          x.unreadable > 0 ? 'row(${x.unreadable})' : x.text;
      expect(
        shown.first.unreadable,
        2,
        reason: 'newest first: ${[for (final x in shown) label(x)]}',
      );
    });

    test(
      'U13 marking a row and a real message read in one call: the '
      'sender is told the message was read, and nothing of the row',
      () async {
        final (d, dana, b, bob, c) = await pair();
        await loseOne(d, dana, bob, c);
        await dana.collect();
        await dana.collect();
        await bob.collect();
        final real = await bob.send(bob.keys.conversations().single, 'real');
        await dana.collect();
        await settle(dana);
        final row = rows(dana, c).single;
        expect(
          await dana.markSeen(dana.keys.conversation(c.id), [row.id, real]),
          isTrue,
        );
        await settle(dana);
        expect(dana.ticksWaiting, 0);
        await bob.collect();
        expect(
          [
            for (final t in b.ticks)
              if (hexOf(t.messageId) == hexOf(real)) t.status,
          ],
          [1, 2],
          reason: '${b.events}',
        );
        expect(
          [
            for (final t in b.ticks)
              if (hexOf(t.messageId) == hexOf(row.id)) t.status,
          ],
          isEmpty,
        );
        // The row is still a row.
        expect(rows(dana, c).single.unreadable, 1);
      },
    );

    test('U15a a report sent under the message label is kept as a report: '
        'one tick, no row', () async {
      final (d, dana, b, _, c) = await pair();
      final q = await dana.send(c, 'question');
      final report = Content.create(
        contentType: statusType,
        content: encodeStatus([(messageId: q, status: Status.read.code)]),
        senderUri: senderUri('bob-phone'),
        roomUri: roomUri(c.id),
      );
      final to = await b.client!.mailbox.findDevice('dana-phone');
      await b.client!.mailbox.send(
        to: to!,
        label: Label.message,
        bytes: await b.realKeys.conversation(c.id).encrypt(report.encode()),
      );
      await dana.collect();
      expect(
        [
          for (final t in d.ticks)
            if (hexOf(t.messageId) == hexOf(q)) t.status,
        ],
        [2],
        reason: '${d.events}',
      );
      expect(rows(dana, c), isEmpty);
      expect(d.events, isNot(contains('undecryptable')));
    });

    test('U15b a message sent under the status label is shown once, and '
        'the same bytes then sent under the message label show nothing '
        'more: no second message, no row', () async {
      final (d, dana, _, bob, c) = await pair();
      final o = await bob.prepare(bob.keys.conversations().single, 'crossed');
      await bob.mailbox.send(
        to: o.recipients.single,
        label: Label.status,
        bytes: o.blob,
      );
      await dana.collect();
      expect(d.got, ['zero', 'crossed'], reason: '${d.events}');
      await bob.deliver(o);
      await dana.collect();
      expect(d.got, ['zero', 'crossed'], reason: '${d.events}');
      expect(
        rows(dana, c),
        isEmpty,
        reason: 'a row for a message that was read\n${d.events}',
      );
    });

    test('U16 delivered and read reports under the status label, through '
        "a failed send, two restarts and a lost answer: the sender's "
        'ticks are [1, 2], every report went labelled status', () async {
      final (d, dana, b, bob, c) = await pair();
      b.posted.clear();
      final q = await dana.send(c, 'q1');
      // Bob reads it and cannot post.
      b.wire.failOtherPosts = true;
      await bob.collect();
      await settle(bob);
      expect(bob.ticksWaiting, greaterThan(0));
      var again = await b.restart();
      await again.flushTicks();
      await settle(again);
      await dana.collect();
      List<int> ticksOf(Uint8List id) => [
        for (final t in d.ticks)
          if (hexOf(t.messageId) == hexOf(id)) t.status,
      ];
      expect(ticksOf(q), [1], reason: 'dana ${d.events}\nbob ${b.events}');
      // The read report reaches the server and its answer is lost.
      b.wire.loseNextPostAnswer = true;
      await again.markSeen(again.keys.conversation(c.id), [q]);
      await settle(again);
      again = await b.restart();
      await again.flushTicks();
      await settle(again);
      await dana.collect();
      await dana.collect();
      expect(ticksOf(q), [1, 2], reason: 'dana ${d.events}\nbob ${b.events}');
      // A report that waits while Dana changes her key is written again
      // in the new epoch and still arrives.
      final q2 = await dana.send(dana.keys.conversation(c.id), 'q2');
      b.wire.failOtherPosts = true;
      await again.collect();
      await settle(again);
      await dana.refreshKeys(dana.keys.conversation(c.id));
      b.wire.failOtherPosts = false;
      await again.collect();
      await again.flushTicks();
      await settle(again);
      await dana.collect();
      expect(ticksOf(q2), [1], reason: 'dana ${d.events}\nbob ${b.events}');
      // A restart also publishes key packages.
      expect(
        b.posted.where((l) => l != Label.keyPackage.code).toSet(),
        {Label.status.code},
        reason: '${b.posted}',
      );
      expect(b.posted, contains(Label.status.code));
      expect(rows(dana, c), isEmpty);
      expect(d.events, isNot(contains('undecryptable')));
      expect(b.got, ['one', 'q1', 'q2']);
    });

    test('U18 two messages that come while a rejoin waits to be finished, '
        'the app restarted between them: one row counted 2 once the '
        'rejoin is done, and the conversation works', () async {
      final (d, dana, b, bob, c) = await pair();
      await bob.collect();
      await breakStep(d, dana, c);
      await bob.collect();
      var refuse = true;
      void refusing(String call, Invocation inv) {
        if (call == 'k:rejoin' && refuse) {
          throw const KeysError('the key store refuses the rejoin');
        }
      }

      d.faults.on = refusing;
      await dana.collect();
      await settle(dana);
      expect(d.realKeys.conversations(), isEmpty, reason: '${d.events}');
      final conv = bob.keys.conversations().single;
      await bob.send(conv, 'waiting-1');
      await dana.collect();
      final again = await d.restart();
      d.faults.on = refusing;
      await bob.send(conv, 'waiting-2');
      await again.collect();
      await again.collect();
      expect(d.realKeys.conversations(), isEmpty, reason: '${d.events}');
      refuse = false;
      await again.collect();
      await again.collect();
      expect(d.realKeys.conversations(), hasLength(1), reason: '${d.events}');
      final r = rows(again, c);
      expect(r, hasLength(1), reason: '${d.events}');
      expect(r.single.unreadable, 2);
      expect(d.told, [1, 2]);
      await flows(d, again, b, bob, c, why: 'after the rejoin');
    });

    test('U20 a chat message that could not be posted, sent again from '
        'the outbox after a restart, goes labelled a message, is read '
        'once, and its delivered report comes back', () async {
      final (d, dana, b, bob, c) = await pair();
      b.posted.clear();
      b.wire.failOtherPosts = true;
      await expectLater(
        bob.send(bob.keys.conversations().single, 'from-outbox'),
        throwsA(isA<MailboxError>()),
      );
      // The wire notes a post as it leaves, the failed one too.
      expect(b.posted, [Label.message.code]);
      b.posted.clear();
      final again = await b.restart();
      await again.resendOutbox();
      expect(again.unsent(c.id), isEmpty, reason: '${b.events}');
      await dana.collect();
      await dana.flushTicks();
      await settle(dana);
      expect(d.got, ['zero', 'from-outbox'], reason: '${d.events}');
      expect(
        b.posted.where((l) => l != Label.keyPackage.code),
        [Label.message.code],
      );
      await again.collect();
      final sent = again
          .messages(c.id)
          .singleWhere((m) => m.text == 'from-outbox');
      expect(
        [
          for (final t in b.ticks)
            if (hexOf(t.messageId) == hexOf(sent.id)) t.status,
        ],
        [1],
        reason: '${b.events}',
      );
      expect(rows(dana, c), isEmpty);
    });

    for (final killed in [false, true]) {
      test('U19 a message that can be read, '
          '${killed ? 'the app killed' : 'the store failing once'} at its '
          'blob mark: shown once, delivered once, no row', () async {
        final (d, dana, b, bob, c) = await pair();
        final id = await bob.send(bob.keys.conversations().single, 'x');
        var hit = 0;
        d.faults.on = (call, inv) {
          if (isBlobMark(call, inv) && hit == 0) {
            hit++;
            if (killed) {
              d.faults.die('the blob mark');
            }
            throw const KeysError('the store failed marking the blob');
          }
        };
        try {
          await dana.collect();
        } on Object {
          // Dead.
        }
        expect(hit, 1);
        final now = killed ? await d.restart() : dana;
        await now.collect();
        await now.collect();
        await settle(now);
        expect(
          [
            for (final x in now.messages(c.id))
              if (x.text == 'x') 1,
          ],
          hasLength(1),
          reason: '${d.events}',
        );
        if (!killed) {
          expect(d.got, ['zero', 'x']);
        }
        expect(rows(now, c), isEmpty);
        await bob.collect();
        expect(
          [
            for (final t in b.ticks)
              if (hexOf(t.messageId) == hexOf(id)) t.status,
          ],
          [1],
          reason: 'bob ${b.events}',
        );
      });
    }
  });

  group('suspicions the thirty-third review could not test', () {
    test("S1 a member's commit posted under the message label, never "
        'offered to the server, is not applied: a message waiting behind '
        'it in the same epoch is still read', () async {
      final (d, dana, b, bob, c) = await pair();
      final o = await bob.prepare(bob.keys.conversations().single, 'behind');
      final before = await d.realKeys.conversation(c.id).epoch();
      final change = await b.realKeys.conversation(c.id).refreshKeys();
      await bob.mailbox.send(
        to: o.recipients.single,
        label: Label.message,
        bytes: change.commit,
      );
      await bob.deliver(o);
      await dana.collect();
      final after = await d.realKeys.holds(c.id)
          ? await d.realKeys.conversation(c.id).epoch()
          : null;
      expect(
        d.got,
        ['zero', 'behind'],
        reason:
            'epoch $before before, $after after; rows '
            '${[for (final r in rows(dana, c)) r.unreadable]}\n${d.events}',
      );
      expect(after, before, reason: '${d.events}');
    });

    test('S2 a kept rejoin snapshot that can never be joined from (its '
        'saved bytes damaged): collects end, and the conversation comes '
        'back once the server holds a newer snapshot', () async {
      final (d, dana, b, bob, c) = await pair();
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
      expect(d.realKeys.conversations(), isEmpty);
      await d.kill();
      // The kept snapshot is damaged on disk: openmls will refuse it for
      // good.
      final h = await d.openRealHistory();
      final state =
          jsonDecode(utf8.decode(h.state('client-state')!))
              as Map<String, Object?>;
      final rejoining = state['rejoining']! as Map<String, Object?>;
      expect(rejoining, hasLength(1));
      final entry = rejoining.values.single! as Map<String, Object?>;
      final gi = bytesOfHex(entry['groupInfo']! as String);
      gi[gi.length - 3] ^= 0xff;
      entry['groupInfo'] = hexOf(gi);
      h.setState('client-state', bytesOf(jsonEncode(state)));
      await h.close();
      final again = await d.start();
      for (var i = 0; i < 3; i++) {
        await again.collect().timeout(const Duration(seconds: 30));
      }
      // As the review wrote this test the conversation was expected to
      // stay gone here, until the peer's next key change. The fix does
      // better: the server still holds an undamaged copy of the snapshot,
      // beside the commit, and the phone joins from that at once, after
      // the checks the kept one passed.
      expect(d.count('kept-snapshot-refused'), 1, reason: '${d.events}');
      expect(
        d.realKeys.conversations(),
        hasLength(1),
        reason: 'still waiting on the damaged snapshot\n${d.events}',
      );
      await flows(d, again, b, bob, c, why: 'after the damaged snapshot');
    });

    test('S2b the kept snapshot is damaged and the server holds nothing '
        'it can be replaced by yet (its own copy is refused too): collects '
        'end, the conversation stays gone, and it comes back once the '
        'server holds a newer snapshot', () async {
      final (d, dana, b, bob, c) = await pair();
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
      // The key store's check refuses every snapshot for now, as openmls
      // would one it cannot join from.
      var refuse = true;
      d.faults.on = (call, inv) {
        if (call == 'k:verifySnapshot' && refuse) {
          throw const RejoinRefused('the snapshot does not verify');
        }
      };
      for (var i = 0; i < 3; i++) {
        await again.collect().timeout(const Duration(seconds: 30));
      }
      expect(d.realKeys.conversations(), isEmpty, reason: '${d.events}');
      expect(d.count('rejoin-refused'), greaterThan(0));
      // Bob changes his key: the server holds a newer commit and snapshot.
      refuse = false;
      await bob.collect();
      await bob.refreshKeys(bob.keys.conversations().single);
      for (var i = 0; i < 3; i++) {
        await again.collect().timeout(const Duration(seconds: 30));
      }
      expect(
        d.realKeys.conversations(),
        hasLength(1),
        reason: 'still waiting on the damaged snapshot\n${d.events}',
      );
      await flows(d, again, b, bob, c, why: 'after a newer snapshot');
    });

    test('S3 the server answers one commit read as if it held none (the '
        "commit into the phone's own epoch): the phone does not go back "
        'to an older snapshot, and a message waiting in its epoch is '
        'still read', () async {
      final (d, dana, _, bob, c) = await pair();
      await bob.refreshKeys(bob.keys.conversations().single);
      await dana.collect();
      expect(await d.realKeys.conversation(c.id).epoch(), BigInt.two);
      await bob.send(bob.keys.conversations().single, 'waiting');
      d.wire.withhold.add(':2');
      try {
        await dana.refreshKeys(dana.keys.conversation(c.id));
      } on MailboxError {
        // Refusing to change the key now is an answer too.
      }
      d.wire.withhold.clear();
      await dana.collect();
      await dana.collect();
      expect(d.wire.withheld, greaterThan(0));
      expect(
        d.got,
        ['zero', 'waiting'],
        reason:
            'rows ${[for (final r in rows(dana, c)) r.unreadable]}\n'
            '${[
              for (final e in d.log)
                if (e['event'] == 'commit-missing') e,
            ]}\n${d.events}',
      );
      expect(d.events, isNot(contains('commit-missing')));
    });

    test('S3b the same empty answer during a plain collect, nothing '
        'waiting: the next message the peer sends is still read', () async {
      final (d, dana, _, bob, c) = await pair();
      await bob.refreshKeys(bob.keys.conversations().single);
      await dana.collect();
      expect(await d.realKeys.conversation(c.id).epoch(), BigInt.two);
      d.wire.withhold.add(':2');
      await dana.collect();
      d.wire.withhold.clear();
      expect(d.wire.withheld, greaterThan(0));
      await bob.collect();
      await bob.send(bob.keys.conversations().single, 'next');
      await dana.collect();
      await dana.collect();
      expect(
        d.got,
        ['zero', 'next'],
        reason:
            'rows ${[for (final r in rows(dana, c)) r.unreadable]}\n'
            'dana ${d.events}',
      );
    });
  });

  group('areas no review had reached', () {
    test('N1 Content.decode and decodeStatus fed mutated, cut and '
        'wrongly typed CBOR throw only FormatException', () {
      final rng = Random(34);
      final id = Uint8List.fromList(List.generate(32, (i) => i));
      final bases = [
        Content.create(
          contentType: textType,
          content: bytesOf('hello'),
          senderUri: senderUri('bob-phone'),
          roomUri: roomUri(id),
        ).encode(),
        Content(
          salt: Uint8List(16),
          contentType: statusType,
          content: encodeStatus([(messageId: id, status: 2)]),
          replaces: id,
          inReplyTo: id,
        ).encode(),
      ];
      final odd = <CborValue>[
        const CborSmallInt(1),
        CborInt(BigInt.parse('99999999999999999999')),
        CborInt(BigInt.parse('-99999999999999999999')),
        CborString('x'),
        CborBytes([1, 2, 3]),
        const CborNull(),
        CborList([]),
        CborMap({}),
        CborFloat(1.5),
        const CborBool(true),
        CborBytes(List.filled(32, 9)),
      ];
      final other = <String>{};
      void content(List<int> x) {
        try {
          final c = Content.decode(Uint8List.fromList(x));
          if (c.contentType == statusType) {
            decodeStatus(c.content);
          } else {
            utf8.decode(c.content);
          }
        } on FormatException {
          // Refused.
        } on Object catch (e) {
          other.add('${e.runtimeType}: $e');
        }
      }

      void status(List<int> x) {
        try {
          decodeStatus(Uint8List.fromList(x));
        } on FormatException {
          // Refused.
        } on Object catch (e) {
          other.add('status ${e.runtimeType}: $e');
        }
      }

      for (final base in bases) {
        for (var n = 0; n <= base.length; n++) {
          content(base.sublist(0, n));
        }
        for (var i = 0; i < 20000; i++) {
          final x = Uint8List.fromList(base);
          for (var k = rng.nextInt(3) + 1; k > 0; k--) {
            x[rng.nextInt(x.length)] = rng.nextInt(256);
          }
          content(x);
        }
      }
      // Each field in turn replaced by each wrong type.
      List<CborValue> fields() => [
        CborBytes(List.filled(16, 1)),
        const CborNull(),
        CborBytes(const []),
        const CborNull(),
        const CborNull(),
        CborMap({}),
        CborList([
          const CborSmallInt(1),
          CborString(''),
          const CborSmallInt(1),
          CborString(textType),
          CborBytes(utf8.encode('hi')),
        ]),
      ];
      for (var f = 0; f < 7; f++) {
        for (final o in odd) {
          content(cbor.encode(CborList(fields()..[f] = o)));
        }
      }
      for (var f = 0; f < 5; f++) {
        for (final o in odd) {
          final all = fields();
          final body = [...all[6] as CborList]..[f] = o;
          content(cbor.encode(CborList(all..[6] = CborList(body))));
        }
      }
      for (final key in odd) {
        for (final o in odd) {
          content(
            cbor.encode(CborList(fields()..[5] = CborMap({key: o}))),
          );
        }
      }
      for (final a in odd) {
        status(cbor.encode(a));
        for (final s in odd) {
          status(
            cbor.encode(
              CborList([
                CborList([a, s]),
              ]),
            ),
          );
          status(
            cbor.encode(
              CborList([
                CborList([CborBytes(id), s]),
                a,
              ]),
            ),
          );
        }
      }
      final st = encodeStatus([
        (messageId: id, status: 1),
        (messageId: id, status: 255),
      ]);
      for (var n = 0; n <= st.length; n++) {
        status(st.sublist(0, n));
      }
      for (var i = 0; i < 20000; i++) {
        final x = Uint8List.fromList(st);
        for (var k = rng.nextInt(3) + 1; k > 0; k--) {
          x[rng.nextInt(x.length)] = rng.nextInt(256);
        }
        status(x);
      }
      expect(other, isEmpty);
    });

    test('N2 one message through three failures of different kinds and a '
        'kill (the collect read, the store, the acknowledgement, the '
        'app): shown once, reported delivered once', () async {
      final (d, dana, b, bob, c) = await pair();
      final id = await bob.send(bob.keys.conversations().single, 'tri');
      d.wire.failCollectReads = 1;
      await expectLater(dana.collect(), throwsA(isA<MailboxError>()));
      var failed = 0;
      d.faults.on = (call, inv) {
        if (call == 'h:keep' && failed == 0) {
          failed++;
          throw const KeysError('the store failed keeping the message');
        }
      };
      await dana.collect();
      expect(failed, 1);
      expect(d.got, ['zero']);
      d.wire.failDeletes = true;
      await expectLater(dana.collect(), throwsA(isA<MailboxError>()));
      expect(d.got, ['zero', 'tri'], reason: '${d.events}');
      final again = await d.restart();
      await again.collect();
      await again.collect();
      await again.flushTicks();
      await settle(again);
      expect(d.got, ['zero', 'tri'], reason: '${d.events}');
      expect(
        [
          for (final x in again.messages(c.id))
            if (x.text == 'tri') 1,
        ],
        hasLength(1),
      );
      expect(rows(again, c), isEmpty);
      expect(await again.mailbox.pending(), 0);
      await bob.collect();
      await bob.collect();
      expect(
        [
          for (final t in b.ticks)
            if (hexOf(t.messageId) == hexOf(id)) t.status,
        ],
        [1],
        reason: 'bob ${b.events}\ndana ${d.events}',
      );
    });

    for (final at in ['epoch', 'inspect', 'members', 'receive']) {
      test('N5 the key store fails once, as its own storage would, at '
          '$at while a message that can be read is handled: the message '
          'is shown once, not deleted unread, and no row says it could '
          'not be read', () async {
        final (d, dana, _, bob, c) = await pair();
        await bob.send(bob.keys.conversations().single, 'x');
        var failed = 0;
        d.faults.on = (call, inv) {
          if (call == 'c:$at' && failed == 0) {
            failed++;
            throw const KeysError('the key store failed: disk I/O error');
          }
        };
        try {
          await dana.collect();
        } on KeysError {
          // The failure reaching the app is an answer too.
        }
        expect(failed, 1, reason: '${d.events}');
        await dana.collect();
        await dana.collect();
        expect(
          [
            for (final x in dana.messages(c.id))
              if (x.text == 'x') 1,
          ],
          hasLength(1),
          reason:
              'rows ${[for (final r in rows(dana, c)) r.unreadable]}\n'
              '${d.events}',
        );
        expect(rows(dana, c), isEmpty, reason: '${d.events}');
        expect(d.got, ['zero', 'x'], reason: '${d.events}');
      });
    }

    test("N3 the peer's key change lands while a message is on its way "
        '(D9, open until 2027-01-01: the row stayed, the message was lost): '
        'it is sent again, and no row is left', () async {
      final (d, dana, b, bob, c) = await pair();
      final release = b.wire.holdNextOtherPost();
      final sending = bob.send(bob.keys.conversations().single, 'on-its-way');
      while (b.wire.otherPostsHeld == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await dana.refreshKeys(dana.keys.conversation(c.id));
      release();
      await sending;
      await dana.collect();
      await dana.collect();
      // The plan, forty-sixth, 8.
      expect(d.got, ['zero', 'on-its-way']);
      expect(rows(dana, c), isEmpty, reason: '${d.events}');
      expect(bob.unsent(c.id), isEmpty);
      await flows(d, dana, b, bob, c, why: 'after the message sent again');
    });

    test('N3b one message whose answer was lost and which was sent again, '
        'neither copy readable: one message, counted once. Added '
        '2027-01-01 (the plan, forty-seventh, 10)', () async {
      final (d, dana, b, bob, c) = await pair();
      await breakStep(d, dana, c);
      await bob.collect();
      b.wire
        ..loseNextPostAnswer = true
        ..failPostsAfterLoss = true;
      try {
        await bob.send(bob.keys.conversations().single, 'twice');
      } on MailboxError {
        // Its answer was lost.
      }
      b.wire
        ..loseNextPostAnswer = false
        ..failPostsAfterLoss = false
        ..failPosts = false;
      await bob.resendOutbox();
      expect(bob.unsent(c.id), isEmpty, reason: '${b.events}');
      await dana.collect();
      await dana.collect();
      expect(
        d.events.where((e) => e == 'undecryptable'),
        hasLength(2),
        reason: 'the harness: ${d.events}',
      );
      expect(rows(dana, c).single.unreadable, 1, reason: '${d.events}');
      expect(d.told, [1]);
    });

    test('N4 the purge on a phone with a row, a read message and a sent '
        'one, each due in the same hour: all three go together, and a '
        'copy of the lost blob posted again after it makes no new row '
        'while its mark is kept', () async {
      const limit = Duration(hours: 1);
      final (d, dana, _, bob, c) = await pair(limit: limit);
      await bob.collect();
      await breakStep(d, dana, c);
      await bob.collect();
      final lost = await bob.prepare(
        bob.keys.conversations().single,
        'meanwhile',
      );
      await bob.deliver(lost);
      await dana.collect();
      await dana.collect();
      expect(rows(dana, c), hasLength(1), reason: '${d.events}');
      expect(dana.messages(c.id), hasLength(3));
      d.wire.dateShift = const Duration(minutes: 90);
      await dana.collect();
      await dana.purgesSettled;
      // 90 minutes on: every row is due, hidden at once and purged when
      // its hour ends.
      expect(dana.messages(c.id), isEmpty, reason: '${d.events}');
      await bob.mailbox.send(
        to: lost.recipients.single,
        label: Label.message,
        bytes: lost.blob,
      );
      await dana.collect();
      expect(dana.messages(c.id), isEmpty, reason: '${d.events}');
      expect(d.told, [1]);
    });
  });
}
