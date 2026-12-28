// Written by the fifth fresh review of F01 step 3 (2026-12-27) against
// ec09b1db. Each asserts what F01-STEP3-PLAN.md or D9 says.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';
import 'kept_test.dart' show Crash, CrashingHistory, Device;
import 'review4_order_test.dart' show DyingHistory;

/// [inner], with the outbox's "the server took it" write held or failing.
/// A held write stands in for History's one-at-a-time queue being busy
/// (an earlier write waiting on the vault): writes called before it, a
/// purge and a new message's queue, run first.
class SentHistory extends CrashingHistory {
  SentHistory(History inner) : super(inner, 'none');
  Completer<void>? sentHold;
  final Completer<void> sentReached = Completer();
  int sentFails = 0;

  @override
  Future<void> sentQueued(
    int row,
    Uint8List id,
    DateTime time,
    DateTime due,
  ) async {
    if (sentFails > 0) {
      sentFails--;
      throw const KeysError('disk full');
    }
    final h = sentHold;
    if (h != null) {
      sentHold = null;
      sentReached.complete();
      await h.future;
    }
    return inner.sentQueued(row, id, time, due);
  }
}

/// A [Wire] that can fail exactly the next POSTs that are not commit
/// offers (a welcome, a message).
class OnceWire extends Wire {
  int failNextOther = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final commitPost =
        request.method == 'POST' &&
        (request.headers['If-None-Exist'] ?? '').contains(commitSystem);
    final isCommunication = request.url.path.endsWith('/Communication');
    if (failNextOther > 0 &&
        request.method == 'POST' &&
        !commitPost &&
        isCommunication) {
      failNextOther--;
      throw http.ClientException('link down', request.url);
    }
    return super.send(request);
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review5');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // History.sentQueued and finishSend name a row by number only; row
  // numbers are used again once a row is gone (History.dropQueued's doc).
  // _resendNow files a row from a list read before its turn.
  test(
    'F1 filing a stale outbox row never marks another message sent',
    () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final hist = SentHistory(await a.history());
      final alice = await a.start(
        history: hist,
        limit: const Duration(hours: 1),
      );
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      // An hour Alice keeps, ended once her clock is right: Bob's message
      // read while the server's Date is set back.
      final now = DateTime.now().toUtc();
      final hourStart = DateTime.utc(now.year, now.month, now.day, now.hour);
      a.wire.dateShift = hourStart
          .subtract(const Duration(hours: 1, minutes: 30))
          .difference(now);
      await bob.send(bob.keys.conversations().single, 'x');
      await alice.collect();
      expect(alice.history.hours, isNotEmpty);
      // A: every recipient has it; the move into history fails (vault).
      // Sent on the right clock: a sent message is dated no later than its
      // answer's Date (thirtieth fresh review), so A must be sent with the
      // Date right to land in an hour of its own that filing must seal.
      a.wire.dateShift = Duration.zero;
      a.vault.refused.add('seal');
      await alice.send(c, 'A');
      expect(a.log.where((e) => e['event'] == 'sent-unfiled'), hasLength(1));
      final aRow = alice.history.outbox().single.row;
      a.vault.refused.clear();
      // The resend files A; its write waits its turn.
      final hold = Completer<void>();
      hist.sentHold = hold;
      final resend = alice.resendOutbox();
      await hist.sentReached.future;
      // Meanwhile: a reading on the right clock purges (moving A into
      // history), and the person writes B.
      a.wire.dateShift = Duration.zero;
      await alice.mailbox.pending();
      await alice.purgesSettled;
      expect(alice.history.outbox(), isEmpty, reason: 'purge moved A');
      final ob = await alice.prepare(c, 'B');
      final bRow = alice.history.outbox().single.row;
      expect(bRow, aRow, reason: 'the row number is used again');
      hold.complete();
      await resend;
      await alice.deliver(ob);
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      expect(
        [for (final m in got) m.text],
        contains('B'),
        reason: 'B was filed as sent and never sent',
      );
      await alice.close();
      await bob.close();
    },
  );

  // Same principle as review4 R2/R2c, at the other filing step: the outbox
  // write that records "every recipient has it" fails.
  test('F2 a message every recipient has is not shown unsent when its '
      'first filing write fails', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final hist = SentHistory(await a.history());
    final alice = await a.start(history: hist);
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    hist.sentFails = 1;
    await alice.send(c, 'kept by bob');
    expect(await bob.mailbox.pending(), 1);
    final unsent = alice.unsent(c.id);
    expect(unsent, isEmpty, reason: 'shown as not sent though Bob has it');
    await alice.close();
    await bob.close();
  });

  // close() does not wait for a send the app started; its filing then
  // meets a closed history.
  test(
    'F3 a send in flight at close is not shown unsent after the restart',
    () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      var alice = await a.start();
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      final release = a.wire.holdNextOtherPost();
      final sending = alice.send(c, 'in flight');
      while (a.wire.otherPostsHeld == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      // close waits for the send; the link answers meanwhile.
      final closing = alice.close();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      release();
      await closing;
      await sending;
      alice = await a.start();
      final shown = [for (final m in alice.unsent(c.id)) m.text];
      expect(shown, isEmpty, reason: 'Bob has it; shown as not sent');
      await alice.close();
      await bob.close();
    },
  );

  // _catchUpNow reports a failed welcome and returns; _deliverNow then
  // seals and sends the message to a peer who has not joined.
  test('F4 a message is not sent ahead of the welcome', () async {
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
    final wire = OnceWire();
    final alice = await Client.start(
      keys: await a.keys(),
      history: await a.history(),
      mailbox: Mailbox(
        base: a.base,
        client: wire,
        uptime: a.uptime,
        phoneClock: () => DateTime.now().toUtc(),
      ),
      report: a.log.add,
      bootCount: () => a.boots,
    );
    final c = alice.keys.conversations().single;
    wire.failNextOther = 1;
    // The catch-up's welcome fails; the send tries it again first, and
    // the message goes only after it.
    await alice.send(c, 'before the welcome?');
    expect(a.log.where((e) => e['event'] == 'welcome-failed'), hasLength(1));
    expect(a.log.where((e) => e['event'] == 'welcome-sent'), hasLength(1));
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    await bob.collect();
    await alice.collect();
    await bob.collect();
    expect(
      [for (final m in got) m.text],
      ['before the welcome?'],
      reason: 'sent before the welcome: Bob could not read it',
    );
    expect(
      [
        for (final e in b.log)
          if (e['event'] == 'undecryptable') e,
      ],
      isEmpty,
    );
    await alice.close();
    await bob.close();
  });

  test(
    'F4b a message waits in the outbox while its welcome cannot go',
    () async {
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
      final wire = OnceWire();
      final alice = await Client.start(
        keys: await a.keys(),
        history: await a.history(),
        mailbox: Mailbox(
          base: a.base,
          client: wire,
          uptime: a.uptime,
          phoneClock: () => DateTime.now().toUtc(),
        ),
        report: a.log.add,
        bootCount: () => a.boots,
      );
      final c = alice.keys.conversations().single;
      wire.failNextOther = 2;
      // Both tries at the welcome fail: the message waits in the outbox,
      // and goes after the welcome at the next collect.
      await expectLater(
        alice.send(c, 'before the welcome?'),
        throwsA(isA<MailboxError>()),
      );
      expect(alice.unsent(c.id), hasLength(1));
      expect(await bob.mailbox.pending(), 0);
      final got = <Incoming>[];
      bob.incoming.listen(got.add);
      await bob.collect();
      await alice.collect();
      await alice.resendOutbox();
      await bob.collect();
      expect(
        [for (final m in got) m.text],
        ['before the welcome?'],
        reason: 'sent before the welcome: Bob could not read it',
      );
      expect(
        [
          for (final e in b.log)
            if (e['event'] == 'undecryptable') e,
        ],
        isEmpty,
      );
      await alice.close();
      await bob.close();
    },
  );
}
