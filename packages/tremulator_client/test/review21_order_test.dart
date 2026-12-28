// Twenty-first fresh review of F01 step 3 (2026-12-28, against 52d89df8):
// a welcome into a conversation the phone already holds.
// W1 failed at 52d89df8 and passes with the fix (measured).
import 'dart:io';

import 'package:test/test.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show Device;

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review21');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // Mallory, a member of no conversation with Alice, makes a group under
  // the id of Alice and Bob's (the server sees it on every message) and
  // sends Bob a welcome into it, with a key package the server hands her.
  // Joined, it replaced Alice's conversation on Bob's phone: Bob's replies
  // to Alice went to Mallory.
  test('W1 a welcome into a conversation Bob holds is refused, and his '
      'conversation with Alice goes on', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final m = device('mallory-phone');
    final alice = await a.start();
    final bob = await b.start();
    final mallory = await m.start();
    final got = <String>[];
    bob.incoming.listen((x) => got.add(x.text));
    final c = await alice.open('bob-phone');
    await alice.send(c, 'one');
    await bob.collect();
    final bobId = (await mallory.mailbox.findDevice('bob-phone'))!;
    final kp = await mallory.mailbox.takeKeyPackage(bobId);
    final fake = await mallory.keys.start(id: c.id);
    final change = await fake.add([kp!]);
    await fake.confirm();
    await mallory.mailbox.send(
      to: bobId,
      label: Label.welcome,
      bytes: change.welcome!,
    );
    await bob.collect();
    // Bob answers Alice right after: it must reach her, not Mallory.
    final heard = <String>[];
    alice.incoming.listen((x) => heard.add(x.text));
    await bob.send(bob.keys.conversation(c.id), 'reply');
    await alice.collect();
    expect(heard, [
      'reply',
    ], reason: 'events ${[for (final e in b.log) e['event']]}');
    await alice.send(c, 'two');
    await bob.collect();
    expect(got, ['one', 'two']);
    expect(
      [for (final e in b.log) e['event']],
      contains('welcome-refused'),
    );
    await alice.close();
    await bob.close();
    await mallory.close();
  });
}
