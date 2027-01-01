import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cbor/cbor.dart';
import 'package:crypto/crypto.dart';

/// What goes inside the encryption: the MIMI content format,
/// draft-ietf-mimi-content-10 (read 2026-12-12), and, for delivered and
/// seen ticks (D9), its status report, draft-mahy-mimi-message-status-02.
///
/// Only the parts we use are built: a single body part, no replies, edits,
/// topics or expiry. A received reply or edit is decoded, and its
/// `inReplyTo` and `replaces` are handed to the caller (Incoming); topics,
/// expiry and other body shapes are refused (Content.decode).
///
/// Carrying a status report as the body part of a MIMI content message is
/// our choice: neither draft says how a report travels (status-02 says
/// only that members send it; content-10 section 3.5 says receipts are
/// "typically modeled as another message"). Doing so gives each report an
/// id and the same checks as any message.

/// `text/plain;charset=utf-8`: a chat message.
const textType = 'text/plain;charset=utf-8';

/// Section 7.1: every client "MUST be able to receive" GitHub Flavored
/// Markdown in this variant. Received and handed on as text (with its type,
/// for whoever renders it); we do not send it.
const markdownType = 'text/markdown;variant=GFM-MIMI';

/// The franking tag of a message, which its sender puts in the clear
/// beside the encrypted message. draft-ietf-mimi-protocol-05 section
/// 5.4.1.1 (read 2026-12-30): "the client calculates the franking_tag, as
/// the HMAC SHA256 of the application_data ... using the salt in the MIMI
/// content format", `franking_tag = HMAC_SHA256( salt, application_data)`,
/// and "The client includes the franking_tag in the Additional
/// Authenticated Data of the MLS PrivateMessage using the frank_aad Safe
/// AAD component". The same content encrypted again carries the same
/// tag; without the salt, which is inside the message, the tag says
/// nothing of the content.
Uint8List frankingTag(Uint8List salt, Uint8List applicationData) =>
    Uint8List.fromList(Hmac(sha256, salt).convert(applicationData).bytes);

/// The component id the tag goes under in the SafeAAD. The draft's own is
/// not assigned yet (section 10.1: "Value: TBD1", "Name: frank_aad"), so
/// this is one from the private-use range (draft-ietf-mls-extensions-08
/// section 7.5: "0x8000 0000 to 0xFFFF FFFF are for private use"), to be
/// replaced by the assigned value. The item's data is the draft's
/// FrankAAD, `uint8 franking_tag[32]`.
const frankAadComponent = 0x80000001;

/// draft-mahy-mimi-message-status-02 section 3: the report's media type.
const statusType = 'application/mimi-message-status';

/// draft-ietf-mimi-content-10 section 3.3: SHA-256's id in the IANA
/// named-information hash algorithm registry.
const _sha256Id = 0x01;

/// draft-ietf-mimi-content-10 section 4.4, `baseDispos`: render.
const _render = 1;

/// Section 4.4, cardinality: single.
const _single = 1;

/// The sender URI of the message id (section 3.3), for a phone whose
/// credential names it [device]. A tag URI (RFC 4151): we have no user
/// handles, one phone is one identity (tremulator_keys `Identity`).
String senderUri(String device) =>
    'tag:tremulator.fhirfli.dev,2026:device/${Uri.encodeComponent(device)}';

/// The room URI of the message id, for the MLS group [conversation].
String roomUri(Uint8List conversation) =>
    'tag:tremulator.fhirfli.dev,2026:room/${_hex(conversation)}';

/// A message's 32-octet id, draft-ietf-mimi-content-10 section 3.3:
/// `hashAlg || SHA-256(senderUriLength || senderUri || roomUriLength ||
/// roomUri || message || salt)[0..30]`, the lengths big-endian 16-bit.
Uint8List messageId({
  required String sender,
  required String room,
  required Uint8List message,
  required Uint8List salt,
}) {
  final s = utf8.encode(sender);
  final r = utf8.encode(room);
  final input = BytesBuilder(copy: false)
    ..add(_u16(s.length))
    ..add(s)
    ..add(_u16(r.length))
    ..add(r)
    ..add(message)
    ..add(salt);
  final hash = sha256.convert(input.takeBytes()).bytes;
  return Uint8List.fromList([_sha256Id, ...hash.sublist(0, 31)]);
}

/// One MIMI content message with a single body part.
class Content {
  /// A message whose body is [content] of media type [contentType].
  const Content({
    required this.salt,
    required this.contentType,
    required this.content,
    this.senderUri,
    this.roomUri,
    this.replaces,
    this.inReplyTo,
    this.times,
  });

  /// A new message, with a fresh random salt (section 9.2: from a
  /// cryptographically secure source), naming its sender and room in the
  /// extensions so the receiver can check them (section 3.3).
  factory Content.create({
    required String contentType,
    required Uint8List content,
    required String senderUri,
    required String roomUri,
    List<DateTime?>? times,
  }) {
    final rng = Random.secure();
    return Content(
      salt: Uint8List.fromList([for (var i = 0; i < 16; i++) rng.nextInt(256)]),
      contentType: contentType,
      content: content,
      senderUri: senderUri,
      roomUri: roomUri,
      times: times,
    );
  }

  /// The 16-octet salt.
  final Uint8List salt;

  /// The body part's media type.
  final String contentType;

  /// The body part.
  final Uint8List content;

  /// Extension 1, if present.
  final String? senderUri;

  /// Extension 2, if present.
  final String? roomUri;

  /// Field {1}, if not null.
  final Uint8List? replaces;

  /// Field {4}, if not null.
  final Uint8List? inReplyTo;

  /// Our own extension, for a status report only: for each message it
  /// names, in order, the time the reporting phone shows for it, or null
  /// where it has none. draft-ietf-mimi-content-10 section 4.3 leaves text
  /// string keys to private use; draft-mahy-mimi-message-status-02 section 4
  /// gives an entry an id and a status and no place for a time.
  final List<DateTime?>? times;

  static const _timesKey = 'tremulator.times';

  /// Deterministic CBOR (section 6.1): the encoder writes definite lengths
  /// in their shortest form, and the one map has keys 1, 2 and the text
  /// string in order.
  Uint8List encode() => Uint8List.fromList(
    cbor.encode(
      CborList([
        CborBytes(salt),
        if (replaces == null) const CborNull() else CborBytes(replaces!),
        CborBytes(const []),
        const CborNull(),
        if (inReplyTo == null) const CborNull() else CborBytes(inReplyTo!),
        CborMap({
          if (senderUri != null) const CborSmallInt(1): CborString(senderUri!),
          if (roomUri != null) const CborSmallInt(2): CborString(roomUri!),
          if (times != null)
            CborString(_timesKey): CborList([
              for (final t in times!)
                if (t == null)
                  const CborNull()
                else
                  CborInt(BigInt.from(t.microsecondsSinceEpoch)),
            ]),
        }),
        CborList([
          const CborSmallInt(_render),
          CborString(''),
          const CborSmallInt(_single),
          CborString(contentType),
          CborBytes(content),
        ]),
      ]),
    ),
  );

  /// Decodes [bytes], or throws [FormatException]. Refuses anything whose
  /// deterministic re-encoding differs: section 6.1 requires refusing
  /// indefinite lengths and duplicate map keys, and comparing with the
  /// re-encoding catches both (and also non-shortest forms, which the draft
  /// does not require receivers to refuse; our own sender never writes
  /// them). Only a single inline body part is accepted.
  static Content decode(Uint8List bytes) {
    final CborValue v;
    try {
      v = cbor.decode(bytes);
    } on Object catch (e) {
      throw FormatException('not CBOR: $e');
    }
    if (v is! CborList || v.length != 7) {
      throw const FormatException('not a 7-item MIMI content array');
    }
    final salt = _bytes(v[0], 'salt');
    if (salt.length != 16) {
      throw const FormatException('salt is not 16 octets');
    }
    final ext = v[5];
    if (ext is! CborMap) {
      throw const FormatException('extensions is not a map');
    }
    final body = v[6];
    if (body is! CborList || body.length != 5) {
      throw const FormatException('body is not a single inline part');
    }
    if (_int(body[2]) != _single) {
      throw const FormatException('body cardinality is not single');
    }
    final c = Content(
      salt: salt,
      replaces: _nullableId(v[1], 'replaces'),
      inReplyTo: _nullableId(v[4], 'inReplyTo'),
      senderUri: _text(ext[const CborSmallInt(1)]),
      roomUri: _text(ext[const CborSmallInt(2)]),
      times: _times(ext[CborString(_timesKey)]),
      contentType: _text(body[3]) ?? (throw const FormatException('no type')),
      content: _bytes(body[4], 'content'),
    );
    final again = Content(
      salt: c.salt,
      replaces: c.replaces,
      inReplyTo: c.inReplyTo,
      senderUri: c.senderUri,
      roomUri: c.roomUri,
      times: c.times,
      contentType: c.contentType,
      content: c.content,
    ).encode();
    final topic = v[2];
    if (topic is! CborBytes || topic.bytes.isNotEmpty || v[3] is! CborNull) {
      // Topics and expiry are not built yet; refusing beats dropping them.
      throw const FormatException('topicId or expires set: not supported');
    }
    if (_int(body[0]) != _render || _text(body[1]) != '' || ext.length > 3) {
      throw const FormatException('disposition, language or extension set');
    }
    if (!_same(again, bytes)) {
      throw const FormatException('not deterministic CBOR');
    }
    return c;
  }
}

/// draft-mahy-mimi-message-status-02 section 3, the values we send.
enum Status {
  /// 1: a client of the reporting user received the message.
  delivered(1),

  /// 2: the reporting user read the message.
  read(2);

  const Status(this.code);

  /// The value on the wire.
  final int code;
}

/// One message's status in a report: its id and the status code (any
/// value 0..255 is carried; [Status] names the two we send).
typedef PerMessageStatus = ({Uint8List messageId, int status});

/// A status report, section 4: `[ * [messageId, status] ]`.
Uint8List encodeStatus(List<PerMessageStatus> report) => Uint8List.fromList(
  cbor.encode(
    CborList([
      for (final r in report)
        CborList([CborBytes(r.messageId), CborSmallInt(r.status)]),
    ]),
  ),
);

/// Decodes a status report, or throws [FormatException].
List<PerMessageStatus> decodeStatus(Uint8List bytes) {
  final CborValue v;
  try {
    v = cbor.decode(bytes);
  } on Object catch (e) {
    throw FormatException('not CBOR: $e');
  }
  if (v is! CborList) {
    throw const FormatException('status report is not an array');
  }
  final out = <PerMessageStatus>[];
  for (final p in v) {
    if (p is! CborList || p.length != 2) {
      throw const FormatException('status entry is not a pair');
    }
    final id = _bytes(p[0], 'messageId');
    final s = _int(p[1]);
    if (id.length != 32 || s == null || s < 0 || s > 255) {
      throw const FormatException('bad status entry');
    }
    out.add((messageId: id, status: s));
  }
  return out;
}

/// Lower-case hex, for logs and map keys.
String hexOf(List<int> bytes) => _hex(bytes);

/// The bytes [hex] (as [hexOf] writes them) spells.
Uint8List bytesOfHex(String hex) {
  if (hex.length.isOdd) {
    throw FormatException('odd-length hex', hex);
  }
  return Uint8List.fromList([
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ]);
}

String _hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Uint8List _u16(int n) => Uint8List.fromList([(n >> 8) & 0xff, n & 0xff]);

Uint8List _bytes(CborValue v, String what) => v is CborBytes
    ? Uint8List.fromList(v.bytes)
    : throw FormatException('$what is not a byte string');

Uint8List? _nullableId(CborValue v, String what) {
  if (v is CborNull) {
    return null;
  }
  final b = _bytes(v, what);
  if (b.length != 32) {
    throw FormatException('$what is not a 32-octet message id');
  }
  return b;
}

String? _text(CborValue? v) => v is CborString ? v.toString() : null;

List<DateTime?>? _times(CborValue? v) {
  if (v == null) {
    return null;
  }
  if (v is! CborList) {
    throw const FormatException('times is not an array');
  }
  return [
    for (final t in v)
      if (t is CborNull)
        null
      else if (t is CborInt && t.toBigInt().abs() < _latest)
        DateTime.fromMicrosecondsSinceEpoch(t.toInt(), isUtc: true)
      else
        throw const FormatException('a time is not one'),
  ];
}

/// Past the year 2200, in microseconds since 1970, and within what the web
/// counts exactly (2^53).
final _latest = BigInt.from(8000000000000000);

int? _int(CborValue v) => v is CborInt ? v.toInt() : null;

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}
