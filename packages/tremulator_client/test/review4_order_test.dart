// Written by the fourth fresh review of F01 step 3 (2026-12-27), each seen
// failing on 7f26f851. Each asserts what F01-STEP3-PLAN.md or D9 says.
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show Crash, CrashingHistory, Device, writtenAhead;

/// The app dies just after the next save of the client's state: that save
/// is written, then nothing more runs.
class DyingHistory extends CrashingHistory {
  DyingHistory(History inner) : super(inner, 'none');
  bool armed = false;
  bool dead = false;

  @override
  void setState(String key, Uint8List? value) {
    if (dead) {
      throw Crash();
    }
    super.setState(key, value);
    if (armed && key == 'client-state' && !writtenAhead(value)) {
      dead = true;
      throw Crash();
    }
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review4');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // D9: delivered = "delivered to the recipient's phone". _keep queues the
  // delivered tick (client.dart line 2164) before history.keep (2169).
  test(
    'R1 a message the store could not keep is not ticked delivered',
    () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      await alice.send(c, 'not kept yet');
      // Bob's vault refuses (phone locked): a new hour cannot be kept.
      b.vault.refused.add('seal');
      await bob.collect();
      await bob.flushTicks();
      expect(bob.history.messages(c.id), isEmpty);
      expect(await bob.mailbox.pending(), 1);
      await alice.collect();
      // Bob's phone does not hold the message; Alice must not see delivered.
      expect(alice.messages(c.id).single.ticks, isEmpty);
      b.vault.refused.clear();
      await alice.close();
      await bob.close();
    },
  );

  // Plan: a row with its due time set is one every recipient has, being
  // moved into history; "An unsent message older than the limit is no
  // longer resent by itself". _resendNow skips mayResend when q.due is set
  // (client.dart line 796) and sends it to every recipient again.
  test('R2 a message every recipient has is not sent again after a restart, '
      'and never past the limit', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    var alice = await a.start(limit: const Duration(hours: 1));
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    // The vault refuses while the message moves into history (finishSend
    // needs a new hour's key).
    a.vault.refused.add('seal');
    // Every recipient has it: the send does not say it failed, and the
    // message is not shown as unsent.
    await alice.send(c, 'delivered once');
    expect(await bob.mailbox.pending(), 1);
    expect(alice.unsent(c.id), isEmpty);
    expect(a.log.where((e) => e['event'] == 'sent-unfiled'), hasLength(1));
    await bob.collect();
    expect(await bob.mailbox.pending(), 0);
    await alice.close();
    a
      ..vault.refused.clear()
      ..pass(const Duration(hours: 2))
      ..wire.dateShift = const Duration(hours: 2);
    alice = await a.start(limit: const Duration(hours: 1));
    await alice.resendOutbox();
    await alice.purgesSettled;
    // R2b: nothing new for Bob; no resend.
    final again = await bob.mailbox.pending();
    expect(a.log.where((e) => e['event'] == 'resent'), isEmpty);
    expect(again, 0);
    await alice.close();
    await bob.close();
  });

  // Plan, "Deleting": repeat ids "are kept a further limit past their
  // message's due hour"; Proof: "a resend arriving after the original's due
  // hour is dropped". _keep marks handed until the collect Date plus the
  // limit (client.dart lines 2106, 2179), so the mark goes with the row.
  test(
    'R3 a resend arriving after the original was purged is dropped',
    () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final alice = await a.start();
      var bob = await b.start(limit: const Duration(hours: 1));
      final c = await alice.open('bob-phone');
      await bob.collect();
      final o = await alice.prepare(c, 'once');
      // The server takes it; the answer is lost.
      a.wire.loseNextPostAnswer = true;
      await expectLater(alice.deliver(o), throwsA(isA<MailboxError>()));
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      // Bob reads it on a server clock set back so that the message falls
      // due a minute before the current hour began: its hour has ended and
      // is purged, and its repeat mark (a limit past due) is still live.
      // Stands in for time passing: the test server's stored times cannot
      // be moved.
      final now = DateTime.now().toUtc();
      final hourStart = DateTime.utc(now.year, now.month, now.day, now.hour);
      b.wire.dateShift = hourStart
          .subtract(const Duration(hours: 1, minutes: 1))
          .difference(now);
      await bob.collect();
      expect([for (final m in got) m.text], ['once']);
      // The clock comes right: the message's hour has ended and is purged.
      b.wire.dateShift = Duration.zero;
      await bob.mailbox.pending();
      await bob.purgesSettled;
      expect(bob.history.messages(c.id), isEmpty);
      expect(bob.history.hours, hasLength(1), reason: "the mark's hour");
      // Bob's app restarts (days pass in the real case).
      await bob.close();
      bob = await b.start(limit: const Duration(hours: 1));
      bob.incoming.listen(got.add);
      // Alice's resend, encrypted again after a key change.
      await alice.refreshKeys(c);
      await alice.deliver(o);
      expect(o.resealed, 1);
      await bob.collect();
      expect(
        [for (final m in got) m.text],
        ['once'],
        reason: 'the resend was shown a second time',
      );
      await alice.close();
      await bob.close();
    },
  );

  // open() saves the held add (_offer, client.dart lines 1737-1738) before
  // the welcome exists (_unwelcomed is set at line 508, after the offer).
  // A death in between leaves the add saved and no welcome: the restart
  // offers and applies the add, and the peer can never join.
  test('R4 an app that dies while opening a conversation leaves none the '
      'peer cannot join', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final keys = await a.keys();
    final dying = DyingHistory(await a.history());
    final first = await a.start(keys: keys, history: dying);
    final bob = await b.start();
    dying.armed = true;
    await expectLater(first.open('bob-phone'), throwsA(isA<Crash>()));
    try {
      await first.close();
    } on Object {
      await keys.close();
      await dying.inner.close();
    }
    final alice = await a.start();
    await alice.collect();
    final kept = alice.keys.conversations();
    if (kept.isNotEmpty) {
      final c = kept.single;
      await alice.send(c, 'can bob read this?');
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect([for (final m in got) m.text], ['can bob read this?']);
    }
    await alice.close();
    await bob.close();
  });

  // Same start as R2: the vault refuses as the sent message moves into
  // history. It is not offered for discard, and once the vault opens it is
  // filed in history, not sent again.
  test('R2c a message every recipient has cannot be discarded from the '
      "sender's history", () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    a.vault.refused.add('seal');
    await alice.send(c, 'kept by bob');
    expect(alice.unsent(c.id), isEmpty);
    a.vault.refused.clear();
    await alice.resendOutbox();
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    await bob.collect();
    expect([for (final m in got) m.text], ['kept by bob']);
    expect([for (final m in alice.messages(c.id)) m.text], ['kept by bob']);
    expect(a.log.where((e) => e['event'] == 'resent'), isEmpty);
    await alice.close();
    await bob.close();
  });
}
