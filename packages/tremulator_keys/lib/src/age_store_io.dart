import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';
import 'package:tremulator_keys/src/age_store.dart';
import 'package:tremulator_keys/src/errors.dart';

/// Opens the key ages beside the openmls database at [dbPath], as
/// `<dbPath>.ages`, an SQLite file encrypted by SQLite3MultipleCiphers
/// (DECISIONS.md D22). The encryption runs in that C library, not in Dart
/// (DESIGN.md step 1). [storageKey] is given to it as a passphrase, from
/// which it derives its own key (its default cipher, ChaCha20-Poly1305,
/// with PBKDF2-SHA256 over a salt in the file), so this file and the
/// openmls one, which takes the key raw, are not under the same key.
/// `:memory:` keeps them in memory, for tests.
AgeStore openAgeStore({
  required String dbPath,
  required Uint8List storageKey,
}) {
  // package:sqlite3 can fall back to the system's SQLite, which has no
  // encryption, when its own library fails to load (its doc/hook.md); a
  // `pragma key` would then do nothing and the file be written plain.
  // SQLite3MultipleCiphers answers `pragma cipher`; plain SQLite answers
  // nothing. Asked of a database in memory, so a refusal leaves no file.
  final probe = sqlite3.openInMemory();
  final encrypted = probe.select('PRAGMA cipher').isNotEmpty;
  probe.close();
  if (!encrypted) {
    throw const KeysError(
      'the encrypted SQLite library is not loaded: set hooks: '
      'user_defines: sqlite3: source: sqlite3mc in the app pubspec',
    );
  }
  final inMemory = dbPath == ':memory:';
  final db = sqlite3.open(inMemory ? ':memory:' : '$dbPath.ages');
  try {
    if (!inMemory) {
      final hex = [
        for (final b in storageKey) b.toRadixString(16).padLeft(2, '0'),
      ].join();
      db
        ..execute("PRAGMA key = '$hex'")
        // The key is only checked at the first read: a wrong one fails
        // here, not later.
        ..select('SELECT count(*) FROM sqlite_master');
    }
    db
      ..execute('''
        CREATE TABLE IF NOT EXISTS own_key (
          conversation BLOB PRIMARY KEY,
          leaf_key BLOB NOT NULL,
          since INTEGER NOT NULL,
          sent INTEGER NOT NULL
        )''')
      ..execute('''
        CREATE TABLE IF NOT EXISTS key_package (
          leaf_key BLOB PRIMARY KEY,
          made INTEGER NOT NULL
        )''')
      ..execute('''
        CREATE TABLE IF NOT EXISTS conversation (
          id BLOB PRIMARY KEY
        )''');
  } on SqliteException catch (e) {
    db.close();
    throw KeysError('cannot open the key ages: ${e.message}');
  } on Object {
    db.close();
    rethrow;
  }
  return _SqliteAgeStore(db);
}

class _SqliteAgeStore implements AgeStore {
  _SqliteAgeStore(this._db);

  final Database _db;

  /// Runs [op], giving a database failure as a [KeysError], as the rest of
  /// this package does.
  static T _guard<T>(T Function() op) {
    try {
      return op();
    } on SqliteException catch (e) {
      throw KeysError('key ages: ${e.message}');
    }
  }

  static DateTime _time(Object? us) =>
      DateTime.fromMicrosecondsSinceEpoch(us! as int, isUtc: true);

  @override
  AgeRow? row(Uint8List conversation) => _guard(() => _row(conversation));

  AgeRow? _row(Uint8List conversation) {
    final r = _db.select(
      'SELECT leaf_key, since, sent FROM own_key WHERE conversation = ?',
      [conversation],
    ).firstOrNull;
    if (r == null) {
      return null;
    }
    return AgeRow(
      leafKey: Uint8List.fromList(r['leaf_key'] as List<int>),
      since: _time(r['since']),
      sent: r['sent'] as int,
    );
  }

  @override
  void put(Uint8List conversation, AgeRow row) => _guard(
    () => _db.execute(
      'INSERT OR REPLACE INTO own_key (conversation, leaf_key, since, sent) '
      'VALUES (?, ?, ?, ?)',
      [conversation, row.leafKey, row.since.microsecondsSinceEpoch, row.sent],
    ),
  );

  @override
  void countSent(Uint8List conversation) => _guard(
    () => _db.execute(
      'UPDATE own_key SET sent = sent + 1 WHERE conversation = ?',
      [conversation],
    ),
  );

  @override
  void forget(Uint8List conversation) => _guard(() {
    // One transaction: half a forget left the key's age behind
    // (nineteenth fresh review 2026-12-28, traced).
    _db.execute('BEGIN');
    try {
      _db
        ..execute('DELETE FROM own_key WHERE conversation = ?', [conversation])
        ..execute('DELETE FROM conversation WHERE id = ?', [conversation])
        ..execute('COMMIT');
    } on Object {
      _db.execute('ROLLBACK');
      rethrow;
    }
  });

  @override
  void noteConversation(Uint8List conversation) => _guard(
    () => _db.execute('INSERT OR IGNORE INTO conversation (id) VALUES (?)', [
      conversation,
    ]),
  );

  @override
  List<Uint8List> conversations() => _guard(
    () => [
      for (final r in _db.select('SELECT id FROM conversation ORDER BY id'))
        Uint8List.fromList(r['id'] as List<int>),
    ],
  );

  @override
  void notePackage(Uint8List leafKey, DateTime made) => _guard(
    () => _db.execute(
      'INSERT OR REPLACE INTO key_package (leaf_key, made) VALUES (?, ?)',
      [leafKey, made.microsecondsSinceEpoch],
    ),
  );

  @override
  DateTime? takePackage(Uint8List leafKey) =>
      _guard(() => _takePackage(leafKey));

  DateTime? _takePackage(Uint8List leafKey) {
    final r = _db.select('SELECT made FROM key_package WHERE leaf_key = ?', [
      leafKey,
    ]).firstOrNull;
    if (r == null) {
      return null;
    }
    _db.execute('DELETE FROM key_package WHERE leaf_key = ?', [leafKey]);
    return _time(r['made']);
  }

  @override
  DateTime? packageMade(Uint8List leafKey) => _guard(() {
    final r = _db.select('SELECT made FROM key_package WHERE leaf_key = ?', [
      leafKey,
    ]).firstOrNull;
    return r == null ? null : _time(r['made']);
  });

  @override
  void forgetPackagesBefore(DateTime cutoff) => _guard(
    () => _db.execute(
      'DELETE FROM key_package WHERE made < ?',
      [cutoff.microsecondsSinceEpoch],
    ),
  );

  @override
  void close() => _db.close();
}
