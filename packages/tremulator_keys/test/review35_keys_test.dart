// Thirty-fifth fresh review of F01 step 3 (2026-12-29, against 7a69ad51):
// History.move beside a purge, and with the copies an unfinished move
// leaves. The client's use of it is attacked in
// tremulator_client/test/review35_test.dart (A1).
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_keys/file_vault.dart';
import 'package:tremulator_keys/memory_history.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

/// The stand-in vault, whose next seal can be held: the phone's hardware
/// takes as long as it takes, and other calls run meanwhile.
class HeldVault extends FileKeyVault {
  HeldVault(super.folder);
  Completer<void>? _hold;
  int held = 0;

  void Function() holdNextSeal() {
    final h = _hold = Completer<void>();
    return h.complete;
  }

  @override
  Future<Uint8List> seal(String name, Uint8List plain) async {
    final h = _hold;
    if (h != null) {
      _hold = null;
      held++;
      await h.future;
    }
    return super.seal(name, plain);
  }
}

DateTime at(int hour, [int minute = 0]) => DateTime.fromMillisecondsSinceEpoch(
  hour * 3600000 + minute * 60000,
  isUtc: true,
);

const base = 490000; // an hour in 2025

void main() {
  late Directory dir;
  late HeldVault vault;
  final key = randomKey();
  setUp(() {
    dir = Directory.systemTemp.createTempSync('review35keys');
    vault = HeldVault('${dir.path}/vault');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<History> open() => openHistory(
    dbPath: '${dir.path}/keys.db',
    storageKey: key,
    account: 'acct1',
    vault: vault,
  );

  final conv = bytes('conversation');
  final id = bytes('id-row');

  test(
    'a move asked for while a purge of the hour its row is in is at the key '
    'hardware (the row found a moment before): the row is in no hour '
    'afterwards, the caller is given no sign, and the store reopens',
    () async {
      final h = await open();
      await h.keep(
        conversation: conv,
        id: id,
        time: at(base, 5),
        due: at(base, 30),
        record: bytes('one'),
      );
      await h.keep(
        conversation: conv,
        id: bytes('id-other'),
        time: at(base + 3),
        due: at(base + 240),
        record: bytes('other'),
      );
      final release = vault.holdNextSeal();
      final purge = h.purge(at(base + 2));
      // The purge is in the queue, waiting on the hardware.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(vault.held, 1);
      final found = h.findId(id);
      expect(found, isNotNull, reason: 'the hour is not gone yet');
      final move = h.move(
        found!,
        time: at(base + 2),
        due: at(base + 242),
        record: bytes('two'),
      );
      release();
      await purge;
      // Completes normally: nothing tells the caller the row was not moved.
      await move;
      expect(h.findId(id), isNull);
      expect(h.messages(conv).map((k) => String.fromCharCodes(k.record)), [
        'other',
      ]);
      await h.close();
      final again = await open();
      expect(again.findId(id), isNull);
      expect(again.messages(conv), hasLength(1));
      await again.close();
    },
  );

  test('two copies of a row (a move a death cut short), and the next move '
      'is given the older copy: one copy afterwards, with the new record, '
      'on disk and in memory alike where memory can hold two', () async {
    final h = await open();
    await h.keep(
      conversation: conv,
      id: id,
      time: at(base, 5),
      due: at(base, 30),
      record: bytes('old'),
    );
    await h.keep(
      conversation: conv,
      id: id,
      time: at(base + 1, 5),
      due: at(base + 4, 30),
      record: bytes('new'),
    );
    final copies = h.messages(conv);
    expect(copies, hasLength(2));
    final older = copies.firstWhere((k) => k.hour == base);
    await h.move(
      older,
      time: at(base + 2),
      due: at(base + 6),
      record: bytes('moved'),
    );
    final after = h.messages(conv);
    expect(after.map((k) => String.fromCharCodes(k.record)), ['moved']);
    expect(after.single.hour, base + 6);
    expect(String.fromCharCodes(h.findId(id)!.record), 'moved');
    await h.close();
  });

  test('a move into an earlier hour (the interface allows it): one copy, '
      'found by findId, on disk and in memory alike', () async {
    for (final h in [await open(), memoryHistory()]) {
      await h.keep(
        conversation: conv,
        id: id,
        time: at(base + 3),
        due: at(base + 9, 30),
        record: bytes('late'),
      );
      await h.move(
        h.findId(id)!,
        time: at(base + 1),
        due: at(base + 5, 30),
        record: bytes('earlier'),
      );
      final all = h.messages(conv);
      expect(all.map((k) => String.fromCharCodes(k.record)), ['earlier']);
      expect(all.single.hour, base + 5);
      expect(h.findId(id)!.hour, base + 5);
      expect(h.findId(id)!.time, at(base + 1));
      await h.purge(at(base + 6));
      expect(h.findId(id), isNull);
      await h.close();
    }
  });
}
