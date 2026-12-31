import 'dart:convert';
import 'dart:typed_data';

import 'package:tremulator_client/src/content.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

/// A chat message kept on the phone, as [Client.messages] gives it.
class ChatMessage {
  /// A kept message.
  const ChatMessage({
    required this.conversation,
    required this.id,
    required this.time,
    required this.due,
    required this.outgoing,
    required this.senderName,
    required this.contentType,
    required this.text,
    this.from,
    this.replaces,
    this.inReplyTo,
    this.ticks = const {},
    this.place,
    this.unreadable = 0,
    this.lost = const [],
    this.franks = const {},
    this.emptied = false,
    this.frank,
  });

  /// Reads a row of history written by [record].
  factory ChatMessage.fromKept(Kept k) {
    final m = jsonDecode(utf8.decode(k.record)) as Map<String, Object?>;
    Uint8List? bytes(String key) {
      final v = m[key] as String?;
      return v == null ? null : bytesOfHex(v);
    }

    return ChatMessage(
      place: k.place,
      conversation: k.conversation,
      id: k.id,
      time: k.time,
      due: k.due,
      outgoing: m['out'] == true,
      senderName: m['name']! as String,
      contentType: m['type']! as String,
      text: m['text']! as String,
      from: m['from'] as String?,
      replaces: bytes('replaces'),
      inReplyTo: bytes('inReplyTo'),
      ticks: {
        for (final e
            in ((m['ticks'] as Map<String, Object?>?) ?? const {}).entries)
          e.key: e.value! as int,
      },
      unreadable: (m['unreadable'] as int?) ?? 0,
      lost: [...?(m['lost'] as List<Object?>?)?.cast<String>()],
      franks: {
        for (final e
            in ((m['franks'] as Map<String, Object?>?) ?? const {}).entries)
          e.key: e.value! as String,
      },
      emptied: m['unreadable'] == 0,
      frank: m['frank'] as String?,
    );
  }

  /// The conversation id.
  final Uint8List conversation;

  /// Its MIMI message id (draft-ietf-mimi-content-10 section 3.3).
  final Uint8List id;

  /// The time shown for it: the server's stored time.
  final DateTime time;

  /// When it is deleted.
  final DateTime due;

  /// Sent from this phone.
  final bool outgoing;

  /// The sender, from their MLS credential.
  final String senderName;

  /// Its MIMI content type.
  final String contentType;

  /// The text.
  final String text;

  /// The sender's Device id, if the envelope said.
  final String? from;

  /// The message this one replaces (an edit), if any.
  final Uint8List? replaces;

  /// The message this one answers, if any.
  final Uint8List? inReplyTo;

  /// The latest status each other member reported for it, by name: 1
  /// delivered, 2 read ([Status]).
  final Map<String, int> ticks;

  /// Where it stands in [Client.messages]' newest-first order: pass it as
  /// `olderThan` for the next page. Null for a message not read from
  /// history.
  final Place? place;

  /// Above zero for a row that stands in place of messages this phone
  /// could not read ([Client.unreadable]): how many. Such a row has no
  /// sender, type or text, and its [id] names no message. Counted once
  /// for each different blob ([lost]).
  final int unreadable;

  /// For a row that stands for messages that could not be read
  /// ([unreadable]): the SHA-256, in hex, of each blob it counts. Kept in
  /// the row so that counting a blob is one write: counted beside a mark
  /// written after, a failed mark counted the blob again at every collect
  /// (U2, thirty-fourth fresh review 2026-12-28). Nothing for an app.
  final List<String> lost;

  /// For such a row: the franking tag (hex) each blob in [lost] carried in
  /// the clear, by the blob's hash, for the blobs that carried one
  /// (draft-ietf-mimi-protocol-05 section 5.4.1.1). A message read later
  /// whose content gives that tag is the blob sent again, and the blob is
  /// then taken out of the row. Nothing for an app.
  final Map<String, String> franks;

  /// True for a row whose every blob turned out to be a message read
  /// since: it stands for nothing, is not shown ([Client.messages]), and
  /// is told to [Client.unreadable] once, with [unreadable] zero, so the
  /// app takes it down.
  final bool emptied;

  /// For a message received: its franking tag (hex), worked out from its
  /// content when it was read. A blob met later that carries this tag and
  /// cannot be read is an older copy of this message, and no row is kept
  /// for it. Nothing for an app.
  final String? frank;

  /// What is kept in history's record for it: everything not in the row
  /// itself (conversation, id, time and due are columns).
  Uint8List get record => Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        if (outgoing) 'out': true,
        'name': senderName,
        'type': contentType,
        'text': text,
        'from': ?from,
        if (replaces != null) 'replaces': hexOf(replaces!),
        if (inReplyTo != null) 'inReplyTo': hexOf(inReplyTo!),
        if (ticks.isNotEmpty) 'ticks': ticks,
        if (unreadable > 0 || emptied) 'unreadable': unreadable,
        if (lost.isNotEmpty) 'lost': lost,
        if (franks.isNotEmpty) 'franks': franks,
        'frank': ?frank,
      }),
    ),
  );
}

/// A chat message in the outbox: not yet taken by the server for every
/// recipient ([Client.unsent]).
class UnsentMessage {
  /// An outbox row.
  const UnsentMessage({
    required this.row,
    required this.conversation,
    required this.id,
    required this.text,
    this.written,
  });

  /// Its outbox row.
  final int row;

  /// The conversation id.
  final Uint8List conversation;

  /// Its MIMI message id.
  final Uint8List id;

  /// The text.
  final String text;

  /// When it was written, on the server's clock; null while that cannot
  /// be known (written before the first reading of a boot).
  final DateTime? written;
}
