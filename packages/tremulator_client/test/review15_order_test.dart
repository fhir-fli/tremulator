// Fifteenth fresh review of F01 step 3 (2026-12-28, against 6a4e6195).
// Each test failed at 6a4e6195 (a finding) and passes with its fix.
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_client/src/content.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show Crash, CrashingHistory, Device;
import 'review14_order_test.dart' show StepHistory;

/// StepHistory plus [outboxFails] store refusals of setOutboxState.
class SaveHistory extends StepHistory {
  SaveHistory(super.inner);
  int outboxFails = 0;

  @override
  void setOutboxState(String key, Uint8List? value) {
    if (outboxFails > 0) {
      outboxFails--;
      throw const KeysError('the store refused');
    }
    inner.setOutboxState(key, value);
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review15');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // Same contract as E1 (review14): "Only once saved: a failed save leaves
  // the report for the next collect, which must hand the status on". Here
  // the failing save is the early tick's own state save: _earlyTicks is set
  // in memory before _saveState throws, a filing before the retry writes it
  // into the row, and the retry finds the row already holding it.
  test('S1 a seen tick whose early-tick state save failed is handed on '
      'after the filing', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final h = SaveHistory(await a.history());
    final alice = await a.start(history: h);
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    final got = <int>[];
    alice.ticks.listen((t) => got.add(t.status));
    h.finishFails = 1000;
    final mid = await alice.send(c, 'hello');
    expect(alice.history.outbox(), hasLength(1));
    await bob.collect();
    await bob.flushTicks();
    await alice.collect();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(got, [1], reason: 'delivered handed on: ${a.log}');
    await bob.markSeen(bob.keys.conversation(c.id), [mid]);
    h.outboxFails = 1;
    await alice.collect();
    expect(h.outboxFails, 0, reason: 'the save was reached');
    expect(
      [for (final e in a.log) e['event']],
      contains('collect-interrupted'),
    );
    h.finishFails = 0;
    await alice.resendOutbox();
    expect(alice.history.outbox(), isEmpty, reason: '${a.log}');
    await alice.collect();
    await Future<void>.delayed(const Duration(seconds: 3));
    final shown = alice.messages(c.id).single;
    expect(shown.ticks, {'bob-phone': 2}, reason: 'the row holds it');
    expect(got, [
      1,
      2,
    ], reason: 'events: ${[for (final e in a.log) e['event']]}');
    await alice.close();
    await bob.close();
  });

  // D9: "A repeat of the status last handed on for a message is not handed
  // on again"; client.dart _keep: the delivered tick is queued "also when
  // the row was there already ... (a second tick changes nothing at the
  // sender)". After a restart the row is shown, the person reads it, and
  // the blob's next copy queues delivered again: the sender, which hands on
  // a change back as well as forward, goes from read back to delivered.
  test('C1 a crash after keeping a message, then read after the restart, '
      "does not turn the sender's read back into delivered", () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    var bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    final got = <int>[];
    alice.ticks.listen((t) => got.add(t.status));
    final mid = await alice.send(c, 'hello');
    // Bob keeps the row and queues delivered, then dies at the handed mark.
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
    bob = await b.start();
    await bob.flushTicks();
    // The row is in history: shown, and read.
    expect(bob.messages(c.id).single.id, mid);
    expect(await bob.markSeen(bob.keys.conversation(c.id), [mid]), isTrue);
    // The blob is still on the server: the next collect handles it.
    await bob.collect();
    await bob.flushTicks();
    await alice.collect();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(alice.messages(c.id).single.ticks, {
      'bob-phone': 2,
    }, reason: 'ticks handed on: $got');
    expect(got.last, 2, reason: 'ticks handed on: $got');
    await alice.close();
    await bob.close();
  });

  // D9: a change is handed on, back as well as forward. status-02 neither
  // allows nor forbids one report naming a message twice; another client
  // may send [2, 0, 2]. Traced by the review, measured here.
  test('S2 one report naming a message with no row as read, unread, read '
      'hands on all three', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    final bc = bob.keys.conversation(c.id);
    final other = Uint8List.fromList(List.filled(32, 5));
    final got = <int>[];
    alice.ticks.listen((t) => got.add(t.status));
    final content = Content.create(
      contentType: statusType,
      content: encodeStatus([
        (messageId: other, status: 2),
        (messageId: other, status: 0),
        (messageId: other, status: 2),
      ]),
      senderUri: senderUri('bob-phone'),
      roomUri: roomUri(c.id),
    );
    await bob.mailbox.send(
      to: alice.device,
      label: Label.message,
      bytes: await bc.encrypt(content.encode()),
    );
    await alice.collect();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(got, [2, 0, 2]);
    await alice.close();
    await bob.close();
  });
}
