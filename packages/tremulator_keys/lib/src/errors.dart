/// Anything the encryption library refuses to do.
///
/// The library reports failures as plain strings. They are wrapped here so a
/// caller can catch one type and show the text, and so no caller has to know
/// what the library throws.
class KeysError implements Exception {
  /// Wraps [message].
  const KeysError(this.message);

  /// What went wrong, in the library's words.
  final String message;

  @override
  String toString() => 'KeysError: $message';
}

/// A welcome for no key package this phone holds: openmls's
/// `NoMatchingKeyPackage` (a repeat of a welcome already used, or one meant
/// for another phone).
class WelcomeUnmatched extends KeysError {
  /// Wraps [message].
  const WelcomeUnmatched(super.message);
}

/// A welcome into a conversation this phone already holds. No honest
/// welcome names one (its creator picks the id, and a phone is added to a
/// conversation once), and openmls would replace the held one without a
/// word (twenty-first fresh review 2026-12-28, measured).
class WelcomeForHeld extends KeysError {
  /// Wraps [message].
  const WelcomeForHeld(super.message);
}

/// A rejoin from a snapshot no member this phone knew signed: anyone who
/// can post to the server can put one beside a commit under the
/// conversation's id, and rejoining from it moved the conversation into
/// their group, where they read what came next (twenty-third fresh review
/// 2026-12-28, measured; THREAT-MODEL A1, A6; D7).
class RejoinRefused extends KeysError {
  /// Wraps [message].
  const RejoinRefused(super.message);
}

/// Runs [body] and turns whatever the library throws into a [KeysError].
Future<T> guarded<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on KeysError {
    rethrow;
  } catch (e) {
    throw KeysError('$e');
  }
}
