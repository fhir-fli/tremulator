import 'dart:convert';

import 'package:http/http.dart' as http;

/// Signs in to a fhirant server with a username and password and returns the
/// bearer token. fhirant's `POST /auth/login` answers `{"token": ...}`
/// (`login_handler.dart`, read 2026-10-06).
Future<String> login({
  required Uri base,
  required String username,
  required String password,
  http.Client? client,
}) async {
  final c = client ?? http.Client();
  final r = await c
      .post(
        _under(base, 'auth/login'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'username': username, 'password': password}),
      )
      .timeout(const Duration(seconds: 30));
  if (r.statusCode != 200) {
    throw MailboxError('login failed: ${r.statusCode} ${r.body}');
  }
  Object? body;
  try {
    body = jsonDecode(r.body);
  } on FormatException {
    // A sign-in page answering 200 (eighteenth fresh review 2026-12-28).
    body = null;
  }
  final token = body is Map<String, dynamic> ? body['token'] : null;
  if (token is! String) {
    throw const MailboxError('login answered without a token');
  }
  return token;
}

/// Registers an account. The first account on a fresh server needs no
/// authority (fhirant `register_handler.dart`: "if no users exist, anyone can
/// register and is forced to admin role"); later ones need an admin's [token].
Future<void> register({
  required Uri base,
  required String username,
  required String password,
  String? token,
  http.Client? client,
}) async {
  final c = client ?? http.Client();
  final r = await c
      .post(
        _under(base, 'auth/register'),
        headers: {
          'Content-Type': 'application/json',
          if (token != null) 'Authorization': 'Bearer $token',
        },
        body: jsonEncode({'username': username, 'password': password}),
      )
      .timeout(const Duration(seconds: 30));
  if (r.statusCode != 200 && r.statusCode != 201) {
    throw MailboxError('register failed: ${r.statusCode} ${r.body}');
  }
}

/// The address of [path] under [base], typed with a slash at its end or not:
/// with one, signing in was refused, the path being another (O2, sixty-fifth
/// fresh review 2027-01-02, measured).
Uri _under(Uri base, String path) => base.replace(
  path: '${base.path.replaceFirst(RegExp(r'/+$'), '')}/$path',
);

/// Anything the server refused, with its words.
class MailboxError implements Exception {
  /// Wraps [message].
  const MailboxError(this.message);

  /// What went wrong.
  final String message;

  @override
  String toString() => 'MailboxError: $message';
}

/// The server answered, with a status that is not what was asked for. Not a
/// failed link: the next request may well go.
class AnswerError extends MailboxError {
  /// Wraps [message], the server having answered [status].
  const AnswerError(super.message, this.status);

  /// The HTTP status.
  final int status;
}

/// The server will not take a body this large (HTTP 413). Not a failed link:
/// sent again, it is refused again.
class TooLarge extends MailboxError {
  /// Wraps [message].
  const TooLarge(super.message);
}

/// The server answered, and the signing key its Device lists cannot be
/// read. Not a failed link: asking again gives the same answer.
class KeyUnreadable extends MailboxError {
  /// Wraps [message].
  const KeyUnreadable(super.message);
}

/// What a [TokenSource] throws when the person will not get a token until
/// someone acts: they signed out, or the main server refused them, has them
/// deactivated, or does not know the phone. Only the source can tell a
/// refusal from an outage, so it says so with this type; anything else it
/// throws is taken as an outage and retried. In Scarab: fhirant's
/// PersonSignInFailure with reason waiting, signedOut, refused, deactivated
/// or unknownPhone becomes this, and the app calls Client.resume() when the
/// person is let in (for waiting, on fhirant's approval nudge,
/// watchApprovals), so a phone waiting for approval does not ask the main
/// server for a token every retry period; other is an outage (fhirant: "A
/// main server out of reach is not a refusal").
class TokenRefused implements Exception {
  /// Why, in the source's words.
  const TokenRefused(this.reason);

  /// Why, in the source's words.
  final String reason;

  @override
  String toString() => 'TokenRefused: $reason';
}

/// The token source refused ([TokenRefused]). Not an outage: retrying will
/// not help until the person is let in again, so tremulator_client stops
/// retrying on it until told to resume.
class MailboxSignInError extends MailboxError {
  /// Wraps the source's refusal.
  MailboxSignInError(this.cause) : super('sign-in refused: ${cause.reason}');

  /// The source's refusal.
  final TokenRefused cause;
}
