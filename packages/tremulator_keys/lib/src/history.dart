import 'dart:typed_data';

/// One message kept in history.
class Kept {
  /// A row of history.
  const Kept({
    required this.hour,
    required this.row,
    required this.conversation,
    required this.id,
    required this.time,
    required this.due,
    required this.record,
  });

  /// The hour (UTC, counted from 1970) whose key holds it: the hour it is
  /// due in.
  final int hour;

  /// Its row number within that hour.
  final int row;

  /// The conversation it belongs to.
  final Uint8List conversation;

  /// The message id.
  final Uint8List id;

  /// The time shown for it (the server's stored time).
  final DateTime time;

  /// When it is due to be deleted.
  final DateTime due;

  /// Everything else about it, as the client encodes it.
  final Uint8List record;

  /// Where it stands in newest-first order.
  Place get place => (time: time, id: id, hour: hour, row: row);
}

/// Where a message stands in newest-first order: its shown time, then its
/// message id (bytes compared in order, as SQLite compares blobs), then
/// its hour and row for the rare same id twice. Times alone tie (many
/// messages of one collect share its answer's second), so paging by time
/// alone skipped the rest of a second (eighth fresh review 2026-12-27).
/// The id, not the row, comes next because it does not change when a
/// sent message moves from the outbox into history between two pages
/// (ninth fresh review 2026-12-28).
typedef Place = ({DateTime time, Uint8List id, int hour, int row});

/// Negative if [a] comes before [b] newest-first, positive if after, zero
/// for the same place.
int newestFirst(Place a, Place b) {
  final t = b.time.compareTo(a.time);
  if (t != 0) {
    return t;
  }
  final i = compareBytes(b.id, a.id);
  if (i != 0) {
    return i;
  }
  final h = b.hour.compareTo(a.hour);
  return h != 0 ? h : b.row.compareTo(a.row);
}

/// Compares byte strings as SQLite compares blobs: byte by byte, then the
/// shorter first.
int compareBytes(Uint8List a, Uint8List b) {
  final n = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    if (a[i] != b[i]) {
      return a[i] - b[i];
    }
  }
  return a.length - b.length;
}

/// One message waiting to be sent.
class Queued {
  /// A row of the outbox.
  const Queued({
    required this.row,
    required this.conversation,
    required this.id,
    required this.record,
    this.written,
    this.boot,
    this.uptime,
    this.due,
    this.time,
    this.floor,
  });

  /// Its row number in the outbox.
  final int row;

  /// The conversation it is for.
  final Uint8List conversation;

  /// The message id.
  final Uint8List id;

  /// The message as the client encodes it.
  final Uint8List record;

  /// When it was written, on confirmed time; null while that is not known
  /// (F01-STEP3-PLAN.md, "Deleting", the outbox).
  final DateTime? written;

  /// The boot count, or the run of the app, it was written in while the
  /// time was unconfirmed; null once [written] is known.
  final int? boot;

  /// The time since boot it was written at while the time was unconfirmed.
  final Duration? uptime;

  /// Set once the server has taken it: when it is due. A row with this set
  /// is being moved into history ([History.finishSend]).
  final DateTime? due;

  /// Set with [due]: the server's stored time, shown for it.
  final DateTime? time;

  /// For a message written while the time was unconfirmed: the server time
  /// of the last clock reading kept before it, the earliest it can have
  /// been written; null if none was kept (F01-STEP3-PLAN.md, the outbox).
  final DateTime? floor;
}

/// What kind of id a mark holds ([History.mark]).
enum MarkKind {
  /// A chat message or tick report already handed on.
  handed,

  /// A server blob already handled.
  taken,

  /// A status for a message with no row here, already handed on: the
  /// conversation, member, message id and status.
  status,

  /// The SHA-256 of a message blob's bytes, read here or counted as
  /// unreadable: a second copy of the same bytes under another server id
  /// (a send again after a lost answer) is known by it. Added last: kinds
  /// are stored by their place in this list.
  blob,

  /// The franking tag of a blob counted as unreadable (see
  /// `safeAadItems`), hashed with its conversation: a message read later
  /// whose content gives the same tag was that blob sent again. Added
  /// last, for the same reason.
  frank,
}

/// Messages and the client's state, kept on the phone so that only
/// destroying keys is needed to erase them (F01-STEP3-PLAN.md).
///
/// Changes run one at a time in the order they were called; reads see the
/// changes that have finished.
///
/// Each hour that holds anything has its own key and its own encrypted
/// file; the outbox has a key and a file of its own. Those keys are sealed
/// by a wrapping key in the phone's key hardware, replaced at every
/// [purge]. A purge deletes the hours that have ended and their keys; any
/// copy of their files left on the flash can then not be opened.
abstract class History {
  /// The number of the wrapping key in use (for tests).
  int get wrap;

  /// The hours that have a key.
  List<int> get hours;

  /// Whether a purge's rotation was stopped (a crash or a vault refusal)
  /// and waits to be finished, before the next purge or at the next open.
  bool get rotationPending;

  /// Keeps a message due at [due]. If a message with [id] is already kept
  /// in that hour, keeps the first and returns false.
  Future<bool> keep({
    required Uint8List conversation,
    required Uint8List id,
    required DateTime time,
    required DateTime due,
    required Uint8List record,
  });

  /// The message with [id] kept in the hour [due] falls in, or null.
  Kept? find(Uint8List id, DateTime due);

  /// The message with [id] kept in any hour, the latest hour first, or
  /// null: for a tick, which names a message by its id alone.
  Kept? findId(Uint8List id);

  /// Replaces the record of a kept message. Does nothing if it has been
  /// purged, even if its hour has been kept in again since.
  Future<void> update(Kept kept, Uint8List record);

  /// Gives a kept row a new [time], [due] time and [record], under the
  /// same id: for a row that stands for more than one thing and must last
  /// as long as the latest of them. False, with nothing written, if it
  /// has been purged (while the move waited its turn, too).
  ///
  /// A row is filed by the hour it is due in. If that hour changes, the
  /// row is written in the new hour first and then deleted from the old,
  /// so a death between the two leaves it in both, never in neither:
  /// [findId] gives the one in the later hour, [messages] gives both until
  /// the next move of that id, which deletes every other copy whether or
  /// not the hour changes, or until the earlier hour is purged.
  Future<bool> move(
    Kept kept, {
    required DateTime time,
    required DateTime due,
    required Uint8List record,
  });

  /// Messages kept for [conversation], newest first ([newestFirst]): at
  /// most [limit], all after [olderThan] in that order if given (the place
  /// of the last one a page showed), and all due after [dueAfter] if given
  /// (the client hides what is due on unconfirmed time).
  List<Kept> messages(
    Uint8List conversation, {
    Place? olderThan,
    DateTime? dueAfter,
    int limit,
  });

  /// Notes that [id] of [kind] was seen, kept until [until].
  Future<void> mark(MarkKind kind, Uint8List id, DateTime until);

  /// Whether [id] of [kind] has been marked in any hour still kept.
  bool marked(MarkKind kind, Uint8List id);

  /// Puts a message in the outbox.
  Future<int> queue({
    required Uint8List conversation,
    required Uint8List id,
    required Uint8List record,
    DateTime? written,
    int? boot,
    Duration? uptime,
    DateTime? floor,
  });

  /// Everything in the outbox, oldest first.
  List<Queued> outbox();

  // Every outbox change names the row and the message id, and does nothing
  // if that row now holds another message: row numbers are used again once
  // a row is gone (a rotation starts a new outbox file), and a change
  // waiting its turn must not land on a newer message (fifth fresh review
  // 2026-12-27: a waiting filing marked a new message sent unsent).

  /// Sets when outbox message [id] at [row] was written, once known.
  Future<void> dateQueued(int row, Uint8List id, DateTime written);

  /// Records that the server took outbox message [id] at [row] for every
  /// recipient: it becomes due at [due], shown at [time]. Then
  /// [finishSend] moves it.
  Future<void> sentQueued(
    int row,
    Uint8List id,
    DateTime time,
    DateTime due,
  );

  /// Moves outbox message [id] at [row], which the server took
  /// ([sentQueued]), into history.
  Future<void> finishSend(int row, Uint8List id);

  /// Removes outbox message [id] at [row] without keeping it. Nothing if
  /// that row now holds another message: row numbers can be used again
  /// once a row is gone.
  Future<void> dropQueued(int row, Uint8List id);

  /// A value of the client's own state, or null.
  Uint8List? state(String key);

  /// Sets ([value] not null) or clears a value of the client's own state.
  /// Kept under the storage key, which outlives every purge: nothing that
  /// tells when a message was sent or who answered it goes here (use
  /// [setOutboxState]).
  void setState(String key, Uint8List? value);

  /// A value of the client's state about outbox messages, or null.
  Uint8List? outboxState(String key);

  /// Sets or clears a value of the client's state about outbox messages
  /// (their times, statuses that came early): kept in the outbox file,
  /// under the outbox key, which each purge's rotation replaces, so a
  /// leftover copy of it is unreadable after the next purge, as the
  /// outbox rows are (F01-STEP3-PLAN.md, "Deleting"; eleventh fresh review
  /// 2026-12-28).
  void setOutboxState(String key, Uint8List? value);

  /// Deletes every hour that has ended by [now] and replaces the wrapping
  /// key. Does nothing if none has ended. [now] must be confirmed time
  /// (F01-STEP3-PLAN.md, "Confirmed and unconfirmed time").
  Future<void> purge(DateTime now);

  /// The earliest hour still kept, or null.
  int? get earliest;

  /// Releases the files and zeroes the keys in memory.
  Future<void> close();
}

/// The hour (UTC, counted from 1970) [t] falls in.
int hourOf(DateTime t) => t.toUtc().millisecondsSinceEpoch ~/ 3600000;

/// When hour [hour] ends.
DateTime hourEnd(int hour) =>
    DateTime.fromMillisecondsSinceEpoch((hour + 1) * 3600000, isUtc: true);

/// The name of wrapping key [n] of [account] in the key vault.
String wrapName(String account, int n) => '${wrapPrefix(account)}$n';

/// The start shared by every wrapping key name of [account].
String wrapPrefix(String account) => 'tremulator-wrap-$account-';
