// Client-level tests for promises in F01-STEP3-PLAN.md "Proof" that the
// eleventh fresh review (2026-12-28) found tested only below the client,
// or not at all.
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show Device;

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('proof');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  final conv = Uint8List.fromList([7, 7, 7]);
  Uint8List bytes(String s) => Uint8List.fromList(s.codeUnits);
  Future<void> keepDue(History h, String id, DateTime due) => h.keep(
    conversation: conv,
    id: bytes(id),
    time: due.subtract(const Duration(days: 10)),
    due: due,
    record: bytes(id),
  );
  List<String> shown(Client c) => [
    for (final k in c.history.messages(conv, dueAfter: c.clock.hiding))
      String.fromCharCodes(k.record),
  ];
  bool kept(Client c, String id) => c.history.findId(bytes(id)) != null;

  test('a received blob with no stored time is shown, due a limit after '
      'the answer', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    b.wire.stripCollected = true;
    await alice.send(c, 'no stored time');
    final before = DateTime.now().toUtc();
    await bob.collect();
    final got = bob.messages(c.id);
    expect([for (final m in got) m.text], ['no stored time']);
    final due = got.single.due.difference(before.add(bob.limit));
    expect(due.inMinutes.abs(), lessThan(2));
    await alice.close();
    await bob.close();
  });

  test('phone restarted with its clock 15 days ahead, no server: nothing '
      'is deleted and the next 15 days are hidden; a 15-second answer '
      'shows what is not due and the purge deletes what is', () async {
    final a = device('alice-phone');
    var alice = await a.start();
    final now = alice.clock.confirmed!;
    await keepDue(alice.history, 'due', now.add(const Duration(minutes: 30)));
    await keepDue(alice.history, 'notdue', now.add(const Duration(days: 3)));
    final wrap = alice.history.wrap;
    await alice.close();
    a
      ..phoneAhead = const Duration(days: 15)
      ..restart();
    a.wire.failAll = true;
    alice = await a.start();
    expect(alice.clock.confirmed, isNull);
    expect(kept(alice, 'due'), isTrue);
    expect(kept(alice, 'notdue'), isTrue);
    expect(shown(alice), isEmpty);
    // The server two hours on, reached by a 15-second answer.
    a.wire
      ..failAll = false
      ..answerTakes = const Duration(seconds: 15)
      ..dateShift = const Duration(hours: 2);
    await alice.collect();
    await alice.purgesSettled;
    expect(alice.clock.confirmed, isNotNull);
    expect(shown(alice), ['notdue']);
    expect(kept(alice, 'due'), isFalse);
    expect(alice.history.wrap, greaterThan(wrap));
    await alice.close();
  });

  test('every answer slow (15 s), phone restarted with its clock right: '
      'the first answer confirms the time and the purge follows', () async {
    final a = device('alice-phone');
    var alice = await a.start();
    final now = alice.clock.confirmed!;
    await keepDue(alice.history, 'due', now.add(const Duration(minutes: 30)));
    await keepDue(alice.history, 'notdue', now.add(const Duration(days: 3)));
    await alice.close();
    a.restart();
    a.wire
      ..answerTakes = const Duration(seconds: 15)
      ..dateShift = const Duration(hours: 2);
    alice = await a.start();
    await alice.purgesSettled;
    expect(alice.clock.confirmed, isNotNull);
    expect(kept(alice, 'due'), isFalse);
    expect(shown(alice), ['notdue']);
    await alice.close();
  });

  test('no extra purges: a second reading in the same hour rotates '
      'nothing', () async {
    final a = device('alice-phone');
    final alice = await a.start();
    final real = DateTime.now().toUtc();
    final end = hourEnd(hourOf(real));
    await keepDue(
      alice.history,
      'ended',
      end.subtract(
        const Duration(
          seconds: 1,
        ),
      ),
    );
    await keepDue(alice.history, 'later', end.add(const Duration(days: 1)));
    // The server at five past the next hour: the hour has ended.
    a.wire.dateShift = end.add(const Duration(minutes: 5)).difference(real);
    await alice.mailbox.pending();
    await alice.purgesSettled;
    expect(kept(alice, 'ended'), isFalse);
    final wrap = alice.history.wrap;
    // Twenty to the hour, the same hour: nothing more has ended.
    a.wire.dateShift += const Duration(minutes: 35);
    await alice.mailbox.pending();
    await alice.purgesSettled;
    expect(alice.history.wrap, wrap);
    expect(a.log.where((e) => e['event'] == 'purged'), hasLength(1));
    await alice.close();
  });

  test('an open app on a phone asleep 8 hours with no server deletes what '
      'fell due overnight when it wakes', () async {
    final a = device('alice-phone');
    final alice = await a.start();
    final now = alice.clock.confirmed!;
    await keepDue(
      alice.history,
      'overnight',
      now.add(
        const Duration(hours: 4),
      ),
    );
    await keepDue(alice.history, 'later', now.add(const Duration(hours: 20)));
    a.wire.failAll = true;
    a.pass(const Duration(hours: 8));
    await alice.wake();
    await alice.purgesSettled;
    expect(kept(alice, 'overnight'), isFalse);
    expect(kept(alice, 'later'), isTrue);
    await alice.close();
  });

  test('two messages written offline 10 minutes apart with the phone clock '
      '12 days slow are dated from the first reading, 10 minutes apart, '
      'and both go', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    var alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.close();
    a
      ..phoneAhead = -const Duration(days: 12)
      ..restart();
    a.wire.failAll = true;
    alice = await a.start();
    final conversation = alice.keys.conversation(c.id);
    for (final text in ['one', 'two']) {
      try {
        await alice.send(conversation, text);
      } on MailboxError {
        // Kept in the outbox, sealed later.
      }
      a.pass(const Duration(minutes: 10));
    }
    expect(alice.unsent(c.id), hasLength(2));
    a.wire.failAll = false;
    final reading = DateTime.now().toUtc();
    // A lookup needs no registration: its answer is the first reading.
    await alice.mailbox.findDevice('bob-phone');
    await alice.purgesSettled;
    final rows = alice.history.outbox();
    final written = [for (final q in rows) q.written];
    expect(written, everyElement(isNotNull));
    // Measured since boot: the reading came 20 minutes after the first
    // write and 10 after the second, on the server's clock, not 12 days
    // back on the phone's.
    expect(written[1]!.difference(written[0]!).inMinutes, 10);
    expect(reading.difference(written[0]!).inMinutes, inInclusiveRange(19, 21));
    await alice.collect();
    await alice.resendOutbox();
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    await bob.collect();
    expect([for (final m in got) m.text], ['one', 'two']);
    await alice.close();
    await bob.close();
  });
}
