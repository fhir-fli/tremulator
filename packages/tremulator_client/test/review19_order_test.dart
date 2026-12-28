// Nineteenth fresh review of F01 step 3 (2026-12-28, against 26214a99):
// the relisten on a closed wake-up socket.
// Each test failed at 26214a99 (L1c is a control) and passes with its fix.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'kept_test.dart' show Device;

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review19');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  Future<Client> startWith(
    Device d,
    List<WebSocketChannel> channels, {
    TokenSource? tokens,
  }) async => Client.start(
    keys: await d.keys(),
    history: await d.history(),
    mailbox: Mailbox(
      base: server.base,
      client: d.wire,
      tokens: tokens,
      uptime: d.uptime,
      phoneClock: () => DateTime.now().toUtc(),
      connectSocket: (u, h) {
        final ch = IOWebSocketChannel.connect(u, headers: h);
        channels.add(ch);
        return ch;
      },
    ),
    report: d.log.add,
    bootCount: () => d.boots,
  );

  Future<int> subscriptions() async {
    final r = await http.get(
      server.base.replace(
        path: '${server.base.path}/Subscription',
        queryParameters: {'_format': 'json', '_count': '100'},
      ),
    );
    final body = jsonDecode(r.body) as Map<String, dynamic>;
    return (body['entry'] as List<dynamic>? ?? const []).length;
  }

  // Two listen() calls at once (the relisten timer and the app, or the app
  // twice): both read _wakeup as null before either sets it, so the first
  // socket is neither ended nor tracked. close() closes only _wakeup.
  test('L1 two listens at once leave nothing running after close '
      '(control: L1c)', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final channels = <WebSocketChannel>[];
    final bob = await startWith(b, channels);
    final c = await alice.open('bob-phone');
    await bob.collect();
    await Future.wait([bob.listen(), bob.listen()]);
    await bob.close();
    final atClose = b.log.length;
    await alice.send(c, 'after bob closed');
    await Future<void>.delayed(const Duration(seconds: 2));
    final after = [for (final e in b.log.skip(atClose)) e['event']];
    // (IOWebSocketChannel.closeCode is no instrument here: it stays null
    // on a socket close() did close, seen in the control.)
    expect(
      after,
      isEmpty,
      reason:
          '${channels.length} sockets; ${await subscriptions()} '
          'Subscriptions on the server',
    );
    await alice.close();
  });

  // L1's control: one listen, the same steps.
  test('L1c control: one listen leaves nothing running after close', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final channels = <WebSocketChannel>[];
    final bob = await startWith(b, channels);
    final c = await alice.open('bob-phone');
    await bob.collect();
    await bob.listen();
    await bob.close();
    final atClose = b.log.length;
    await alice.send(c, 'after bob closed');
    await Future<void>.delayed(const Duration(seconds: 2));
    final after = [for (final e in b.log.skip(atClose)) e['event']];
    // (IOWebSocketChannel.closeCode is no instrument here: it stays null
    // on a socket close() did close, seen in the control.)
    expect(
      after,
      isEmpty,
      reason: '${channels.length} sockets',
    );
    await alice.close();
  });

  // onDone sets _wakeup to null and relistens; listen() then has no old
  // Wakeup to end, so the dropped socket's Subscription stays on the
  // server. Each drop adds one.
  // L1's leak counted on the server: with the client's closed check the
  // leaked socket's pings do nothing, so L1 alone no longer shows it.
  test('L1b two listens at once leave one Subscription', () async {
    final b = device('bob-phone');
    final channels = <WebSocketChannel>[];
    final bob = await startWith(b, channels);
    await Future.wait([bob.listen(), bob.listen()]);
    expect(await subscriptions(), 1, reason: '${channels.length} sockets');
    await bob.close();
  });

  test('L2 a relisten after a dropped socket removes the old '
      'Subscription', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final channels = <WebSocketChannel>[];
    final bob = await startWith(b, channels);
    final got = <String>[];
    bob.incoming.listen((m) => got.add(m.text));
    final c = await alice.open('bob-phone');
    await bob.listen();
    final before = await subscriptions();
    for (var drop = 0; drop < 2; drop++) {
      await channels.last.sink.close();
      for (var i = 0; i < 100 && channels.length < drop + 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    await alice.send(c, 'after two drops');
    for (var i = 0; i < 100 && got.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(got, ['after two drops'], reason: 'control: relisten works');
    expect(
      await subscriptions(),
      before,
      reason:
          '${channels.length} sockets; events '
          '${[for (final e in b.log) e['event']]}',
    );
    await alice.close();
    await bob.close();
  });

  // The relisten meets a sign-in refusal: it reports relisten-failed and
  // stops, but does not set the refused state, so signInRefused stays
  // false and resume() returns at once. Once the person is let in, nothing
  // listens again: a wake-up never comes.
  test('L3 after a sign-in refusal stops a relisten, resume() brings the '
      'wake-ups back', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final channels = <WebSocketChannel>[];
    var refuse = false;
    final bob = await startWith(
      b,
      channels,
      tokens: ({required fresh}) async {
        if (refuse) {
          throw const TokenRefused('signed out');
        }
        return null;
      },
    );
    final got = <String>[];
    bob.incoming.listen((m) => got.add(m.text));
    final c = await alice.open('bob-phone');
    await bob.listen();
    // The link drops while the person is signed out.
    refuse = true;
    await channels.single.sink.close();
    await Future<void>.delayed(const Duration(seconds: 4));
    final refusedSeen = bob.signInRefused;
    // Signed back in.
    refuse = false;
    await bob.resume();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await alice.send(c, 'after signing back in');
    await Future<void>.delayed(const Duration(seconds: 6));
    // Two expects: records compare their lists by identity, so the one
    // expect failed even when both matched (measured).
    final why =
        'sockets ${channels.length}; events '
        '${[for (final e in b.log) e['event']]}';
    expect(refusedSeen, isTrue, reason: why);
    expect(got, ['after signing back in'], reason: why);
    await alice.close();
    await bob.close();
  });
}
