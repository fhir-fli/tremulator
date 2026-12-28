// A call setup message collected later than Client.callLifetime (90 s)
// after the server stored it is dropped and reported, not handed on: the
// caller gave up on that call at its own setup deadline
// (Calls.setupDeadline, 90 s). Matrix: minimum recommended m.call.invite
// lifetime 90 s; Signal ringrtc: MAX_MESSAGE_AGE 60 s.
import 'dart:io';

import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show Device;

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('call_expiry');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  test('an offer collected two minutes late does not ring and is reported; '
      'the next one rings', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.sendCall(c, '{"type":"offer","n":1}');
    b.wire.dateShift = const Duration(minutes: 2);
    await bob.collect();
    expect(got, isEmpty);
    final expired = b.log.where((e) => e['event'] == 'call-expired').toList();
    expect(expired, hasLength(1));
    expect(await bob.mailbox.pending(), 0);
    // Its key is used up in order: a fresh offer reads.
    b.wire.dateShift = Duration.zero;
    await alice.sendCall(c, '{"type":"offer","n":2}');
    await bob.collect();
    expect([for (final m in got) m.text], ['{"type":"offer","n":2}']);
    // The report names the sender as the ringing offer does.
    expect(expired.single['from'], got.single.from);
    expect(b.log.where((e) => e['event'] == 'undecryptable'), isEmpty);
    await alice.close();
    await bob.close();
  });

  test('an offer collected a minute late still rings', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.sendCall(c, '{"type":"offer"}');
    b.wire.dateShift = const Duration(minutes: 1);
    await bob.collect();
    expect(
      [for (final m in got) (m.label, m.text)],
      [
        (Label.call, '{"type":"offer"}'),
      ],
    );
    expect(b.log.where((e) => e['event'] == 'call-expired'), isEmpty);
    await alice.close();
    await bob.close();
  });

  test('a chat message two minutes late is still shown', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.send(c, 'hello');
    b.wire.dateShift = const Duration(minutes: 2);
    await bob.collect();
    expect([for (final m in got) m.text], ['hello']);
    await alice.close();
    await bob.close();
  });
}
