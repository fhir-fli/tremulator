// Call setup is handed on with its age by the server's time, so the calls
// layer can drop an invite past its lifetime (Matrix client-server API
// v1.13, Call Event Liveness). Every call setup message is handed on, a
// late hang-up included: Matrix gives the lifetime to the invite and the
// negotiation only, and Signal ringrtc checks MAX_MESSAGE_AGE on offers
// only (call_manager.rs validate_offer), not on hang-ups.
// Found by the twenty-seventh review: 2674acb1 dropped every call setup
// message past 90 s in the client, a hang-up too, so a phone already
// ringing kept ringing.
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
    tmp = Directory.systemTemp.createTempSync('call_age');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  const offer = '{"type":"offer","call":"c1","sdp":"v=0","n":0}';
  const hangup = '{"type":"hangup","call":"c1"}';

  test('an offer and a hang-up collected two minutes late are both handed '
      'on, aged two minutes', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.sendCall(c, offer);
    await alice.sendCall(c, hangup);
    b.wire.dateShift = const Duration(minutes: 2);
    await bob.collect();
    expect(
      [for (final m in got) (m.label, m.text)],
      [
        (Label.call, offer),
        (Label.call, hangup),
      ],
    );
    for (final m in got) {
      expect(m.age, isNotNull);
      // The Date is whole seconds (RFC 9110 section 5.6.7), so the age
      // can read up to a second short.
      expect(
        m.age,
        greaterThanOrEqualTo(const Duration(minutes: 1, seconds: 59)),
      );
      expect(m.age, lessThan(const Duration(minutes: 2, seconds: 10)));
    }
    await alice.close();
    await bob.close();
  });

  test('an offer collected at once is aged seconds, not minutes', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.sendCall(c, offer);
    await bob.collect();
    expect(got.single.age, isNotNull);
    expect(got.single.age, lessThan(const Duration(seconds: 10)));
    await alice.close();
    await bob.close();
  });

  test('an offer with no stored time has no age', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.sendCall(c, offer);
    b.wire
      ..stripCollected = true
      ..dateShift = const Duration(days: 10);
    await bob.collect();
    expect([for (final m in got) (m.text, m.age)], [(offer, null)]);
    await alice.close();
    await bob.close();
  });

  // Matrix client-server API v1.13, Call Event Liveness: the age is "the
  // event's age field in the sync response plus the time since it
  // received the event from the homeserver"; the answer's time in transit
  // is not added. Found by the twenty-eighth review: ages were taken
  // against ServerClock.latest, which adds the last round trip and a
  // second, so a slow answer made a fresh offer look old.
  test('a slow answer does not age the offer', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    final c = await alice.open('bob-phone');
    await bob.collect();
    await alice.sendCall(c, offer);
    // Every answer takes 25 s to come back, by the phone's time since boot.
    b.wire.answerTakes = const Duration(seconds: 25);
    await bob.collect();
    expect(got.single.age, isNotNull);
    expect(got.single.age, lessThan(const Duration(seconds: 10)));
    await alice.close();
    await bob.close();
  });

  test('a chat message two minutes late is shown, with no age', () async {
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
    expect([for (final m in got) (m.text, m.age)], [('hello', null)]);
    await alice.close();
    await bob.close();
  });
}
