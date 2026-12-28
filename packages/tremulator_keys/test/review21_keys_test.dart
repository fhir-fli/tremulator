// Twenty-first fresh review of F01 step 3 (2026-12-28, against 52d89df8).
// J1 failed there (measured by the review) and passes with the fix.
import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

void main() {
  // The twentieth round refused a rejoin snapshot of another held
  // conversation, and a start with a held id, because openmls replaces a
  // group held under the same id. join() has no such check: a welcome's
  // group id is chosen by whoever made the group, and any key package of
  // Bob's the server hands out will do.
  test('J1 a welcome naming the id of a conversation Bob already holds '
      'does not replace that conversation', () async {
    final alice = await phone('alice-phone');
    final bob = await phone('bob-phone');
    final mallory = await phone('mallory-phone');
    final (a, b) = await pair(alice, bob);
    final epochBefore = await b.epoch();
    // Mallory makes a group under the same id and adds Bob.
    final m = await mallory.start(id: b.id);
    final change = await m.add([await bob.makeKeyPackage()]);
    await m.confirm();
    Object? error;
    try {
      await bob.join(change.welcome!);
    } on Object catch (e) {
      error = e;
    }
    expect(error, isA<WelcomeForHeld>());
    // Whatever join did, Alice's conversation must still work for Bob.
    final out = await a.encrypt(Uint8List.fromList(utf8.encode('still here')));
    final got = await bob.conversation(b.id).receive(out);
    expect(
      text(got),
      'still here',
      reason:
          'join threw: $error; Bob epoch before $epochBefore, now '
          '${await bob.conversation(b.id).epoch()}',
    );
    await alice.close();
    await bob.close();
    await mallory.close();
  });

  test('J1 control: the same steps without Bob joining read fine', () async {
    final alice = await phone('alice-phone');
    final bob = await phone('bob-phone');
    final mallory = await phone('mallory-phone');
    final (a, b) = await pair(alice, bob);
    final m = await mallory.start(id: b.id);
    await m.add([await bob.makeKeyPackage()]);
    await m.confirm();
    final out = await a.encrypt(Uint8List.fromList(utf8.encode('still here')));
    expect(text(await bob.conversation(b.id).receive(out)), 'still here');
    await alice.close();
    await bob.close();
    await mallory.close();
  });
}
