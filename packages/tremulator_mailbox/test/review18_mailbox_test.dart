// Eighteenth fresh review of F01 step 3 (2026-12-28, against bfc1a499):
// answers the mailbox takes on their status alone, and failures that leave
// it as something other than a MailboxError.
// Each test failed at bfc1a499 and passes with its fix.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';

const page = '<html>Sign in to the hotel wifi</html>';

http.Response json(Object body, int status) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/fhir+json'},
);

http.Response portal(int status) =>
    http.Response(page, status, headers: {'content-type': 'text/html'});

/// A mailbox registered as `d1`; after that every request goes to [then].
Future<Mailbox> registered(
  Future<http.Response> Function(http.Request) then, {
  Uri? base,
}) async {
  var first = true;
  final m = Mailbox(
    base: base ?? Uri.parse('http://server.test'),
    client: MockClient((r) async {
      if (first) {
        first = false;
        return json({'resourceType': 'Device', 'id': 'd1'}, 201);
      }
      return then(r);
    }),
  );
  await m.register(deviceName: 'alice-phone', publicKey: Uint8List(32));
  return m;
}

void main() {
  for (final status in [200, 201]) {
    test('M1-$status a commit offer answered by a sign-in page ($status) '
        'is a MailboxError, not an answer', () async {
      final m = await registered((_) async => portal(status));
      await expectLater(
        m.sendCommit(
          to: ['d2'],
          conversation: Uint8List.fromList([1, 2]),
          epoch: BigInt.two,
          commit: Uint8List(4),
          groupInfo: Uint8List(4),
        ),
        throwsA(isA<MailboxError>()),
      );
    });
  }

  test('M2 a key package delete answered by a sign-in page (200) does not '
      'hand out a key package the server still holds', () async {
    final m = await registered((r) async {
      if (r.method == 'GET') {
        return json({
          'resourceType': 'Bundle',
          'type': 'searchset',
          'entry': [
            {
              'resource': {
                'resourceType': 'Communication',
                'id': 'kp1',
                'status': 'in-progress',
                'payload': [
                  {
                    'contentAttachment': {
                      'contentType': 'message/mls',
                      'data': base64.encode([7, 7, 7]),
                    },
                  },
                ],
              },
            },
          ],
        }, 200);
      }
      return portal(200);
    });
    Object? result;
    try {
      result = await m.takeKeyPackage('d2');
    } on MailboxError catch (e) {
      result = e;
    }
    expect(result, anyOf(isNull, isA<MailboxError>()), reason: '$result');
  });

  test('M3 login answered by a sign-in page is a MailboxError', () async {
    await expectLater(
      login(
        base: Uri.parse('http://server.test'),
        username: 'a',
        password: 'b',
        client: MockClient((_) async => portal(200)),
      ),
      throwsA(isA<MailboxError>()),
    );
  });

  test(
    'M4 a Device whose signing key is not base64url is a MailboxError',
    () async {
      final m = Mailbox(
        base: Uri.parse('http://server.test'),
        client: MockClient(
          (_) async => json({
            'resourceType': 'Device',
            'id': 'd2',
            'identifier': [
              {'system': signingKeySystem, 'value': 'not base64!'},
            ],
          }, 200),
        ),
      );
      await expectLater(m.signingKeyOf('d2'), throwsA(isA<MailboxError>()));
    },
  );

  test('M5 a wake-up socket that cannot connect is a MailboxError', () async {
    // A port nothing listens on.
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = s.port;
    await s.close();
    final m = await registered(
      (_) async => json({'resourceType': 'Subscription', 'id': 's1'}, 201),
      base: Uri.parse('http://127.0.0.1:$port'),
    );
    Object? err;
    try {
      await m.wakeups();
    } on Object catch (e) {
      err = e;
    }
    expect(err, isA<MailboxError>(), reason: '${err.runtimeType}: $err');
  });
}
