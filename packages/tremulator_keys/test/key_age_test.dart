import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_keys/src/age_store_io.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

/// DECISIONS.md D22: each phone keeps, per conversation, how long it has
/// held its own key and how many chat messages it has sent under it, in a
/// file encrypted under the storage key.
void main() {
  var clock = DateTime.utc(2026, 12, 15, 9);
  DateTime now() => clock;

  Future<KeyStore> at(String name) async => KeyStore.open(
    dbPath: ':memory:',
    storageKey: randomKey(),
    identity: await Identity.create(name),
    now: now,
  );

  setUp(() => clock = DateTime.utc(2026, 12, 15, 9));

  test('a started conversation counts its key from the start', () async {
    final alice = await at('alice-phone');
    final a = await alice.start();
    clock = clock.add(const Duration(hours: 5));
    final age = await a.keyAge();
    expect(age.since, DateTime.utc(2026, 12, 15, 9));
    expect(age.sent, 0);
    await alice.close();
  });

  test('a joined conversation counts its key from when the key package '
      'was made, not from the join', () async {
    final alice = await at('alice-phone');
    final bob = await at('bob-phone');
    final kp = await bob.makeKeyPackage();
    clock = clock.add(const Duration(days: 3));
    final a = await alice.start();
    final change = await a.add([kp]);
    await a.confirm();
    final b = await bob.join(change.welcome!);
    expect((await b.keyAge()).since, DateTime.utc(2026, 12, 15, 9));
    await alice.close();
    await bob.close();
  });

  test('sends are counted, and a key change of its own starts the count '
      'and the clock again', () async {
    final alice = await at('alice-phone');
    final bob = await at('bob-phone');
    final (a, _) = await pair(alice, bob);
    for (var i = 0; i < 3; i++) {
      await a.countSent();
    }
    expect((await a.keyAge()).sent, 3);
    clock = clock.add(const Duration(days: 2));
    await a.refreshKeys();
    // Held, not applied: the old key is still the one in use.
    expect((await a.keyAge()).sent, 3);
    await a.confirm();
    // Read a day later: the clock started at the change, not at the read.
    clock = clock.add(const Duration(days: 1));
    final age = await a.keyAge();
    expect(age.sent, 0);
    expect(age.since, DateTime.utc(2026, 12, 17, 9));
    await alice.close();
    await bob.close();
  });

  test("another member's key change does not reset this phone's", () async {
    final alice = await at('alice-phone');
    final bob = await at('bob-phone');
    final (a, b) = await pair(alice, bob);
    await a.countSent();
    final before = await a.keyAge();
    clock = clock.add(const Duration(days: 1));
    final change = await b.refreshKeys();
    await b.confirm();
    await a.receive(change.commit);
    final after = await a.keyAge();
    expect(after.since, before.since);
    expect(after.sent, 1);
    await alice.close();
    await bob.close();
  });

  test('a rejoin counts its new key from the rejoin', () async {
    final alice = await at('alice-phone');
    final bob = await at('bob-phone');
    final (a, b) = await pair(alice, bob);
    await b.countSent();
    clock = clock.add(const Duration(days: 4));
    final snapshot = await a.snapshot();
    await b.destroy();
    final rejoined = await bob.rejoin(snapshot);
    clock = clock.add(const Duration(hours: 1));
    final age = await rejoined.conversation.keyAge();
    expect(age.since, DateTime.utc(2026, 12, 19, 9));
    expect(age.sent, 0);
    await alice.close();
    await bob.close();
  });

  test('ages survive close and reopen; the file is encrypted and the wrong '
      'key opens nothing', () async {
    final dir = Directory('${Directory.current.path}/build/keys_test')
      ..createSync(recursive: true);
    final path = '${dir.path}/ages.db';
    fresh(path);
    final key = randomKey();
    final id = await Identity.create('alice-phone');
    var alice = await KeyStore.open(
      dbPath: path,
      storageKey: key,
      identity: id,
      now: now,
    );
    final bob = await at('bob-phone');
    final (a, _) = await pair(alice, bob);
    for (var i = 0; i < 7; i++) {
      await a.countSent();
    }
    await alice.close();

    final file = File('$path.ages').readAsBytesSync();
    // A plain SQLite file starts with this header (sqlite.org fileformat2,
    // section 1.3.1); an encrypted one does not.
    expect(
      utf8.decode(file.sublist(0, 15), allowMalformed: true),
      isNot('SQLite format 3'),
    );
    expect(_contains(file, a.id), isFalse);

    expect(
      () => openAgeStore(dbPath: path, storageKey: randomKey()),
      throwsA(isA<KeysError>()),
    );

    clock = clock.add(const Duration(days: 6));
    alice = await KeyStore.open(
      dbPath: path,
      storageKey: key,
      identity: id,
      now: now,
    );
    final age = await alice.conversation(a.id).keyAge();
    expect(age.sent, 7);
    expect(age.since, DateTime.utc(2026, 12, 15, 9));
    await alice.close();
    await bob.close();
  });

  test('destroying a conversation forgets its age', () async {
    final dir = Directory('${Directory.current.path}/build/keys_test')
      ..createSync(recursive: true);
    final path = '${dir.path}/forget.db';
    fresh(path);
    final key = randomKey();
    final alice = await KeyStore.open(
      dbPath: path,
      storageKey: key,
      identity: await Identity.create('alice-phone'),
      now: now,
    );
    final bob = await at('bob-phone');
    final (a, _) = await pair(alice, bob);
    await a.countSent();
    await a.destroy();
    await alice.close();
    final ages = openAgeStore(dbPath: path, storageKey: key);
    expect(ages.row(a.id), isNull);
    ages.close();
    await bob.close();
  });
}

bool _contains(Uint8List hay, Uint8List needle) {
  for (var i = 0; i + needle.length <= hay.length; i++) {
    var all = true;
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) {
        all = false;
        break;
      }
    }
    if (all) {
      return true;
    }
  }
  return false;
}
