import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_keys/src/age_store_io.dart';
import 'package:tremulator_keys/src/mls_message.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

/// DECISIONS.md D22: each phone keeps, per conversation, how long it has
/// held its own key and how many chat messages it has sent under it, in a
/// file encrypted under the storage key.
void main() {
  var clock = DateTime.utc(2026, 12, 15, 9);
  DateTime now() => clock;

  Future<KeyStore> at(String name) async => KeyStore.open(
    dbPath: ':memory:',
    storageKey: randomKey(),
    identity: await Identity.create(name),
    now: now,
  );

  setUp(() => clock = DateTime.utc(2026, 12, 15, 9));

  test('a started conversation counts its key from the start', () async {
    final alice = await at('alice-phone');
    final a = await alice.start();
    clock = clock.add(const Duration(hours: 5));
    final age = await a.keyAge();
    expect(age.since, DateTime.utc(2026, 12, 15, 9));
    expect(age.sent, 0);
    await alice.close();
  });

  test('a joined conversation counts its key from when the key package '
      'was made, not from the join', () async {
    final alice = await at('alice-phone');
    final bob = await at('bob-phone');
    final kp = await bob.makeKeyPackage();
    clock = clock.add(const Duration(days: 3));
    final a = await alice.start();
    final change = await a.add([kp]);
    await a.confirm();
    final b = await bob.join(change.welcome!);
    expect((await b.keyAge()).since, DateTime.utc(2026, 12, 15, 9));
    await alice.close();
    await bob.close();
  });

  test('sends are counted, and a key change of its own starts the count '
      'and the clock again', () async {
    final alice = await at('alice-phone');
    final bob = await at('bob-phone');
    final (a, _) = await pair(alice, bob);
    for (var i = 0; i < 3; i++) {
      await a.countSent();
    }
    expect((await a.keyAge()).sent, 3);
    clock = clock.add(const Duration(days: 2));
    await a.refreshKeys();
    // Held, not applied: the old key is still the one in use.
    expect((await a.keyAge()).sent, 3);
    await a.confirm();
    // Read a day later: the clock started at the change, not at the read.
    clock = clock.add(const Duration(days: 1));
    final age = await a.keyAge();
    expect(age.sent, 0);
    expect(age.since, DateTime.utc(2026, 12, 17, 9));
    await alice.close();
    await bob.close();
  });

  test("another member's key change does not reset this phone's", () async {
    final alice = await at('alice-phone');
    final bob = await at('bob-phone');
    final (a, b) = await pair(alice, bob);
    await a.countSent();
    final before = await a.keyAge();
    clock = clock.add(const Duration(days: 1));
    final change = await b.refreshKeys();
    await b.confirm();
    await a.receive(change.commit);
    final after = await a.keyAge();
    expect(after.since, before.since);
    expect(after.sent, 1);
    await alice.close();
    await bob.close();
  });

  test('a rejoin counts its new key from the rejoin', () async {
    final alice = await at('alice-phone');
    final bob = await at('bob-phone');
    final (a, b) = await pair(alice, bob);
    await b.countSent();
    clock = clock.add(const Duration(days: 4));
    final snapshot = await a.snapshot();
    final trusted = [for (final m in await b.members()) m.publicKey];
    await b.destroy();
    final rejoined = await bob.rejoin(snapshot, id: b.id, trusted: trusted);
    clock = clock.add(const Duration(hours: 1));
    final age = await rejoined.conversation.keyAge();
    expect(age.since, DateTime.utc(2026, 12, 19, 9));
    expect(age.sent, 0);
    await alice.close();
    await bob.close();
  });

  test('ages survive close and reopen; the file is encrypted and the wrong '
      'key opens nothing', () async {
    final dir = Directory('${Directory.current.path}/build/keys_test')
      ..createSync(recursive: true);
    final path = '${dir.path}/ages.db';
    fresh(path);
    final key = randomKey();
    final id = await Identity.create('alice-phone');
    var alice = await KeyStore.open(
      dbPath: path,
      storageKey: key,
      identity: id,
      now: now,
    );
    final bob = await at('bob-phone');
    final (a, _) = await pair(alice, bob);
    for (var i = 0; i < 7; i++) {
      await a.countSent();
    }
    await alice.close();

    final file = File('$path.ages').readAsBytesSync();
    // A plain SQLite file starts with this header (sqlite.org fileformat2,
    // section 1.3.1); an encrypted one does not.
    expect(
      utf8.decode(file.sublist(0, 15), allowMalformed: true),
      isNot('SQLite format 3'),
    );
    expect(_contains(file, a.id), isFalse);

    expect(
      () => openAgeStore(dbPath: path, storageKey: randomKey()),
      throwsA(isA<KeysError>()),
    );

    clock = clock.add(const Duration(days: 6));
    alice = await KeyStore.open(
      dbPath: path,
      storageKey: key,
      identity: id,
      now: now,
    );
    final age = await alice.conversation(a.id).keyAge();
    expect(age.sent, 7);
    expect(age.since, DateTime.utc(2026, 12, 15, 9));
    await alice.close();
    await bob.close();
  });

  test('destroying a conversation forgets its age', () async {
    final dir = Directory('${Directory.current.path}/build/keys_test')
      ..createSync(recursive: true);
    final path = '${dir.path}/forget.db';
    fresh(path);
    final key = randomKey();
    final alice = await KeyStore.open(
      dbPath: path,
      storageKey: key,
      identity: await Identity.create('alice-phone'),
      now: now,
    );
    final bob = await at('bob-phone');
    final (a, _) = await pair(alice, bob);
    await a.countSent();
    await a.destroy();
    await alice.close();
    final ages = openAgeStore(dbPath: path, storageKey: key);
    expect(ages.row(a.id), isNull);
    ages.close();
    await bob.close();
  });

  test('key packages older than their lifetime are forgotten at open; '
      'younger ones are kept', () async {
    final dir = Directory('${Directory.current.path}/build/keys_test')
      ..createSync(recursive: true);
    final path = '${dir.path}/packages.db';
    fresh(path);
    final key = randomKey();
    final id = await Identity.create('bob-phone');
    var bob = await KeyStore.open(
      dbPath: path,
      storageKey: key,
      identity: id,
      now: now,
    );
    // makeKeyPackage wraps the package in an MLSMessage, whose version and
    // wire_format (2 bytes each, RFC 9420 section 6) come first.
    Uint8List leafOf(Uint8List message) =>
        leafKeyOfPackage(Uint8List.sublistView(message, 4));
    final old = leafOf(await bob.makeKeyPackage());
    clock = clock.add(const Duration(days: 1));
    final young = leafOf(await bob.makeKeyPackage());
    await bob.close();

    // One second past the first package's lifetime; inside the second's.
    clock = DateTime.utc(2026, 12, 15, 9).add(
      keyPackageLifetime + const Duration(seconds: 1),
    );
    bob = await KeyStore.open(
      dbPath: path,
      storageKey: key,
      identity: id,
      now: now,
    );
    await bob.close();
    final ages = openAgeStore(dbPath: path, storageKey: key);
    expect(ages.takePackage(old), isNull);
    expect(ages.takePackage(young), DateTime.utc(2026, 12, 16, 9));
    ages.close();
  });

  test('an open that fails leaves no file of it open', () async {
    // What this process holds open, by the kernel's own list.
    List<String> held() => [
      // Links not followed: followed, the listing itself threw when a
      // descriptor another test file had open closed meanwhile (2 runs
      // of 4, 2026-12-30); [_target] already allows for that.
      for (final fd in Directory(
        '/proc/self/fd',
      ).listSync(followLinks: false))
        ?_target(fd.path),
    ];
    final dir = Directory('${Directory.current.path}/build/keys_test')
      ..createSync(recursive: true);
    final path = '${dir.path}/failed.db';
    fresh(path);
    final id = await Identity.create('alice-phone');
    await (await KeyStore.open(
      dbPath: path,
      storageKey: randomKey(),
      identity: id,
    )).close();
    // The key ages gone, so they open under a new key; the MLS store then
    // refuses that key.
    File('$path.ages').deleteSync();
    await expectLater(
      KeyStore.open(dbPath: path, storageKey: randomKey(), identity: id),
      throwsA(isA<KeysError>()),
    );
    expect(held(), isNotEmpty);
    expect(held().where((f) => f.startsWith(path)), isEmpty);

    // Both open, then the key ages cannot be written: the MLS store, open
    // by then, is closed too.
    fresh(path);
    final key = randomKey();
    await (await KeyStore.open(
      dbPath: path,
      storageKey: key,
      identity: id,
    )).close();
    final ages = File('$path.ages');
    Process.runSync('chmod', ['444', ages.path]);
    addTearDown(() => Process.runSync('chmod', ['644', ages.path]));
    await expectLater(
      KeyStore.open(dbPath: path, storageKey: key, identity: id),
      throwsA(isA<KeysError>()),
    );
    expect(held().where((f) => f.startsWith(path)), isEmpty);
  }, testOn: 'linux');

  test('refuses to run on an SQLite without encryption, and writes no '
      'file', () async {
    // An app whose pubspec does not select SQLite3MultipleCiphers, here
    // one that loads the system's plain SQLite: the fallback the check is
    // for.
    final system = Process.runSync('ldconfig', ['-p']).stdout as String;
    final lib = RegExp(
      r'libsqlite3\.so\.0 \(libc6,x86-64\) => (\S+)',
    ).firstMatch(system)?.group(1);
    if (lib == null) {
      markTestSkipped('no system libsqlite3.so.0 to load');
      return;
    }
    final app = Directory('${Directory.current.path}/build/plain_sqlite_app');
    if (app.existsSync()) {
      app.deleteSync(recursive: true);
    }
    Directory('${app.path}/bin').createSync(recursive: true);
    addTearDown(() => app.deleteSync(recursive: true));
    File('${app.path}/pubspec.yaml').writeAsStringSync(
      [
        'name: plain_sqlite_app',
        'publish_to: none',
        'environment:',
        '  sdk: ^3.10.0',
        'dependencies:',
        '  tremulator_keys:',
        '    path: ../..',
        'hooks:',
        '  user_defines:',
        '    sqlite3:',
        '      source: system',
        '      name: $lib',
        '',
      ].join('\n'),
    );
    File('${app.path}/bin/open.dart').writeAsStringSync(
      [
        '// Run as a process by key_age_test.dart; it prints its answer.',
        '// ignore_for_file: avoid_print',
        "import 'dart:typed_data';",
        "import 'package:tremulator_keys/src/age_store_io.dart';",
        "import 'package:tremulator_keys/tremulator_keys.dart';",
        'void main(List<String> args) {',
        '  try {',
        '    openAgeStore(dbPath: args.single, storageKey: Uint8List(32))',
        '        .close();',
        "    print('opened');",
        '  } on KeysError catch (e) {',
        r"    print('refused: ${e.message}');",
        '  }',
        '}',
        '',
      ].join('\n'),
    );
    final get = Process.runSync('dart', [
      'pub',
      'get',
      '--offline',
    ], workingDirectory: app.path);
    expect(get.exitCode, 0, reason: '${get.stdout}${get.stderr}');
    final db = '${app.path}/plain.db';
    final run = Process.runSync('dart', [
      'run',
      'bin/open.dart',
      db,
    ], workingDirectory: app.path);
    expect(run.exitCode, 0, reason: '${run.stdout}${run.stderr}');
    expect(run.stdout as String, contains('refused: the encrypted SQLite'));
    expect(File('$db.ages').existsSync(), isFalse);
  }, timeout: const Timeout(Duration(minutes: 5)));
}

bool _contains(Uint8List hay, Uint8List needle) {
  for (var i = 0; i + needle.length <= hay.length; i++) {
    var all = true;
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) {
        all = false;
        break;
      }
    }
    if (all) {
      return true;
    }
  }
  return false;
}

/// Where the descriptor link [fd] points, or null if it closed while
/// listed.
String? _target(String fd) {
  try {
    return Link(fd).targetSync();
  } on FileSystemException {
    return null;
  }
}
