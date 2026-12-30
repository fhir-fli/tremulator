// Twenty-second fresh review of F01 step 3 (2026-12-28, against 136a4180):
// whole flows across restarts at awkward points, against the test server.
// O1 and W3 failed at 136a4180 (measured by the review) and pass with the
// fixes; J1 and W2 passed there.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

import 'kept_test.dart' show Crash, CrashingHistory, Device, writtenAhead;

/// Dies (as the app being killed) right after the client's state is saved
/// with no held change and no welcome, once [armed].
class DieAfterEmptySave extends CrashingHistory {
  DieAfterEmptySave(History inner) : super(inner, 'none');
  bool armed = false;

  @override
  void setState(String key, Uint8List? value) {
    super.setState(key, value);
    if (!armed ||
        key != 'client-state' ||
        value == null ||
        writtenAhead(value)) {
      return;
    }
    final s = jsonDecode(utf8.decode(value)) as Map<String, Object?>;
    if ((s['welcomes']! as Map).isEmpty && (s['unoffered']! as Map).isEmpty) {
      armed = false;
      throw Crash();
    }
  }
}

void main() {
  late TestServer server;
  late Directory tmp;
  setUp(() async {
    server = await TestServer.start();
    tmp = Directory.systemTemp.createTempSync('review22');
  });
  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Device device(String name) =>
      Device(name, Directory('${tmp.path}/$name')..createSync(), server.base);

  // open(): the server takes the add, its answer is lost, open() gives up
  // and saves a state with no welcome; the app dies before destroy().
  test('O1 an open whose add the server took, answer lost, killed before '
      'its cleanup, leaves no conversation the peer cannot join', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final keys = await a.keys();
    final inner = await a.history();
    final h = DieAfterEmptySave(inner);
    final dying = await a.start(keys: keys, history: h);
    final bob = await b.start();
    h.armed = true;
    a.wire.loseNextPostAnswer = true;
    // At 136a4180 open() gave up and saved a state with no welcome, and
    // the harness killed it there (Crash). Now it keeps the welcome and
    // the held change, so no such save comes and open() fails with the
    // lost answer; the restart below is the kill.
    await expectLater(dying.open('bob-phone'), throwsA(anything));
    try {
      await dying.close();
    } on Object {
      await keys.close();
      await inner.close();
    }
    final alice = await a.start();
    await alice.collect();
    await bob.collect();
    final held = alice.keys.conversations();
    // The server took the add, so the conversation is finished, not
    // dropped.
    expect(held, hasLength(1));
    final bobHolds = {
      for (final c in bob.keys.conversations()) conversationKey(c.id),
    };
    for (final c in held) {
      // Alice's app lists it, and can write in it.
      final epoch = await c.epoch();
      final heard = <String>[];
      bob.incoming.listen((x) => heard.add(x.text));
      if (epoch > BigInt.zero) {
        await alice.send(c, 'hello');
        await bob.collect();
      }
      expect(
        bobHolds.contains(conversationKey(c.id)),
        isTrue,
        reason:
            'Alice holds ${conversationKey(c.id)} at epoch $epoch, Bob '
            'never joined it; Bob heard $heard; alice events '
            '${[for (final e in a.log) e['event']]}; bob events '
            '${[for (final e in b.log) e['event']]}',
      );
      expect(heard, ['hello'], reason: 'epoch $epoch');
    }
    expect(bob.keys.conversations(), hasLength(1));
    await alice.close();
    await bob.close();
  });

  // join(): the app dies after openmls joined and before the welcome is
  // acknowledged; the next collect meets the same welcome again.
  test('J1 a welcome collected again after a kill past the join leaves Bob '
      'in the conversation', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final alice = await a.start();
    var bob = await b.start();
    final c = await alice.open('bob-phone');
    b.wire.failDeletes = true;
    await expectLater(bob.collect(), throwsA(isA<MailboxError>()));
    await bob.close();
    b.wire.failDeletes = false;
    bob = await b.start();
    final got = <String>[];
    bob.incoming.listen((x) => got.add(x.text));
    await bob.collect();
    await alice.send(c, 'one');
    await bob.collect();
    expect(got, ['one'], reason: '${[for (final e in b.log) e['event']]}');
    await alice.close();
    await bob.close();
  });

  // The forged welcome comes first: the server sees the conversation's id
  // in the commit identifier before Alice's welcome goes. Bob joins the
  // forgery (nothing held yet), then refuses Alice's real welcome as one
  // "into a conversation this phone holds".
  test('W2 a forged welcome that reaches Bob before the real one does not '
      'cost Bob the real welcome or the messages after it', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final m = device('mallory-phone');
    final alice = await a.start();
    final bob = await b.start();
    final mallory = await m.start();
    final got = <String>[];
    bob.incoming.listen((x) => got.add(x.text));
    final release = a.wire.holdNextOtherPost();
    final opening = alice.open('bob-phone');
    while (a.wire.otherPostsHeld == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final id = alice.keys.conversations().single.id;
    final bobId = (await mallory.mailbox.findDevice('bob-phone'))!;
    final kp = await mallory.mailbox.takeKeyPackage(bobId);
    final fake = await mallory.keys.start(id: id);
    final change = await fake.add([kp!]);
    await fake.confirm();
    await mallory.mailbox.send(
      to: bobId,
      label: Label.welcome,
      bytes: change.welcome!,
    );
    await bob.collect();
    release();
    final c = await opening;
    await alice.send(c, 'one');
    await bob.collect();
    await alice.send(c, 'two');
    await bob.collect();
    expect(
      got,
      ['one', 'two'],
      reason: '${[for (final e in b.log) e['event']]}',
    );
    await alice.close();
    await bob.close();
    await mallory.close();
  });
  // As W2, Bob not collecting in between: the server sees the conversation's id
  // in the commit identifier before Alice's welcome goes. Bob joins the
  // forgery (nothing held yet), then refuses Alice's real welcome as one
  // "into a conversation this phone holds".
  test('W3 as W2, with the forgery, the real welcome and the first message '
      'all collected in one collect', () async {
    final a = device('alice-phone');
    final b = device('bob-phone');
    final m = device('mallory-phone');
    final alice = await a.start();
    final bob = await b.start();
    final mallory = await m.start();
    final got = <String>[];
    bob.incoming.listen((x) => got.add(x.text));
    final release = a.wire.holdNextOtherPost();
    final opening = alice.open('bob-phone');
    while (a.wire.otherPostsHeld == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final id = alice.keys.conversations().single.id;
    final bobId = (await mallory.mailbox.findDevice('bob-phone'))!;
    final kp = await mallory.mailbox.takeKeyPackage(bobId);
    final fake = await mallory.keys.start(id: id);
    final change = await fake.add([kp!]);
    await fake.confirm();
    await mallory.mailbox.send(
      to: bobId,
      label: Label.welcome,
      bytes: change.welcome!,
    );
    release();
    final c = await opening;
    await alice.send(c, 'one');
    await bob.collect();
    await alice.send(c, 'two');
    await bob.collect();
    expect(
      got,
      ['one', 'two'],
      reason: '${[for (final e in b.log) e['event']]}',
    );
    await alice.close();
    await bob.close();
    await mallory.close();
  });

  // A start refused at sign-in threw with the mailbox still feeding the
  // dead client its readings (traced by the review; S1 failed at 136a4180,
  // measured).
  test('S1 a refused start leaves the mailbox as it was', () async {
    final b = device('bob-phone');
    final mailbox = Mailbox(
      base: server.base,
      client: b.wire,
      tokens: ({required fresh}) async =>
          throw const TokenRefused('signed out'),
    );
    await expectLater(
      Client.start(
        keys: await b.keys(),
        history: await b.history(),
        mailbox: mailbox,
      ),
      throwsA(isA<MailboxSignInError>()),
    );
    expect(mailbox.onReading, isNull);
  });
}
