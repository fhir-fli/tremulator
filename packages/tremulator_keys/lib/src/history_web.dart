import 'dart:convert';
import 'dart:typed_data';

import 'package:tremulator_keys/src/history.dart';
import 'package:tremulator_keys/src/vault.dart';

/// In a browser, history lives in memory and goes with the page. The
/// browser build is for demonstrations only (Grey: "The browser version is
/// just for demo purposes"); nothing here is encrypted or kept.
Future<History> openHistory({
  required String dbPath,
  required Uint8List storageKey,
  required String account,
  required KeyVault vault,
  Set<String> faults = const {},
}) async => memoryHistory();

/// History in memory only, gone when the app stops: the browser demo's,
/// and for tests that never restart a phone.
History memoryHistory() => _MemoryHistory();

class _MemoryHistory implements History {
  final Map<int, List<Kept>> _rows = {};
  final Map<int, Set<String>> _marks = {};
  final List<Queued> _box = [];
  final Map<String, Uint8List> _state = {};
  int _next = 1;

  static String _k(MarkKind kind, Uint8List id) =>
      '${kind.index}:${base64.encode(id)}';

  static bool _same(Uint8List a, Uint8List b) =>
      base64.encode(a) == base64.encode(b);

  @override
  int get wrap => 0;

  @override
  bool get rotationPending => false;

  @override
  List<int> get hours => {..._rows.keys, ..._marks.keys}.toList()..sort();

  @override
  int? get earliest => hours.isEmpty ? null : hours.first;

  @override
  Future<bool> keep({
    required Uint8List conversation,
    required Uint8List id,
    required DateTime time,
    required DateTime due,
    required Uint8List record,
  }) async {
    final hour = hourOf(due);
    final rows = _rows.putIfAbsent(hour, () => []);
    if (rows.any((k) => _same(k.id, id))) {
      return false;
    }
    rows.add(
      Kept(
        hour: hour,
        row: _next++,
        conversation: conversation,
        id: id,
        time: time,
        due: due,
        record: record,
      ),
    );
    return true;
  }

  @override
  Kept? find(Uint8List id, DateTime due) =>
      _rows[hourOf(due)]?.where((k) => _same(k.id, id)).firstOrNull;

  @override
  Kept? findId(Uint8List id) {
    for (final hour in _rows.keys.toList()..sort((a, b) => b - a)) {
      final k = _rows[hour]!.where((k) => _same(k.id, id)).firstOrNull;
      if (k != null) {
        return k;
      }
    }
    return null;
  }

  @override
  Future<bool> move(
    Kept kept, {
    required DateTime time,
    required DateTime due,
    required Uint8List record,
  }) async {
    final from = _rows[kept.hour];
    if (from == null ||
        !from.any((k) => k.row == kept.row && _same(k.id, kept.id))) {
      return false;
    }
    final hour = hourOf(due);
    for (final rows in _rows.values) {
      rows.removeWhere((k) => _same(k.id, kept.id));
    }
    _rows
        .putIfAbsent(hour, () => [])
        .add(
          Kept(
            hour: hour,
            row: hour == kept.hour ? kept.row : _next++,
            conversation: kept.conversation,
            id: kept.id,
            time: time,
            due: due,
            record: record,
          ),
        );
    return true;
  }

  @override
  Future<void> update(Kept kept, Uint8List record) async {
    final rows = _rows[kept.hour];
    if (rows == null) {
      return;
    }
    final i = rows.indexWhere(
      (k) => k.row == kept.row && _same(k.id, kept.id),
    );
    if (i >= 0) {
      final k = rows[i];
      rows[i] = Kept(
        hour: k.hour,
        row: k.row,
        conversation: k.conversation,
        id: k.id,
        time: k.time,
        due: k.due,
        record: record,
      );
    }
  }

  @override
  List<Kept> messages(
    Uint8List conversation, {
    Place? olderThan,
    DateTime? dueAfter,
    int limit = 50,
  }) {
    final all = [
      for (final rows in _rows.values)
        for (final k in rows)
          if (_same(k.conversation, conversation) &&
              (olderThan == null || newestFirst(k.place, olderThan) > 0) &&
              (dueAfter == null || k.due.isAfter(dueAfter)))
            k,
    ]..sort((a, b) => newestFirst(a.place, b.place));
    return all.take(limit).toList();
  }

  @override
  Future<void> mark(MarkKind kind, Uint8List id, DateTime until) async {
    _marks.putIfAbsent(hourOf(until), () => {}).add(_k(kind, id));
  }

  @override
  bool marked(MarkKind kind, Uint8List id) =>
      _marks.values.any((s) => s.contains(_k(kind, id)));

  @override
  Future<int> queue({
    required Uint8List conversation,
    required Uint8List id,
    required Uint8List record,
    DateTime? written,
    int? boot,
    Duration? uptime,
    DateTime? floor,
  }) async {
    final row = _next++;
    _box.add(
      Queued(
        row: row,
        conversation: conversation,
        id: id,
        record: record,
        written: written,
        boot: boot,
        uptime: uptime,
        floor: floor,
      ),
    );
    return row;
  }

  @override
  List<Queued> outbox() => List.of(_box);

  void _replace(int row, Uint8List id, Queued Function(Queued q) change) {
    final i = _box.indexWhere((q) => q.row == row && _same(q.id, id));
    if (i >= 0) {
      _box[i] = change(_box[i]);
    }
  }

  @override
  Future<void> dateQueued(int row, Uint8List id, DateTime written) async =>
      _replace(
        row,
        id,
        (q) => Queued(
          row: q.row,
          conversation: q.conversation,
          id: q.id,
          record: q.record,
          written: written,
          due: q.due,
          time: q.time,
          floor: q.floor,
        ),
      );

  @override
  Future<void> sentQueued(
    int row,
    Uint8List id,
    DateTime time,
    DateTime due,
  ) async => _replace(
    row,
    id,
    (q) => q.due != null
        ? q
        : Queued(
            row: q.row,
            conversation: q.conversation,
            id: q.id,
            record: q.record,
            written: q.written,
            boot: q.boot,
            uptime: q.uptime,
            due: due,
            time: time,
            floor: q.floor,
          ),
  );

  @override
  Future<void> finishSend(int row, Uint8List id) async {
    final q = _box.where((q) => q.row == row && _same(q.id, id)).firstOrNull;
    final due = q?.due;
    final time = q?.time;
    if (q == null || due == null || time == null) {
      return;
    }
    await keep(
      conversation: q.conversation,
      id: q.id,
      time: time,
      due: due,
      record: q.record,
    );
    _box.removeWhere((q) => q.row == row && _same(q.id, id));
  }

  @override
  Future<void> dropQueued(int row, Uint8List id) async =>
      _box.removeWhere((q) => q.row == row && _same(q.id, id));

  @override
  Uint8List? state(String key) => _state[key];

  @override
  void setState(String key, Uint8List? value) {
    if (value == null) {
      _state.remove(key);
    } else {
      _state[key] = value;
    }
  }

  final Map<String, Uint8List> _outboxState = {};

  @override
  Uint8List? outboxState(String key) => _outboxState[key];

  @override
  void setOutboxState(String key, Uint8List? value) {
    if (value == null) {
      _outboxState.remove(key);
    } else {
      _outboxState[key] = value;
    }
  }

  @override
  Future<void> purge(DateTime now) async {
    for (final h in hours) {
      if (!hourEnd(h).isAfter(now)) {
        _rows.remove(h);
        _marks.remove(h);
      }
    }
  }

  @override
  Future<void> close() async {}
}
