// Thirty-eighth fresh review (2026-12-30, against d526b1a7): KeyStore's
// start, join and drop now run one at a time (10acd794). A step that
// throws must not hold up the next, and Conversation.destroy and
// KeyStore.rejoin, which are not in that queue, are run beside a start
// and a join of the same id. KeyStore.start's own note: "never a group
// nothing lists".
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

void main() {
  test('K1 a start that is refused (the id is held) and a join that is '
      'refused (not a welcome) do not hold up the steps called after '
      'them', () async {
    final alice = await phone('alice-phone');
    final bob = await phone('bob-phone');
    final id = Uint8List.fromList(List.filled(16, 7));
    await alice.start(id: id);
    final results = await Future.wait([
      alice
          .start(id: id)
          .then<Object?>((c) => 'made', onError: (Object e) => e),
      alice
          .join(Uint8List.fromList([1, 2, 3]))
          .then<Object?>((c) => 'joined', onError: (Object e) => e),
      alice.drop(id).then<Object?>((_) => 'dropped'),
      alice
          .start(id: id)
          .then<Object?>((c) => 'made', onError: (Object e) => e),
    ]).timeout(const Duration(seconds: 20));
    expect(results[0], isA<KeysError>());
    expect(results[1], isA<KeysError>());
    expect(results[2], 'dropped');
    expect(results[3], 'made');
    expect(await alice.holds(id), isTrue);
    await alice.close();
    await bob.close();
  });

  test('K2 a destroy of a conversation called while a start of the same '
      'id runs: whichever wins, the list and the key store agree on '
      'whether the conversation is held', () async {
    final alice = await phone('alice-phone');
    final bad = <String>[];
    for (var i = 0; i < 20; i++) {
      final id = Uint8List.fromList(List.filled(16, 60 + i));
      final old = await alice.start(id: id);
      final destroyed = old.destroy().then<Object?>(
        (_) => null,
        onError: (Object e) => e,
      );
      final started = alice
          .start(id: id)
          .then<Object?>((c) => c, onError: (Object e) => e);
      await destroyed;
      await started;
      final listed = alice.conversations().any((c) => '${c.id}' == '$id');
      final held = await alice.holds(id);
      if (listed != held) {
        bad.add('round $i: listed $listed, held $held');
      }
    }
    await alice.close();
    expect(bad, isEmpty, reason: bad.join('\n'));
  });

  test('K3 a destroy of a conversation called while a join into the same '
      'id runs (a second welcome into it): the list and the key store '
      'agree on whether the conversation is held', () async {
    final alice = await phone('alice-phone');
    final bob = await phone('bob-phone');
    final mallory = await phone('mallory-phone');
    final bad = <String>[];
    for (var i = 0; i < 20; i++) {
      final (a, b) = await pair(alice, bob);
      final fake = await mallory.start(id: a.id);
      final change = await fake.add([await bob.makeKeyPackage()]);
      await fake.confirm();
      final destroyed = b.destroy().then<Object?>(
        (_) => null,
        onError: (Object e) => e,
      );
      final joined = bob
          .join(change.welcome!)
          .then<Object?>((c) => c, onError: (Object e) => e);
      await destroyed;
      await joined;
      final listed = bob.conversations().any((c) => '${c.id}' == '${a.id}');
      final held = await bob.holds(a.id);
      if (listed != held) {
        bad.add('round $i: listed $listed, held $held');
      }
      await mallory.drop(a.id);
      await alice.drop(a.id);
    }
    await alice.close();
    await bob.close();
    await mallory.close();
    expect(bad, isEmpty, reason: bad.join('\n'));
  });
}
