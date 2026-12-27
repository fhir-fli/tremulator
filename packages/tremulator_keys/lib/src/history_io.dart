import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';
import 'package:tremulator_keys/src/errors.dart';
import 'package:tremulator_keys/src/history.dart';
import 'package:tremulator_keys/src/vault.dart';

/// Opens the history of [account] beside the openmls database at [dbPath]
/// (F01-STEP3-PLAN.md). The client's own state goes in `<dbPath>.ages`
/// (the key ages' file, DECISIONS.md D22) under [storageKey]; each hour's
/// messages in `<dbPath>.hours/h<hour>.db` under that hour's key; the
/// outbox in `<dbPath>.hours/o<n>.db` under the outbox key. The hour keys
/// and the outbox key are sealed by wrapping key `n` in [vault].
///
/// All encryption of the files runs in SQLite3MultipleCiphers, in C
/// (DESIGN.md step 1); the sealing runs in the vault's hardware.
/// Finishes a rotation a crash interrupted, and deletes leftover files and
/// wrapping keys, before returning.
Future<History> openHistory({
  required String dbPath,
  required Uint8List storageKey,
  required String account,
  required KeyVault vault,
  Set<String> faults = const {},
}) async {
  if (dbPath == ':memory:') {
    throw const KeysError('history needs a file path');
  }
  final dir = Directory('$dbPath.hours')..createSync(recursive: true);
  final main = _openEncrypted('$dbPath.ages', _hex(storageKey), raw: false);
  try {
    main
      ..execute('PRAGMA synchronous = EXTRA')
      ..execute('''
        CREATE TABLE IF NOT EXISTS ring (
          id INTEGER PRIMARY KEY CHECK (id = 0),
          wrap INTEGER NOT NULL,
          sealed BLOB NOT NULL,
          rotating INTEGER
        )''')
      ..execute('''
        CREATE TABLE IF NOT EXISTS state (
          key TEXT PRIMARY KEY,
          value BLOB NOT NULL
        )''');
  } on Object {
    main.close();
    rethrow;
  }
  final h = _History(main, dir, account, vault, faults);
  try {
    await h._load();
  } on Object {
    await h.close();
    rethrow;
  }
  return h;
}

String _hex(List<int> bytes) => [
  for (final b in bytes) b.toRadixString(16).padLeft(2, '0'),
].join();

/// Opens [path] encrypted. [raw] keys are 32 random bytes given straight
/// to the cipher (no passphrase stretching, which adds nothing to a random
/// key); otherwise [hexKey] is a passphrase, as the key ages' file has
/// always been opened (age_store_io.dart).
Database _openEncrypted(String path, String hexKey, {required bool raw}) {
  final probe = sqlite3.openInMemory();
  final encrypted = probe.select('PRAGMA cipher').isNotEmpty;
  probe.close();
  if (!encrypted) {
    throw const KeysError(
      'the encrypted SQLite library is not loaded: set hooks: '
      'user_defines: sqlite3: source: sqlite3mc in the app pubspec',
    );
  }
  final db = sqlite3.open(path);
  try {
    if (raw) {
      db
        ..execute("PRAGMA cipher = 'chacha20'")
        ..execute('PRAGMA key = "x\'$hexKey\'"');
    } else {
      db.execute("PRAGMA key = '$hexKey'");
    }
    db
      ..select('SELECT count(*) FROM sqlite_master')
      ..execute('PRAGMA secure_delete = ON')
      ..execute('PRAGMA temp_store = MEMORY');
  } on SqliteException catch (e) {
    db.close();
    throw KeysError('cannot open $path: ${e.message}');
  }
  return db;
}

Uint8List _randomKey() {
  final r = Random.secure();
  return Uint8List.fromList([for (var i = 0; i < 32; i++) r.nextInt(256)]);
}

void _zero(Uint8List b) => b.fillRange(0, b.length, 0);

/// The hour keys and the outbox key, as sealed by the wrapping key: 8-byte
/// hour then 32-byte key, repeated; the outbox key is under hour -1.
Uint8List _encodeRing(Map<int, Uint8List> hours, Uint8List outbox) {
  final out = BytesBuilder();
  void put(int hour, Uint8List key) {
    final b = ByteData(8)..setInt64(0, hour);
    out
      ..add(b.buffer.asUint8List())
      ..add(key);
  }

  put(-1, outbox);
  hours.forEach(put);
  return out.takeBytes();
}

(Map<int, Uint8List>, Uint8List) _decodeRing(Uint8List bytes) {
  if (bytes.length % 40 != 0) {
    throw const KeysError('history key ring is damaged');
  }
  final hours = <int, Uint8List>{};
  Uint8List? outbox;
  final view = ByteData.sublistView(bytes);
  for (var i = 0; i < bytes.length; i += 40) {
    final hour = view.getInt64(i);
    final key = Uint8List.fromList(bytes.sublist(i + 8, i + 40));
    if (hour == -1) {
      outbox = key;
    } else {
      hours[hour] = key;
    }
  }
  if (outbox == null) {
    throw const KeysError('history key ring has no outbox key');
  }
  return (hours, outbox);
}

class _History implements History {
  _History(this._main, this._dir, this._account, this._vault, this._faults);

  final Database _main;
  final Directory _dir;
  final String _account;
  final KeyVault _vault;

  /// For tests only: points where this history stops as if the app were
  /// killed (`step1` to `step3`, after that step has been written), and
  /// faults built in on purpose to prove the erase test can fail
  /// (`skip-step4`: old wrapping keys are left; `keep-outbox-key`: the
  /// outbox keeps its key through a rotation).
  final Set<String> _faults;

  void _stopAt(String point) {
    if (_faults.contains(point)) {
      throw HistoryKilled(point);
    }
  }

  int _wrap = 0;
  Map<int, Uint8List> _keys = {};
  Uint8List _outboxKey = Uint8List(0);
  final Map<int, Database> _open = {};
  Database? _outbox;
  bool _closed = false;

  @override
  int get wrap => _wrap;

  @override
  List<int> get hours => _keys.keys.toList()..sort();

  @override
  int? get earliest => _keys.isEmpty ? null : hours.first;

  String _hourPath(int hour) => '${_dir.path}/h$hour.db';
  String _outboxPath(int n) => '${_dir.path}/o$n.db';

  static T _guard<T>(T Function() op) {
    try {
      return op();
    } on SqliteException catch (e) {
      throw KeysError('history: ${e.message}');
    }
  }

  Future<void> _load() async {
    final r = _main
        .select('SELECT wrap, sealed, rotating FROM ring')
        .firstOrNull;
    if (r == null) {
      await _first();
      return;
    }
    _wrap = r['wrap'] as int;
    final ring = await _vault.open(
      wrapName(_account, _wrap),
      Uint8List.fromList(r['sealed'] as List<int>),
    );
    try {
      final (keys, outboxKey) = _decodeRing(ring);
      _keys = keys;
      _outboxKey = outboxKey;
    } finally {
      _zero(ring);
    }
    final rotating = r['rotating'] as int?;
    if (rotating != null) {
      await _finishRotation(rotating);
    } else {
      _outbox = _openOutbox(_wrap, _outboxKey);
    }
    await _deleteOldWraps();
    _deleteLeftovers();
  }

  /// No ring yet: anything in the folder is from an open that never
  /// finished, and nothing can read it.
  Future<void> _first() async {
    for (final f in _dir.listSync().whereType<File>()) {
      f.deleteSync();
    }
    await _vault.make(wrapName(_account, 0));
    _outboxKey = _randomKey();
    _outbox = _openOutbox(0, _outboxKey);
    final sealed = await _vault.seal(
      wrapName(_account, 0),
      _encodeRing(_keys, _outboxKey),
    );
    _main.execute(
      'INSERT INTO ring (id, wrap, sealed, rotating) VALUES (0, 0, ?, NULL)',
      [sealed],
    );
    _wrap = 0;
    await _deleteOldWraps();
  }

  Database _openOutbox(int n, Uint8List key) {
    final db = _openEncrypted(_outboxPath(n), _hex(key), raw: true);
    try {
      db.execute('''
        CREATE TABLE IF NOT EXISTS item (
          row INTEGER PRIMARY KEY,
          conversation BLOB NOT NULL,
          id BLOB NOT NULL,
          record BLOB NOT NULL,
          written INTEGER,
          boot INTEGER,
          uptime INTEGER,
          due INTEGER,
          time INTEGER
        )''');
    } on Object {
      db.close();
      rethrow;
    }
    return db;
  }

  Database _hour(int hour) {
    final open = _open[hour];
    if (open != null) {
      return open;
    }
    final key = _keys[hour];
    if (key == null) {
      throw KeysError('history: hour $hour has no key');
    }
    final db = _openEncrypted(_hourPath(hour), _hex(key), raw: true);
    try {
      db
        ..execute('''
          CREATE TABLE IF NOT EXISTS message (
            row INTEGER PRIMARY KEY,
            conversation BLOB NOT NULL,
            id BLOB NOT NULL,
            time INTEGER NOT NULL,
            due INTEGER NOT NULL,
            record BLOB NOT NULL
          )''')
        ..execute(
          'CREATE INDEX IF NOT EXISTS message_by_conversation '
          'ON message (conversation, time)',
        )
        ..execute('CREATE INDEX IF NOT EXISTS message_by_id ON message (id)')
        ..execute('''
          CREATE TABLE IF NOT EXISTS mark (
            kind INTEGER NOT NULL,
            id BLOB NOT NULL,
            PRIMARY KEY (kind, id)
          )''');
    } on Object {
      db.close();
      rethrow;
    }
    _open[hour] = db;
    return db;
  }

  /// Gives hour [hour] a key, sealing the ring again first, so that no
  /// file is ever written under a key the ring does not hold.
  Future<void> _ensureHour(int hour) async {
    if (_keys.containsKey(hour)) {
      return;
    }
    final key = _randomKey();
    final next = {..._keys, hour: key};
    final sealed = await _vault.seal(
      wrapName(_account, _wrap),
      _encodeRing(next, _outboxKey),
    );
    if (_keys.containsKey(hour)) {
      // Another call added it while this one waited for the vault.
      _zero(key);
      return;
    }
    // A file left by a crash before its key was saved cannot be read.
    final stale = File(_hourPath(hour));
    if (stale.existsSync()) {
      stale.deleteSync();
    }
    _guard(
      () => _main.execute('UPDATE ring SET sealed = ? WHERE id = 0', [sealed]),
    );
    _keys = next;
  }

  @override
  Future<bool> keep({
    required Uint8List conversation,
    required Uint8List id,
    required DateTime time,
    required DateTime due,
    required Uint8List record,
  }) async {
    final hour = hourOf(due);
    await _ensureHour(hour);
    return _guard(() {
      final db = _hour(hour);
      final have = db.select('SELECT 1 FROM message WHERE id = ?', [id]);
      if (have.isNotEmpty) {
        return false;
      }
      db.execute(
        'INSERT INTO message (conversation, id, time, due, record) '
        'VALUES (?, ?, ?, ?, ?)',
        [
          conversation,
          id,
          time.microsecondsSinceEpoch,
          due.microsecondsSinceEpoch,
          record,
        ],
      );
      return true;
    });
  }

  Kept _kept(int hour, Row r) => Kept(
    hour: hour,
    row: r['row'] as int,
    conversation: Uint8List.fromList(r['conversation'] as List<int>),
    id: Uint8List.fromList(r['id'] as List<int>),
    time: DateTime.fromMicrosecondsSinceEpoch(r['time'] as int, isUtc: true),
    due: DateTime.fromMicrosecondsSinceEpoch(r['due'] as int, isUtc: true),
    record: Uint8List.fromList(r['record'] as List<int>),
  );

  @override
  Kept? find(Uint8List id, DateTime due) {
    final hour = hourOf(due);
    if (!_keys.containsKey(hour)) {
      return null;
    }
    return _guard(() {
      final r = _hour(hour).select(
        'SELECT * FROM message WHERE id = ?',
        [id],
      ).firstOrNull;
      return r == null ? null : _kept(hour, r);
    });
  }

  @override
  void update(Kept kept, Uint8List record) => _guard(
    () => _hour(kept.hour).execute(
      'UPDATE message SET record = ? WHERE row = ?',
      [record, kept.row],
    ),
  );

  @override
  List<Kept> messages(
    Uint8List conversation, {
    DateTime? before,
    int limit = 50,
  }) => _guard(() {
    final all = <Kept>[];
    final cut = before?.microsecondsSinceEpoch ?? (1 << 62);
    for (final hour in hours) {
      final rows = _hour(hour).select(
        'SELECT * FROM message WHERE conversation = ? AND time < ? '
        'ORDER BY time DESC, row DESC LIMIT ?',
        [conversation, cut, limit],
      );
      all.addAll([for (final r in rows) _kept(hour, r)]);
    }
    all.sort((a, b) {
      final t = b.time.compareTo(a.time);
      return t != 0 ? t : b.row.compareTo(a.row);
    });
    return all.take(limit).toList();
  });

  @override
  Future<void> mark(MarkKind kind, Uint8List id, DateTime until) async {
    final hour = hourOf(until);
    await _ensureHour(hour);
    _guard(
      () => _hour(hour).execute(
        'INSERT OR IGNORE INTO mark (kind, id) VALUES (?, ?)',
        [kind.index, id],
      ),
    );
  }

  @override
  bool marked(MarkKind kind, Uint8List id) => _guard(() {
    for (final hour in hours) {
      final r = _hour(hour).select(
        'SELECT 1 FROM mark WHERE kind = ? AND id = ?',
        [kind.index, id],
      );
      if (r.isNotEmpty) {
        return true;
      }
    }
    return false;
  });

  Database get _box {
    final b = _outbox;
    if (b == null || _closed) {
      throw const KeysError('history is closed');
    }
    return b;
  }

  @override
  int queue({
    required Uint8List conversation,
    required Uint8List id,
    required Uint8List record,
    DateTime? written,
    int? boot,
    Duration? uptime,
  }) => _guard(() {
    _box.execute(
      'INSERT INTO item (conversation, id, record, written, boot, uptime) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [
        conversation,
        id,
        record,
        written?.microsecondsSinceEpoch,
        boot,
        uptime?.inMicroseconds,
      ],
    );
    return _box.lastInsertRowId;
  });

  static DateTime? _at(Object? us) => us == null
      ? null
      : DateTime.fromMicrosecondsSinceEpoch(us as int, isUtc: true);

  @override
  List<Queued> outbox() => _guard(
    () => [
      for (final r in _box.select('SELECT * FROM item ORDER BY row'))
        Queued(
          row: r['row'] as int,
          conversation: Uint8List.fromList(r['conversation'] as List<int>),
          id: Uint8List.fromList(r['id'] as List<int>),
          record: Uint8List.fromList(r['record'] as List<int>),
          written: _at(r['written']),
          boot: r['boot'] as int?,
          uptime: r['uptime'] == null
              ? null
              : Duration(microseconds: r['uptime'] as int),
          due: _at(r['due']),
          time: _at(r['time']),
        ),
    ],
  );

  @override
  void dateQueued(int row, DateTime written) => _guard(
    () => _box.execute(
      'UPDATE item SET written = ?, boot = NULL, uptime = NULL WHERE row = ?',
      [written.microsecondsSinceEpoch, row],
    ),
  );

  @override
  void sentQueued(int row, DateTime time, DateTime due) => _guard(
    () => _box.execute(
      'UPDATE item SET time = ?, due = ? WHERE row = ? AND due IS NULL',
      [time.microsecondsSinceEpoch, due.microsecondsSinceEpoch, row],
    ),
  );

  @override
  Future<void> finishSend(int row) async {
    final q = outbox().where((q) => q.row == row).firstOrNull;
    if (q == null) {
      return;
    }
    final due = q.due;
    final time = q.time;
    if (due == null || time == null) {
      throw KeysError('history: outbox row $row was not taken');
    }
    await keep(
      conversation: q.conversation,
      id: q.id,
      time: time,
      due: due,
      record: q.record,
    );
    dropQueued(row);
  }

  @override
  void dropQueued(int row) =>
      _guard(() => _box.execute('DELETE FROM item WHERE row = ?', [row]));

  @override
  Uint8List? state(String key) => _guard(() {
    final r = _main.select('SELECT value FROM state WHERE key = ?', [
      key,
    ]).firstOrNull;
    return r == null ? null : Uint8List.fromList(r['value'] as List<int>);
  });

  @override
  void setState(String key, Uint8List? value) => _guard(() {
    if (value == null) {
      _main.execute('DELETE FROM state WHERE key = ?', [key]);
    } else {
      _main.execute(
        'INSERT OR REPLACE INTO state (key, value) VALUES (?, ?)',
        [key, value],
      );
    }
  });

  @override
  Future<void> purge(DateTime now) async {
    final ended = [
      for (final h in hours)
        if (!hourEnd(h).isAfter(now)) h,
    ];
    if (ended.isEmpty) {
      return;
    }
    // Step 1: forget the ended hours' keys and record the rotation, in one
    // write.
    final remaining = {..._keys}..removeWhere((h, _) => ended.contains(h));
    final sealed = await _vault.seal(
      wrapName(_account, _wrap),
      _encodeRing(remaining, _outboxKey),
    );
    final next = _wrap + 1;
    _guard(
      () => _main.execute(
        'UPDATE ring SET sealed = ?, rotating = ? WHERE id = 0',
        [sealed, next],
      ),
    );
    for (final h in ended) {
      _open.remove(h)?.close();
      _zero(_keys[h]!);
      _deleteFile(_hourPath(h));
    }
    _keys = remaining;
    _stopAt('step1');
    await _finishRotation(next);
    await _deleteOldWraps();
  }

  void _deleteFile(String path) {
    for (final p in [path, '$path-journal', '$path-wal', '$path-shm']) {
      final f = File(p);
      if (f.existsSync()) {
        f.deleteSync();
      }
    }
  }

  /// Steps 2 and 3 of the rotation (F01-STEP3-PLAN.md): make wrapping key
  /// [next], move the outbox under a fresh key, and seal every key under
  /// [next].
  Future<void> _finishRotation(int next) async {
    // Step 2.
    await _vault.make(wrapName(_account, next));
    _stopAt('step2');
    // Step 3: a fresh outbox key and file, holding the same rows.
    final oldBox = _outbox ?? _openOutbox(_wrap, _outboxKey);
    _outbox = null;
    _deleteFile(_outboxPath(next));
    final newKey = _faults.contains('keep-outbox-key')
        ? Uint8List.fromList(_outboxKey)
        : _randomKey();
    final newBox = _openOutbox(next, newKey);
    try {
      final rows = oldBox.select('SELECT * FROM item ORDER BY row');
      newBox.execute('BEGIN');
      for (final r in rows) {
        newBox.execute(
          'INSERT INTO item (row, conversation, id, record, written, boot, '
          'uptime, due, time) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [
            r['row'],
            r['conversation'],
            r['id'],
            r['record'],
            r['written'],
            r['boot'],
            r['uptime'],
            r['due'],
            r['time'],
          ],
        );
      }
      newBox.execute('COMMIT');
      final sealed = await _vault.seal(
        wrapName(_account, next),
        _encodeRing(_keys, newKey),
      );
      _guard(
        () => _main.execute(
          'UPDATE ring SET wrap = ?, sealed = ?, rotating = NULL WHERE id = 0',
          [next, sealed],
        ),
      );
    } on Object {
      newBox.close();
      _outbox = oldBox;
      rethrow;
    }
    oldBox.close();
    final oldWrap = _wrap;
    _zero(_outboxKey);
    _outboxKey = newKey;
    _outbox = newBox;
    _wrap = next;
    _deleteFile(_outboxPath(oldWrap));
    _stopAt('step3');
  }

  /// Step 4: every wrapping key below the current one goes, from the
  /// vault's own list, so one a crash or an error left behind goes too.
  Future<void> _deleteOldWraps() async {
    if (_faults.contains('skip-step4')) {
      return;
    }
    final prefix = wrapPrefix(_account);
    for (final name in await _vault.names(prefix)) {
      final n = int.tryParse(name.substring(prefix.length));
      if (n != null && n < _wrap) {
        await _vault.delete(name);
      }
    }
  }

  /// Files with no key in the ring cannot be read; delete them.
  void _deleteLeftovers() {
    for (final f in _dir.listSync().whereType<File>()) {
      final name = f.uri.pathSegments.last;
      final m = RegExp(r'^([ho])(-?\d+)\.db').firstMatch(name);
      if (m == null) {
        continue;
      }
      final n = int.parse(m.group(2)!);
      final keep = m.group(1) == 'h' ? _keys.containsKey(n) : n == _wrap;
      if (!keep) {
        f.deleteSync();
      }
    }
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    for (final db in _open.values) {
      db.close();
    }
    _open.clear();
    _outbox?.close();
    _outbox = null;
    _keys.values.forEach(_zero);
    _keys = {};
    _zero(_outboxKey);
    _main.close();
  }
}

/// Thrown by a test fault where the app would have been killed.
class HistoryKilled implements Exception {
  /// Killed at [point].
  const HistoryKilled(this.point);

  /// Where.
  final String point;

  @override
  String toString() => 'HistoryKilled($point)';
}
