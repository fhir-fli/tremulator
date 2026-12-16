import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

/// The lab client (bin/tremulator_client.dart) as the Gate 2 harness runs
/// it: each send is due at the first send's time plus its slot plus at most
/// --spread-ms, never a gap after the one before finished (text24a drifted).
void main() {
  test('the lab client sends on a schedule, each within its spread', () async {
    final server = await TestServer.start();
    addTearDown(server.stop);
    final dir = Directory.systemTemp.createTempSync('lab-cli-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final stop = '${dir.path}/stop';
    final bob = await Process.start(Platform.resolvedExecutable, [
      'run',
      'bin/tremulator_client.dart',
      '--server',
      '${server.base}',
      '--name',
      'bob',
      '--state',
      '${dir.path}/bob',
      '--out',
      '${dir.path}/bob.jsonl',
      '--until-file',
      stop,
    ]);
    addTearDown(bob.kill);
    await Future<void>.delayed(const Duration(seconds: 8));
    final alice = await Process.run(Platform.resolvedExecutable, [
      'run',
      'bin/tremulator_client.dart',
      '--server',
      '${server.base}',
      '--name',
      'alice',
      '--state',
      '${dir.path}/alice',
      '--out',
      '${dir.path}/alice.jsonl',
      '--peer',
      'bob',
      '--send',
      '5',
      '--interval-ms',
      '1500',
      '--spread-ms',
      '600',
    ]);
    expect(alice.exitCode, 0, reason: '${alice.stdout}${alice.stderr}');
    File(stop).writeAsStringSync('');
    await bob.exitCode.timeout(const Duration(seconds: 60));
    final sent = [
      for (final l in File('${dir.path}/alice.jsonl').readAsLinesSync())
        if (jsonDecode(l) case {'event': 'sent', 'sent': final String at})
          DateTime.parse(at),
    ];
    expect(sent, hasLength(5));
    for (var i = 1; i < sent.length; i++) {
      final due = sent.first.difference(sent[i]).abs().inMilliseconds;
      // Slot i at 1500 ms each, plus up to 600 ms spread, plus scheduling
      // slack; the first send has its own spread, so allow it either way.
      expect(
        due,
        inInclusiveRange(i * 1500 - 600, i * 1500 + 600 + 300),
        reason: 'send $i at $due ms after the first',
      );
    }
    final received = [
      for (final l in File('${dir.path}/bob.jsonl').readAsLinesSync())
        if (jsonDecode(l) case {'event': 'received'}) l,
    ];
    expect(received, hasLength(5));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('--key-change-messages makes the lab client change its key that '
      'often, and the other still reads every message', () async {
    final server = await TestServer.start();
    addTearDown(server.stop);
    final dir = Directory('${Directory.current.path}/build/lab_cli_test')
      ..createSync(recursive: true);
    final run = dir.createTempSync('key-change-');
    addTearDown(() => run.deleteSync(recursive: true));
    final stop = '${run.path}/stop';
    final bob = await Process.start(Platform.resolvedExecutable, [
      'run',
      'bin/tremulator_client.dart',
      '--server',
      '${server.base}',
      '--name',
      'bob',
      '--state',
      '${run.path}/bob',
      '--out',
      '${run.path}/bob.jsonl',
      '--until-file',
      stop,
    ]);
    addTearDown(bob.kill);
    await Future<void>.delayed(const Duration(seconds: 8));
    final alice = await Process.run(Platform.resolvedExecutable, [
      'run',
      'bin/tremulator_client.dart',
      '--server',
      '${server.base}',
      '--name',
      'alice',
      '--state',
      '${run.path}/alice',
      '--out',
      '${run.path}/alice.jsonl',
      '--peer',
      'bob',
      '--send',
      '5',
      '--interval-ms',
      '500',
      '--key-change-messages',
      '2',
    ]);
    expect(alice.exitCode, 0, reason: '${alice.stdout}${alice.stderr}');
    File(stop).writeAsStringSync('');
    await bob.exitCode.timeout(const Duration(seconds: 60));
    final changes = [
      for (final l in File('${run.path}/alice.jsonl').readAsLinesSync())
        if (jsonDecode(l) case {
          'event': 'refreshed-keys',
          'reason': 'messages',
          'commit-accepted': true,
        })
          l,
    ];
    // After the 2nd and the 4th message.
    expect(changes, hasLength(2));
    final received = [
      for (final l in File('${run.path}/bob.jsonl').readAsLinesSync())
        if (jsonDecode(l) case {'event': 'received'}) l,
    ];
    expect(received, hasLength(5));
  }, timeout: const Timeout(Duration(minutes: 3)));
}
