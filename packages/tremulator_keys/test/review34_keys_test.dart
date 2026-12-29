// Thirty-fourth fresh review of F01 step 3 (2026-12-28, against 6f6db71d):
// the history store's hour files read and written directly. Paging with
// rows that change between pages, the new blob mark kept through a close
// and deleted with its hour, and a row counted up from two calls at once.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_keys/file_vault.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

void main() {
  late Directory tmp;
  late Uint8List storageKey;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('review34keys');
    storageKey = randomKey();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<History> open() => openHistory(
    dbPath: '${tmp.path}/history.db',
    storageKey: storageKey,
    account: 'dana',
    vault: FileKeyVault('${tmp.path}/vault'),
  );

  test('H1 paging newest first, seven at a time, over three hours, with '
      'tied times, one id kept in two hours, and records changed between '
      'pages: every row once, in order', () async {
    final h = await open();
    final rng = Random(34);
    final conv = bytes('conversation');
    final other = bytes('another');
    final base = DateTime.utc(2026, 12, 28, 10);
    Uint8List id() =>
        Uint8List.fromList(List.generate(32, (_) => rng.nextInt(256)));
    final twice = id();
    for (var i = 0; i < 60; i++) {
      final time = base.add(Duration(seconds: rng.nextInt(5)));
      final due = base.add(Duration(minutes: 30 + rng.nextInt(170)));
      expect(
        await h.keep(
          conversation: i % 6 == 5 ? other : conv,
          id: id(),
          time: time,
          due: due,
          record: bytes('r$i'),
        ),
        isTrue,
      );
    }
    for (final hours in [1, 2]) {
      await h.keep(
        conversation: conv,
        id: twice,
        time: base,
        due: base.add(Duration(hours: hours)),
        record: bytes('twice$hours'),
      );
    }
    expect(h.hours.length, greaterThanOrEqualTo(3));
    final all = h.messages(conv, limit: 1000);
    expect(all, hasLength(52));
    for (var i = 1; i < all.length; i++) {
      expect(newestFirst(all[i - 1].place, all[i].place), lessThan(0));
    }
    final paged = <Kept>[];
    Place? from;
    while (true) {
      final page = h.messages(conv, olderThan: from, limit: 7);
      if (page.isEmpty) {
        break;
      }
      paged.addAll(page);
      from = page.last.place;
      // One row already shown and one not yet shown change meanwhile.
      await h.update(paged[rng.nextInt(paged.length)], bytes('changed'));
      await h.update(all[rng.nextInt(all.length)], bytes('changed'));
    }
    String key(Kept k) => '${k.hour}:${k.row}';
    expect([for (final k in paged) key(k)], [for (final k in all) key(k)]);
    expect({for (final k in paged) key(k)}, hasLength(52));
    await h.close();
  });

  test('H2 a blob mark is told from the other kinds, is kept through a '
      'close, and goes when the hour it is kept until has ended, not '
      'before', () async {
    var h = await open();
    final id = bytes('a blob hash');
    final until = DateTime.utc(2026, 12, 28, 10, 20);
    await h.mark(MarkKind.blob, id, until);
    await h.mark(MarkKind.taken, bytes('a server id'), until);
    expect(h.marked(MarkKind.blob, id), isTrue);
    for (final k in MarkKind.values) {
      if (k != MarkKind.blob) {
        expect(h.marked(k, id), isFalse, reason: '$k');
      }
    }
    expect(h.marked(MarkKind.blob, bytes('a server id')), isFalse);
    await h.close();
    h = await open();
    expect(h.marked(MarkKind.blob, id), isTrue);
    await h.purge(until);
    expect(h.marked(MarkKind.blob, id), isTrue);
    await h.purge(DateTime.utc(2026, 12, 28, 10, 59, 59, 999));
    expect(h.marked(MarkKind.blob, id), isTrue);
    await h.purge(DateTime.utc(2026, 12, 28, 11));
    expect(h.marked(MarkKind.blob, id), isFalse);
    expect(h.hours, isEmpty);
    await h.close();
  });

  test('H3 a row found, then purged, then its hour kept in again: an '
      'update through the stale handle changes nothing, and findId sees '
      'only the new row', () async {
    final h = await open();
    final conv = bytes('conversation');
    final due = DateTime.utc(2026, 12, 28, 10, 20);
    await h.keep(
      conversation: conv,
      id: bytes('row'),
      time: due,
      due: due,
      record: bytes('first'),
    );
    final stale = h.findId(bytes('row'))!;
    await h.purge(DateTime.utc(2026, 12, 28, 11));
    expect(h.findId(bytes('row')), isNull);
    await h.keep(
      conversation: conv,
      id: bytes('other'),
      time: due,
      due: due,
      record: bytes('second'),
    );
    await h.update(stale, bytes('overwritten'));
    final now = h.messages(conv);
    expect(now, hasLength(1));
    expect(String.fromCharCodes(now.single.record), 'second');
    expect(h.findId(bytes('row')), isNull);
    await h.close();
  });

  test('H4 keep, mark and purge called at once without waiting: each '
      'lands, the ended hour goes, the live hour stays, and the store '
      'opens again', () async {
    var h = await open();
    final conv = bytes('conversation');
    final early = DateTime.utc(2026, 12, 28, 10, 20);
    final later = DateTime.utc(2026, 12, 28, 13, 20);
    final calls = <Future<void>>[];
    for (var i = 0; i < 20; i++) {
      calls
        ..add(
          h.keep(
            conversation: conv,
            id: bytes('early$i'),
            time: early,
            due: early,
            record: bytes('e'),
          ),
        )
        ..add(
          h.keep(
            conversation: conv,
            id: bytes('later$i'),
            time: later,
            due: later,
            record: bytes('l'),
          ),
        )
        ..add(h.mark(MarkKind.blob, bytes('m$i'), i.isEven ? early : later));
      if (i == 10) {
        calls.add(h.purge(DateTime.utc(2026, 12, 28, 11)));
      }
    }
    await Future.wait(calls);
    await h.purge(DateTime.utc(2026, 12, 28, 11));
    expect(h.rotationPending, isFalse);
    expect(h.messages(conv, limit: 100), hasLength(20));
    expect(h.marked(MarkKind.blob, bytes('m1')), isTrue);
    expect(h.marked(MarkKind.blob, bytes('m0')), isFalse);
    await h.close();
    h = await open();
    expect(h.messages(conv, limit: 100), hasLength(20));
    expect(h.hours, [hourOf(later)]);
    await h.close();
  });
}
