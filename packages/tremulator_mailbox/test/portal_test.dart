// A sign-in page (hotel, airport) answers 200 with HTML in place of the
// server. Every answer the mailbox reads must come back as a MailboxError,
// the one type callers catch as the link (seventeenth fresh review of F01
// step 3, 2026-12-28: a FormatException escaped an automatic resend).
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';

void main() {
  const page = '<html>Sign in to the hotel wifi</html>';
  Mailbox portal(int status) => Mailbox(
    base: Uri.parse('http://server.test'),
    client: MockClient(
      (request) async => http.Response(
        page,
        status,
        headers: {'content-type': 'text/html'},
      ),
    ),
  );

  test('a search answered with a sign-in page', () async {
    await expectLater(
      portal(200).findDevice('bob-phone'),
      throwsA(
        isA<MailboxError>().having((e) => e.message, 'message', contains(page)),
      ),
    );
  });

  test('a read answered with a sign-in page', () async {
    await expectLater(
      portal(200).signingKeyOf('some-device'),
      throwsA(isA<MailboxError>()),
    );
  });

  test('a create answered with a sign-in page', () async {
    await expectLater(
      portal(201).register(
        deviceName: 'alice-phone',
        publicKey: Uint8List(32),
      ),
      throwsA(isA<MailboxError>()),
    );
  });
}
