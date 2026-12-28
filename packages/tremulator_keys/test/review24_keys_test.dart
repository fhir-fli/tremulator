// Twenty-fourth fresh review of F01 step 3 (2026-12-28, against eb88c563).
// Passes at eb88c563 and fails with the reader pointed at leaf 0 for every
// signer (measured 2026-12-28).
// review23_keys_test only checks that the key read is in the trusted list,
// with the signer at leaf 0. These pin the key read to the signer's own,
// at leaves 0, 1 and 2 (the last after a parent node), so a reader that
// returned leaf 0, or any member, would fail.
import 'package:test/test.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart' show randomKey;

void main() {
  Future<KeyStore> phone(String name) async => KeyStore.open(
    dbPath: ':memory:',
    storageKey: randomKey(),
    identity: await Identity.create(name),
  );

  test(
    'the signer read from a snapshot is its signer, at leaves 0, 1 and 2',
    () async {
      final alice = await phone('alice-phone');
      final bob = await phone('bob-phone');
      final carol = await phone('carol-phone');
      final a = await alice.start();
      final change = await a.add([
        await bob.makeKeyPackage(),
        await carol.makeKeyPackage(),
      ]);
      await a.confirm();
      final b = await bob.join(change.welcome!);
      final c = await carol.join(change.welcome!);
      // Carol updates so the tree has a filled parent node on her path.
      final cu = await c.refreshKeys();
      await c.confirm();
      await a.receive(cu.commit);
      await b.receive(cu.commit);
      final keys = {
        'alice': alice.identity.publicKey,
        'bob': bob.identity.publicKey,
        'carol': carol.identity.publicKey,
      };
      final snaps = {
        'alice': await a.snapshot(),
        'bob': await b.snapshot(),
        'carol': await c.snapshot(),
      };
      for (final signer in snaps.keys) {
        for (final other in keys.keys) {
          void check() => alice.checkSnapshot(
            snaps[signer]!,
            id: a.id,
            trusted: [keys[other]!],
          );
          if (signer == other) {
            check();
          } else {
            expect(
              check,
              throwsA(isA<RejoinRefused>()),
              reason: 'snapshot by $signer, trusted only $other',
            );
          }
        }
      }
      await alice.close();
      await bob.close();
      await carol.close();
    },
  );
}
