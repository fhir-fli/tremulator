// Thirtieth fresh review (messaging core, 2026-12-28, against c9ffb841).
// Both failed there (measured by the review: due 40 days out; send
// returned, nothing unsent, Bob got nothing) and pass with the fixes.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/file_vault.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'helpers.dart';

/// A [Wire] whose POST answers carry a `meta.lastUpdated` moved by
/// [storedShift]: a server whose stored times are wrong (a clock fault, or
/// a server that lies), with its Date header right.
class ShiftWire extends Wire {
  Duration storedShift = Duration.zero;

  /// Device names whose lookup the server answers with nothing (withheld).
  final Set<String> hiddenDevices = {};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final ident = request.url.queryParameters['identifier'] ?? '';
    if (request.method == 'GET' &&
        request.url.path.endsWith('/Device') &&
        hiddenDevices.any(ident.endsWith)) {
      final bytes = utf8.encode(
        '{"resourceType":"Bundle","type":"searchset","total":0}',
      );
      return http.StreamedResponse(
        Stream.value(bytes),
        200,
        contentLength: bytes.length,
        request: request,
        headers: {
          'content-type': 'application/fhir+json',
          'date': HttpDate.format(DateTime.now().toUtc()),
        },
      );
    }
    final r = await super.send(request);
    if (storedShift == Duration.zero || request.method != 'POST') {
      return r;
    }
    final body = await r.stream.bytesToString();
    var out = body;
    if (body.isNotEmpty) {
      final json = jsonDecode(body);
      if (json is Map<String, dynamic>) {
        final meta = json['meta'] as Map<String, dynamic>?;
        final last = meta?['lastUpdated'] as String?;
        if (last != null) {
          meta!['lastUpdated'] = DateTime.parse(
            last,
          ).toUtc().add(storedShift).toIso8601String();
        }
        out = jsonEncode(json);
      }
    }
    final bytes = utf8.encode(out);
    return http.StreamedResponse(
      Stream.value(bytes),
      r.statusCode,
      contentLength: bytes.length,
      request: r.request,
      headers: {...r.headers, 'content-length': '${bytes.length}'},
      reasonPhrase: r.reasonPhrase,
    );
  }
}

class Phone {
  Phone(this.name, this.dir, this.base);
  final String name;
  final Directory dir;
  final Uri base;
  final Uint8List storageKey = randomKey();
  late final Future<Identity> identity = Identity.create(name);
  late final ShiftWire wire = ShiftWire()..passTime = pass;
  final List<Map<String, Object?>> log = [];
  final Stopwatch _w = Stopwatch()..start();
  Duration _moved = const Duration(minutes: 30);
  int? boots = 3;
  Duration uptime() => _w.elapsed + _moved;
  void pass(Duration d) => _moved += d;
  late final FileKeyVault vault = FileKeyVault('${dir.path}/vault');

  Future<Client> start({Duration limit = const Duration(days: 10)}) async =>
      Client.start(
        keys: await KeyStore.open(
          dbPath: '${dir.path}/keys.db',
          storageKey: storageKey,
          identity: await identity,
        ),
        history: await openHistory(
          dbPath: '${dir.path}/history.db',
          storageKey: storageKey,
          account: name,
          vault: vault,
        ),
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
    tmp = Directory.systemTemp.createTempSync('review30');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Phone phone(String name) =>
      Phone(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  test('a sent message whose stored time the server gives 30 days in the '
      'future is not kept past the limit after the Date', () async {
    final a = phone('alice-phone');
    final b = phone('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    a.wire.storedShift = const Duration(days: 30);
    final before = DateTime.now().toUtc();
    await alice.send(c, 'future');
    final sent = alice.messages(c.id).single;
    // The receiver takes a stored time past the Date as a clock fault and
    // uses the Date (F01-STEP3-PLAN.md, "Received"); 10 days after sending
    // (SPEC.md) is at most about 10 days from now on the server's Date.
    expect(
      sent.due.isAfter(before.add(const Duration(days: 10, minutes: 5))),
      isFalse,
      reason: 'kept until ${sent.due}, 40 days away',
    );
    await alice.close();
    await bob.close();
  });

  test('a message whose only recipient the server hides is not filed as '
      'sent with no copy anywhere', () async {
    final a = phone('alice-phone');
    final b = phone('bob-phone');
    var alice = await a.start();
    final bob = await b.start();
    final c = await alice.open('bob-phone');
    await bob.collect();
    // A fresh run, so no Device id is cached; the server then withholds
    // Bob's Device.
    await alice.close();
    alice = await a.start();
    a.wire.hiddenDevices.add('bob-phone');
    // The send says it failed, so the app shows it not sent.
    await expectLater(
      alice.send(alice.keys.conversation(c.id), 'lost'),
      throwsA(isA<MailboxError>()),
    );
    final got = <Incoming>[];
    bob.incoming.listen(got.add);
    await bob.collect();
    // Either still in the outbox, shown not sent, or Bob has it.
    expect(
      alice.unsent(c.id).isNotEmpty || got.isNotEmpty,
      isTrue,
      reason: 'shown as sent, out of the outbox, and Bob never got it',
    );
    // Once the server shows Bob's Device again, the message goes.
    a.wire.hiddenDevices.clear();
    await alice.resendOutbox();
    await bob.collect();
    expect([for (final m in got) m.text], ['lost']);
    expect(alice.unsent(c.id), isEmpty);
    await alice.close();
    await bob.close();
  });
}
