// A refusal of the bytes given ([BytesRefused]) is told from a failure of
// the key store itself (any other [KeysError]), against the real library
// (N5, thirty-fourth fresh review 2026-12-28: a client that took a store
// failure for "cannot decrypt" deleted a message that could be read).
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

final Matcher refused = throwsA(isA<BytesRefused>());

/// A [KeysError] that is neither a [BytesRefused] nor a [NotHeld].
final Matcher storeFailure = throwsA(
  allOf(isA<KeysError>(), isNot(isA<BytesRefused>()), isNot(isA<NotHeld>())),
);

void main() {
  late KeyStore alice;
  late KeyStore bob;
  setUp(() async {
    alice = await phone('alice-phone');
    bob = await phone('bob-phone');
  });
  tearDown(() async {
    for (final k in [alice, bob]) {
      if (!k.isClosed) {
        await k.close();
      }
    }
  });

  final garbage = Uint8List.fromList([1, 2, 3]);

  test('a blob MLS refuses is BytesRefused, from receive and from inspect: '
      'not MLS, damaged, its own, read already, of an epoch left, of an '
      'epoch not reached, a GroupInfo, its own held commit', () async {
    final (a, b) = await pair(alice, bob);
    final one = await a.encrypt(bytes('one'));
    for (final read in [b.receive, b.inspect]) {
      await expectLater(read(garbage), refused);
      await expectLater(
        read(Uint8List.fromList(one)..[one.length - 2] ^= 0xff),
        refused,
      );
      await expectLater(read((await a.snapshot()).groupInfo), refused);
    }
    await expectLater(a.receive(one), refused);
    await expectLater(a.inspect(one), refused);
    expect(text(await b.receive(one)), 'one');
    await expectLater(b.receive(one), refused);
    await expectLater(b.inspect(one), refused);
    final change = await a.refreshKeys();
    await expectLater(a.receive(change.commit), refused);
    final left = await a.encrypt(bytes('written in the epoch left'));
    await a.confirm();
    await b.receive(change.commit);
    await expectLater(b.receive(left), refused);
    await expectLater(b.inspect(left), refused);
    await a.refreshKeys();
    await a.confirm();
    final ahead = await a.encrypt(bytes('written an epoch ahead'));
    await expectLater(b.receive(ahead), refused);
    await expectLater(b.inspect(ahead), refused);
  });

  test('the header readers refuse what is not MLS as BytesRefused', () {
    expect(() => peekConversationId(garbage), refused);
    expect(() => peekEpoch(garbage), refused);
    expect(() => Snapshot(groupInfo: garbage).confirmationTag, refused);
  });

  test('a welcome that is not one is BytesRefused', () async {
    final (a, _) = await pair(alice, bob);
    await expectLater(bob.join(garbage), refused);
    await expectLater(bob.join(await a.encrypt(bytes('x'))), refused);
  });

  test('a snapshot that cannot be rejoined from is BytesRefused: not a '
      'GroupInfo, of another conversation, its signature broken', () async {
    final (a, b) = await pair(alice, bob);
    final other = await alice.start();
    final snapshot = await a.snapshot();
    final trusted = [for (final m in await b.members()) m.publicKey];
    await b.destroy();
    Future<Rejoined> from(Uint8List groupInfo) => bob.rejoin(
      Snapshot(groupInfo: groupInfo),
      id: b.id,
      trusted: trusted,
    );
    await expectLater(from(garbage), refused);
    await expectLater(from((await other.snapshot()).groupInfo), refused);
    final gi = snapshot.groupInfo;
    await expectLater(
      from(Uint8List.fromList(gi)..[gi.length - 3] ^= 0xff),
      refused,
    );
    // Nothing above was at the store: the real one is still joined from.
    expect((await from(gi)).conversation.id, b.id);
  });

  test("the store's own failures are not BytesRefused, the bytes being "
      'ones it reads when it works: a conversation it no longer holds, a '
      'store that is closed', () async {
    final (a, b) = await pair(alice, bob);
    final good = await a.encrypt(bytes('good'));
    final (a2, b2) = await pair(alice, bob);
    final good2 = await a2.encrypt(bytes('good too'));
    await b2.destroy();
    // Not held: its own kind, neither the bytes' fault nor the store's.
    final notHeld = throwsA(isA<NotHeld>());
    await expectLater(b2.receive(good2), notHeld);
    await expectLater(b2.inspect(good2), notHeld);
    await expectLater(b2.epoch(), notHeld);
    await expectLater(b2.members(), notHeld);
    expect(await bob.holds(b2.id), isFalse);
    await bob.close();
    await expectLater(b.receive(good), storeFailure);
    await expectLater(b.inspect(good), storeFailure);
    await expectLater(b.epoch(), storeFailure);
    await expectLater(b.members(), storeFailure);
    await expectLater(bob.holds(b.id), storeFailure);
    await expectLater(bob.join(garbage), storeFailure);
  });

  test('a failure whose text the lists do not know is a store failure, '
      'and one they know is refused, whatever follows the prefix', () async {
    await expectLater(
      guardedBytes<void>(
        refusedMessage,
        // The library throws its failures as Strings.
        // ignore: only_throw_errors
        () => throw 'a text nobody has seen yet',
      ),
      storeFailure,
    );
    await expectLater(
      guardedBytes<void>(refusedMessage, () => throw StateError('disposed')),
      storeFailure,
    );
    for (final prefix in [
      ...refusedMessage,
      ...refusedWelcome,
      ...refusedGroupInfo,
    ]) {
      await expectLater(
        guardedBytes<void>(
          [...refusedMessage, ...refusedWelcome, ...refusedGroupInfo],
          // ignore: only_throw_errors
          () => throw '${prefix}anything',
        ),
        refused,
      );
    }
  });
}
