// The history store (F01-STEP3-PLAN.md): messages kept per hour under
// their own keys, deleted by destroying keys, with the rotation finished
// after a crash.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:tremulator_keys/file_vault.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

const account = 'acct1';
final Uint8List conv = bytes('conversation-1');

class Phone {
  Phone(this.dir) : storageKey = randomKey();
  final Directory dir;
  final Uint8List storageKey;
  late final FileKeyVault vault = FileKeyVault('${dir.path}/vault');
  String get dbPath => '${dir.path}/keys.db';

  Future<History> open({Set<String> faults = const {}}) => openHistory(
    dbPath: dbPath,
    storageKey: storageKey,
    account: account,
    vault: vault,
    faults: faults,
  );
}

DateTime at(int hour, [int minute = 0]) => DateTime.fromMillisecondsSinceEpoch(
  hour * 3600000 + minute * 60000,
  isUtc: true,
);

const base = 490000; // an hour in 2025

Future<void> keepText(History h, String text, DateTime due) => h.keep(
  conversation: conv,
  id: bytes('id-$text'),
  time: due.subtract(const Duration(days: 10)),
  due: due,
  record: bytes(text),
);

List<String> texts(History h) => [
  for (final k in h.messages(conv)) utf8.decode(k.record),
];

/// Every file under [from], copied to [to]: what someone who images the
/// flash at that moment holds.
void copyAll(Directory from, Directory to) {
  for (final e in from.listSync(recursive: true).whereType<File>()) {
    final rel = e.path.substring(from.path.length);
    if (rel.startsWith('/vault')) {
      continue;
    }
    final dest = File('${to.path}$rel')..parent.createSync(recursive: true);
    e.copySync(dest.path);
  }
}

String hex(List<int> b) =>
    [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();

/// What the attacker can read of [marker] from the files in [copies]:
/// they hold the storage key, every key still in [vault], and so every
/// hour and outbox key any ring in any copy (or the live files) opens to.
Future<List<String>> attackerFinds(
  String marker,
  List<Directory> copies,
  Phone p,
) async {
  final found = <String>[];
  final wraps = await p.vault.names(wrapPrefix(account));
  final keys = <Uint8List>[];
  final dbFiles = [
    for (final d in copies)
      for (final f in d.listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.db') || f.path.endsWith('.ages')) f,
  ];
  // Rings: in every copy's key-ages file, under the storage key.
  for (final f in dbFiles.where((f) => f.path.endsWith('.ages'))) {
    final db = sqlite3.open(f.path);
    try {
      db.execute("PRAGMA key = '${hex(p.storageKey)}'");
      for (final r in db.select('SELECT sealed FROM ring')) {
        for (final w in wraps) {
          try {
            final ring = await p.vault.open(
              w,
              Uint8List.fromList(r['sealed'] as List<int>),
            );
            for (var i = 0; i < ring.length; i += 40) {
              keys.add(ring.sublist(i + 8, i + 40));
            }
          } on KeysError {
            // This wrapping key did not seal it.
          }
        }
      }
    } on SqliteException {
      // Not readable.
    } finally {
      db.close();
    }
  }
  // Every hour and outbox file in every copy, under every key found.
  for (final f in dbFiles.where((f) => f.path.endsWith('.db'))) {
    final raw = latin1.decode(f.readAsBytesSync());
    if (raw.contains(marker)) {
      found.add('${f.path}: in the clear');
    }
    for (final k in keys) {
      final db = sqlite3.open(f.path);
      try {
        db
          ..execute("PRAGMA cipher = 'chacha20'")
          ..execute('PRAGMA key = "x\'${hex(k)}\'"');
        final tables = db.select(
          "SELECT name FROM sqlite_master WHERE type = 'table'",
        );
        for (final t in tables) {
          for (final r in db.select('SELECT * FROM ${t['name']}')) {
            for (final v in r.values) {
              final s = v is List<int> ? latin1.decode(v) : '$v';
              if (s.contains(marker)) {
                found.add('${f.path}: opened');
              }
            }
          }
        }
      } on SqliteException {
        // Wrong key.
      } finally {
        db.close();
      }
    }
  }
  // Journals left beside the copies.
  for (final d in copies) {
    for (final f in d.listSync(recursive: true).whereType<File>()) {
      if (f.path.endsWith('-journal') &&
          latin1.decode(f.readAsBytesSync()).contains(marker)) {
        found.add('${f.path}: journal in the clear');
      }
    }
  }
  return found;
}

void main() {
  late Directory tmp;
  late Phone p;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('history');
    p = Phone(Directory('${tmp.path}/phone')..createSync());
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('messages read back after the store is closed and reopened', () async {
    final h = await p.open();
    await keepText(h, 'first', at(base, 10));
    await keepText(h, 'second', at(base + 3, 10));
    await h.close();
    final again = await p.open();
    expect(texts(again), ['second', 'first']);
    await again.close();
  });

  test('a message with the same id in the same hour is kept once', () async {
    final h = await p.open();
    await keepText(h, 'one', at(base, 10));
    final second = await h.keep(
      conversation: conv,
      id: bytes('id-one'),
      time: at(base),
      due: at(base, 20),
      record: bytes('other'),
    );
    expect(second, isFalse);
    expect(texts(h), ['one']);
    await h.close();
  });

  test(
    'a purge deletes ended hours only, and replaces the wrapping key',
    () async {
      final h = await p.open();
      await keepText(h, 'ended', at(base, 10));
      await keepText(h, 'later', at(base + 1, 30));
      final before = h.wrap;
      await h.purge(at(base + 1, 5));
      expect(texts(h), ['later']);
      expect(h.wrap, before + 1);
      expect(await p.vault.names(wrapPrefix(account)), [
        wrapName(account, before + 1),
      ]);
      // A purge with nothing ended does not rotate.
      await h.purge(at(base + 1, 40));
      expect(h.wrap, before + 1);
      await h.close();
      final again = await p.open();
      expect(texts(again), ['later']);
      await again.close();
    },
  );

  test('the hour boundary: a message due at H:59 stays until H+1:00', () async {
    final h = await p.open();
    await keepText(h, 'edge', at(base, 59));
    await h.purge(at(base, 59).add(const Duration(seconds: 59)));
    expect(texts(h), ['edge']);
    await h.purge(at(base + 1));
    expect(texts(h), isEmpty);
    await h.close();
  });

  test('marks are found in any hour and go with their hour', () async {
    final h = await p.open();
    await h.mark(MarkKind.handed, bytes('m1'), at(base + 5));
    expect(h.marked(MarkKind.handed, bytes('m1')), isTrue);
    expect(h.marked(MarkKind.taken, bytes('m1')), isFalse);
    await h.purge(at(base + 6));
    expect(h.marked(MarkKind.handed, bytes('m1')), isFalse);
    await h.close();
  });

  test('the outbox survives a purge and a reopen, and moves on send', () async {
    final h = await p.open();
    final row = h.queue(
      conversation: conv,
      id: bytes('o1'),
      record: bytes('x'),
    );
    await keepText(h, 'ended', at(base, 10));
    await h.purge(at(base + 1));
    expect(h.outbox().single.row, row);
    await h.close();
    final again = await p.open();
    expect(again.outbox().single.row, row);
    again.sentQueued(row, at(base + 2), at(base + 50));
    await again.finishSend(row);
    expect(again.outbox(), isEmpty);
    expect(again.find(bytes('o1'), at(base + 50))?.record, bytes('x'));
    await again.close();
  });

  group('erase, the attacker view', () {
    // Two copies of the flash: one while the message is still in the
    // outbox, one just before the purge after it was sent. The attacker
    // also holds the live files, the storage key and every vault key that
    // still exists.
    Future<List<String>> run({Set<String> faults = const {}}) async {
      const marker = 'PATIENTSECRET-4417';
      final h = await p.open(faults: faults);
      // Something kept past the purge, so the live ring is not empty.
      await keepText(h, 'stays', at(base + 30));
      final row = h.queue(
        conversation: conv,
        id: bytes('msg'),
        record: bytes(marker),
      );
      final copyA = Directory('${tmp.path}/copyA')..createSync();
      copyAll(p.dir, copyA);
      h.sentQueued(row, at(base), at(base + 1, 10));
      await h.finishSend(row);
      final copyB = Directory('${tmp.path}/copyB')..createSync();
      copyAll(p.dir, copyB);
      await h.purge(at(base + 2));
      expect(texts(h), ['stays']);
      await h.close();
      return attackerFinds(marker, [copyA, copyB, p.dir], p);
    }

    test('nothing of a purged message can be read from either copy', () async {
      expect(await run(), isEmpty);
    });

    test(
      'with step 4 turned off, the message reads from the second copy',
      () async {
        final found = await run(faults: {'skip-step4'});
        expect(found.where((f) => f.contains('copyB')), isNotEmpty);
      },
    );

    test(
      'with the outbox key kept, the message reads from the first copy',
      () async {
        final found = await run(faults: {'keep-outbox-key'});
        expect(found.where((f) => f.contains('copyA')), isNotEmpty);
      },
    );
  });

  group('rotation stopped part way', () {
    Future<void> check(History h) async {
      expect(texts(h), ['later']);
      expect(h.outbox().single.id, bytes('o1'));
      final wraps = await p.vault.names(wrapPrefix(account));
      expect(wraps, [wrapName(account, h.wrap)]);
    }

    Future<History> setUpAndKill(Set<String> faults) async {
      final h = await p.open();
      await keepText(h, 'ended', at(base, 10));
      await keepText(h, 'later', at(base + 5, 10));
      h.queue(conversation: conv, id: bytes('o1'), record: bytes('x'));
      await h.close();
      final k = await p.open(faults: faults);
      await expectLater(k.purge(at(base + 1)), throwsA(isA<HistoryKilled>()));
      await k.close();
      return p.open();
    }

    for (final step in ['step1', 'step2', 'step3']) {
      test('killed after $step: reopening finishes it', () async {
        final h = await setUpAndKill({step});
        await check(h);
        await h.close();
      });
    }

    test(
      'killed after step 2, and again after step 2 while finishing',
      () async {
        final h = await p.open();
        await keepText(h, 'ended', at(base, 10));
        await keepText(h, 'later', at(base + 5, 10));
        h.queue(conversation: conv, id: bytes('o1'), record: bytes('x'));
        await h.close();
        final k = await p.open(faults: {'step2'});
        await expectLater(k.purge(at(base + 1)), throwsA(isA<HistoryKilled>()));
        await k.close();
        await expectLater(
          p.open(faults: {'step2'}),
          throwsA(isA<HistoryKilled>()),
        );
        final last = await p.open();
        await check(last);
        await last.close();
      },
    );

    test('the vault refuses step 2: the next open finishes it', () async {
      final h = await p.open();
      await keepText(h, 'ended', at(base, 10));
      await keepText(h, 'later', at(base + 5, 10));
      h.queue(conversation: conv, id: bytes('o1'), record: bytes('x'));
      p.vault.refused.add('make');
      await expectLater(h.purge(at(base + 1)), throwsA(isA<KeysError>()));
      await h.close();
      p.vault.refused.clear();
      final again = await p.open();
      await check(again);
      await again.close();
    });

    test(
      'the vault refuses step 4: the next purge or open deletes the key',
      () async {
        final h = await p.open();
        await keepText(h, 'ended', at(base, 10));
        await keepText(h, 'later', at(base + 5, 10));
        h.queue(conversation: conv, id: bytes('o1'), record: bytes('x'));
        p.vault.refused.add('delete');
        await expectLater(h.purge(at(base + 1)), throwsA(isA<KeysError>()));
        await h.close();
        expect(await p.vault.names(wrapPrefix(account)), hasLength(2));
        p.vault.refused.clear();
        final again = await p.open();
        await check(again);
        await again.close();
      },
    );
  });

  test('two accounts on one phone keep their own wrapping keys', () async {
    final other = await openHistory(
      dbPath: '${p.dir.path}/other.db',
      storageKey: p.storageKey,
      account: 'acct2',
      vault: p.vault,
    );
    final h = await p.open();
    await keepText(h, 'ended', at(base, 10));
    await h.purge(at(base + 1));
    expect(await p.vault.names(wrapPrefix('acct2')), [wrapName('acct2', 0)]);
    await other.close();
    await h.close();
  });
}
