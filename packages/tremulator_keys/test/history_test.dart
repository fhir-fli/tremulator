// The history store (F01-STEP3-PLAN.md): messages kept per hour under
// their own keys, deleted by destroying keys, with the rotation finished
// after a crash.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:tremulator_keys/file_vault.dart';
import 'package:tremulator_keys/memory_history.dart';
import 'package:tremulator_keys/src/history_io.dart' show secureDeleteOf;
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

const account = 'acct1';
final Uint8List conv = bytes('conversation-1');

class Phone {
  Phone(this.dir) : storageKey = randomKey();
  final Directory dir;
  final Uint8List storageKey;
  late final SlowVault vault = SlowVault('${dir.path}/vault');
  String get dbPath => '${dir.path}/keys.db';

  Future<History> open({Set<String> faults = const {}}) => openHistory(
    dbPath: dbPath,
    storageKey: storageKey,
    account: account,
    vault: vault,
    faults: faults,
  );
}

/// The stand-in vault, each seal taking [delay]: the phone's hardware is
/// slow enough for other calls to run while it works.
class SlowVault extends FileKeyVault {
  SlowVault(super.folder);
  Duration delay = Duration.zero;

  /// Set: [make] throws this instead of a KeysError, as platform code may.
  Error? makeThrows;

  @override
  Future<void> make(String name) async {
    final e = makeThrows;
    if (e != null) {
      throw e;
    }
    return super.make(name);
  }

  @override
  Future<Uint8List> seal(String name, Uint8List plain) async {
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    return super.seal(name, plain);
  }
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

  test('findId finds a message in any hour, and nothing once purged', () async {
    for (final h in [await p.open(), memoryHistory()]) {
      await keepText(h, 'early', at(base, 10));
      await keepText(h, 'late', at(base + 30, 10));
      expect(utf8.decode(h.findId(bytes('id-late'))!.record), 'late');
      expect(utf8.decode(h.findId(bytes('id-early'))!.record), 'early');
      expect(h.findId(bytes('id-none')), isNull);
      await h.purge(at(base + 1));
      expect(h.findId(bytes('id-early')), isNull);
      await h.close();
    }
  });

  test('move gives a row a new time, due time and record under its id: in '
      'its hour, and into a later hour, where a purge of the old hour '
      'leaves it; a copy an unfinished move left behind goes; a purged '
      'row is not moved', () async {
    for (final h in [await p.open(), memoryHistory()]) {
      final id = bytes('id-row');
      Future<void> keepRow(String text, DateTime due) async {
        await h.keep(
          conversation: bytes('conversation'),
          id: id,
          time: due.subtract(const Duration(hours: 1)),
          due: due,
          record: bytes(text),
        );
      }

      List<Kept> all() => [
        for (final k in h.messages(bytes('conversation')))
          if (utf8.decode(k.id) == 'id-row') k,
      ];
      await keepRow('one', at(base, 10));
      await keepText(h, 'other', at(base, 20));
      // In its hour.
      expect(
        await h.move(
          h.findId(id)!,
          time: at(base, 5),
          due: at(base, 40),
          record: bytes('two'),
        ),
        isTrue,
      );
      var k = all().single;
      expect(utf8.decode(k.record), 'two');
      expect(k.time, at(base, 5));
      expect(k.due, at(base, 40));
      expect(k.hour, base);
      // Into a later hour.
      await h.move(
        k,
        time: at(base + 2),
        due: at(base + 5, 30),
        record: bytes('three'),
      );
      k = all().single;
      expect(utf8.decode(k.record), 'three');
      expect(k.time, at(base + 2));
      expect(k.due, at(base + 5, 30));
      expect(k.hour, base + 5);
      expect(h.findId(id)!.hour, base + 5);
      expect(texts(h), contains('other'));
      // A copy an unfinished move left in an earlier hour.
      await keepRow('left behind', at(base + 3, 10));
      expect(all(), hasLength(2));
      expect(utf8.decode(h.findId(id)!.record), 'three');
      await h.move(
        h.findId(id)!,
        time: at(base + 4),
        due: at(base + 7),
        record: bytes('four'),
      );
      k = all().single;
      expect(utf8.decode(k.record), 'four');
      expect(k.hour, base + 7);
      // And a move that stays in its hour removes one too.
      await keepRow('left behind again', at(base + 6, 10));
      expect(all(), hasLength(2));
      await h.move(
        h.findId(id)!,
        time: at(base + 4, 30),
        due: at(base + 7, 30),
        record: bytes('four and a half'),
      );
      k = all().single;
      expect(utf8.decode(k.record), 'four and a half');
      expect(k.hour, base + 7);
      // The hours it left are purged; it stays.
      await h.purge(at(base + 6));
      expect(texts(h), isNot(contains('other')));
      expect(utf8.decode(all().single.record), 'four and a half');
      // Purged, it is not moved back in.
      final stale = all().single;
      await h.purge(at(base + 8));
      expect(all(), isEmpty);
      expect(
        await h.move(
          stale,
          time: at(base + 9),
          due: at(base + 12),
          record: bytes('five'),
        ),
        isFalse,
      );
      expect(all(), isEmpty);
      expect(h.findId(id), isNull);
      await h.close();
    }
  });

  test('dropping an outbox row whose number now holds another message '
      'does nothing', () async {
    for (final h in [await p.open(), memoryHistory()]) {
      final a = await h.queue(
        conversation: conv,
        id: bytes('a'),
        record: bytes('a'),
      );
      await h.dropQueued(a, bytes('a'));
      final b = await h.queue(
        conversation: conv,
        id: bytes('b'),
        record: bytes('b'),
      );
      await h.dropQueued(b, bytes('a'));
      expect([for (final q in h.outbox()) utf8.decode(q.record)], ['b']);
      await h.dropQueued(b, bytes('b'));
      expect(h.outbox(), isEmpty);
      await h.close();
    }
  });

  test('messages due at or before dueAfter are left out', () async {
    for (final h in [await p.open(), memoryHistory()]) {
      await keepText(h, 'due', at(base, 10));
      await keepText(h, 'edge', at(base, 20));
      await keepText(h, 'later', at(base + 3, 10));
      expect(
        [
          for (final k in h.messages(conv, dueAfter: at(base, 20)))
            utf8.decode(k.record),
        ],
        ['later'],
      );
      expect(h.messages(conv, dueAfter: at(base, 19)), hasLength(2));
      await h.close();
    }
  });

  test('paging by place reads every message once, even many sharing one '
      'second across two hours', () async {
    for (final h in [await p.open(), memoryHistory()]) {
      final shown = at(base - 240);
      // 60 messages with one shown time (one collect's answer), due in two
      // hours, kept in an interleaved order.
      for (var i = 0; i < 60; i++) {
        await h.keep(
          conversation: conv,
          id: bytes('same-$i'),
          time: shown,
          due: at(base + i % 2, i),
          record: bytes('m$i'),
        );
      }
      final read = <String>[];
      Place? olderThan;
      for (var pages = 0; pages < 10; pages++) {
        final page = h.messages(conv, olderThan: olderThan, limit: 7);
        if (page.isEmpty) {
          break;
        }
        read.addAll([for (final k in page) utf8.decode(k.record)]);
        olderThan = page.last.place;
      }
      expect(read, hasLength(60));
      expect(read.toSet(), hasLength(60));
      expect(read, [
        for (final k in h.messages(conv, limit: 100)) utf8.decode(k.record),
      ]);
      await h.close();
    }
  });

  test('a sent message keeps its place among messages of the same second '
      'when it moves from the outbox into history', () async {
    for (final h in [await p.open(), memoryHistory()]) {
      final shown = at(base - 240);
      for (var i = 0; i < 6; i++) {
        await h.keep(
          conversation: conv,
          id: bytes('k$i'),
          time: shown,
          due: at(base, i),
          record: bytes('k$i'),
        );
      }
      // Shown from the outbox (hour -1, its outbox row) before filing.
      final waiting = (time: shown, id: bytes('k3x'), hour: -1, row: 7);
      await h.keep(
        conversation: conv,
        id: bytes('k3x'),
        time: shown,
        due: at(base, 59),
        record: bytes('k3x'),
      );
      final filed = h.findId(bytes('k3x'))!.place;
      for (final k in h.messages(conv, limit: 100)) {
        if (k.record.length == 3 && utf8.decode(k.record) == 'k3x') {
          continue;
        }
        expect(
          newestFirst(waiting, k.place).sign,
          newestFirst(filed, k.place).sign,
          reason: utf8.decode(k.record),
        );
      }
      await h.close();
    }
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
    final row = await h.queue(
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
    await again.sentQueued(row, bytes('o1'), at(base + 2), at(base + 50));
    await again.finishSend(row, bytes('o1'));
    expect(again.outbox(), isEmpty);
    expect(again.find(bytes('o1'), at(base + 50))?.record, bytes('x'));
    await again.close();
  });

  test('outbox state survives a purge (the outbox key changes) and a '
      'reopen', () async {
    final h = await p.open();
    h.setOutboxState('s', bytes('when'));
    final before = h.wrap;
    await keepText(h, 'ended', at(base, 10));
    await h.purge(at(base + 1));
    expect(h.wrap, isNot(before));
    expect(h.outboxState('s'), bytes('when'));
    await h.close();
    final again = await p.open();
    expect(again.outboxState('s'), bytes('when'));
    again.setOutboxState('s', null);
    expect(again.outboxState('s'), isNull);
    await again.close();
  });

  test('secure_delete is on for every database the history opens', () async {
    // F01-STEP3-PLAN.md, "Proof": the probe is a test that prints the
    // value. SQLite3MultipleCiphers 2.8.0 defaults it to 0 (measured
    // 2026-12-27, lab/tool/bin/sqlite_defaults.dart).
    final h = await p.open();
    await keepText(h, 'one', at(base, 30));
    await h.queue(conversation: conv, id: bytes('q1'), record: bytes('x'));
    final values = secureDeleteOf(h);
    // ignore: avoid_print, the measurement is the printed value
    print('secure_delete per database: $values');
    expect(values.length, greaterThanOrEqualTo(3));
    expect(values, everyElement(1));
    await h.close();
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
      final row = await h.queue(
        conversation: conv,
        id: bytes('msg'),
        record: bytes(marker),
      );
      final copyA = Directory('${tmp.path}/copyA')..createSync();
      copyAll(p.dir, copyA);
      await h.sentQueued(row, bytes('msg'), at(base), at(base + 1, 10));
      await h.finishSend(row, bytes('msg'));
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
    // Each case ends the same way: the ended message gone from a copy of
    // the flash taken before the purge, the later one and the outbox still
    // there, the wrapping key moved on from 0 to 1 and the only one left.
    late Directory before;
    Future<void> check(History h) async {
      expect(texts(h), ['later']);
      expect(h.outbox().single.id, bytes('o1'));
      expect(h.wrap, 1);
      expect(h.rotationPending, isFalse);
      final wraps = await p.vault.names(wrapPrefix(account));
      expect(wraps, [wrapName(account, 1)]);
      expect(await attackerFinds('ended', [before, p.dir], p), isEmpty);
    }

    Future<History> setUpAndKill(Set<String> faults) async {
      final h = await p.open();
      await keepText(h, 'ended', at(base, 10));
      await keepText(h, 'later', at(base + 5, 10));
      await h.queue(conversation: conv, id: bytes('o1'), record: bytes('x'));
      await h.close();
      before = Directory('${tmp.path}/before')..createSync();
      copyAll(p.dir, before);
      final k = await p.open(faults: faults);
      await expectLater(k.purge(at(base + 1)), throwsA(isA<HistoryKilled>()));
      await k.close();
      return p.open();
    }

    for (final step in ['step1', 'step2', 'step3', 'step4']) {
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
        await h.queue(conversation: conv, id: bytes('o1'), record: bytes('x'));
        await h.close();
        before = Directory('${tmp.path}/before')..createSync();
        copyAll(p.dir, before);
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
      await h.queue(conversation: conv, id: bytes('o1'), record: bytes('x'));
      before = Directory('${tmp.path}/before')..createSync();
      copyAll(p.dir, before);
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
        await h.queue(conversation: conv, id: bytes('o1'), record: bytes('x'));
        before = Directory('${tmp.path}/before')..createSync();
        copyAll(p.dir, before);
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

  group('calls at the same time', () {
    test('a purge and a new hour at once leave a store that reopens', () async {
      p.vault.delay = const Duration(milliseconds: 200);
      final h = await p.open();
      await keepText(h, 'ended', at(base, 10));
      final newHour = keepText(h, 'new', at(base + 7, 10));
      final purge = h.purge(at(base + 1));
      await Future.wait([newHour, purge]);
      expect(texts(h), ['new']);
      expect(h.hours, [base + 7]);
      await h.close();
      p.vault.delay = Duration.zero;
      final again = await p.open();
      expect(texts(again), ['new']);
      await again.close();
    });

    test('two new hours at once are both kept', () async {
      p.vault.delay = const Duration(milliseconds: 100);
      final h = await p.open();
      await Future.wait([
        keepText(h, 'one', at(base + 1, 10)),
        keepText(h, 'two', at(base + 2, 10)),
      ]);
      expect(h.hours, [base + 1, base + 2]);
      await h.close();
      p.vault.delay = Duration.zero;
      final again = await p.open();
      expect(texts(again), unorderedEquals(['one', 'two']));
      await again.close();
    });
  });

  test(
    'a message the server took is not carried into the next outbox',
    () async {
      const marker = 'TAKENSECRET-77';
      final h = await p.open();
      await keepText(h, 'stays', at(base + 30));
      final row = await h.queue(
        conversation: conv,
        id: bytes('t1'),
        record: bytes(marker),
      );
      // Taken, but the move into history never ran (a crash, a refusal).
      await h.sentQueued(row, bytes('t1'), at(base), at(base, 30));
      final copy = Directory('${tmp.path}/copy')..createSync();
      copyAll(p.dir, copy);
      await h.purge(at(base + 2));
      expect(h.outbox(), isEmpty);
      await h.close();
      expect(await attackerFinds(marker, [copy, p.dir], p), isEmpty);
    },
  );

  test(
    "account a never takes account a-'s wrapping keys for its own",
    () async {
      final dash = await openHistory(
        dbPath: '${p.dir.path}/dash.db',
        storageKey: p.storageKey,
        account: 'a-',
        vault: p.vault,
      );
      await dash.close();
      final plain = await openHistory(
        dbPath: '${p.dir.path}/plain.db',
        storageKey: p.storageKey,
        account: 'a',
        vault: p.vault,
      );
      await keepText(plain, 'ended', at(base, 10));
      await plain.purge(at(base + 1));
      await plain.close();
      final again = await openHistory(
        dbPath: '${p.dir.path}/dash.db',
        storageKey: p.storageKey,
        account: 'a-',
        vault: p.vault,
      );
      expect(again.wrap, 0);
      await again.close();
    },
  );

  test('a wiped store leaves no wrapping key to be taken up again', () async {
    final h = await p.open();
    for (var i = 0; i < 3; i++) {
      await keepText(h, 'm$i', at(base + i, 10));
      await h.purge(at(base + i + 1));
    }
    expect(h.wrap, 3);
    await h.close();
    File('${p.dbPath}.ages').deleteSync();
    final fresh = await p.open();
    expect(fresh.wrap, 0);
    expect(await p.vault.names(wrapPrefix(account)), [wrapName(account, 0)]);
    await fresh.close();
  });

  test('a vault that refuses at open still shows history; the next purge '
      'finishes the rotation', () async {
    final h = await p.open();
    await keepText(h, 'ended', at(base, 10));
    await keepText(h, 'later', at(base + 5, 10));
    final k = await p.open(faults: {'step1'});
    await h.close();
    await expectLater(k.purge(at(base + 1)), throwsA(isA<HistoryKilled>()));
    await k.close();
    p.vault.refused.add('make');
    final shown = await p.open();
    expect(texts(shown), ['later']);
    expect(shown.rotationPending, isTrue);
    p.vault.refused.clear();
    await shown.purge(at(base + 1));
    expect(shown.rotationPending, isFalse);
    expect(shown.wrap, 1);
    expect(await p.vault.names(wrapPrefix(account)), [wrapName(account, 1)]);
    await shown.close();
  });

  group('a rotation stopped by any failure still shows history at open', () {
    Future<void> stopAtStep1() async {
      final h = await p.open();
      await keepText(h, 'ended', at(base, 10));
      await keepText(h, 'later', at(base + 5, 10));
      await h.close();
      final k = await p.open(faults: {'step1'});
      await expectLater(k.purge(at(base + 1)), throwsA(isA<HistoryKilled>()));
      await k.close();
    }

    test('the vault throws something other than a KeysError', () async {
      await stopAtStep1();
      p.vault.makeThrows = StateError('platform refused make');
      final shown = await p.open();
      expect(texts(shown), ['later']);
      expect(shown.rotationPending, isTrue);
      p.vault.makeThrows = null;
      await shown.purge(at(base + 1));
      expect(shown.rotationPending, isFalse);
      await shown.close();
    });

    test(
      'SQLite cannot make the new outbox file (a folder in its place)',
      () async {
        await stopAtStep1();
        final blocker = Directory('${p.dbPath}.hours/o1.db')..createSync();
        final shown = await p.open();
        expect(texts(shown), ['later']);
        expect(shown.rotationPending, isTrue);
        blocker.deleteSync();
        await shown.purge(at(base + 1));
        expect(shown.rotationPending, isFalse);
        expect(shown.wrap, 1);
        await shown.close();
      },
    );
  });

  test('the outbox still works after step 3 fails', () async {
    final h = await p.open();
    await keepText(h, 'ended', at(base, 10));
    await h.queue(conversation: conv, id: bytes('o1'), record: bytes('x'));
    p.vault.refused.add('seal ${wrapName(account, 1)}');
    await expectLater(h.purge(at(base + 1)), throwsA(isA<KeysError>()));
    await h.queue(conversation: conv, id: bytes('o2'), record: bytes('y'));
    expect(h.outbox().map((q) => String.fromCharCodes(q.id)), ['o1', 'o2']);
    p.vault.refused.clear();
    await h.purge(at(base + 1));
    expect(h.wrap, 1);
    expect(h.outbox(), hasLength(2));
    await h.close();
  });

  test(
    'an update from before a purge never lands on a later message',
    () async {
      final h = await p.open();
      await keepText(h, 'old', at(base, 10));
      final old = h.find(bytes('id-old'), at(base, 10))!;
      await h.purge(at(base + 1));
      await keepText(h, 'late', at(base, 20));
      await h.update(old, bytes('OVERWRITTEN'));
      expect(texts(h), ['late']);
      await h.close();
    },
  );

  test("a row's floor time is carried into the next outbox", () async {
    final h = await p.open();
    await keepText(h, 'ended', at(base, 10));
    await h.queue(
      conversation: conv,
      id: bytes('o1'),
      record: bytes('x'),
      boot: 4,
      uptime: const Duration(hours: 2),
      floor: at(base, 5),
    );
    await h.purge(at(base + 1));
    expect(h.wrap, 1);
    expect(h.outbox().single.floor, at(base, 5));
    await h.close();
    final again = await p.open();
    expect(again.outbox().single.floor, at(base, 5));
    await again.close();
  });
}
