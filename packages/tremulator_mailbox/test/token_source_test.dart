import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';

import 'package:tremulator_test_server/tremulator_test_server.dart';

void main() {
  test(
    'a refused token is fetched again once and the request goes through',
    () async {
      final server = await TestServer.start(devMode: false);
      addTearDown(server.stop);
      await register(
        base: server.base,
        username: 'alice',
        password: 'a-long-enough-password-123',
      );
      Future<String> good() => login(
        base: server.base,
        username: 'alice',
        password: 'a-long-enough-password-123',
      );

      final asked = <bool>[];
      // The first token handed out has run out (any refused token stands in
      // for it); asked again with fresh: true, the source signs in anew.
      final alice = Mailbox(
        base: server.base,
        tokens: ({required fresh}) async {
          asked.add(fresh);
          return fresh ? good() : 'expired-token';
        },
      );
      addTearDown(alice.close);
      final id = await alice.register(
        deviceName: 'alice-phone',
        publicKey: Uint8List(32),
      );
      expect(id, isNotEmpty);
      expect(asked, [false, true]);

      // The fresh token is kept: the next request asks nothing.
      expect(await alice.pending(), 0);
      expect(asked, [false, true]);
    },
  );

  test('a source that keeps handing out refused tokens fails once, '
      'without looping', () async {
    final server = await TestServer.start(devMode: false);
    addTearDown(server.stop);
    await register(
      base: server.base,
      username: 'alice',
      password: 'a-long-enough-password-123',
    );
    var asks = 0;
    final m = Mailbox(
      base: server.base,
      tokens: ({required fresh}) async {
        asks++;
        return 'never-valid';
      },
    );
    addTearDown(m.close);
    await expectLater(
      m.register(deviceName: 'x', publicKey: Uint8List(1)),
      throwsA(isA<MailboxError>()),
    );
    expect(asks, 2);
  });
}
