// Thirty-first fresh review of F01 step 3 (2026-12-28): the GroupInfo
// readers fed malformed and hostile bytes throw only KeysError.
import 'dart:math';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_keys/src/mls_message.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

void main() {
  epochRewritten();
  test('readers throw only KeysError on mutated and cut GroupInfo', () async {
    final alice = await phone('alice-phone');
    final bob = await phone('bob-phone');
    final (a, b) = await pair(alice, bob);
    final gi = (await a.snapshot()).groupInfo;
    final trusted = [for (final m in await b.members()) m.publicKey];
    expect(signerKeyOf(gi), isNotEmpty);
    final rng = Random(31);
    var other = 0;
    final seen = <String>{};
    void run(Uint8List x) {
      for (final f in <void Function()>[
        () => groupIdOf(x),
        () => epochOf(x),
        () => signerKeyOf(x),
        () => confirmationTagOf(x),
        () => bob.checkSnapshot(
          Snapshot(groupInfo: x),
          id: b.id,
          trusted: trusted,
          epoch: BigInt.one,
        ),
      ]) {
        try {
          f();
        } on KeysError {
          // expected
        } on Object catch (e) {
          other++;
          seen.add(e.runtimeType.toString());
        }
      }
    }

    for (var n = 0; n <= gi.length; n++) {
      run(Uint8List.sublistView(gi, 0, n));
    }
    for (var i = 0; i < 20000; i++) {
      final x = Uint8List.fromList(gi);
      for (var k = rng.nextInt(4) + 1; k > 0; k--) {
        x[rng.nextInt(x.length)] = rng.nextInt(256);
      }
      run(x);
    }
    expect(other, 0, reason: 'non-KeysError: $seen');
    await alice.close();
    await bob.close();
  });
}

// The same check, at the key store: a snapshot whose epoch was rewritten
// (its signature no longer verifies) passed checkSnapshot at ee5cc25c, so a
// rejoin destroyed the held state before openmls refused it. The client
// now asks verifySnapshot, which openmls answers, before destroying.
void epochRewritten() {
  test('verifySnapshot refuses a GroupInfo whose signature does not verify, '
      'and passes the same snapshot unaltered', () async {
    final alice = await phone('alice-phone');
    final bob = await phone('bob-phone');
    final (a, b) = await pair(alice, bob);
    final real = await a.snapshot();
    final gi = Uint8List.fromList(real.groupInfo);
    final trusted = [for (final m in await b.members()) m.publicKey];
    await bob.verifySnapshot(
      real,
      id: b.id,
      trusted: trusted,
      epoch: BigInt.one,
    );
    // Epoch field: header 4, version 2, suite 2, group_id<V>.
    final n = gi[8] & 0x3F; // group ids here are under 64 bytes
    gi[8 + 1 + n + 7] ^= 0x03; // epoch 1 -> 2
    expect(epochOf(gi), BigInt.two);
    await expectLater(
      bob.verifySnapshot(
        Snapshot(groupInfo: gi),
        id: b.id,
        trusted: trusted,
        epoch: BigInt.two,
      ),
      throwsA(isA<RejoinRefused>()),
    );
    // Nothing of Bob's was written or lost.
    expect(await b.epoch(), BigInt.one);
    await alice.close();
    await bob.close();
  });
}
