import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';

import 'package:tremulator_test_server/tremulator_test_server.dart';

const _password = 'a-long-enough-password-123';

void main() {
  late TestServer server;
  setUp(() async {
    server = await TestServer.start(devMode: false);
    await register(base: server.base, username: 'alice', password: _password);
  });
  tearDown(() => server.stop());

  Future<String> good() =>
      login(base: server.base, username: 'alice', password: _password);

  test(
    'a refused token is fetched again once and the request goes through',
    () async {
      // Like fhirant's MainServerAccess.token: keeps its token, and signs in
      // anew when asked for a fresh one. Its first token has run out (any
      // refused token stands in for it).
      var kept = 'expired-token';
      final asked = <bool>[];
      final alice = Mailbox(
        base: server.base,
        tokens: ({required fresh}) async {
          asked.add(fresh);
          if (fresh) {
            kept = await good();
          }
          return kept;
        },
      );
      addTearDown(alice.close);
      final id = await alice.register(
        deviceName: 'alice-phone',
        publicKey: Uint8List(32),
      );
      expect(id, isNotEmpty);
      expect(asked, [false, true]);

      // The source is asked on every request (it alone knows about
      // sign-out and expiry); with its kept token good, no fresh sign-in.
      expect(await alice.pending(), 0);
      expect(asked, [false, true, false]);
    },
  );

  test('a source that keeps handing out refused tokens fails after one '
      'retry, without looping', () async {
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

  test('after sign-out the next request fails as a sign-in error, '
      'not an outage', () async {
    final token = await good();
    var signedIn = true;
    final m = Mailbox(
      base: server.base,
      tokens: ({required fresh}) async {
        if (!signedIn) {
          throw StateError('signed out');
        }
        return token;
      },
    );
    addTearDown(m.close);
    await m.register(deviceName: 'phone', publicKey: Uint8List(32));
    signedIn = false;
    await expectLater(
      m.pending(),
      throwsA(
        isA<MailboxSignInError>().having(
          (e) => e.cause,
          'cause',
          isA<StateError>(),
        ),
      ),
    );
  });

  test(
    'the wake-up socket opens on a server with authentication on',
    () async {
      final token = await good();
      final m = Mailbox(
        base: server.base,
        tokens: ({required fresh}) async => token,
      );
      addTearDown(m.close);
      await m.register(deviceName: 'phone', publicKey: Uint8List(32));
      final w = await m.wakeups();
      expect(w.subscriptionId, isNotEmpty);
      await w.close();
    },
  );
}
