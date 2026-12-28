// Thirteenth fresh review of F01 step 3 (2026-12-28, against e2f52bc0).
// Each test failed at e2f52bc0 (a finding) and passes with its fix.
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_client/src/content.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show Device;

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review13');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // D9: "A repeat of the status last handed on for a message is not handed
  // on again; a change is, back as well as forward (status-02 section 3:
  // 'delivered, then read, then unread')." status-02 section 3: 0 unread,
  // 2 read. The eleventh round's MarkKind.status keys the mark on the
  // status value, so read -> unread -> read drops the second read.
  test('S1 a status that changes back to one seen before is handed on '
      '(read, unread, read) for a message with no row here', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    final bc = bob.keys.conversation(c.id);
    // A message this phone holds no row for (not its own, or purged).
    final other = Uint8List.fromList(List.filled(32, 7));
    final got = <int>[];
    alice.ticks.listen((t) => got.add(t.status));
    Future<void> report(int status) async {
      final content = Content.create(
        contentType: statusType,
        content: encodeStatus([(messageId: other, status: status)]),
        senderUri: senderUri('bob-phone'),
        roomUri: roomUri(c.id),
      );
      final blob = await bc.encrypt(content.encode());
      await bob.mailbox.send(
        to: alice.device,
        label: Label.message,
        bytes: blob,
      );
      await alice.collect();
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }

    await report(2);
    await report(0);
    await report(2);
    expect(got, [2, 0, 2], reason: 'alice log: ${a.log}');
    await alice.close();
    await bob.close();
  });

  // The same across a restart, when only the marks hold the last status:
  // read, unread, restart, read goes; read again does not (the plan's
  // table row `_lastTick`: lost on restart means "a tick repeats").
  test('S2 after a restart the last status comes from the marks: a change '
      'back goes, a repeat does not', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    var alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    final bc = bob.keys.conversation(c.id);
    final other = Uint8List.fromList(List.filled(32, 9));
    final got = <int>[];
    var sub = alice.ticks.listen((t) => got.add(t.status));
    Future<void> report(int status) async {
      final content = Content.create(
        contentType: statusType,
        content: encodeStatus([(messageId: other, status: status)]),
        senderUri: senderUri('bob-phone'),
        roomUri: roomUri(c.id),
      );
      final blob = await bc.encrypt(content.encode());
      await bob.mailbox.send(
        to: alice.device,
        label: Label.message,
        bytes: blob,
      );
      await alice.collect();
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }

    await report(2);
    await report(0);
    await sub.cancel();
    await alice.close();
    alice = await a.start();
    sub = alice.ticks.listen((t) => got.add(t.status));
    await report(0);
    expect(got, [2, 0], reason: 'a repeat of the last status after restart');
    await report(2);
    expect(got, [2, 0, 2], reason: 'a change back after restart');
    await sub.cancel();
    await alice.close();
    await bob.close();
  });

  // _offer's own doc: "Kept before anything that can fail on the link";
  // refreshKeys' doc: "If the offer fails it is kept and offered again at
  // the next catch-up." The twelfth round put `await _register()` ahead of
  // the keep, so a register that fails after the local change is made
  // leaves the change held in the key store and unknown to the client.
  test('K1 a key change whose offer fails at registration is offered '
      'again at the next catch-up', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    var alice = await a.start();
    final bob = await b.start();
    final c0 = await alice.open('bob-phone');
    await bob.collect();
    await alice.close();
    a.restart();
    a.wire.failAll = true;
    alice = await a.start();
    expect(alice.registered, isFalse);
    a.wire.failAll = false;
    final c = alice.keys.conversation(c0.id);
    final before = await c.epoch();
    // Reads go, writes do not: the catch-up passes, the register fails.
    a.wire.failOtherPosts = true;
    Object? err;
    try {
      await alice.refreshKeys(c);
    } on Object catch (e) {
      err = e;
    }
    expect(err, isA<MailboxError>());
    a.wire.failOtherPosts = false;
    await alice.collect();
    await alice.keyChangesSettled;
    final after = await alice.keys.conversation(c.id).epoch();
    expect(
      after,
      before + BigInt.one,
      reason: 'events: ${[for (final e in a.log) e['event']]}',
    );
    // And the conversation still works both ways.
    await bob.collect();
    final got = <String>[];
    bob.incoming.listen((m) => got.add(m.text));
    await alice.send(alice.keys.conversation(c.id), 'after the change');
    await bob.collect();
    expect(got, ['after the change']);
    await alice.close();
    await bob.close();
  });

  test('K2 after a key change lost at registration, a second refreshKeys '
      'goes', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    var alice = await a.start();
    final bob = await b.start();
    final c0 = await alice.open('bob-phone');
    await bob.collect();
    await alice.close();
    a.restart();
    a.wire.failAll = true;
    alice = await a.start();
    a.wire.failAll = false;
    final c = alice.keys.conversation(c0.id);
    final before = await c.epoch();
    a.wire.failOtherPosts = true;
    try {
      await alice.refreshKeys(c);
    } on Object {
      // Expected: the register failed.
    }
    a.wire.failOtherPosts = false;
    Object? err;
    try {
      await alice.refreshKeys(alice.keys.conversation(c.id));
    } on Object catch (e) {
      err = e;
    }
    expect(err, isNull, reason: 'second refreshKeys threw: $err');
    // Two refreshes asked for, both go: the first, kept when registering
    // failed, is offered at the second's catch-up (refreshKeys' doc: "If
    // the offer fails it is kept and offered again at the next
    // catch-up"), then the second's own. The review's draft expected one.
    expect(
      await alice.keys.conversation(c.id).epoch(),
      before + BigInt.two,
    );
    await alice.close();
    await bob.close();
  });
}
