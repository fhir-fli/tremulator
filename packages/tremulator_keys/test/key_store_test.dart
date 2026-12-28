import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

void main() {
  test('the storage key must be 32 bytes', () async {
    final id = await Identity.create('x');
    expect(
      () => KeyStore.open(
        dbPath: ':memory:',
        storageKey: Uint8List(16),
        identity: id,
      ),
      throwsA(isA<KeysError>()),
    );
  });

  test(
    'state survives close and reopen with the same key and identity',
    () async {
      final dir = Directory('${Directory.current.path}/build/keys_test')
        ..createSync(recursive: true);
      final path = '${dir.path}/alice.db';
      fresh(path);
      final key = randomKey();
      final id = await Identity.create('alice-phone');
      var alice = KeyStore.open(dbPath: path, storageKey: key, identity: id);
      final bob = await phone('bob-phone');

      var store = await alice;
      final (a, b) = await pair(store, bob);
      final conversationId = a.id;
      expect(text(await b.receive(await a.encrypt(bytes('one')))), 'one');
      await store.close();
      expect(store.isClosed, isTrue);
      expect(a.epoch, throwsA(isA<KeysError>()));

      alice = KeyStore.open(
        dbPath: path,
        storageKey: key,
        identity: Identity.restore(
          name: id.name,
          publicKey: id.publicKey,
          secret: id.secret,
        ),
      );
      store = await alice;
      final a2 = store.conversation(conversationId);
      expect(await a2.epoch(), await b.epoch());
      expect(text(await b.receive(await a2.encrypt(bytes('two')))), 'two');
      expect(text(await a2.receive(await b.encrypt(bytes('three')))), 'three');
      await store.close();
      await bob.close();

      // The wrong key opens nothing.
      expect(
        () =>
            KeyStore.open(dbPath: path, storageKey: randomKey(), identity: id),
        throwsA(isA<KeysError>()),
      );
    },
  );

  test('a welcome used twice is refused as unmatched, not as broken', () async {
    // The second copy finds no key package: openmls's NoMatchingKeyPackage,
    // which KeyStore.join turns into WelcomeUnmatched by its text. This
    // test pins that text against the library.
    final alice = await phone('alice-phone');
    final bob = await phone('bob-phone');
    final a = await alice.start();
    final change = await a.add([await bob.makeKeyPackage()]);
    await a.confirm();
    await bob.join(change.welcome!);
    await expectLater(
      bob.join(change.welcome!),
      throwsA(isA<WelcomeUnmatched>()),
    );
    // Any other refusal stays a plain KeysError.
    await expectLater(
      bob.join(Uint8List.fromList([1, 2, 3])),
      throwsA(
        allOf(isA<KeysError>(), isNot(isA<WelcomeUnmatched>())),
      ),
    );
    await alice.close();
    await bob.close();
  });

  test('a held change survives close and reopen, and is still held', () async {
    final dir = Directory('${Directory.current.path}/build/keys_test')
      ..createSync(recursive: true);
    final path = '${dir.path}/held.db';
    fresh(path);
    final key = randomKey();
    final id = await Identity.create('alice-phone');
    var store = await KeyStore.open(
      dbPath: path,
      storageKey: key,
      identity: id,
    );
    final bob = await phone('bob-phone');
    final (a, b) = await pair(store, bob);
    final before = await a.epoch();
    final change = await a.refreshKeys();
    await store.close();

    store = await KeyStore.open(dbPath: path, storageKey: key, identity: id);
    final again = store.conversation(a.id);
    expect(await again.epoch(), before);
    // Still held: a second change is refused, and the others' messages in
    // the current epoch are read.
    expect(again.refreshKeys, throwsA(isA<KeysError>()));
    expect(text(await again.receive(await b.encrypt(bytes('held')))), 'held');
    await again.confirm();
    expect(await again.epoch(), before + BigInt.one);
    await b.receive(change.commit);
    expect(text(await b.receive(await again.encrypt(bytes('after')))), 'after');
    await store.close();
  });

  test(
    'the store lists its conversations, across a reopen, until destroyed',
    () async {
      final dir = Directory('${Directory.current.path}/build/keys_test')
        ..createSync(recursive: true);
      final path = '${dir.path}/lister.db';
      fresh(path);
      final key = randomKey();
      final id = await Identity.create('lister-phone');
      var store = await KeyStore.open(
        dbPath: path,
        storageKey: key,
        identity: id,
      );
      final bob = await phone('bob-phone');
      final (a, _) = await pair(store, bob);
      final (_, joined) = await pair(bob, store);
      expect(
        {for (final c in store.conversations()) _hex(c.id)},
        {
          _hex(a.id),
          _hex(joined.id),
        },
      );
      await store.close();
      store = await KeyStore.open(dbPath: path, storageKey: key, identity: id);
      expect(store.conversations(), hasLength(2));
      await store.conversation(a.id).destroy();
      expect(
        [for (final c in store.conversations()) _hex(c.id)],
        [
          _hex(joined.id),
        ],
      );
      await store.close();
      await bob.close();
    },
  );

  test('inspect reads a message without using up its key', () async {
    final alice = await phone('alice-phone');
    final bob = await phone('bob-phone');
    final (a, b) = await pair(alice, bob);
    final blob = await a.encrypt(bytes('kept'));
    expect(text((await b.inspect(blob))!), 'kept');
    expect(text((await b.inspect(blob))!), 'kept');
    expect(text(await b.receive(blob)), 'kept');
    // Once received, the key is gone: neither works again.
    await expectLater(b.inspect(blob), throwsA(isA<KeysError>()));
    await expectLater(b.receive(blob), throwsA(isA<KeysError>()));
    // A change is not inspected.
    final change = await a.refreshKeys();
    await a.confirm();
    expect(await b.inspect(change.commit), isNull);
    await alice.close();
    await bob.close();
  });
}

String _hex(Uint8List b) =>
    [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();
