// Reproduces the open defect recorded in docs/DECISIONS.md D9 (found
// 2026-12-13): a chat message written by a phone that has not yet seen
// another member's key refresh is lost. Prints what Alice got; exits 1 while
// the defect stands, 0 once she gets the message.
//
//   dart run tool/epoch_loss_probe.dart
//
// A tool, not a test: it shows a defect, and a test that asserted the loss
// would defend it.
import 'dart:io';

import 'package:tremulator_test_server/tremulator_test_server.dart';

import '../test/helpers.dart';

Future<void> main() async {
  final server = await TestServer.start();
  final aliceLog = <Map<String, Object?>>[];
  final alice = await phone('alice-phone', server.base, log: aliceLog);
  final bob = await phone('bob-phone', server.base);
  final c = await alice.open('bob-phone');
  await bob.collect();
  await alice.refreshKeys(c);
  // Bob writes before collecting, so before he has seen the refresh.
  await bob.send(bob.keys.conversation(c.id), 'written in the old epoch');
  final got = <String>[];
  alice.incoming.listen((m) => got.add(m.text));
  await alice.collect();
  final undecryptable = aliceLog
      .where((e) => e['event'] == 'undecryptable')
      .length;
  stdout.writeln('alice got $got; undecryptable $undecryptable');
  await alice.close();
  await bob.close();
  await server.stop();
  exit(got.contains('written in the old epoch') ? 0 : 1);
}
