// Eighteenth fresh review of F01 step 3 (2026-12-28, against bfc1a499).
// Each test failed at bfc1a499 (R3-201 is a control) and passes with its fix.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';

import 'package:tremulator_test_server/tremulator_test_server.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'kept_test.dart' show CrashingHistory, Device, writtenAhead;

/// Copies every file under [from] into [to], synchronously: a picture of
/// the phone's disk at one instant, as a kill would leave it.
void copyTree(Directory from, Directory to) {
  to.createSync(recursive: true);
  for (final e in from.listSync(recursive: true)) {
    final rel = e.path.substring(from.path.length);
    if (e is Directory) {
      Directory('${to.path}$rel').createSync(recursive: true);
    } else if (e is File) {
      File('${to.path}$rel').parent.createSync(recursive: true);
      e.copySync('${to.path}$rel');
    }
  }
}

/// Takes a picture of [dir] right after the [n]th save of the client's
/// state once [armed] is set.
class SnapshotHistory extends CrashingHistory {
  SnapshotHistory(History inner, this.dir, this.into) : super(inner, 'none');
  final Directory dir;
  final Directory into;
  bool armed = false;
  int saves = 0;
  int n = 2;
  bool taken = false;

  @override
  void setState(String key, Uint8List? value) {
    super.setState(key, value);
    if (armed &&
        key == 'client-state' &&
        !writtenAhead(value) &&
        ++saves == n &&
        !taken) {
      taken = true;
      copyTree(dir, into);
    }
  }
}

/// [inner], except that the next commit offer is answered by a captive
/// portal: [portalStatus] with an HTML page, never reaching the server.
class PortalWire extends http.BaseClient {
  PortalWire(this.inner);
  final http.Client inner;
  int? portalStatus;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final status = portalStatus;
    if (status != null &&
        request.method == 'POST' &&
        (request.headers['If-None-Exist'] ?? '').contains(commitSystem)) {
      portalStatus = null;
      await request.finalize().drain<void>();
      return http.StreamedResponse(
        Stream.value(utf8.encode('<html>Sign in to the hotel wifi</html>')),
        status,
        headers: {'content-type': 'text/html'},
        request: request,
      );
    }
    return inner.send(request);
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review18');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // open(): _offer saves the state with the held change removed as soon as
  // the server takes the commit (save 2), then applies the change
  // (c.confirm()). An app killed between the two leaves, on disk: the
  // conversation at epoch 0 with its change still held in the key store,
  // the welcome kept, no held change in the client's state, and the commit
  // on the server. Before bfc1a499 the next catch-up found the commit,
  // applied it (_applyOwn) and sent the welcome. Start now destroys it.
  test("R1 a kill after the server took open's commit and before it was "
      'applied leaves a conversation the peer can still join', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final picture = Directory('${tmp.path}/alice-picture');
    final keys = await a.keys();
    final h = SnapshotHistory(await a.history(), a.dir, picture);
    final alice = await a.start(keys: keys, history: h);
    final bob = await b.start();
    // The welcome cannot go in the first run (it would reach Bob from a
    // run the kill never let finish).
    a.wire.failOtherPosts = true;
    h.armed = true;
    final c = await alice.open('bob-phone');
    expect(h.taken, isTrue, reason: 'no picture taken');
    await alice.close();
    a.wire.failOtherPosts = false;
    // The phone comes back as the kill left it.
    for (final e in a.dir.listSync()) {
      e.deleteSync(recursive: true);
    }
    copyTree(picture, a.dir);
    final again = await a.start();
    expect(
      [for (final e in a.log) e['event']],
      isNot(contains('unoffered-dropped')),
      reason: 'start destroyed a conversation whose commit the server took',
    );
    await again.collect();
    await bob.collect();
    expect(
      [for (final x in bob.keys.conversations()) conversationKey(x.id)],
      contains(conversationKey(c.id)),
      reason:
          'bob never joined; alice events: '
          '${[for (final e in a.log) e['event']]}',
    );
    await again.close();
    await bob.close();
  });

  Future<Client> startOn(Device d, http.Client wire) async => Client.start(
    keys: await d.keys(),
    history: await d.history(),
    mailbox: Mailbox(
      base: server.base,
      client: wire,
      uptime: d.uptime,
      phoneClock: () => DateTime.now().toUtc(),
    ),
    report: d.log.add,
    bootCount: () => d.boots,
  );

  for (final status in [200, 201]) {
    // sendCommit checks only the status (200 or 201) and never reads the
    // body, so a portal page is taken as an answer: 200 as "a rival's
    // commit was first", 201 as "taken". bfc1a499 meant every answer to
    // go through _read.
    test('R2-$status a portal page answering a key change ($status, HTML) '
        "is not taken as the server's answer", () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final wire = PortalWire(a.wire);
      final alice = await startOn(a, wire);
      final bob = await b.start();
      final c = await alice.open('bob-phone');
      await bob.collect();
      final before = await c.epoch();
      wire.portalStatus = status;
      Object? err;
      try {
        await alice.refreshKeys(c);
      } on Object catch (e) {
        err = e;
      }
      final events = [
        for (final e in a.log)
          if (e['event'] == 'refreshed-keys') e,
      ];
      expect(
        err,
        isA<MailboxError>(),
        reason:
            'refreshKeys returned normally; refreshed-keys: $events; epoch '
            '$before -> ${await alice.keys.conversation(c.id).epoch()}',
      );
      await alice.close();
      await bob.close();
    });

    test('R3-$status after a portal page answered a key change ($status), '
        'the conversation goes on', () async {
      final a = device('alice-phone');
      final b = device('bob-phone');
      final wire = PortalWire(a.wire);
      final alice = await startOn(a, wire);
      final bob = await b.start();
      final got = <String>[];
      bob.incoming.listen((m) => got.add(m.text));
      final c = await alice.open('bob-phone');
      await bob.collect();
      wire.portalStatus = status;
      try {
        await alice.refreshKeys(c);
      } on Object {
        // Whatever it says, the link is back now.
      }
      Object? again;
      try {
        await alice.refreshKeys(alice.keys.conversation(c.id));
      } on Object catch (e) {
        again = e;
      }
      Object? sendErr;
      try {
        await alice.send(alice.keys.conversation(c.id), 'after the portal');
      } on Object catch (e) {
        sendErr = e;
      }
      await bob.collect();
      await alice.collect();
      await bob.collect();
      final why =
          'alice events: ${[for (final e in a.log) e['event']]}; '
          'bob events: ${[for (final e in b.log) e['event']]}';
      expect(again, isNull, reason: why);
      expect(sendErr, isNull, reason: why);
      expect(got, ['after the portal'], reason: why);
      await alice.close();
      await bob.close();
    });
  }

  // The wake-up socket drops (a server restart, the phone changing
  // network). Wakeup.bind closes its pings stream (onDone), and
  // Client.listen's pings.listen has no onDone: nothing is reported,
  // nothing reconnects, and a listening phone collects nothing more until
  // the app collects by hand.
  test('R4 a listening phone whose wake-up socket drops still gets the '
      'next message, or says it stopped listening', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final channels = <WebSocketChannel>[];
    final bob = await Client.start(
      keys: await b.keys(),
      history: await b.history(),
      mailbox: Mailbox(
        base: server.base,
        client: b.wire,
        uptime: b.uptime,
        phoneClock: () => DateTime.now().toUtc(),
        connectSocket: (u, h) {
          final ch = IOWebSocketChannel.connect(u, headers: h);
          channels.add(ch);
          return ch;
        },
      ),
      report: b.log.add,
      bootCount: () => b.boots,
    );
    final got = <String>[];
    bob.incoming.listen((m) => got.add(m.text));
    final c = await alice.open('bob-phone');
    await bob.listen();
    await alice.send(c, 'while listening');
    for (var i = 0; i < 100 && got.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(got, ['while listening'], reason: 'control: the wake-up works');
    // The link drops.
    await channels.single.sink.close();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await alice.send(c, 'after the drop');
    await Future<void>.delayed(const Duration(seconds: 6));
    final events = [for (final e in b.log) e['event']];
    expect(
      got.contains('after the drop') ||
          events.any(
            (e) =>
                '$e'.contains('wake-up') ||
                '$e'.contains('listen') && e != 'listening',
          ),
      isTrue,
      reason: 'bob got $got; events $events; sockets ${channels.length}',
    );
    await alice.close();
    await bob.close();
  });

  // R4's fix: the client listens again on its own.
  test('R4b a listening phone whose wake-up socket drops listens again '
      'and gets the next message', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final channels = <WebSocketChannel>[];
    final bob = await Client.start(
      keys: await b.keys(),
      history: await b.history(),
      mailbox: Mailbox(
        base: server.base,
        client: b.wire,
        uptime: b.uptime,
        phoneClock: () => DateTime.now().toUtc(),
        connectSocket: (u, h) {
          final ch = IOWebSocketChannel.connect(u, headers: h);
          channels.add(ch);
          return ch;
        },
      ),
      report: b.log.add,
      bootCount: () => b.boots,
    );
    final got = <String>[];
    bob.incoming.listen((m) => got.add(m.text));
    final c = await alice.open('bob-phone');
    await bob.listen();
    await alice.send(c, 'while listening');
    for (var i = 0; i < 100 && got.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(got, ['while listening'], reason: 'control: the wake-up works');
    // The link drops.
    await channels.single.sink.close();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await alice.send(c, 'after the drop');
    await Future<void>.delayed(const Duration(seconds: 6));
    // Reconnected after collectRetry (2 s), and what came meanwhile
    // collected.
    expect(got, contains('after the drop'), reason: 'events ${b.log}');
    expect(channels, hasLength(2));
    await alice.close();
    await bob.close();
  });

  // Mailbox._timed hands every answer's Date header to the clock before
  // looking at the answer. A sign-in page (the case bfc1a499 guards the
  // body against) carries its own Date, from the portal's own clock: here
  // 3 days ahead. The clock takes it as the server's, and the purge then
  // runs on it, deleting a message due 1 day from now.
  test("R5 a sign-in page's Date does not move the purge time", () async {
    final a = device('alice-phone');
    final wire = DatedPortalWire(a.wire);
    final alice = await startOn(a, wire);
    final now = alice.clock.confirmed!;
    final conv = Uint8List.fromList([1, 2, 3]);
    final due = now.add(const Duration(days: 1));
    await alice.history.keep(
      conversation: conv,
      id: Uint8List.fromList('kept'.codeUnits),
      time: due.subtract(const Duration(days: 10)),
      due: due,
      record: Uint8List.fromList('kept'.codeUnits),
    );
    final hoursBefore = List.of(alice.history.hours);
    wire.portalDate = DateTime.now().toUtc().add(const Duration(days: 3));
    try {
      await alice.mailbox.pending();
    } on MailboxError {
      // The page is not FHIR: the call fails, as bfc1a499 meant.
    }
    wire.portalDate = null;
    await alice.purgesSettled;
    expect(
      alice.history.hours,
      hoursBefore,
      reason:
          'confirmed now ${alice.clock.confirmed} (was $now); events '
          '${[for (final e in a.log) e['event']]}',
    );
    await alice.close();
  });
}

/// [inner], except that while [portalDate] is set every request is
/// answered by a sign-in page (200, HTML) whose Date is [portalDate].
class DatedPortalWire extends http.BaseClient {
  DatedPortalWire(this.inner);
  final http.Client inner;
  DateTime? portalDate;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final d = portalDate;
    if (d == null) {
      return inner.send(request);
    }
    await request.finalize().drain<void>();
    return http.StreamedResponse(
      Stream.value(utf8.encode('<html>Sign in to the hotel wifi</html>')),
      200,
      headers: {'content-type': 'text/html', 'date': HttpDate.format(d)},
      request: request,
    );
  }
}
