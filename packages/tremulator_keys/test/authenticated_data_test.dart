import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

void main() {
  // draft-ietf-mls-extensions-08 section 4.9, SafeAAD, built by hand:
  // aad_items<V> of two SafeAADItem, each a uint32 component_id and an
  // aad_item_data<V>, "sorted in increasing numerical order of the
  // component_id".
  final byHand = Uint8List.fromList([
    13, // 4 + 1 + 2, then 4 + 1 + 1
    0, 0, 0, 7, 2, 0xAA, 0xBB,
    0x80, 0, 0, 1, 1, 0xCC,
  ]);

  test('a SafeAAD is framed as the draft gives it, items in order of '
      'component id whatever order they were given in', () {
    expect(
      safeAad({
        0x80000001: Uint8List.fromList([0xCC]),
        7: Uint8List.fromList([0xAA, 0xBB]),
      }),
      byHand,
    );
  });

  test('a SafeAAD built by hand reads back by component id, and what '
      'follows it is left alone', () {
    final items = safeAadItems(Uint8List.fromList([...byHand, 9, 9, 9]));
    expect(items.keys, [7, 0x80000001]);
    expect(items[7], [0xAA, 0xBB]);
    expect(items[0x80000001], [0xCC]);
  });

  test('an item of 64 octets takes a two-octet length (RFC 9420 section '
      '2.1.2)', () {
    final framed = safeAad({1: Uint8List(64)});
    // 4 + 2 + 64 = 70 inside: 0x40 0x46; the item's own length 0x40 0x40.
    expect(framed.sublist(0, 8), [0x40, 70, 0, 0, 0, 1, 0x40, 64]);
    expect(safeAadItems(framed)[1], hasLength(64));
  });

  test('bytes that are no SafeAAD are refused', () {
    expect(
      () => safeAadItems(Uint8List.fromList([5, 0, 0, 0, 1])),
      throwsA(isA<BytesRefused>()),
    );
    expect(
      () => safeAadItems(Uint8List.fromList([6, 0, 0, 0, 1, 3, 1])),
      throwsA(isA<BytesRefused>()),
    );
  });

  test('a blob that is no private message has no authenticated data to '
      'read', () {
    expect(
      () => peekAuthenticatedData(Uint8List.fromList([0, 1, 0, 4, 0])),
      throwsA(isA<BytesRefused>()),
    );
    expect(
      () => peekAuthenticatedData(Uint8List(0)),
      throwsA(isA<BytesRefused>()),
    );
  });

  group('on a real message', () {
    late KeyStore alice;
    late KeyStore bob;

    setUp(() async {
      alice = await phone('alice-phone');
      bob = await phone('bob-phone');
    });

    tearDown(() async {
      await alice.close();
      await bob.close();
    });

    test('what is given as authenticated data is read from the blob '
        'without its keys, the message still opens, and the next message '
        'sent without any carries none', () async {
      final (a, b) = await pair(alice, bob);
      final aad = safeAad({0x80000001: Uint8List.fromList(List.filled(32, 7))});
      final first = await a.encrypt(bytes('one'), authenticated: aad);
      expect(peekAuthenticatedData(first), aad);
      expect(text(await b.receive(first)), 'one');
      final second = await a.encrypt(bytes('two'));
      expect(peekAuthenticatedData(second), isEmpty);
      expect(text(await b.receive(second)), 'two');
    });

    test('a blob whose authenticated data was changed on the way does '
        'not open (RFC 9420 section 6.3.1, PrivateContentAAD)', () async {
      final (a, b) = await pair(alice, bob);
      final aad = safeAad({0x80000001: Uint8List.fromList(List.filled(32, 7))});
      final blob = await a.encrypt(bytes('one'), authenticated: aad);
      final start = _indexOf(blob, aad);
      expect(start, isNonNegative);
      final changed = Uint8List.fromList(blob)..[start + aad.length - 1] ^= 1;
      await expectLater(b.receive(changed), throwsA(isA<KeysError>()));
      // The untouched blob still opens.
      expect(text(await b.receive(blob)), 'one');
    });
  });
}

int _indexOf(Uint8List all, Uint8List part) {
  for (var i = 0; i + part.length <= all.length; i++) {
    var same = true;
    for (var j = 0; j < part.length && same; j++) {
      same = all[i + j] == part[j];
    }
    if (same) {
      return i;
    }
  }
  return -1;
}
