// Tenth fresh review of F01 step 3 (2026-12-28, against f8c02ebd).
// Round 9 moved the outbox dating into the _purges chain and added a
// `_closed` check inside it. close() already awaits _purges before
// history.close(), so the check only drops datings that were queued
// before close() and had not run yet.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show CrashingHistory, Device;

/// Holds the first purge until [release] completes.
class HeldPurge extends CrashingHistory {
  HeldPurge(History inner) : super(inner, 'none');
  final Completer<void> release = Completer();
  final Completer<void> purging = Completer();
  bool armed = false;

  @override
  Future<void> purge(DateTime now) async {
    if (armed) {
      armed = false;
      purging.complete();
      await release.future;
    }
    return inner.purge(now);
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review10');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  for (final closeEarly in [false, true]) {
    test(
      'R10a a dating queued before close is still written '
      '(close while queued: $closeEarly)',
      () async {
        final a = device('alice-phone');
        final held = HeldPurge(await a.history());
        final alice = await a.start(history: held);
        final now = alice.clock.confirmed!;
        final conv = Uint8List.fromList([1, 2, 3]);
        // An hour that has ended, so the next reading purges (held).
        await held.keep(
          conversation: conv,
          id: Uint8List.fromList([9]),
          time: now.subtract(const Duration(days: 10, hours: 2)),
          due: now.subtract(const Duration(hours: 2)),
          record: Uint8List.fromList([9]),
        );
        held.armed = true;
        await alice.mailbox.pending(); // reading 1: dating (none), purge held
        await held.purging.future;
        // A row stamped on time since boot in this boot, which reading 1's
        // dating did not date (its write landed after that dating read the
        // outbox, or that dating failed and waits for the next reading).
        final id = Uint8List.fromList([7, 7]);
        await held.queue(
          conversation: conv,
          id: id,
          record: Uint8List.fromList('{}'.codeUnits),
          boot: a.boots,
          uptime: a.uptime(),
        );
        await alice.mailbox.pending(); // reading 2: dating queued behind it
        if (closeEarly) {
          final closing = alice.close();
          held.release.complete();
          await closing;
        } else {
          held.release.complete();
          await alice.purgesSettled;
          await alice.close();
        }
        final h = await a.history();
        final q = h.outbox().singleWhere((q) => q.id[0] == 7);
        await h.close();
        // Reading 2 is from the same boot and came after the write: the
        // plan says the write time "becomes the reading's server time less
        // the time since boot that passed". Undated, a phone restart
        // leaves it with no write time (floor null): never resent.
        expect(q.written, isNotNull);
      },
    );
  }
}
