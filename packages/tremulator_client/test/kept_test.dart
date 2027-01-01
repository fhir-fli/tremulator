// What the client keeps on the phone, and when it deletes it
// (F01-STEP3-PLAN.md, "What the client gains" and "When a message is due").
// Phones here keep their keys and history in files, so they can restart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/file_vault.dart';
import 'package:tremulator_keys/memory_history.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';

/// A phone whose keys and history live in [dir], restartable. Its time
/// since boot runs on across app restarts, can be moved on by hand
/// ([pass]), and starts again at a phone restart ([restart]).
class Device {
  Device(this.name, this.dir, this.base);
  final String name;
  final Directory dir;
  final Uri base;
  final Uint8List storageKey = randomKey();
  late final Future<Identity> identity = Identity.create(name);
  late final Wire wire = Wire()..passTime = pass;
  final List<Map<String, Object?>> log = [];
  final Stopwatch _w = Stopwatch()..start();
  Duration _moved = const Duration(minutes: 30);
  int? boots = 3;

  /// How far the phone's own clock is ahead of the true time.
  Duration phoneAhead = Duration.zero;

  Duration uptime() => _w.elapsed + _moved;

  /// Time passes while nothing runs.
  void pass(Duration d) => _moved += d;

  /// The phone is switched off and on again.
  void restart() {
    _moved = const Duration(minutes: 1) - _w.elapsed;
    boots = boots! + 1;
  }

  Future<KeyStore> keys() async => KeyStore.open(
    dbPath: '${dir.path}/keys.db',
    storageKey: storageKey,
    identity: await identity,
  );

  /// The phone's key vault, kept across app restarts like the hardware.
  late final FileKeyVault vault = FileKeyVault('${dir.path}/vault');

  Future<History> history() => openHistory(
    dbPath: '${dir.path}/history.db',
    storageKey: storageKey,
    account: name,
    vault: vault,
  );

  Future<Client> start({
    KeyStore? keys,
    History? history,
    Duration limit = const Duration(days: 10),
  }) async => Client.start(
    keys: keys ?? await this.keys(),
    history: history ?? await this.history(),
    mailbox: Mailbox(
      base: base,
      client: wire,
      uptime: uptime,
      phoneClock: () => DateTime.now().toUtc().add(phoneAhead),
    ),
    report: log.add,
    bootCount: () => boots,
    limit: limit,
  );
}

/// The app dying at a chosen step of keeping a message.
class Crash implements Exception {}

/// Whether the saved client state [value] is the note written ahead of a
/// key store step (`unsettled`: before a conversation is made, joined or
/// dropped). The harnesses that kill or picture the app at a save of an
/// open were written before that note existed (thirty-sixth fresh review
/// 2026-12-30) and mean the saves that follow it: counted, the note moved
/// each of them to a point before the conversation was made.
bool writtenAhead(Uint8List? value) {
  if (value == null) {
    return false;
  }
  final s = jsonDecode(utf8.decode(value)) as Map<String, Object?>;
  return ((s['unsettled'] as Map?) ?? const <String, Object?>{}).isNotEmpty;
}

/// [inner], except that the step [crashAt] names dies: 'keep', 'handed'
/// (its mark) or 'taken' (its mark). With [hold] set, the next taken mark
/// waits for it, completing [reached] first.
class CrashingHistory implements History {
  CrashingHistory(this.inner, this.crashAt);
  final History inner;
  String crashAt;

  /// The step [crashAt] names fails this many times as the store itself
  /// would (a KeysError: a vault refusal, a full disk), not as a crash.
  int storeFails = 0;

  /// How long [dropQueued] waits first, as a busy store queue would.
  Duration dropDelay = Duration.zero;

  /// With this set, the next [update] waits for it, completing
  /// [updateReached] first.
  Completer<void>? updateHold;
  final Completer<void> updateReached = Completer();

  void _step(String name) {
    if (crashAt != name) {
      return;
    }
    if (storeFails > 0) {
      if (--storeFails == 0) {
        crashAt = 'none';
      }
      throw const KeysError('the store refused');
    }
    throw Crash();
  }

  Completer<void>? hold;
  final Completer<void> reached = Completer();

  /// With this set, the held taken mark then fails as the store would.
  bool failAfterHold = false;

  @override
  int get wrap => inner.wrap;
  @override
  List<int> get hours => inner.hours;
  @override
  bool get rotationPending => inner.rotationPending;
  @override
  int? get earliest => inner.earliest;

  @override
  Future<bool> keep({
    required Uint8List conversation,
    required Uint8List id,
    required DateTime time,
    required DateTime due,
    required Uint8List record,
  }) {
    _step('keep');
    return inner.keep(
      conversation: conversation,
      id: id,
      time: time,
      due: due,
      record: record,
    );
  }

  @override
  Future<void> mark(MarkKind kind, Uint8List id, DateTime until) async {
    _step(kind.name);
    final h = hold;
    if (kind == MarkKind.taken && h != null) {
      hold = null;
      reached.complete();
      await h.future;
      if (failAfterHold) {
        throw const KeysError('the store refused');
      }
    }
    return inner.mark(kind, id, until);
  }

  @override
  Kept? find(Uint8List id, DateTime due) => inner.find(id, due);
  @override
  Kept? findId(Uint8List id) => inner.findId(id);
  @override
  Future<void> update(Kept kept, Uint8List record) async {
    _step('update');
    final h = updateHold;
    if (h != null) {
      updateHold = null;
      updateReached.complete();
      await h.future;
    }
    return inner.update(kept, record);
  }

  @override
  Future<bool> move(
    Kept kept, {
    required DateTime time,
    required DateTime due,
    required Uint8List record,
  }) async {
    _step('move');
    return inner.move(kept, time: time, due: due, record: record);
  }

  @override
  List<Kept> messages(
    Uint8List conversation, {
    Place? olderThan,
    DateTime? dueAfter,
    int limit = 50,
  }) => inner.messages(
    conversation,
    olderThan: olderThan,
    dueAfter: dueAfter,
    limit: limit,
  );
  @override
  bool marked(MarkKind kind, Uint8List id) => inner.marked(kind, id);
  @override
  Future<int> queue({
    required Uint8List conversation,
    required Uint8List id,
    required Uint8List record,
    DateTime? written,
    int? boot,
    Duration? uptime,
    DateTime? floor,
  }) => inner.queue(
    conversation: conversation,
    id: id,
    record: record,
    written: written,
    boot: boot,
    uptime: uptime,
    floor: floor,
  );
  @override
  List<Queued> outbox() => inner.outbox();
  @override
  Future<void> dateQueued(int row, Uint8List id, DateTime written) =>
      inner.dateQueued(row, id, written);
  @override
  Future<void> sentQueued(
    int row,
    Uint8List id,
    DateTime time,
    DateTime due,
  ) => inner.sentQueued(row, id, time, due);
  @override
  Future<void> finishSend(int row, Uint8List id) => inner.finishSend(row, id);
  @override
  Future<void> dropQueued(int row, Uint8List id) async {
    await Future<void>.delayed(dropDelay);
    return inner.dropQueued(row, id);
  }

  @override
  Uint8List? state(String key) => inner.state(key);
  @override
  void setState(String key, Uint8List? value) {
    // The client's own state only (the clock keeps its readings here too).
    // Not the note written ahead of a key store step ([writtenAhead]).
    if (key == 'client-state' && !writtenAhead(value)) {
      _step('state');
    } else if (key == 'server-clock') {
      _step('clock');
    }
    inner.setState(key, value);
  }

  @override
  Uint8List? outboxState(String key) => inner.outboxState(key);
  @override
  void setOutboxState(String key, Uint8List? value) {
    if (key == 'client-state') {
      _step('state');
    }
    inner.setOutboxState(key, value);
  }

  @override
  Future<void> purge(DateTime now) => inner.purge(now);
  @override
  Future<void> close() => inner.close();
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('kept');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  test('after a restart the client still walks a quiet conversation '
      'forward', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    var bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    await bob.close();
    bob = await b.start();
    // Alice changes her key; nothing is sent to Bob but the commit, which
    // only a catch-up of a conversation the client knows applies.
    await alice.refreshKeys(c);
    final want = await c.epoch();
    await bob.collect();
    expect(await bob.keys.conversation(c.id).epoch(), want);
    await alice.close();
    await bob.close();
  });

  group('purge timing', () {
    final conv = Uint8List.fromList([1, 2, 3]);

    Future<void> keepDue(History h, String id, DateTime due) => h.keep(
      conversation: conv,
      id: Uint8List.fromList(id.codeUnits),
      time: due.subtract(const Duration(days: 10)),
      due: due,
      record: Uint8List.fromList(id.codeUnits),
    );

    test('a reading purges an hour that has ended, at once', () async {
      final a = device('alice-phone');
      final alice = await a.start();
      final now = alice.clock.confirmed!;
      await keepDue(
        alice.history,
        'past',
        now.subtract(const Duration(hours: 2)),
      );
      await keepDue(alice.history, 'later', now.add(const Duration(hours: 3)));
      // Any answer is a reading.
      await alice.mailbox.pending();
      await _settled(alice);
      expect(alice.history.hours, [hourOf(now.add(const Duration(hours: 3)))]);
      expect(a.log.where((e) => e['event'] == 'purged'), hasLength(1));
      await alice.close();
    });

    test('an open, idle client purges on its timer', () async {
      final a = device('alice-phone');
      final alice = await a.start();
      // The server's clock 3 s before an hour ends, a message due in it.
      final real = DateTime.now().toUtc();
      final end = hourEnd(hourOf(real) + 1);
      final fake = end.subtract(const Duration(seconds: 3));
      a.wire.dateShift = fake.difference(real);
      await keepDue(alice.history, 'soon', fake);
      await alice.mailbox.pending();
      await _settled(alice);
      expect(alice.history.hours, [hourOf(fake)]);
      // No request from here on: only the timer can purge.
      await Future<void>.delayed(const Duration(seconds: 6));
      await _settled(alice);
      expect(alice.history.hours, isEmpty);
      await alice.close();
    });

    test('sign-in purges what fell due while the app was closed, before '
        'the server answers', () async {
      final a = device('alice-phone');
      final alice = await a.start();
      final now = alice.clock.confirmed!;
      await keepDue(alice.history, 'due', now.add(const Duration(minutes: 1)));
      await alice.close();
      // Closed for 2 hours, the phone not restarted: the reading still
      // confirms the time. Every request fails, so only sign-in can purge.
      a.pass(const Duration(hours: 2));
      a.wire.failAll = true;
      // The phone starts without the server (the plan: sign-in works
      // offline), and the purge has run.
      final offline = await a.start();
      expect(offline.registered, isFalse);
      expect(offline.history.hours, isEmpty);
      await offline.close();
    });

    test('after a phone restart nothing is purged until a reading', () async {
      final a = device('alice-phone');
      var alice = await a.start();
      final now = alice.clock.confirmed!;
      await keepDue(
        alice.history,
        'past',
        now.subtract(const Duration(hours: 2)),
      );
      // Kept while the hour had ended: the purge comes at the next reading.
      await alice.close();
      a.restart();
      a.wire.failAll = true;
      // Started offline: the message is kept, and hidden (unconfirmed
      // time), not deleted.
      final offline = await a.start();
      expect(offline.history.hours, hasLength(1));
      expect(offline.messages(conv), isEmpty);
      await offline.close();
      a.wire.failAll = false;
      alice = await a.start();
      await _settled(alice);
      expect(alice.history.hours, isEmpty);
      await alice.close();
    });
  });

  group('received messages', () {
    test("a received message is kept at the server's stored time and is "
        'still there after a restart', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      var bob = await b.start(limit: const Duration(days: 3));
      final c = await alice.open('bob-phone');
      final id = await alice.send(c, 'hello');
      final before = DateTime.now().toUtc();
      await bob.collect();
      final after = DateTime.now().toUtc();
      void check(List<ChatMessage> got) {
        expect(got, hasLength(1));
        final m = got.single;
        expect(m.text, 'hello');
        expect(m.senderName, 'alice-phone');
        expect(m.id, id);
        expect(m.outgoing, isFalse);
        expect(m.contentType, 'text/plain;charset=utf-8');
        // Stored by the server before Bob's collect read it.
        expect(m.time.isAfter(after), isFalse);
        expect(
          m.time.isAfter(before.subtract(const Duration(minutes: 1))),
          isTrue,
        );
        expect(m.due, m.time.add(const Duration(days: 3)));
      }

      check(bob.messages(c.id));
      await bob.close();
      bob = await b.start(limit: const Duration(days: 3));
      check(bob.messages(c.id));
      expect(await bob.mailbox.pending(), 0);
      await alice.close();
      await bob.close();
    });

    // Where the app dies, and what each run hands on: (first, after).
    const steps = {
      'keep': (0, 1),
      'handed': (0, 0),
      'taken': (0, 0),
      'ack': (1, 0),
    };
    for (final MapEntry(key: step, value: (want1, want2)) in steps.entries) {
      test('the app dying at $step loses no message, hands none on twice '
          'and reports none undecryptable', () async {
        final a = device('alice-phone');
        final b = device('bob-phone');
        final alice = await a.start();
        var bob = await b.start();
        final c = await alice.open('bob-phone');
        await bob.collect();
        await bob.close();
        await alice.send(c, 'one');
        final keys = await b.keys();
        final inner = await b.history();
        b.wire.failDeletes = step == 'ack';
        final dying = await b.start(
          keys: keys,
          history: step == 'ack' ? inner : CrashingHistory(inner, step),
        );
        final first = <Incoming>[];
        dying.incoming.listen(first.add);
        await expectLater(
          dying.collect(),
          throwsA(step == 'ack' ? isA<MailboxError>() : isA<Crash>()),
        );
        // Nothing more runs; the timers are stopped and the files let go.
        try {
          await dying.close();
        } on Crash {
          await keys.close();
          await inner.close();
        }
        b.wire.failDeletes = false;
        bob = await b.start();
        final again = <Incoming>[];
        bob.incoming.listen(again.add);
        await bob.collect();
        expect([for (final m in bob.messages(c.id)) m.text], ['one']);
        expect((first.length, again.length), (want1, want2));
        expect(b.log.where((e) => e['event'] == 'undecryptable'), isEmpty);
        expect(await bob.mailbox.pending(), 0);
        // Its delivered tick reaches Alice.
        await bob.flushTicks();
        await alice.collect();
        expect(alice.messages(c.id).single.ticks, {'bob-phone': 1});
        // The keys after it are whole.
        await alice.send(c, 'two');
        await bob.collect();
        expect([for (final m in bob.messages(c.id)) m.text], ['two', 'one']);
        await alice.close();
        await bob.close();
      });
    }

    test('a second copy after a restart is dropped by its id, even when '
        'it falls in another hour', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      var bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      final o = await alice.prepare(c, 'twice');
      await alice.deliver(o);
      await bob.collect();
      await bob.close();
      bob = await b.start();
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      // Alice resends after a refresh (a lost answer): the same content,
      // encrypted again. Read with the Date 2 hours back, it is due in
      // another hour, so only the id can drop it.
      await alice.refreshKeys(c);
      await alice.deliver(o);
      expect(o.resealed, 1);
      b.wire.dateShift = const Duration(hours: -2);
      await bob.collect();
      expect(got, isEmpty);
      expect(b.log.where((e) => e['event'] == 'duplicate'), hasLength(1));
      expect(bob.history.messages(c.id), hasLength(1));
      await alice.close();
      await bob.close();
    });

    test('a store failure leaves the message on the server, not reported '
        'undecryptable, and the next collect keeps it', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      await alice.send(c, 'stored later');
      // The phone's vault refuses (locked): a new hour cannot be kept.
      b.vault.refused.add('seal');
      await expectLater(bob.collect(), completes);
      expect(await bob.mailbox.pending(), 1);
      expect(bob.history.messages(c.id), isEmpty);
      expect(b.log.where((e) => e['event'] == 'undecryptable'), isEmpty);
      b.vault.refused.clear();
      await bob.collect();
      expect([for (final m in bob.messages(c.id)) m.text], ['stored later']);
      expect(await bob.mailbox.pending(), 0);
      await alice.close();
      await bob.close();
    });

    test('a send that catches up while a collect is between keeping a '
        'message and processing it waits, and the message is read', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      var bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      await bob.close();
      // A message, then a key change behind it on the server.
      await alice.send(c, 'before the change');
      await alice.refreshKeys(c);
      final keys = await b.keys();
      final gate = Completer<void>();
      final held = CrashingHistory(await b.history(), 'none')..hold = gate;
      bob = await b.start(keys: keys, history: held);
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      final collecting = bob.collect();
      await held.reached.future;
      // Bob writes meanwhile: his send catches up through the change.
      final sending = bob.send(bob.keys.conversation(c.id), 'reply');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      gate.complete();
      await collecting;
      await sending;
      expect([for (final m in got) m.text], ['before the change']);
      expect(b.log.where((e) => e['event'] == 'undecryptable'), isEmpty);
      await alice.close();
      await bob.close();
    });

    test('a store failure during a catch-up leaves the message for the '
        'next collect', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      var bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      await bob.close();
      // A message, then a key change behind it.
      await alice.send(c, 'before the change');
      await alice.refreshKeys(c);
      final store = CrashingHistory(await b.history(), 'keep')..storeFails = 1;
      bob = await b.start(history: store);
      // Bob's own key change catches up first; keeping the message fails.
      await expectLater(
        bob.refreshKeys(bob.keys.conversation(c.id)),
        throwsA(isA<StoreError>()),
      );
      await bob.collect();
      expect(
        [for (final m in bob.messages(c.id)) m.text],
        ['before the change'],
      );
      expect(b.log.where((e) => e['event'] == 'undecryptable'), isEmpty);
      await alice.close();
      await bob.close();
    });

    test(
      'a store that cannot save the client state fails a new '
      'conversation as a store failure, and leaves no conversation',
      () async {
        final a = device('alice-phone');
        final b = device('bob-phone');
        final store = CrashingHistory(await a.history(), 'none');
        final alice = await a.start(history: store);
        // Armed after the start: registering saves the state too, since the
        // forty-first review.
        store
          ..storeFails = 1000
          ..crashAt = 'state';
        final bob = await b.start();
        await expectLater(alice.open('bob-phone'), throwsA(isA<StoreError>()));
        expect(alice.keys.conversations(), isEmpty);
        store
          ..crashAt = 'none'
          ..storeFails = 0;
        await alice.close();
        await bob.close();
      },
    );

    test('a message already due when collected is used up, and neither '
        'kept, shown nor ticked', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start(limit: const Duration(hours: 1));
      final c = await alice.open('bob-phone');
      await bob.collect();
      await alice.send(c, 'old');
      // Bob reads it two hours after the server stored it.
      b.wire.dateShift = const Duration(hours: 2);
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect(got, isEmpty);
      expect(bob.history.messages(c.id), isEmpty);
      expect(bob.ticksWaiting, 0);
      expect(b.log.where((e) => e['event'] == 'past-due'), hasLength(1));
      expect(b.log.where((e) => e['event'] == 'undecryptable'), isEmpty);
      expect(await bob.mailbox.pending(), 0);
      // Its key is used up in order: the next one reads.
      b.wire.dateShift = Duration.zero;
      await alice.send(c, 'new');
      await bob.collect();
      expect([for (final m in got) m.text], ['new']);
      await alice.close();
      await bob.close();
    });

    test("a stored time after the collect answer's Date is taken as that "
        'Date', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      await alice.send(c, 'ahead');
      // The server's Date an hour behind the time it stored.
      b.wire.dateShift = const Duration(hours: -1);
      final read = DateTime.now().toUtc();
      await bob.collect();
      final m = bob.history.messages(c.id).single;
      final date = read.subtract(const Duration(hours: 1));
      expect(m.time.difference(date).inSeconds.abs(), lessThan(5));
      expect(m.due, m.time.add(const Duration(days: 10)));
      await alice.close();
      await bob.close();
    });

    test("messages() leaves out what is due on the server's clock before "
        'the purge deletes it', () async {
      final a = device('alice-phone');
      final alice = await a.start();
      final now = alice.clock.confirmed!;
      final conv = Uint8List.fromList([7, 7, 7]);
      Future<void> keepText(String text, DateTime due) {
        final id = Uint8List.fromList(List.filled(32, text.length));
        return alice.history.keep(
          conversation: conv,
          id: id,
          time: due.subtract(const Duration(days: 10)),
          due: due,
          record: ChatMessage(
            conversation: conv,
            id: id,
            time: due,
            due: due,
            outgoing: false,
            senderName: 'bob-phone',
            contentType: 'text/plain;charset=utf-8',
            text: text,
          ).record,
        );
      }

      await keepText('gone', now.subtract(const Duration(minutes: 1)));
      await keepText('here', now.add(const Duration(hours: 1)));
      expect(alice.history.messages(conv), hasLength(2));
      expect([for (final m in alice.messages(conv)) m.text], ['here']);
      await alice.close();
    });
  });

  group('sent messages', () {
    List<String> shown(Client c, Conversation conv) => [
      for (final m in c.messages(conv.id))
        '${m.outgoing ? 'out' : 'in'}:${m.text}',
    ];

    test('two phones exchange messages, both restart, history reads back '
        'and the conversation goes on both ways', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      var alice = await a.start();
      var bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      await alice.send(c, 'a1');
      await bob.collect();
      await bob.send(bob.keys.conversation(c.id), 'b1');
      await alice.collect();
      await alice.close();
      await bob.close();
      alice = await a.start();
      bob = await b.start();
      expect(shown(alice, c), ['in:b1', 'out:a1']);
      expect(shown(bob, c), ['out:b1', 'in:a1']);
      await alice.send(alice.keys.conversation(c.id), 'a2');
      await bob.collect();
      await bob.send(bob.keys.conversation(c.id), 'b2');
      await alice.collect();
      expect(shown(alice, c), ['in:b2', 'out:a2', 'in:b1', 'out:a1']);
      expect(shown(bob, c), ['out:b2', 'in:a2', 'out:b1', 'in:a1']);
      await alice.close();
      await bob.close();
    });

    test(
      "a sent message is shown and due on the server's stored time, the "
      "same as the receiver's, with the phone's clock 2 hours ahead",
      () async {
        final a = device('alice-phone')..phoneAhead = const Duration(hours: 2);
        final b = device('bob-phone');
        final alice = await a.start();
        final bob = await b.start();
        final c = await alice.open('bob-phone');
        await bob.collect();
        // Sent at the start of a second and read within it: the Date, cut
        // to whole seconds, is then earlier than the stored time, which is
        // no clock fault.
        final now = DateTime.now();
        await Future<void>.delayed(
          Duration(
            microseconds: 1000000 - now.microsecond - now.millisecond * 1000,
          ),
        );
        await alice.send(c, 'when');
        await bob.collect();
        final sent = alice.messages(c.id).single;
        final got = bob.messages(c.id).single;
        expect(sent.outgoing, isTrue);
        expect(sent.senderName, 'alice-phone');
        expect(sent.time, got.time);
        expect(sent.due, sent.time.add(const Duration(days: 10)));
        expect(alice.unsent(c.id), isEmpty);
        await alice.close();
        await bob.close();
      },
    );

    test("with no stored time in the server's answer, a sent message is due "
        "on the answer's Date, not the phone's clock", () async {
      final a = device('alice-phone')..phoneAhead = const Duration(hours: 2);
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      a.wire
        ..stripStored = true
        ..dateShift = const Duration(hours: -3);
      final at = DateTime.now().toUtc().subtract(const Duration(hours: 3));
      await alice.send(c, 'dated');
      final sent = alice.messages(c.id).single;
      expect(sent.time.difference(at).inSeconds.abs(), lessThan(5));
      expect(sent.due, sent.time.add(const Duration(days: 10)));
      await alice.close();
      await bob.close();
    });

    test('a message that could not be sent stays in the outbox across a '
        'restart, shown as not sent, and goes once the link is back', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      var alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      a.wire.failOtherPosts = true;
      await expectLater(alice.send(c, 'later'), throwsA(isA<MailboxError>()));
      expect([for (final m in alice.unsent(c.id)) m.text], ['later']);
      expect(alice.messages(c.id), isEmpty);
      await alice.close();
      a.wire.failOtherPosts = false;
      alice = await a.start();
      await alice.resendOutbox();
      expect(alice.unsent(c.id), isEmpty);
      expect(shown(alice, c), ['out:later']);
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['later']);
      await alice.close();
      await bob.close();
    });

    test('a failed message goes again after the next collect, with no '
        'restart', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      a.wire.failOtherPosts = true;
      await expectLater(alice.send(c, 'retry'), throwsA(isA<MailboxError>()));
      a.wire.failOtherPosts = false;
      await alice.collect();
      // close() waits for the resend the collect started.
      await alice.close();
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['retry']);
      await bob.close();
    });

    test('a status that comes while the message is still in the outbox '
        'reaches its row after a restart', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      var alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      // The server takes it; the answer is lost.
      a.wire.loseNextPostAnswer = true;
      await expectLater(alice.send(c, 'lost answer'), throwsA(anything));
      await bob.collect();
      await bob.flushTicks();
      // Alice reads the tick; her resend fails, so the row stays.
      a.wire.failOtherPosts = true;
      await alice.collect();
      expect([for (final m in alice.unsent(c.id)) m.text], ['lost answer']);
      await alice.close();
      a.wire.failOtherPosts = false;
      alice = await a.start();
      await alice.resendOutbox();
      expect(alice.messages(c.id).single.ticks, {'bob-phone': 1});
      await alice.close();
      await bob.close();
    });

    test('a status that came while the message was in the outbox survives '
        'a crash just after the message moved to history', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      var alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      a.wire.loseNextPostAnswer = true;
      await expectLater(alice.send(c, 'lost answer'), throwsA(anything));
      await bob.collect();
      await bob.flushTicks();
      a.wire.failOtherPosts = true;
      await alice.collect();
      await alice.close();
      a.wire.failOtherPosts = false;
      // The resend moves the message to history, then dies writing the
      // status to its row.
      final dying = CrashingHistory(await a.history(), 'update');
      alice = await a.start(history: dying);
      await expectLater(alice.resendOutbox(), throwsA(isA<Crash>()));
      await alice.close();
      alice = await a.start();
      expect(alice.messages(c.id).single.ticks, {'bob-phone': 1});
      await alice.close();
      await bob.close();
    });

    /// Alice's message goes, the answer is lost, Bob's delivered status
    /// comes while it is still in her outbox, and her resend fails: the
    /// status waits for the row.
    Future<(Device, Device, Client, Conversation)> earlyStatus() async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      a.wire.loseNextPostAnswer = true;
      await expectLater(alice.send(c, 'lost answer'), throwsA(anything));
      await bob.collect();
      await bob.flushTicks();
      a.wire.failOtherPosts = true;
      await alice.collect();
      await alice.close();
      a.wire.failOtherPosts = false;
      return (a, b, bob, c);
    }

    test('an early status the store could not write does not overwrite a '
        'newer one after a restart', () async {
      final (a, _, bob, c) = await earlyStatus();
      final failing = CrashingHistory(await a.history(), 'update')
        ..storeFails = 1;
      var alice = await a.start(history: failing);
      await alice.resendOutbox();
      final id = alice.messages(c.id).single.id;
      await bob.markSeen(bob.keys.conversation(c.id), [id]);
      await alice.collect();
      expect(alice.messages(c.id).single.ticks, {'bob-phone': 2});
      await alice.close();
      alice = await a.start();
      expect(alice.messages(c.id).single.ticks, {'bob-phone': 2});
      await alice.close();
      await bob.close();
    });

    test('a row that cannot take an early status does not stop the app '
        'starting', () async {
      final (a, _, bob, c) = await earlyStatus();
      final failing = CrashingHistory(await a.history(), 'update')
        ..storeFails = 1000;
      var alice = await a.start(history: failing);
      await alice.resendOutbox();
      await alice.close();
      for (var i = 0; i < 2; i++) {
        final h = CrashingHistory(await a.history(), 'update')
          ..storeFails = 1000;
        alice = await a.start(history: h);
        expect(alice.messages(c.id).single.text, 'lost answer');
        await alice.close();
      }
      // Two starts, and since the forty-ninth fresh review (T2) each resend
      // tries again as well.
      expect(
        a.log.where((e) => e['event'] == 'early-ticks-unwritten').length,
        greaterThanOrEqualTo(2),
      );
      alice = await a.start();
      expect(alice.messages(c.id).single.ticks, {'bob-phone': 1});
      await alice.close();
      await bob.close();
    });

    test('a status that comes while an early one is being written is not '
        'lost', () async {
      final (a, _, bob, c) = await earlyStatus();
      final gate = Completer<void>();
      final slow = CrashingHistory(await a.history(), 'none')
        ..updateHold = gate;
      final alice = await a.start(history: slow);
      final resending = alice.resendOutbox();
      await slow.updateReached.future;
      final id = alice.messages(c.id).single.id;
      await bob.markSeen(bob.keys.conversation(c.id), [id]);
      final collecting = alice.collect();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      gate.complete();
      await resending;
      await collecting;
      expect(alice.messages(c.id).single.ticks, {'bob-phone': 2});
      await alice.close();
      await bob.close();
    });

    // Until the forty-fourth fresh review this expected the message removed.
    // Bob has it and has ticked it, so answering "removed" was the fault
    // that review found (its G2).
    test('a discard of a message its reader has ticked, the state save '
        'failing, answers that it is not removed, and it is filed as '
        'sent', () async {
      final (a, _, bob, c) = await earlyStatus();
      final h = CrashingHistory(await a.history(), 'none');
      final alice = await a.start(history: h);
      a.wire.failOtherPosts = true;
      await alice.resendOutbox();
      a.wire.failOtherPosts = false;
      final m = alice.unsent(c.id).single;
      h
        ..crashAt = 'state'
        ..storeFails = 1;
      expect(await alice.discard(m), isFalse);
      h
        ..crashAt = 'none'
        ..storeFails = 0;
      await alice.resendOutbox();
      expect(alice.unsent(c.id), isEmpty);
      expect(alice.messages(c.id).single.ticks, {'bob-phone': 1});
      await alice.close();
      await bob.close();
    });

    test('ticks being sealed stay in the kept state while another '
        'conversation saves it', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final d = device('dana-phone');
      final alice = await a.start();
      var bob = await b.start();
      final dana = await d.start();
      final ab = await alice.open('bob-phone');
      final db = await dana.open('bob-phone');
      await bob.collect();
      await bob.flushTicks();
      await bob.close();
      // A fresh start knows no device ids: sealing a report looks one up.
      bob = await b.start();
      final release = b.wire.holdNextDeviceRead();
      await alice.send(ab, 'from alice');
      await bob.collect();
      while (b.wire.deviceReadsHeld == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      // Meanwhile a message in the other conversation saves the state.
      await dana.send(db, 'from dana');
      await bob.collect();
      final saved =
          jsonDecode(utf8.decode(bob.history.state('client-state')!))
              as Map<String, Object?>;
      final k = conversationKey(ab.id);
      expect(
        (saved['ticks']! as Map).containsKey(k) ||
            (saved['ready']! as Map).containsKey(k),
        isTrue,
        reason: 'the delivered tick for Alice is in the saved state',
      );
      release();
      await bob.flushTicks();
      await alice.close();
      await bob.close();
      await dana.close();
    });

    test('a message being resent cannot be discarded, and a second send of '
        'it waits and sends nothing more', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      a.wire.failOtherPosts = true;
      final o = await alice.prepare(c, 'busy');
      await expectLater(alice.deliver(o), throwsA(isA<MailboxError>()));
      a.wire.failOtherPosts = false;
      final release = a.wire.holdNextOtherPost();
      final resending = alice.resendOutbox();
      while (a.wire.otherPostsHeld == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(await alice.discard(alice.unsent(c.id).single), isFalse);
      final again = alice.deliver(o);
      release();
      await resending;
      await again;
      expect(alice.unsent(c.id), isEmpty);
      expect(shown(alice, c), ['out:busy']);
      expect(await bob.mailbox.pending(), 1);
      await alice.close();
      await bob.close();
    });

    test('a discarded message is gone and is not resent', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      a.wire.failOtherPosts = true;
      await expectLater(alice.send(c, 'never'), throwsA(isA<MailboxError>()));
      a.wire.failOtherPosts = false;
      expect(await alice.discard(alice.unsent(c.id).single), isTrue);
      await alice.resendOutbox();
      expect(alice.unsent(c.id), isEmpty);
      expect(await bob.mailbox.pending(), 0);
      await alice.close();
      await bob.close();
    });

    test('a message discarded while another is resent is not sent', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      a.wire.failOtherPosts = true;
      for (final t in ['first', 'second']) {
        await expectLater(alice.send(c, t), throwsA(isA<MailboxError>()));
      }
      a.wire.failOtherPosts = false;
      final release = a.wire.holdNextOtherPost();
      final resending = alice.resendOutbox();
      while (a.wire.otherPostsHeld == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final second = alice.unsent(c.id).last;
      expect(second.text, 'second');
      expect(await alice.discard(second), isTrue);
      release();
      await resending;
      expect(shown(alice, c), ['out:first']);
      expect(await bob.mailbox.pending(), 1);
      await alice.close();
      await bob.close();
    });

    test('a message discarded while another is resent is not sent, with the '
        'store busy', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final busy = CrashingHistory(await a.history(), 'none')
        ..dropDelay = const Duration(milliseconds: 500);
      final alice = await a.start(history: busy);
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      a.wire.failOtherPosts = true;
      for (final t in ['first', 'second']) {
        await expectLater(alice.send(c, t), throwsA(isA<MailboxError>()));
      }
      a.wire.failOtherPosts = false;
      final release = a.wire.holdNextOtherPost();
      final resending = alice.resendOutbox();
      while (a.wire.otherPostsHeld == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final second = alice.unsent(c.id).last;
      expect(second.text, 'second');
      // The removal waits its turn in the store; the resend goes on.
      final discarding = alice.discard(second);
      release();
      expect(await discarding, isTrue);
      await resending;
      expect(shown(alice, c), ['out:first']);
      expect(await bob.mailbox.pending(), 1);
      await alice.close();
      await bob.close();
    });

    test('a message being sent is left to its sender by the resend', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      final o = await alice.prepare(c, 'mine');
      await alice.resendOutbox();
      expect(a.log.where((e) => e['event'] == 'resent'), isEmpty);
      expect(await bob.mailbox.pending(), 0);
      await alice.deliver(o);
      expect(await bob.mailbox.pending(), 1);
      expect(alice.unsent(c.id), isEmpty);
      await alice.close();
      await bob.close();
    });

    test("an unsent message older than the limit on the server's clock is "
        'not resent, and not destroyed', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      var alice = await a.start(limit: const Duration(hours: 1));
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      a.wire.failOtherPosts = true;
      await expectLater(alice.send(c, 'stale'), throwsA(isA<MailboxError>()));
      await alice.close();
      // Two hours later, on the phone's time since boot and the server's
      // clock alike.
      a
        ..pass(const Duration(hours: 2))
        ..wire.failOtherPosts = false
        ..wire.dateShift = const Duration(hours: 2);
      alice = await a.start(limit: const Duration(hours: 1));
      await alice.resendOutbox();
      expect([for (final m in alice.unsent(c.id)) m.text], ['stale']);
      await bob.collect();
      expect(bob.messages(c.id), isEmpty);
      await alice.close();
      await bob.close();
    });

    test('a status is kept in the sent message, and a repeat of it after a '
        'restart is not handed on again', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      var alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      final id = await alice.send(c, 'seen?');
      await bob.collect();
      await bob.flushTicks();
      final bc = bob.keys.conversation(c.id);
      await bob.markSeen(bc, [id]);
      await alice.collect();
      expect(alice.messages(c.id).single.ticks, {'bob-phone': 2});
      await alice.close();
      alice = await a.start();
      expect(alice.messages(c.id).single.ticks, {'bob-phone': 2});
      final ticks = <Tick>[];
      alice.ticks.listen(ticks.add);
      // The same status again, in a report of its own.
      await bob.markSeen(bc, [id]);
      await alice.collect();
      expect(ticks, isEmpty);
      await alice.close();
      await bob.close();
    });

    for (final step in ['handed', 'taken']) {
      test('the app dying at $step while a status comes in keeps the status '
          'in the sent message', () async {
        final a = device('alice-phone');
        final b = device('bob-phone');
        var alice = await a.start();
        final bob = await b.start();
        final c = await alice.open('bob-phone');
        await bob.collect();
        final id = await alice.send(c, 'tick');
        await alice.close();
        await bob.collect();
        await bob.flushTicks();
        final keys = await a.keys();
        final inner = await a.history();
        final dying = await a.start(
          keys: keys,
          history: CrashingHistory(inner, step),
        );
        await expectLater(dying.collect(), throwsA(isA<Crash>()));
        try {
          await dying.close();
        } on Crash {
          await keys.close();
          await inner.close();
        }
        alice = await a.start();
        await alice.collect();
        final m = alice.messages(c.id).single;
        expect(m.id, id);
        expect(m.ticks, {'bob-phone': 1});
        expect(a.log.where((e) => e['event'] == 'undecryptable'), isEmpty);
        expect(await alice.mailbox.pending(), 0);
        await alice.close();
        await bob.close();
      });
    }
  });

  // F01-STEP3-PLAN.md, "What survives a restart today": each row's state
  // set, the app restarted, and the outcome in its right-hand column does
  // not happen.
  group('state across a restart', () {
    test('a delivered tick whose report failed goes after a restart', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      var bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      await alice.send(c, 'tick me');
      b.wire.failOtherPosts = true;
      await bob.collect();
      await bob.flushTicks();
      expect(bob.ticksWaiting, 1);
      await bob.close();
      b.wire.failOtherPosts = false;
      bob = await b.start();
      await bob.flushTicks();
      expect(bob.ticksWaiting, 0);
      await alice.collect();
      expect(alice.messages(c.id).single.ticks, {'bob-phone': 1});
      await alice.close();
      await bob.close();
    });

    test(
      'a seen tick queued with the link down goes after a restart',
      () async {
        final a = device('alice-phone');
        final b = device('bob-phone');
        final alice = await a.start();
        var bob = await b.start();
        final c = await alice.open('bob-phone');
        await bob.collect();
        final id = await alice.send(c, 'see me');
        await bob.collect();
        await bob.flushTicks();
        await bob.close();
        // A fresh start knows no device ids: with the link down the report
        // cannot even be written, so the tick stays queued.
        bob = await b.start();
        b.wire.failAll = true;
        await bob.markSeen(bob.keys.conversation(c.id), [id]);
        expect(bob.ticksWaiting, 1);
        await bob.close();
        b.wire.failAll = false;
        bob = await b.start();
        await bob.flushTicks();
        await alice.collect();
        expect(alice.messages(c.id).single.ticks, {'bob-phone': 2});
        await alice.close();
        await bob.close();
      },
    );

    test('a welcome the server did not take goes after a restart, and the '
        'new member joins', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      var alice = await a.start();
      final bob = await b.start();
      // The commit goes; the welcome does not.
      a.wire.failOtherPosts = true;
      final c = await alice.open('bob-phone');
      await alice.close();
      a.wire.failOtherPosts = false;
      alice = await a.start();
      await alice.collect();
      expect(a.log.where((e) => e['event'] == 'welcome-sent'), hasLength(1));
      await bob.collect();
      await alice.send(alice.keys.conversation(c.id), 'joined?');
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['joined?']);
      await alice.close();
      await bob.close();
    });

    test('a key change whose offer failed is offered again after a '
        'restart, not dropped', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      var alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      final before = await c.epoch();
      a.wire.failCommitPosts = true;
      try {
        await alice.refreshKeys(c);
      } on MailboxError {
        // Kept, to offer again.
      }
      await alice.close();
      a.wire.failCommitPosts = false;
      alice = await a.start();
      await alice.collect();
      expect(
        a.log.where((e) => e['event'] == 'commit-reoffered'),
        hasLength(1),
      );
      final now = alice.keys.conversation(c.id);
      expect(await now.epoch(), before + BigInt.one);
      await alice.send(now, 'after the change');
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['after the change']);
      await alice.close();
      await bob.close();
    });
  });

  test('a memory history works for clients that never restart', () async {
    final c = await Client.start(
      keys: await keyStore('carol-phone'),
      history: memoryHistory(),
      mailbox: Mailbox(base: server.base, client: http.Client()),
    );
    expect(c.clock.confirmed, isNotNull);
    await c.close();
  });
}

Future<void> _settled(Client c) => c.purgesSettled;
