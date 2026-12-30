// Thirty-seventh fresh review (2026-12-30, against 2109a368): KeyStore.drop
// beside a start or a join of the same id. The client now calls drop from
// a collect while an open or a join for the same id may be under way.
// KeyStore.start's own note: "never a group nothing lists".
import 'dart:typed_data';

import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  test('K1 a drop called while a start of the same id runs: whichever '
      'wins, the list and the key store agree on whether the conversation '
      'is held', () async {
    final alice = await phone('alice-phone');
    final bad = <String>[];
    for (var i = 0; i < 20; i++) {
      final id = Uint8List.fromList(List.filled(16, 40 + i));
      final started = alice
          .start(id: id)
          .then<Object?>(
            (c) => c,
            onError: (Object e) => e,
          );
      await alice.drop(id);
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

  test('K2 a drop called while a join into the same id runs: the list '
      'and the key store agree on whether the conversation is held', () async {
    final alice = await phone('alice-phone');
    final bob = await phone('bob-phone');
    final bad = <String>[];
    for (var i = 0; i < 20; i++) {
      final a = await alice.start();
      final change = await a.add([await bob.makeKeyPackage()]);
      await a.confirm();
      final joined = bob
          .join(change.welcome!)
          .then<Object?>(
            (c) => c,
            onError: (Object e) => e,
          );
      await bob.drop(a.id);
      await joined;
      final listed = bob.conversations().any((c) => '${c.id}' == '${a.id}');
      final held = await bob.holds(a.id);
      if (listed != held) {
        bad.add('round $i: listed $listed, held $held');
      }
    }
    await alice.close();
    await bob.close();
    expect(bad, isEmpty, reason: bad.join('\n'));
  });
}
