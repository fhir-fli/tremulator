// What the client keeps on the phone, and when it deletes it
// (F01-STEP3-PLAN.md, "What the client gains" and "When a message is due").
// Phones here keep their keys and history in files, so they can restart.
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/file_vault.dart';
import 'package:tremulator_keys/memory_history.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';

/// A phone whose keys and history live in [dir], restartable. Its time
/// since boot runs on across app restarts, can be moved on by hand
/// ([pass]), and starts again at a phone restart ([restart]).
class Device {
  Device(this.name, this.dir, this.base);
  final String name;
  final Directory dir;
  final Uri base;
  final Uint8List storageKey = randomKey();
  late final Future<Identity> identity = Identity.create(name);
  final Wire wire = Wire();
  final List<Map<String, Object?>> log = [];
  final Stopwatch _w = Stopwatch()..start();
  Duration _moved = const Duration(minutes: 30);
  int? boots = 3;

  Duration uptime() => _w.elapsed + _moved;

  /// Time passes while nothing runs.
  void pass(Duration d) => _moved += d;

  /// The phone is switched off and on again.
  void restart() {
    _moved = const Duration(minutes: 1) - _w.elapsed;
    boots = boots! + 1;
  }

  Future<KeyStore> keys() async => KeyStore.open(
    dbPath: '${dir.path}/keys.db',
    storageKey: storageKey,
    identity: await identity,
  );

  Future<History> history() => openHistory(
    dbPath: '${dir.path}/history.db',
    storageKey: storageKey,
    account: name,
    vault: FileKeyVault('${dir.path}/vault'),
  );

  Future<Client> start({
    KeyStore? keys,
    History? history,
    Duration limit = const Duration(days: 10),
  }) async => Client.start(
    keys: keys ?? await this.keys(),
    history: history ?? await this.history(),
    mailbox: Mailbox(base: base, client: wire, uptime: uptime),
    report: log.add,
    bootCount: () => boots,
    limit: limit,
  );
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('kept');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  test('after a restart the client still walks a quiet conversation '
      'forward', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    var bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    await bob.close();
    bob = await b.start();
    // Alice changes her key; nothing is sent to Bob but the commit, which
    // only a catch-up of a conversation the client knows applies.
    await alice.refreshKeys(c);
    final want = await c.epoch();
    await bob.collect();
    expect(await bob.keys.conversation(c.id).epoch(), want);
    await alice.close();
    await bob.close();
  });

  group('purge timing', () {
    final conv = Uint8List.fromList([1, 2, 3]);

    Future<void> keepDue(History h, String id, DateTime due) => h.keep(
      conversation: conv,
      id: Uint8List.fromList(id.codeUnits),
      time: due.subtract(const Duration(days: 10)),
      due: due,
      record: Uint8List.fromList(id.codeUnits),
    );

    test('a reading purges an hour that has ended, at once', () async {
      final a = device('alice-phone');
      final alice = await a.start();
      final now = alice.clock.confirmed!;
      await keepDue(
        alice.history,
        'past',
        now.subtract(const Duration(hours: 2)),
      );
      await keepDue(alice.history, 'later', now.add(const Duration(hours: 3)));
      // Any answer is a reading.
      await alice.mailbox.pending();
      await _settled(alice);
      expect(alice.history.hours, [hourOf(now.add(const Duration(hours: 3)))]);
      expect(a.log.where((e) => e['event'] == 'purged'), hasLength(1));
      await alice.close();
    });

    test('an open, idle client purges on its timer', () async {
      final a = device('alice-phone');
      final alice = await a.start();
      // The server's clock 3 s before an hour ends, a message due in it.
      final real = DateTime.now().toUtc();
      final end = hourEnd(hourOf(real) + 1);
      final fake = end.subtract(const Duration(seconds: 3));
      a.wire.dateShift = fake.difference(real);
      await keepDue(alice.history, 'soon', fake);
      await alice.mailbox.pending();
      await _settled(alice);
      expect(alice.history.hours, [hourOf(fake)]);
      // No request from here on: only the timer can purge.
      await Future<void>.delayed(const Duration(seconds: 6));
      await _settled(alice);
      expect(alice.history.hours, isEmpty);
      await alice.close();
    });

    test('sign-in purges what fell due while the app was closed, before '
        'the server answers', () async {
      final a = device('alice-phone');
      final alice = await a.start();
      final now = alice.clock.confirmed!;
      await keepDue(alice.history, 'due', now.add(const Duration(minutes: 1)));
      await alice.close();
      // Closed for 2 hours, the phone not restarted: the reading still
      // confirms the time. Every request fails, so only sign-in can purge.
      a.pass(const Duration(hours: 2));
      a.wire.failAll = true;
      final keys = await a.keys();
      final history = await a.history();
      await expectLater(
        a.start(keys: keys, history: history),
        throwsA(isA<MailboxError>()),
      );
      expect(history.hours, isEmpty);
      await keys.close();
      await history.close();
    });

    test('after a phone restart nothing is purged until a reading', () async {
      final a = device('alice-phone');
      var alice = await a.start();
      final now = alice.clock.confirmed!;
      await keepDue(
        alice.history,
        'past',
        now.subtract(const Duration(hours: 2)),
      );
      // Kept while the hour had ended: the purge comes at the next reading.
      await alice.close();
      a.restart();
      a.wire.failAll = true;
      final keys = await a.keys();
      final history = await a.history();
      await expectLater(
        a.start(keys: keys, history: history),
        throwsA(isA<MailboxError>()),
      );
      expect(history.hours, hasLength(1));
      await keys.close();
      await history.close();
      a.wire.failAll = false;
      alice = await a.start();
      await _settled(alice);
      expect(alice.history.hours, isEmpty);
      await alice.close();
    });
  });

  test('a memory history works for clients that never restart', () async {
    final c = await Client.start(
      keys: await keyStore('carol-phone'),
      history: memoryHistory(),
      mailbox: Mailbox(base: server.base, client: http.Client()),
    );
    expect(c.clock.confirmed, isNotNull);
    await c.close();
  });
}

Future<void> _settled(Client c) => c.purgesSettled;
