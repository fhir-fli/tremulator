// KeyStore.inspect and KeyStore.drop, added for the thirty-sixth fresh
// review's findings (2026-12-30): a welcome's id is read before it is
// joined, and a copy can be dropped again after a drop that failed.
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

void main() {
  test("inspect gives the welcome's conversation id and spends nothing: "
      'the welcome can still be joined, and after that is unmatched', () async {
    final alice = await phone('alice-phone');
    final bob = await phone('bob-phone');
    final a = await alice.start();
    final change = await a.add([await bob.makeKeyPackage()]);
    await a.confirm();
    expect(await bob.inspect(change.welcome!), a.id);
    expect(await bob.inspect(change.welcome!), a.id);
    expect(bob.conversations(), isEmpty);
    final b = await bob.join(change.welcome!);
    expect(b.id, a.id);
    await expectLater(
      bob.inspect(change.welcome!),
      throwsA(isA<WelcomeUnmatched>()),
    );
    // Bytes that are no welcome are refused, and not as unmatched.
    await expectLater(
      bob.inspect(Uint8List.fromList([1, 2, 3])),
      throwsA(allOf(isA<BytesRefused>(), isNot(isA<WelcomeUnmatched>()))),
    );
    await alice.close();
    await bob.close();
  });

  test('drop removes a conversation, can be repeated, does nothing for an '
      'id never held, and leaves the id free to start again', () async {
    final alice = await phone('alice-phone');
    final id = Uint8List.fromList(List.filled(16, 7));
    await alice.start(id: id);
    expect(await alice.holds(id), isTrue);
    await alice.drop(id);
    expect(await alice.holds(id), isFalse);
    expect(alice.conversations(), isEmpty);
    await alice.drop(id);
    await alice.drop(Uint8List.fromList(List.filled(16, 9)));
    final again = await alice.start(id: id);
    expect(again.id, id);
    expect(alice.conversations(), hasLength(1));
    await alice.close();
  });
}
