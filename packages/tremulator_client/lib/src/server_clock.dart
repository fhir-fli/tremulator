import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';

/// The longest round trip an answer may take and still count as a reading
/// (F01-STEP3-PLAN.md): longer, the request probably spanned sleep.
const Duration readingLimit = Duration(minutes: 10);

/// Answers this quick also decide the clock warning (fhirant #207,
/// `clockReadingRoundTrip`, 10 s).
const Duration warningRoundTrip = Duration(seconds: 10);

/// A phone clock off from the server's by more than this shows the warning
/// (fhirant #207: off means more than 1 minute).
const Duration clockTolerance = Duration(minutes: 1);

/// How a message written to the outbox is dated (F01-STEP3-PLAN.md,
/// "Deleting", the outbox).
typedef Stamp = ({
  DateTime? written,
  int? boot,
  Duration? uptime,
  DateTime? floor,
});

/// The server's time as this phone knows it (F01-STEP3-PLAN.md, "Purge time
/// follows the server's clock" and "Confirmed and unconfirmed time").
///
/// Each reading is kept in [History]'s state, with the phone's time since
/// boot and boot count at that moment. While a reading exists from this boot
/// (same boot count) the time is confirmed: that reading plus the time since
/// boot since. After a restart, or with no reading, it is not, and the
/// phone's clock corrected by the last offset is used only to hide messages,
/// never to delete them. When the boot count cannot be read, a reading taken
/// in this run of the app confirms this run only.
class ServerClock {
  /// A clock kept in [history]. [uptime] must count sleep (Android
  /// `SystemClock.elapsedRealtime`); [bootCount] returns the phone's boot
  /// count, or null if it cannot be read (Android
  /// `Settings.Global.BOOT_COUNT`).
  ServerClock({
    required History history,
    required Duration Function() uptime,
    required int? Function() bootCount,
    DateTime Function()? phone,
  }) : _history = history,
       _uptime = uptime,
       _bootCount = bootCount,
       _phone = phone ?? (() => DateTime.now().toUtc()),
       // A run of the app, for a phone whose boot count cannot be read:
       // negative, so it can never equal a boot count.
       _run = -1 - Random.secure().nextInt(1 << 31) {
    _load();
  }

  final History _history;
  final Duration Function() _uptime;
  final int? Function() _bootCount;
  final DateTime Function() _phone;
  final int _run;

  static const _key = 'server-clock';

  // The last reading, as kept on disk.
  DateTime? _server;
  Duration? _at;
  int? _readingKey;
  Duration? _offset;

  // The reading's round trip plus the second its Date was cut to: the most
  // the server's time can have been past the Date.
  Duration _slack = Duration.zero;

  /// Whether the phone's clock was found off at the last quick reading.
  bool get warning => _warning;
  bool _warning = false;

  /// The key of this boot, or of this run when the boot count cannot be
  /// read.
  int get _currentKey => _bootCount() ?? _run;

  void _load() {
    final raw = _history.state(_key);
    if (raw == null) {
      return;
    }
    final m = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
    _server = DateTime.fromMicrosecondsSinceEpoch(
      m['server'] as int,
      isUtc: true,
    );
    _at = Duration(microseconds: m['uptime'] as int);
    _readingKey = m['key'] as int;
    _offset = Duration(microseconds: m['offset'] as int);
    _slack = Duration(microseconds: m['slack'] as int);
    // Kept, so an app restart neither raises nor clears it: only a fast
    // reading does (fhirant #207).
    _warning = m['warning'] as bool;
  }

  void _save() => _history.setState(
    _key,
    Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'server': _server!.microsecondsSinceEpoch,
          'uptime': _at!.inMicroseconds,
          'key': _readingKey,
          'offset': _offset!.inMicroseconds,
          'slack': _slack.inMicroseconds,
          'warning': _warning,
        }),
      ),
    ),
  );

  /// Takes one answer's reading. Returns true if it was used.
  bool take(ClockReading r) {
    if (r.roundTrip > readingLimit || r.roundTrip.isNegative) {
      return false;
    }
    if (r.roundTrip <= warningRoundTrip) {
      // fhirant #207 compares against the middle of the round trip.
      final mid = r.date.add(r.roundTrip ~/ 2);
      _warning = r.phone.difference(mid).abs() > clockTolerance;
    }
    // The Date itself, the earliest the server's time can be: a purge on it
    // is late by at most the round trip and a second, never early.
    _server = r.date;
    _at = r.uptime;
    _readingKey = _currentKey;
    _offset = r.phone.difference(r.date);
    _slack = r.roundTrip + const Duration(seconds: 1);
    _save();
    return true;
  }

  /// The confirmed server time, or null while it is unconfirmed.
  DateTime? get confirmed {
    final server = _server;
    final at = _at;
    if (server == null || at == null || _readingKey != _currentKey) {
      return null;
    }
    final up = _uptime();
    if (up < at) {
      // Time since boot went back within one boot: the source does not
      // count from boot (a stopwatch restarted with the app), so it cannot
      // carry the reading forward.
      return null;
    }
    return server.add(up - at);
  }

  /// The latest the server's time can be now, on confirmed time: ages are
  /// measured against this, so an age is never understated
  /// (F01-STEP3-PLAN.md, the outbox).
  DateTime? get _latest => confirmed?.add(_slack);

  /// The time messages are hidden by: [confirmed] if there is one, else the
  /// phone's clock corrected by the last offset, else the phone's clock.
  DateTime get hiding =>
      confirmed ?? _phone().subtract(_offset ?? Duration.zero);

  /// How to date a message written to the outbox now.
  Stamp stamp() {
    final now = confirmed;
    if (now != null) {
      return (written: now, boot: null, uptime: null, floor: null);
    }
    return (
      written: null,
      boot: _currentKey,
      uptime: _uptime(),
      floor: _server,
    );
  }

  /// When outbox message [q] was written, on server time: as stamped; or
  /// converted from its time since boot once a reading of the same boot (or
  /// run) exists; or, if that boot or run has ended, the last reading kept
  /// before it. Null when it cannot be known: written while unconfirmed in
  /// a boot that ended with no reading kept before it, or not yet
  /// converted.
  DateTime? writtenOf(Queued q) {
    final w = q.written;
    if (w != null) {
      return w;
    }
    final boot = q.boot;
    final up = q.uptime;
    if (boot == null || up == null) {
      return null;
    }
    if (boot == _currentKey) {
      final server = _server;
      final at = _at;
      if (_readingKey == boot && server != null && at != null && at >= up) {
        return server.subtract(at - up);
      }
      return null;
    }
    return q.floor;
  }

  /// Outbox messages written earlier in this boot (or run) while the time
  /// was unconfirmed, and the write time a reading now gives them. The
  /// caller records each ([History.dateQueued]) at the first reading, so it
  /// stays known after this boot ends.
  List<(int, Uint8List, DateTime)> datable(List<Queued> outbox) => [
    for (final q in outbox)
      if (q.written == null && q.boot == _currentKey)
        if (writtenOf(q) case final DateTime w) (q.row, q.id, w),
  ];

  /// Whether the time [q] was written can be known yet: false while it was
  /// written in this boot (or run) and no reading has come since.
  bool settled(Queued q) {
    if (q.written != null) {
      return true;
    }
    if (q.boot != _currentKey) {
      return true;
    }
    return writtenOf(q) != null;
  }

  /// Whether outbox message [q] may still be resent on its own: only on
  /// confirmed time, and only while younger than [limit]. One whose write
  /// time can never be known counts as older.
  bool mayResend(Queued q, Duration limit) {
    final now = _latest;
    if (now == null || !settled(q)) {
      return false;
    }
    final w = writtenOf(q);
    if (w == null) {
      return false;
    }
    return now.difference(w) < limit;
  }
}
