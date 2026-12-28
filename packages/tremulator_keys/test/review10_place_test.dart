// Tenth fresh review of F01 step 3 (2026-12-28, against f8c02ebd): the
// SQL paging condition in history_io messages() against newestFirst, with
// ids of unequal length, high bytes, and one id in several hours.
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_keys/memory_history.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'history_test.dart' show Phone, at, base, conv;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('review10'));
  tearDown(() => tmp.deleteSync(recursive: true));

  final ids = <List<int>>[
    [0],
    [0, 0],
    [0, 0xff],
    [0x7f],
    [0x80],
    [0x80, 0],
    [0xff],
    [0xff, 0],
    [0xff, 0xff, 0xff],
    [1, 0xff],
    [1],
    [1, 0],
    [0xfe, 0xff],
  ];

  test('R10b every page size reads the full newest-first order once', () async {
    for (final h in [await Phone(tmp).open(), memoryHistory()]) {
      final shown = at(base - 240);
      var n = 0;
      for (final id in ids) {
        // Each id in three hours (the rare same id twice), interleaved.
        for (final hour in [base + 2, base, base + 1]) {
          await h.keep(
            conversation: conv,
            id: Uint8List.fromList(id),
            time: shown,
            due: at(hour, n % 60),
            record: Uint8List.fromList([n++]),
          );
        }
      }
      final all = h.messages(conv, limit: 1000);
      expect(all, hasLength(ids.length * 3));
      final sorted = [...all]..sort((a, b) => newestFirst(a.place, b.place));
      expect(
        [for (final k in all) k.record[0]],
        [for (final k in sorted) k.record[0]],
      );
      for (var i = 1; i < all.length; i++) {
        expect(newestFirst(all[i - 1].place, all[i].place), lessThan(0));
      }
      for (final size in [1, 2, 3, 5]) {
        final read = <int>[];
        Place? olderThan;
        while (true) {
          final page = h.messages(conv, olderThan: olderThan, limit: size);
          if (page.isEmpty) {
            break;
          }
          read.addAll([for (final k in page) k.record[0]]);
          olderThan = page.last.place;
        }
        expect(read, [for (final k in all) k.record[0]], reason: 'size $size');
      }
      // A cursor that is not a stored row: an outbox row (hour -1) with
      // each id, at the shared time. Everything after it must be exactly
      // the rows newestFirst puts after it.
      for (final id in [
        ...ids,
        [0x80, 0x00, 0x01],
        [0x00, 0x00, 0x00],
      ]) {
        for (final hour in [-1, base, base + 1, base + 5]) {
          final c = (
            time: shown,
            id: Uint8List.fromList(id),
            hour: hour,
            row: 3,
          );
          final got = [
            for (final k in h.messages(conv, olderThan: c, limit: 1000))
              k.record[0],
          ];
          final want = [
            for (final k in all)
              if (newestFirst(k.place, c) > 0) k.record[0],
          ];
          expect(got, want, reason: '$id hour $hour');
        }
      }
      await h.close();
    }
  });
}
