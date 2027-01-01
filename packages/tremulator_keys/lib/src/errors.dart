import 'dart:typed_data';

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

/// The bytes given are at fault, not this phone's key store: malformed, or
/// refused by MLS in the state this phone is in (another epoch, a key
/// already used, a bad signature). The same bytes are refused again for as
/// long as that state lasts.
///
/// Any other [KeysError] but [NotHeld] is the store's own failure (its
/// file, its lock, a store that is closed) and says nothing about the
/// bytes: a caller that deleted a message on one deleted a message that
/// could be read (N5, thirty-fourth fresh review 2026-12-28, measured).
class BytesRefused extends KeysError {
  /// Wraps [message].
  const BytesRefused(super.message);
}

/// The key store holds no such conversation (openmls's "No group found in
/// storage"): destroyed, or never this phone's. Not a failure of the
/// store, and not a fault in any bytes: whatever was to be done with the
/// conversation cannot be, until it is joined again.
class NotHeld extends KeysError {
  /// Wraps [message].
  const NotHeld(super.message);
}

/// openmls's text for a group it does not hold.
bool isNoGroup(Object e) => '$e'.contains('No group found');

/// A welcome for no key package this phone holds: openmls's
/// `NoMatchingKeyPackage` (a repeat of a welcome already used, or one meant
/// for another phone).
class WelcomeUnmatched extends BytesRefused {
  /// Wraps [message].
  const WelcomeUnmatched(super.message);
}

/// A welcome into a conversation this phone already holds. No honest
/// welcome names one (its creator picks the id, and a phone is added to a
/// conversation once), and openmls would replace the held one without a
/// word (twenty-first fresh review 2026-12-28, measured).
class WelcomeForHeld extends BytesRefused {
  /// Wraps [message]; [id] is the conversation the welcome is into.
  const WelcomeForHeld(super.message, {required this.id});

  /// The conversation the welcome is into.
  final Uint8List id;
}

/// A rejoin from a snapshot no member this phone knew signed: anyone who
/// can post to the server can put one beside a commit under the
/// conversation's id, and rejoining from it moved the conversation into
/// their group, where they read what came next (twenty-third fresh review
/// 2026-12-28, measured; THREAT-MODEL A1, A6; D7).
class RejoinRefused extends BytesRefused {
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
    if (isNoGroup(e)) {
      throw NotHeld('$e');
    }
    throw KeysError('$e');
  }
}

/// What openmls_dart 3.3.0 says, at the start of its error text, when it
/// refuses a blob given to `processMessageWithInspect` or `inspectMessage`:
/// every error `process_inspected` and its helpers (`sender_info`,
/// `proposal_info`, `staged_commit_info`, `own_private_message_error`) make
/// from the message itself (`rust/src/api/engine.rs`, read whole
/// 2026-12-28). What it says of its own storage ("Failed to load group",
/// "No group found in storage", "MlsEngine is closed", the database's own
/// errors, "Failed to merge staged commit", "Failed to store pending
/// proposal") is not here. Pinned by bytes_refused_test.dart.
const refusedMessage = [
  'Failed to deserialize message: ',
  'Not a protocol message: ',
  'Failed to process message: ',
  'Cannot decrypt own message: ',
  'Own commit fanned back',
  'Unknown processed message content type',
  'Failed to serialize external sender index: ',
  'External sender index is not four bytes',
  'Failed to serialize credential: ',
  'Failed to serialize encryption key: ',
  'Failed to serialize member credential: ',
  'Failed to serialize add credential: ',
  'Commit removes leaf ',
  "Failed to serialize removed member's credential: ",
  'Failed to serialize committer credential: ',
];

/// The same for a welcome given to `inspectWelcome` or
/// `joinGroupFromWelcomeWithOptions`.
const refusedWelcome = [
  'Failed to deserialize welcome: ',
  'Message is not a Welcome',
  'Failed to deserialize ratchet tree: ',
  'Failed to process welcome: ',
  'Failed to build staged welcome: ',
  'Failed to join group from welcome: ',
];

/// The same for a GroupInfo given to `joinGroupExternalCommitV2`.
const refusedGroupInfo = [
  'Failed to deserialize group info: ',
  'Not a GroupInfo message',
  'Failed to deserialize ratchet tree: ',
  'Failed to build external commit group: ',
  'Failed to build external commit: ',
];

/// [guarded], and a failure whose text starts with one of [refused] is a
/// [BytesRefused]. A text this does not know is the store's failure: the
/// caller keeps the bytes and tries again, and loses nothing.
Future<T> guardedBytes<T>(
  List<String> refused,
  Future<T> Function() body,
) async {
  try {
    return await body();
  } on KeysError {
    rethrow;
  } catch (e) {
    final text = '$e';
    if (refused.any(text.startsWith)) {
      throw BytesRefused(text);
    }
    if (isNoGroup(e)) {
      throw NotHeld(text);
    }
    throw KeysError(text);
  }
}
