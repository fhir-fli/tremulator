import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:args/args.dart';
import 'package:tremulator_client/src/content.dart' show hexOf;
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';

/// A phone with no screen, for the lab.
///
/// Every event is one JSON line appended to --out and flushed as it happens.
/// Message plaintexts carry the sender's clock, so the receiver's line has
/// the one-way time when both run on the same clock (the Docker lab does).
/// With --canary, every message also carries a secret word the lab then
/// hunts for in the server's store and the packet capture.
///
/// Ticks (D9): the receiving phone ticks every message delivered on its
/// own when it collects it, and, standing in for a screen that shows it at
/// once, seen straight after (`seen-sent`, or `seen-queued` while the link
/// is down); the sender logs each tick it
/// gets as `tick`, with the seq of the message it names.
Future<void> main(List<String> argv) async {
  final parser = ArgParser()
    ..addOption('server', mandatory: true, help: 'http://host:port')
    ..addOption('name', mandatory: true, help: "this device's name")
    ..addOption('state', mandatory: true, help: 'directory for keys and db')
    ..addOption('out', mandatory: true, help: 'JSON lines log, appended')
    ..addOption('token', help: 'bearer token, if the server needs one')
    ..addOption('peer', help: 'open a conversation with this device name')
    ..addOption('send', defaultsTo: '0', help: 'messages to send to --peer')
    ..addOption('interval-ms', defaultsTo: '1000', help: 'between sends')
    ..addOption(
      'spread-ms',
      defaultsTo: '0',
      help: 'each send due up to this much after its slot, at random',
    )
    ..addOption('listen-s', defaultsTo: '0', help: 'stay and collect for N s')
    ..addOption(
      'until-file',
      help: "stay and collect until this file exists (the lab's stop sign)",
    )
    ..addOption('canary', help: 'secret word put in every message')
    ..addOption('timeout-s', defaultsTo: '30', help: 'per request')
    ..addOption(
      'key-change-messages',
      defaultsTo: '50',
      help: 'change own key after this many chat messages (D22)',
    )
    ..addOption(
      'key-change-s',
      defaultsTo: '${const Duration(days: 7).inSeconds}',
      help: 'change own key once it is this many seconds old (D22)',
    )
    ..addFlag('poll', help: 'collect every second instead of on wake-up');
  final args = parser.parse(argv);

  final log = LabLog(args['out'] as String);

  final state = Directory(args['state'] as String)..createSync(recursive: true);
  final keys = await openLabKeys(state, args['name'] as String);
  final Client client;
  try {
    client = await Client.start(
      history: await openLabHistory(state, args['name'] as String),
      keys: keys,
      mailbox: Mailbox(
        base: Uri.parse(args['server'] as String),
        token: args['token'] as String?,
        requestTimeout: Duration(
          seconds: int.parse(args['timeout-s'] as String),
        ),
      ),
      report: log.call,
      keyChangeAfterMessages: int.parse(args['key-change-messages'] as String),
      keyChangeAfter: Duration(
        seconds: int.parse(args['key-change-s'] as String),
      ),
    );
  } catch (e) {
    // A dead link ends here: the record says so instead of a crash.
    log({'event': 'start-failed', 'error': '$e'});
    log.close();
    exit(2);
  }
  client.incoming.where((m) => m.label == Label.message).listen((m) {
    final now = DateTime.now().toUtc();
    Map<String, Object?> body;
    try {
      body = jsonDecode(m.text) as Map<String, Object?>;
    } catch (_) {
      body = {'text': m.text};
    }
    final sentAt = body['sent'] as String?;
    log({
      'event': 'received',
      'from': m.from,
      'seq': body['seq'],
      'sent': sentAt,
      'message-id': m.messageId == null ? null : hexOf(m.messageId!),
      'one-way-ms': sentAt == null
          ? null
          : now.difference(DateTime.parse(sentAt)).inMilliseconds,
    });
    if (m.messageId != null) {
      unawaited(
        client
            .markSeen(client.keys.conversation(m.conversation), [m.messageId!])
            .then<void>(
              (gone) => log({
                // seen-queued: the tick waits for the link and goes on its
                // own; the sender's `tick` line is the proof it arrived.
                'event': gone ? 'seen-sent' : 'seen-queued',
                'seq': body['seq'],
              }),
              onError: (Object e) => log({
                'event': 'seen-failed',
                'seq': body['seq'],
                'error': '$e',
              }),
            ),
      );
    }
  });
  // Message id (hex) to seq, for the ticks that come back.
  final seqOf = <String, Object?>{};
  final sentAtOf = <String, String>{};
  client.ticks.listen((t) {
    final id = hexOf(t.messageId);
    final now = DateTime.now().toUtc();
    final at = sentAtOf[id];
    log({
      'event': 'tick',
      'seq': seqOf[id],
      'message-id': id,
      'status': t.status,
      'from': t.senderName,
      'since-sent-ms': at == null
          ? null
          : now.difference(DateTime.parse(at)).inMilliseconds,
    });
  });

  await keepCollecting(client, poll: args['poll'] as bool);

  final peer = args['peer'] as String?;
  final count = int.parse(args['send'] as String);
  final canary = args['canary'] as String?;
  if (peer != null && count > 0) {
    final gap = Duration(
      milliseconds: int.parse(args['interval-ms'] as String),
    );
    final c = await openWithRetry(client, peer, gap: gap);
    // Each send is due at a fixed time from the first, whatever the ones
    // before it cost. text24a waited a full gap after each send finished,
    // and a send into a P4 outage took 60 s more: 243 of 288 went out
    // before the harness stopped Alice at its time limit. With --spread-ms
    // each is due a random amount after its slot, so sends do not all fall
    // at the same point of a repeating outage: text24a's 361 s spacing was
    // four P4 cycles, and after one send hit an outage every later one did.
    final start = DateTime.now();
    final spread = int.parse(args['spread-ms'] as String);
    final random = Random();
    Future<void> untilDue(int next) async {
      final offset = Duration(
        milliseconds: spread > 0 ? random.nextInt(spread) : 0,
      );
      final wait = start.add(gap * next + offset).difference(DateTime.now());
      if (wait > Duration.zero) {
        await Future<void>.delayed(wait);
      }
    }

    for (var i = 0; c != null && i < count; i++) {
      final sentAt = DateTime.now().toUtc().toIso8601String();
      final body = {
        'seq': i,
        'sent': sentAt,
        if (canary != null) 'canary': '$canary-$i',
      };
      // Encrypted once; every attempt sends the same blob, so a retry and
      // an abandoned first request that lands later leave one copy
      // (text24a, before this: 195 of 243 shown twice; the server log shows
      // the timed-out first request arriving about 8 s after its retry).
      final Outgoing o;
      try {
        o = await client.prepare(c, jsonEncode(body));
      } catch (e) {
        log({'event': 'send-failed', 'seq': i, 'attempt': 0, 'error': '$e'});
        await untilDue(i + 1);
        continue;
      }
      seqOf[hexOf(o.messageId)] = i;
      sentAtOf[hexOf(o.messageId)] = sentAt;
      var delivered = false;
      for (var attempt = 1; !delivered && attempt <= 3; attempt++) {
        try {
          await client.deliver(o);
          delivered = true;
          log({
            'event': 'sent',
            'seq': i,
            'sent': sentAt,
            'attempt': attempt,
            'message-id': hexOf(o.messageId),
          });
        } catch (e) {
          log({
            'event': 'send-failed',
            'seq': i,
            'attempt': attempt,
            'error': '$e',
          });
        }
      }
      await untilDue(i + 1);
    }
  }

  final listen = int.parse(args['listen-s'] as String);
  if (listen > 0) {
    await Future<void>.delayed(Duration(seconds: listen));
  }
  final untilFile = args['until-file'] as String?;
  if (untilFile != null) {
    // run6 P4: Bob's fixed window ended before Alice's slowed run did, and
    // four messages sat on the server uncollected.
    await waitForFile(untilFile, log.call);
  }
  await guardedCollect(client);
  log({'event': 'done'});
  try {
    await client.close();
  } catch (e) {
    log({'event': 'close-failed', 'error': '$e'});
  }
  log.close();
  exit(0);
}
