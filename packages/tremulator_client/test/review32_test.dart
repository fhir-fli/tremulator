// Thirty-second fresh review of F01 step 3 (2026-12-28, against d8ba900f).
// The review reproduced nothing; this is its one traced suspicion that a
// test confirms. Each test states what it shows.
import 'dart:io';

import 'package:test/test.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show Device;

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review32');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // The twenty-third review's rule ("an open to this peer left unfinished
  // is finished, not doubled") held only for an open that had already
  // failed. Two opens at once (a double tap) both found nothing
  // unfinished, and each made its own conversation.
  test('O1 two opens to the same peer at once make one conversation, on '
      'both phones', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    final bob = await b.start();
    final both = await Future.wait([
      alice.open('bob-phone'),
      alice.open('bob-phone'),
    ]);
    expect(both[0].id, both[1].id);
    expect(alice.keys.conversations(), hasLength(1));
    await bob.collect();
    expect(bob.keys.conversations(), hasLength(1));
  });
}
