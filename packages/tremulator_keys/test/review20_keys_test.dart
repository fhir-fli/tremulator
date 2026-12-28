// Twentieth fresh review of F01 step 3 (2026-12-28, against 5567ab73).
// R1 and R2 failed at 5567ab73 (measured by the review) and pass with the fix.
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

void main() {
  test('R1 a rejoin given the snapshot of another conversation this phone '
      'holds leaves that other conversation intact', () async {
    final alice = await phone('alice-phone');
    final bob = await phone('bob-phone');
    // Two conversations Bob is in: A (stale, to rejoin) and B (live).
    final (_, bobA) = await pair(alice, bob);
    final (aliceB, bobB) = await pair(alice, bob);
    final epochBefore = await bobB.epoch();
    final snapB = await aliceB.snapshot();
    final trusted = [for (final m in await bobA.members()) m.publicKey];
    await bobA.destroy();
    Object? error;
    try {
      await bob.rejoin(snapB, id: bobA.id, trusted: trusted);
    } on Object catch (e) {
      error = e;
    }
    expect(error, isA<KeysError>(), reason: 'refused: $error');
    // B must still be held, at the epoch it was, and still listed.
    final listed = [for (final c in bob.conversations()) c.id];
    expect(
      listed.any((x) => _same(x, bobB.id)),
      isTrue,
      reason: 'B dropped from the list',
    );
    expect(
      await bob.conversation(bobB.id).epoch(),
      epochBefore,
      reason: 'B overwritten or deleted',
    );
    await alice.close();
    await bob.close();
  });

  // Older than 5567ab73 (start passed the id to openmls before too), and
  // only reachable through start(id:), which the client never uses:
  // openmls does not refuse an id it already holds, it replaces the group.
  test('R2 start with the id of a live conversation is refused, not a '
      'silent replacement', () async {
    final alice = await phone('alice-phone');
    final a = await alice.start();
    final ageBefore = await a.keyAge();
    Object? error;
    try {
      await alice.start(id: a.id);
    } on Object catch (e) {
      error = e;
    }
    expect(error, isNotNull, reason: 'start replaced the live group');
    final listed = [for (final c in alice.conversations()) c.id];
    expect(
      listed.any((x) => _same(x, a.id)),
      isTrue,
      reason: 'live conversation unlisted (start threw: $error)',
    );
    expect((await a.keyAge()).since, ageBefore.since);
    await alice.close();
  });
}

bool _same(Uint8List a, Uint8List b) =>
    a.length == b.length &&
    [for (var i = 0; i < a.length; i++) a[i] == b[i]].every((x) => x);
