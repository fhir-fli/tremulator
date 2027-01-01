import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_client/src/content.dart';

/// The bytes of a hex dump as the drafts print it (spaces and newlines
/// ignored).
Uint8List hex(String s) {
  final t = s.replaceAll(RegExp(r'\s'), '');
  return Uint8List.fromList([
    for (var i = 0; i < t.length; i += 2)
      int.parse(t.substring(i, i + 2), radix: 16),
  ]);
}

/// draft-ietf-mimi-content-10 section 5.1, "Original Message": the pretty
/// printed CBOR, comments removed.
final Uint8List original = hex('''
87 50 5eed9406c2545547ab6f09f20a18b003 f6 40 f6 f6
a2 01 78 20 6d696d693a2f2f6578616d706c652e636f6d2f752f616c6963652d736d697468
   02 78 25 6d696d693a2f2f6578616d706c652e636f6d2f722f656e67696e656572696e675f7465616d
85 01 60 01 78 1e 746578742f6d61726b646f776e3b76617269616e743d47464d2d4d494d49
   58 39 48692065766572796f6e652c207765206a75737420736869707065642072656c6561736520322e302e205f5f476f6f642020776f726b5f5f21
''');

/// Section 5.2, "Reply".
final Uint8List reply = hex('''
87 50 11a458c73b8dd2cf404db4b378b8fe4d f6 40 f6
58 20 017ce54837404c3696e0c747b985cb172716d0ed0a3d249ca63ace7d82a096f4
a2 01 78 1e 6d696d693a2f2f6578616d706c652e636f6d2f752f626f622d6a6f6e6573
   02 78 25 6d696d693a2f2f6578616d706c652e636f6d2f722f656e67696e656572696e675f7465616d
85 01 60 01 78 1e 746578742f6d61726b646f776e3b76617269616e743d47464d2d4d494d49
   58 21 5269676874206f6e21205f436f6e67726174756c6174696f6e735f2027616c6c21
''');

final Uint8List originalId = hex(
  '017ce54837404c3696e0c747b985cb172716d0ed0a3d249ca63ace7d82a096f4',
);
final Uint8List replyId = hex(
  '015354973c2b65ca937bf1e035ae53a5ab80e947afa43d46920d4202e5cc0b27',
);
const room = 'mimi://example.com/r/engineering_team';

void main() {
  group('MIMI content, draft-ietf-mimi-content-10 section 5', () {
    test('5.1 decodes, re-encodes to the same bytes, and has its id', () {
      final c = Content.decode(original);
      expect(c.senderUri, 'mimi://example.com/u/alice-smith');
      expect(c.roomUri, room);
      expect(c.contentType, 'text/markdown;variant=GFM-MIMI');
      expect(
        utf8.decode(c.content),
        'Hi everyone, we just shipped release 2.0. __Good  work__!',
      );
      expect(c.encode(), original);
      final id = messageId(
        sender: c.senderUri!,
        room: room,
        message: original,
        salt: c.salt,
      );
      expect(id, originalId);
    });

    test('5.2 reply carries the original id and has its own', () {
      final c = Content.decode(reply);
      expect(c.inReplyTo, originalId);
      expect(c.encode(), reply);
      expect(
        messageId(
          sender: 'mimi://example.com/u/bob-jones',
          room: room,
          message: reply,
          salt: c.salt,
        ),
        replyId,
      );
    });

    test('the id depends on sender, room, message and salt', () {
      final c = Content.decode(original);
      Uint8List idWith({String? s, String? r, Uint8List? m}) => messageId(
        sender: s ?? c.senderUri!,
        room: r ?? room,
        message: m ?? original,
        salt: c.salt,
      );
      expect(idWith(s: 'mimi://example.com/u/mallory'), isNot(originalId));
      expect(idWith(r: 'mimi://example.com/r/other'), isNot(originalId));
      final changed = Uint8List.fromList(original)..[original.length - 1] ^= 1;
      expect(idWith(m: changed), isNot(originalId));
    });

    test('a new message round-trips and gets a fresh salt each time', () {
      Content make() => Content.create(
        contentType: textType,
        content: Uint8List.fromList(utf8.encode('BP 90/60, start fluids?')),
        senderUri: senderUri('alice'),
        roomUri: roomUri(Uint8List.fromList([1, 2, 3])),
      );
      final a = make();
      final b = make();
      expect(a.salt, isNot(b.salt));
      final back = Content.decode(a.encode());
      expect(utf8.decode(back.content), 'BP 90/60, start fluids?');
      expect(back.senderUri, senderUri('alice'));
      expect(back.roomUri, 'tag:tremulator.fhirfli.dev,2026:room/010203');
    });

    test('section 6.1: indefinite length and duplicate keys are refused', () {
      // The 5.1 message with its outer array made indefinite (9f ... ff).
      final indefinite = Uint8List.fromList([
        0x9f,
        ...original.sublist(1),
        0xff,
      ]);
      expect(() => Content.decode(indefinite), throwsFormatException);
      // The extensions map given key 1 twice: a2 01 .. 02 .. -> a2 01 .. 01 ..
      final dup = Uint8List.fromList(original);
      final at = dup.indexOf(0x02, 20); // the second map key
      expect(dup[at + 1], 0x78);
      dup[at] = 0x01;
      expect(() => Content.decode(dup), throwsFormatException);
    });

    test('the times of a status report (our extension, a text string key: '
        'section 4.3, private use) come back as they went; a bad one is '
        'refused', () {
      final times = [DateTime.utc(2027, 1, 1, 2, 3, 4, 5, 678), null];
      Content content(List<DateTime?>? times) => Content(
        salt: Uint8List(16),
        contentType: statusType,
        content: encodeStatus(const []),
        senderUri: 'a',
        roomUri: 'b',
        times: times,
      );
      expect(Content.decode(content(times).encode()).times, times);
      expect(Content.decode(content(const []).encode()).times, isEmpty);
      expect(Content.decode(content(null).encode()).times, isNull);
      expect(
        () => Content.decode(content([DateTime.utc(9999)]).encode()),
        throwsFormatException,
      );
    });

    test('not MIMI content is refused', () {
      expect(
        () => Content.decode(Uint8List.fromList(utf8.encode('{"seq":1}'))),
        throwsFormatException,
      );
      expect(
        () => Content.decode(Uint8List.fromList([0x83, 0x01, 0x02, 0x03])),
        throwsFormatException,
      );
    });
  });

  group('message status, draft-mahy-mimi-message-status-02 section 5', () {
    final ids = [
      originalId,
      replyId,
      hex('018d825adf9f6be00dcafc5704c4102f5022e74219d0b603e4ba7622654042af'),
      hex('01e59db8173939facc2c8a4a0f0ae8d0c7a11a81239626630c9464a8d6717a03'),
    ];
    // Section 5, the pretty printed CBOR, comments removed.
    final printed = hex('''
84
82 5820 017ce54837404c3696e0c747b985cb172716d0ed0a3d249ca63ace7d82a096f4 02
82 5820 015354973c2b65ca937bf1e035ae53a5ab80e947afa43d46920d4202e5cc0b27 02
82 5820 018d825adf9f6be00dcafc5704c4102f5022e74219d0b603e4ba7622654042af 00
82 5820 01e59db8173939facc2c8a4a0f0ae8d0c7a11a81239626630c9464a8d6717a03 03
''');

    test('the example report encodes to the printed bytes', () {
      final report = [
        (messageId: ids[0], status: 2),
        (messageId: ids[1], status: 2),
        (messageId: ids[2], status: 0),
        (messageId: ids[3], status: 3),
      ];
      expect(encodeStatus(report), printed);
    });

    test('the printed bytes decode to the example report', () {
      final r = decodeStatus(printed);
      expect([for (final p in r) p.status], [2, 2, 0, 3]);
      expect([for (final p in r) p.messageId], ids);
    });

    test('a short message id is refused', () {
      final bad = encodeStatus([
        (messageId: Uint8List(31), status: 1),
      ]);
      expect(() => decodeStatus(bad), throwsFormatException);
    });
  });
}
