// Thirty-first fresh review of F01 step 3 (2026-12-28, against ee5cc25c).
// F1 failed there (both phones' conversations destroyed, measured) and
// passes once the client asks KeyStore.verifySnapshot before destroying.
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show Device;

/// [gi], a GroupInfo MLSMessage, with its GroupContext epoch set to
/// [epoch]: header 4 bytes, version 2, cipher_suite 2, then `group_id<V>`.
/// The signature is left as it was, so it no longer verifies.
Uint8List withEpoch(Uint8List gi, int newEpoch) {
  var epoch = newEpoch;
  final out = Uint8List.fromList(gi);
  var at = 8;
  final prefix = out[at] >> 6;
  final size = 1 << prefix;
  var n = out[at] & 0x3F;
  for (var i = 1; i < size; i++) {
    n = (n << 8) | out[at + i];
  }
  at += size + n;
  for (var i = 7; i >= 0; i--) {
    out[at + i] = epoch & 0xFF;
    epoch >>= 8;
  }
  return out;
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review31');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // The signer and epoch checks read the GroupInfo without verifying its
  // signature. Mallory takes Alice's genuine epoch-1 snapshot, rewrites its
  // epoch to 2 (signature now invalid) and posts it beside a junk commit
  // into epoch 2. Each member passes checkSnapshot (group id, epoch 2,
  // signer Alice), destroys its state, and openmls then refuses the
  // GroupInfo signature: the conversation is gone from the key store.
  test('F1 a member snapshot with its epoch rewritten, beside a junk '
      'commit, does not destroy the conversation', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final m = device('mallory-phone');
    final alice = await a.start();
    final bob = await b.start();
    final mallory = await m.start();
    final bobGot = <String>[];
    bob.incoming.listen((x) => bobGot.add(x.text));
    final aliceGot = <String>[];
    alice.incoming.listen((x) => aliceGot.add(x.text));
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.send(c, 'one');
    await bob.collect();
    expect(bobGot, ['one']);
    final first = (await mallory.mailbox.commitAfter(c.id, BigInt.zero))!;
    final edited = withEpoch(first.extra[0], 2);
    final took = await mallory.mailbox.sendCommit(
      to: const [],
      conversation: c.id,
      epoch: BigInt.two,
      commit: first.bytes,
      groupInfo: edited,
    );
    expect(took, isTrue);
    Object? sendError;
    try {
      await alice.send(c, 'two');
    } on Object catch (e) {
      sendError = e;
    }
    await bob.collect();
    final aEvents = [for (final e in a.log) e['event']];
    final bEvents = [for (final e in b.log) e['event']];
    expect(
      [alice.keys.conversations().length, bob.keys.conversations().length],
      [1, 1],
      reason: 'send error $sendError\nalice $aEvents\nbob $bEvents',
    );
    expect(bobGot, ['one', 'two'], reason: 'alice $aEvents\nbob $bEvents');
    await alice.close();
    await bob.close();
    await mallory.close();
  });
}
