// Sixteenth fresh review of F01 step 3 (2026-12-28, against a34f06ec).
// Each test failed at a34f06ec (a finding) and passes with its fix.
import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';
import 'package:tremulator_client/src/content.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show Crash, CrashingHistory, Device;

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review16');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // Same contract as C1 (review15): the read must not be followed by a
  // delivered for the same message. Here the copy is the first one (the row
  // is fresh): the row is visible in messages() from history.keep on, and
  // _keep waits for _tickWrites before queueing delivered. A read queued in
  // that wait is ignored for a fresh row, so delivered is queued after it.
  test('F1 a message read while its first copy waits for earlier row '
      'writes does not end delivered at the sender', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final h = CrashingHistory(await b.history(), 'none');
    final bob = await b.start(history: h);
    final c = await alice.open('bob-phone');
    await bob.collect();
    final bc = bob.keys.conversation(c.id);
    final got = <String>[];
    alice.ticks.listen((t) => got.add('${t.messageId.first}:${t.status}'));
    final m0 = await alice.send(c, 'first');
    await bob.collect();
    await bob.flushTicks();
    // A row write (the read note for m0) is slow.
    final hold = Completer<void>();
    h.updateHold = hold;
    final seen0 = bob.markSeen(bc, [m0]);
    await h.updateReached.future;
    final m1 = await alice.send(c, 'second');
    final collecting = bob.collect();
    for (var i = 0; i < 500 && bob.history.findId(m1) == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(bob.history.findId(m1), isNotNull, reason: 'kept');
    // The app shows history; the new row is in it, and the person reads it.
    expect(bob.messages(c.id).map((m) => m.text), contains('second'));
    final seen1 = bob.markSeen(bc, [m1]);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    // The held write ends.
    hold.complete();
    await collecting;
    await seen0;
    await seen1;
    await bob.flushTicks();
    await alice.collect();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final row = alice.messages(c.id).firstWhere((m) => m.text == 'second');
    expect(row.ticks, {'bob-phone': 2}, reason: 'handed on: $got');
    await alice.close();
    await bob.close();
  });

  // D9: "A repeat of the status last handed on for a message is not handed
  // on again"; _keep's report path: "Gathered as each is recorded, so a
  // store failure part way through a report leaves the ones already
  // written for the retry to hand on". For a message with a row the retry
  // re-applies each entry against the row's latest status, so one report
  // [delivered, read] hands on delivered, read, delivered, read, and the
  // row passes through delivered again.
  test('G1 a report naming a filed message delivered then read, whose '
      'handed mark fails once, hands each on once', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final h = CrashingHistory(await a.history(), 'none');
    final alice = await a.start(history: h);
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    final bc = bob.keys.conversation(c.id);
    final mid = await alice.send(c, 'hello');
    expect(alice.history.outbox(), isEmpty, reason: 'filed');
    final got = <int>[];
    alice.ticks.listen((t) => got.add(t.status));
    final content = Content.create(
      contentType: statusType,
      content: encodeStatus([
        (messageId: mid, status: 1),
        (messageId: mid, status: 2),
      ]),
      senderUri: senderUri('bob-phone'),
      roomUri: roomUri(c.id),
    );
    await bob.mailbox.send(
      to: alice.device,
      label: Label.message,
      bytes: await bc.encrypt(content.encode()),
    );
    h
      ..crashAt = 'handed'
      ..storeFails = 1;
    await alice.collect();
    expect(
      [for (final e in a.log) e['event']],
      contains('collect-interrupted'),
    );
    await alice.collect();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(alice.messages(c.id).single.ticks, {'bob-phone': 2});
    expect(got, [
      1,
      2,
    ], reason: 'events: ${[for (final e in a.log) e['event']]}');
    await alice.close();
    await bob.close();
  });

  // C1 (review15) with the read's note refused by the store: markSeen's
  // comment says the read still goes. The next copy then finds no note
  // and no queued read, and queues delivered behind the read.
  test('N1 a read whose note the store refused is not undone by the next '
      'copy', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    var bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    final got = <int>[];
    alice.ticks.listen((t) => got.add(t.status));
    final mid = await alice.send(c, 'hello');
    await bob.close();
    final keys = await b.keys();
    final inner = await b.history();
    final dying = await b.start(
      keys: keys,
      history: CrashingHistory(inner, 'handed'),
    );
    await expectLater(dying.collect(), throwsA(isA<Crash>()));
    try {
      await dying.close();
    } on Crash {
      await keys.close();
      await inner.close();
    }
    final h = CrashingHistory(await b.history(), 'update')..storeFails = 1;
    bob = await b.start(history: h);
    await bob.flushTicks();
    expect(bob.messages(c.id).single.id, mid);
    expect(await bob.markSeen(bob.keys.conversation(c.id), [mid]), isTrue);
    await bob.collect();
    await bob.flushTicks();
    await alice.collect();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(
      [for (final e in b.log) e['event']],
      contains('seen-unsaved'),
    );
    expect(alice.messages(c.id).single.ticks, {
      'bob-phone': 2,
    }, reason: 'ticks handed on: $got');
    await alice.close();
    await bob.close();
  });

  // N1 across a restart: the read whose note was refused is kept with the
  // outbox state, so a copy collected after the restart still does not
  // queue delivered behind it.
  test('N2 a read whose note was refused is still guarded after a '
      'restart', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    var bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    final got = <int>[];
    alice.ticks.listen((t) => got.add(t.status));
    final mid = await alice.send(c, 'hello');
    await bob.close();
    final keys = await b.keys();
    final inner = await b.history();
    final dying = await b.start(
      keys: keys,
      history: CrashingHistory(inner, 'handed'),
    );
    await expectLater(dying.collect(), throwsA(isA<Crash>()));
    try {
      await dying.close();
    } on Crash {
      await keys.close();
      await inner.close();
    }
    // Every row update refused in this run: the note never lands.
    final h = CrashingHistory(await b.history(), 'update')..storeFails = 100;
    bob = await b.start(history: h);
    await bob.flushTicks();
    expect(await bob.markSeen(bob.keys.conversation(c.id), [mid]), isTrue);
    await bob.close();
    // Restarted with a store that takes writes; the note is written at
    // start, and the copy still on the server queues nothing behind it.
    bob = await b.start();
    await bob.collect();
    await bob.flushTicks();
    await alice.collect();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(alice.messages(c.id).single.ticks, {
      'bob-phone': 2,
    }, reason: 'ticks handed on: $got');
    expect(got.last, 2);
    await alice.close();
    await bob.close();
  });
}
