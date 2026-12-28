// The server's clock as the mailbox reads it (F01-STEP3-PLAN.md, "Purge
// time follows the server's clock"): every answer's Date, the round trip on
// the time since boot the app hands in, and the stored time a send answers
// with.
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

Uint8List bytes(String s) => Uint8List.fromList(s.codeUnits);
Uint8List mls(int kind, String s) =>
    Uint8List.fromList([0, 1, 0, kind, ...s.codeUnits]);

void main() {
  test(
    'a send answers with the stored time, and readings carry the Date',
    () async {
      final server = await TestServer.start();
      final readings = <ClockReading>[];
      final alice = Mailbox(base: server.base, onReading: readings.add);
      final bob = Mailbox(base: server.base);
      try {
        await alice.register(deviceName: 'a', publicKey: bytes('ka'));
        await bob.register(deviceName: 'b', publicKey: bytes('kb'));
        readings.clear();
        final before = DateTime.now().toUtc();
        final answer = await alice.sendAnswer(
          to: bob.device,
          label: Label.message,
          bytes: mls(2, 'hi'),
          uploadKey: 'u1',
        );
        final stored = answer.stored;
        final date = answer.date;
        expect(stored, isNotNull);
        expect(date, isNotNull);
        // The server is this machine: its times are within a few seconds of
        // the test's own clock.
        expect(stored!.difference(before).inSeconds.abs(), lessThan(5));
        expect(date!.difference(before).inSeconds.abs(), lessThan(5));
        expect(readings, hasLength(1));
        expect(readings.single.date, date);
        // A repeat with the same upload key answers the first copy's time.
        final again = await alice.sendAnswer(
          to: bob.device,
          label: Label.message,
          bytes: mls(2, 'hi'),
          uploadKey: 'u1',
        );
        expect(again.id, answer.id);
        expect(again.stored, stored);
        final page = await bob.collectPage();
        expect(page.date, isNotNull);
        expect(page.envelopes.single.id, answer.id);
      } finally {
        alice.close();
        bob.close();
        await server.stop();
      }
    },
  );

  test('the round trip is timed on the time since boot handed in', () async {
    var uptime = const Duration(hours: 3);
    final client = MockClient((request) async {
      // The request takes 15 seconds of time since boot.
      uptime += const Duration(seconds: 15);
      return http.Response(
        '{"resourceType":"Bundle","type":"searchset"}',
        200,
        // As fhirant answers (measured 2026-12-28): only a FHIR server's
        // answer is read.
        headers: {
          'date': 'Sun, 27 Dec 2026 10:00:00 GMT',
          'content-type': 'application/fhir+json',
        },
      );
    });
    final readings = <ClockReading>[];
    final m = Mailbox(
      base: Uri.parse('http://server.test'),
      client: client,
      uptime: () => uptime,
      phoneClock: () => DateTime.utc(2026, 12, 27, 12),
      onReading: readings.add,
    );
    expect(await m.findDevice('nobody'), isNull);
    final r = readings.single;
    expect(r.roundTrip, const Duration(seconds: 15));
    expect(r.uptime, const Duration(hours: 3, seconds: 15));
    expect(r.phone, DateTime.utc(2026, 12, 27, 12));
    expect(r.date, DateTime.utc(2026, 12, 27, 10));
    m.close();
  });

  test('an answer without a Date gives no reading', () async {
    final client = MockClient(
      (request) async => http.Response(
        '{"resourceType":"Bundle","type":"searchset"}',
        200,
        headers: {'content-type': 'application/fhir+json'},
      ),
    );
    final readings = <ClockReading>[];
    final m = Mailbox(
      base: Uri.parse('http://server.test'),
      client: client,
      onReading: readings.add,
    );
    expect(await m.findDevice('nobody'), isNull);
    expect(readings, isEmpty);
    m.close();
  });
}
