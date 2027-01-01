import 'dart:typed_data';

/// One conversation's record of this phone's own key: which leaf key it
/// holds, since when, and how many messages it has sent since.
class AgeRow {
  /// A row of the store.
  const AgeRow({
    required this.leafKey,
    required this.since,
    required this.sent,
  });

  /// This phone's public leaf encryption key when the row was written.
  final Uint8List leafKey;

  /// When that key was made, as far as this phone knows (see
  /// [Conversation.keyAge]).
  final DateTime since;

  /// Chat messages this phone has sent in the conversation under that key.
  final int sent;
}

/// Where the key ages are kept. On a phone, an encrypted SQLite file beside
/// the openmls one ([openAgeStore] in `age_store_io.dart`); in a browser,
/// memory only (the browser build is a demo, Grey 2026-12-15).
abstract class AgeStore {
  /// The row for [conversation], or null.
  AgeRow? row(Uint8List conversation);

  /// Writes [row] for [conversation].
  void put(Uint8List conversation, AgeRow row);

  /// Adds one to [conversation]'s sent count. Does nothing if it has no
  /// row.
  void countSent(Uint8List conversation);

  /// Forgets [conversation], its age and its place in [conversations].
  void forget(Uint8List conversation);

  /// Notes that this phone is in [conversation] (F01-STEP3-PLAN.md: the
  /// library has no call that lists them).
  void noteConversation(Uint8List conversation);

  /// Every conversation noted and not forgotten.
  List<Uint8List> conversations();

  /// Notes that a key package whose leaf key is [leafKey] was made at
  /// [made].
  void notePackage(Uint8List leafKey, DateTime made);

  /// When the key package whose leaf key is [leafKey] was made, and forgets
  /// it (a key package is used once); null if this store never noted it.
  DateTime? takePackage(Uint8List leafKey);

  /// When the key package whose leaf key is [leafKey] was made; null if
  /// this store never noted it, or it was taken.
  DateTime? packageMade(Uint8List leafKey);

  /// Forgets key packages made before [cutoff].
  void forgetPackagesBefore(DateTime cutoff);

  /// Releases the store.
  void close();
}
