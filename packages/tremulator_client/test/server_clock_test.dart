// Each step on the phone is its own line, read in order like the plan's
// test list; a cascade would hide where one step ends.
// ignore_for_file: cascade_invocations
// The server's clock as the client keeps it (F01-STEP3-PLAN.md, "Purge time
// follows the server's clock", "Confirmed and unconfirmed time", the
// outbox). Each test makes the clocks differ, or restarts something between
// the reading and the check: without that every path gives the same time.
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/file_vault.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';

/// A phone with hand-moved clocks: its own clock, its time since boot, its
/// boot count, and a store that survives an app restart.
class Phone {
  Phone(this.dir);
  final Directory dir;
  final Uint8List storageKey = Uint8List.fromList(List.filled(32, 7));
  late final FileKeyVault vault = FileKeyVault('${dir.path}/vault');
  DateTime phone = DateTime.utc(2026, 12, 1, 9);
  Duration uptime = const Duration(minutes: 30);
  int? boots = 4;
  late History history;
  late ServerClock clock;

  Future<void> start() async {
    history = await openHistory(
      dbPath: '${dir.path}/keys.db',
      storageKey: storageKey,
      account: 'acct',
      vault: vault,
    );
    clock = ServerClock(
      history: history,
      uptime: () => uptime,
      bootCount: () => boots,
      phone: () => phone,
    );
  }

  /// The app is stopped and started; the phone keeps running.
  Future<void> restartApp() async {
    await history.close();
    await start();
  }

  /// The phone is switched off for [off] and on again.
  Future<void> restartPhone(Duration off) async {
    await history.close();
    phone = phone.add(off + uptime);
    uptime = const Duration(minutes: 1);
    boots = boots == null ? null : boots! + 1;
    await start();
  }

  /// Time passes on every clock.
  void pass(Duration d) {
    phone = phone.add(d);
    uptime += d;
  }

  /// An answer whose Date is [date], taking [took].
  bool answer(DateTime date, {Duration took = const Duration(seconds: 1)}) {
    uptime += took;
    phone = phone.add(took);
    return clock.take(
      ClockReading(date: date, roundTrip: took, uptime: uptime, phone: phone),
    );
  }
}

void main() {
  late Directory tmp;
  late Phone p;
  final server = DateTime.utc(2026, 12, 1, 9);
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('clock');
    p = Phone(tmp)..phone = server;
    await p.start();
  });
  tearDown(() async {
    await p.history.close();
    tmp.deleteSync(recursive: true);
  });

  test('no reading: unconfirmed, and hidden by the phone clock', () {
    expect(p.clock.confirmed, isNull);
    expect(p.clock.hiding, p.phone);
  });

  test('phone clock 3 days fast at a reading, then set right offline for a '
      'day: server time throughout, warning raised while it was off', () {
    p.phone = server.add(const Duration(days: 3));
    p.answer(server);
    expect(p.clock.warning, isTrue);
    p.pass(const Duration(hours: 1));
    expect(p.clock.confirmed, server.add(const Duration(hours: 1)));
    p.phone = p.phone.subtract(const Duration(days: 3));
    p.pass(const Duration(days: 1));
    // Not 3 days early (raw phone clock), not 3 days late (always offset).
    expect(p.clock.confirmed, server.add(const Duration(hours: 25)));
  });

  test('the phone sleeps 8 hours: confirmed time counts the sleep', () {
    p.answer(server);
    // The time since boot handed in counts sleep; a stopwatch would not.
    p.uptime += const Duration(hours: 8);
    expect(p.clock.confirmed, server.add(const Duration(hours: 8)));
  });

  test('a reading, the phone clock set back 2 days, the app restarted: '
      'still confirmed on server time', () async {
    p.answer(server);
    p.phone = p.phone.subtract(const Duration(days: 2));
    p.pass(const Duration(hours: 3));
    await p.restartApp();
    expect(p.clock.confirmed, server.add(const Duration(hours: 3)));
  });

  test('reading at 30 minutes up, 5 days off, check at 2 hours up: '
      'unconfirmed', () async {
    p.answer(server);
    final at = p.uptime;
    await p.restartPhone(const Duration(days: 5));
    p.uptime = const Duration(hours: 2);
    // Time since boot is larger than at the reading: only the boot count
    // tells a restarted phone.
    expect(p.uptime > at, isTrue);
    expect(p.clock.confirmed, isNull);
  });

  test('boot count unreadable: a reading confirms this run only', () async {
    p.boots = null;
    await p.restartApp();
    p.answer(server);
    expect(p.clock.confirmed, isNotNull);
    await p.restartApp();
    expect(p.clock.confirmed, isNull);
  });

  test('every reading counts: the server clock corrected an hour back', () {
    p.answer(server);
    p.pass(const Duration(hours: 2));
    // The second answer's Date is an hour earlier than the first predicts.
    p.answer(server.add(const Duration(hours: 1)));
    expect(
      p.clock.confirmed!.difference(server.add(const Duration(hours: 1))),
      lessThan(const Duration(seconds: 2)),
    );
  });

  test('unconfirmed time uses the stored offset', () async {
    p.phone = server.add(const Duration(days: 3));
    p.answer(server);
    await p.restartPhone(const Duration(hours: 1));
    expect(p.clock.confirmed, isNull);
    // Phone still 3 days fast: hidden by server time, not the raw clock.
    expect(
      p.clock.hiding.difference(server).abs(),
      lessThan(const Duration(hours: 2)),
    );
  });

  test('the warning: slow answers neither raise nor clear it', () {
    p.phone = server.add(const Duration(hours: 1));
    p.answer(server, took: const Duration(seconds: 15));
    expect(p.clock.warning, isFalse);
    p.answer(server.add(const Duration(seconds: 15)));
    expect(p.clock.warning, isTrue);
    p.phone = server.add(const Duration(seconds: 30));
    p.answer(
      server.add(const Duration(seconds: 30)),
      took: const Duration(seconds: 15),
    );
    expect(p.clock.warning, isTrue);
    p.answer(server.add(const Duration(seconds: 46)));
    expect(p.clock.warning, isFalse);
  });

  test('an answer that took 11 minutes is not used', () {
    p.answer(server);
    final before = p.clock.confirmed;
    expect(
      p.answer(
        server.add(const Duration(hours: 2)),
        took: const Duration(minutes: 11),
      ),
      isFalse,
    );
    expect(
      p.clock.confirmed!.difference(before!),
      const Duration(minutes: 11),
    );
  });

  test(
    'never early: the Date itself, not the Date plus half the round trip',
    () {
      // The server held its answer 8 minutes and stamped the Date just before
      // sending: its true time at arrival is the Date.
      p.answer(server, took: const Duration(minutes: 8));
      expect(p.clock.confirmed, server);
    },
  );

  test('the warning edge: 70 s off raises it, 50 s off does not', () {
    p.phone = server.add(const Duration(seconds: 70));
    p.answer(server);
    expect(p.clock.warning, isTrue);
    p.phone = server.add(const Duration(seconds: 51));
    p.answer(server);
    expect(p.clock.warning, isFalse);
  });

  test(
    'the resend edge: a minute inside the limit yes, a minute past no',
    () async {
      p.answer(server);
      final s = p.clock.stamp();
      final row = await p.history.queue(
        conversation: Uint8List(1),
        id: Uint8List(1),
        record: Uint8List(1),
        written: s.written,
      );
      final q = p.history.outbox().firstWhere((q) => q.row == row);
      p.pass(const Duration(days: 10, minutes: -1));
      expect(p.clock.mayResend(q, const Duration(days: 10)), isTrue);
      p.pass(const Duration(minutes: 2));
      expect(p.clock.mayResend(q, const Duration(days: 10)), isFalse);
    },
  );

  test('the warning survives an app restart', () async {
    p.phone = server.add(const Duration(hours: 1));
    p.answer(server);
    expect(p.clock.warning, isTrue);
    await p.restartApp();
    expect(p.clock.warning, isTrue);
  });

  test('time since boot going back within one boot: unconfirmed', () async {
    p.answer(server);
    // A source that restarted with the app, though the phone did not.
    p.uptime = const Duration(seconds: 5);
    await p.restartApp();
    expect(p.clock.confirmed, isNull);
  });

  group('outbox stamps', () {
    Future<Queued> write() async {
      final s = p.clock.stamp();
      final row = await p.history.queue(
        conversation: Uint8List(1),
        id: Uint8List.fromList([p.history.outbox().length]),
        record: Uint8List(1),
        written: s.written,
        boot: s.boot,
        uptime: s.uptime,
        floor: s.floor,
      );
      return p.history.outbox().firstWhere((q) => q.row == row);
    }

    test('written while confirmed: stamped with server time', () async {
      p.phone = server.add(const Duration(days: 12));
      p.answer(server);
      final q = await write();
      expect(q.written, server);
      expect(p.clock.mayResend(q, const Duration(days: 10)), isTrue);
    });

    test('written while unconfirmed, the clock set back 15 days: an hour '
        'later the first reading dates it an hour old', () async {
      p.answer(server);
      await p.restartPhone(const Duration(minutes: 5));
      p.phone = p.phone.subtract(const Duration(days: 15));
      final q = await write();
      expect(p.clock.mayResend(q, const Duration(days: 10)), isFalse);
      p.pass(const Duration(hours: 1));
      final now = server.add(const Duration(hours: 2));
      p.answer(now);
      final row = p.history.outbox().single;
      final w = p.clock.writtenOf(row)!;
      expect(now.difference(w).inMinutes, closeTo(61, 1));
      expect(p.clock.mayResend(row, const Duration(days: 10)), isTrue);
      expect(p.clock.datable([row]), hasLength(1));
    });

    test('written in a boot that ended with no reading: the last reading '
        'kept before it, never resent past the limit', () async {
      p.answer(server);
      await p.restartPhone(const Duration(minutes: 5));
      p.uptime = const Duration(hours: 200);
      final q = await write();
      await p.restartPhone(const Duration(minutes: 5));
      p.pass(const Duration(hours: 1));
      p.answer(server.add(const Duration(days: 9, hours: 23)));
      expect(p.clock.writtenOf(q), server);
      expect(p.clock.mayResend(q, const Duration(days: 10)), isTrue);
      p.pass(const Duration(hours: 2));
      expect(p.clock.mayResend(q, const Duration(days: 10)), isFalse);
    });

    test(
      'the new boot runs past the stamp: still the last reading before',
      () async {
        p.answer(server);
        await p.restartPhone(const Duration(minutes: 5));
        p.uptime = const Duration(hours: 1);
        final q = await write();
        await p.restartPhone(const Duration(days: 3));
        p.uptime = const Duration(hours: 2);
        p.answer(server.add(const Duration(days: 3, hours: 3)));
        // Not the reading less one hour (a build reading the old stamp
        // against the new boot's time since boot).
        expect(p.clock.writtenOf(q), server);
      },
    );

    test('boot count unreadable: an app restart ends the run', () async {
      p.boots = null;
      await p.restartApp();
      p.answer(server);
      await p.restartApp();
      p.pass(const Duration(hours: 1));
      final q = await write();
      expect(q.written, isNull);
      await p.restartApp();
      p.answer(server.add(const Duration(hours: 2)));
      expect(p.clock.writtenOf(q), server);
    });

    test('no reading ever kept: never resent', () async {
      final q = await write();
      expect(q.floor, isNull);
      await p.restartPhone(const Duration(minutes: 5));
      p.answer(server);
      expect(p.clock.writtenOf(q), isNull);
      expect(p.clock.mayResend(q, const Duration(days: 10)), isFalse);
    });

    test('stamped on confirmed time, then the phone restarted: not resent '
        'until a reading', () async {
      p.answer(server);
      final q = await write();
      expect(q.written, isNotNull);
      await p.restartPhone(const Duration(minutes: 5));
      expect(p.clock.mayResend(q, const Duration(days: 10)), isFalse);
    });

    test(
      'a slow answer with a lagging Date never understates an age',
      () async {
        p.answer(server);
        final q = await write();
        expect(q.written, server);
        // True time at the answer: 10 days and 5 minutes after the write. The
        // server stamped its Date when the request came, 9 minutes earlier.
        p.pass(const Duration(days: 10, minutes: -4));
        p.answer(
          server.add(const Duration(days: 10, minutes: -4)),
          took: const Duration(minutes: 9),
        );
        expect(p.clock.mayResend(q, const Duration(days: 10)), isFalse);
      },
    );
  });
}
