// Twenty-third fresh review of F01 step 3 (2026-12-28): a rejoin only from
// a snapshot signed by a member the phone knew. Reading the signer's key
// is checked on a known positive (the member who signed it) and a known
// negative (a stranger's group under the same id).
import 'package:test/test.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

void main() {
  test(
    'a snapshot signed by a member is accepted; one signed by a '
    'stranger under the same id is refused before anything is written',
    () async {
      final alice = await phone('alice-phone');
      final bob = await phone('bob-phone');
      final mallory = await phone('mallory-phone');
      final (a, b) = await pair(alice, bob);
      final trusted = [for (final m in await b.members()) m.publicKey];
      bob.checkSnapshot(await a.snapshot(), id: b.id, trusted: trusted);
      final fake = await mallory.start(id: b.id);
      await fake.refreshKeys();
      await fake.confirm();
      final epoch = await b.epoch();
      final forged = await fake.snapshot();
      expect(
        () => bob.checkSnapshot(forged, id: b.id, trusted: trusted),
        throwsA(isA<RejoinRefused>()),
      );
      await expectLater(
        bob.rejoin(forged, id: b.id, trusted: trusted),
        throwsA(isA<RejoinRefused>()),
      );
      expect(await b.epoch(), epoch, reason: 'the held state is untouched');
      await alice.close();
      await bob.close();
      await mallory.close();
    },
  );
}
