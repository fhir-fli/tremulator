// Nineteenth fresh review of F01 step 3 (2026-12-28, against 26214a99):
// the key store's two writes (the openmls database, then the list of
// conversations in `<path>.ages`) are not one transaction. A kill between
// them is pictured by putting back the ages file as it stood before the
// call: the openmls write happened, the list write did not.
import 'dart:io';

import 'package:test/test.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory('${Directory.current.path}/build/review19_keys')
      ..createSync(recursive: true);
    for (final f in dir.listSync()) {
      f.deleteSync(recursive: true);
    }
  });

  // K1 as the review wrote it put back the list from before the join and
  // kept openmls's join: at 26214a99 openmls wrote first, so a kill left
  // that state, and it failed there (measured by the review). join now
  // lists the conversation first, so that state cannot arise; the kill
  // left is the other one, pictured here: the list noted it, openmls's
  // database is as it stood before the join.
  test('K1 a kill inside join (the list noted it, openmls had not joined) '
      'leaves the welcome usable and nothing broken listed', () async {
    final path = '${dir.path}/bob.db';
    final key = randomKey();
    final id = await Identity.create('bob-phone');
    var bob = await KeyStore.open(dbPath: path, storageKey: key, identity: id);
    final alice = await phone('alice-phone');
    final a = await alice.start();
    final change = await a.add([await bob.makeKeyPackage()]);
    await a.confirm();
    await bob.close();
    final before = {
      for (final f in dir.listSync().whereType<File>())
        if (!f.path.endsWith('.ages')) f.path: f.readAsBytesSync(),
    };
    bob = await KeyStore.open(dbPath: path, storageKey: key, identity: id);
    final b = await bob.join(change.welcome!);
    await bob.close();
    // The kill: openmls's write never happened; the list's did.
    for (final f in dir.listSync().whereType<File>()) {
      if (!f.path.endsWith('.ages') && !before.containsKey(f.path)) {
        f.deleteSync();
      }
    }
    before.forEach((p, bytes) => File(p).writeAsBytesSync(bytes));
    bob = await KeyStore.open(dbPath: path, storageKey: key, identity: id);
    expect(bob.conversations(), isEmpty, reason: 'listed with no group');
    // The welcome, collected again, still joins: its key package was not
    // spent.
    final again = await bob.join(change.welcome!);
    expect(again.id, b.id);
    expect([for (final c in bob.conversations()) c.id], [b.id]);
    await bob.close();
    await alice.close();
  });

  test('K2 a kill inside destroy (after openmls deleted the group, before '
      'the list forgot it) leaves a listed conversation that cannot be '
      'used', () async {
    final path = '${dir.path}/alice.db';
    final key = randomKey();
    final id = await Identity.create('alice-phone');
    var alice = await KeyStore.open(
      dbPath: path,
      storageKey: key,
      identity: id,
    );
    final c = await alice.start();
    await alice.close();
    final agesBefore = File('$path.ages').readAsBytesSync();
    alice = await KeyStore.open(dbPath: path, storageKey: key, identity: id);
    await alice.conversation(c.id).destroy();
    await alice.close();
    File('$path.ages').writeAsBytesSync(agesBefore);
    alice = await KeyStore.open(dbPath: path, storageKey: key, identity: id);
    final broken = <String>[];
    for (final x in alice.conversations()) {
      try {
        await x.epoch();
      } on KeysError catch (e) {
        broken.add(e.message);
      }
    }
    expect(broken, isEmpty, reason: 'listed but gone: $broken');
    await alice.close();
  });
}
