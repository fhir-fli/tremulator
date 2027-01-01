import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:tremulator_calls/tremulator_calls.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/memory_history.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';
import 'package:tremulator_test_server/tremulator_test_server.dart';

// Two phones in one process, a real fhirant in the same process, the real
// WebRTC plugin. The call setup goes through the mailbox encrypted; the
// connection itself is over loopback, no relay.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late TestServer server;
  late Client alice;
  late Client bob;
  late Conversation conversation;
  late List<Map<String, Object?>> aliceLog;
  late List<Map<String, Object?>> bobLog;
  late _Link aliceLink;
  late _Link bobLink;

  setUp(() async {
    server = await TestServer.start();
    aliceLog = [];
    bobLog = [];
    aliceLink = _Link();
    bobLink = _Link();
    alice = await _phone('alice-phone', server.base, aliceLog, aliceLink);
    bob = await _phone('bob-phone', server.base, bobLog, bobLink);
    conversation = await alice.open('bob-phone');
    await bob.collect();
    await alice.listen();
    await bob.listen();
  });

  tearDown(() async {
    await alice.close();
    await bob.close();
    await server.stop();
  });

  testWidgets('a call set up through the mailbox connects, then hangs up', (
    _,
  ) async {
    final aliceCalls = Calls(alice);
    final bobCalls = Calls(bob);
    final bobsCall = Completer<Call>();
    bobCalls.ringing.listen((c) async {
      await c.answer();
      bobsCall.complete(c);
    });

    final call = await aliceCalls.start(conversation);
    await call.connected.timeout(const Duration(seconds: 30));
    final answered = await bobsCall.future;
    await answered.connected.timeout(const Duration(seconds: 30));

    final route = await call.route();
    expect(route, isNotNull);
    expect(route!.relayed, isFalse, reason: 'loopback, no relay configured');

    // Each phone logs its own certificate fingerprint as gathered: one
    // SHA-256, as the statistics name it (the lab hunts these on the
    // server, E3 b).
    for (final log in [aliceLog, bobLog]) {
      final fps = log.firstWhere(
        (e) => e['event'] == 'gathered',
      )['fingerprints'];
      expect(fps, [matches(RegExp(r'^[0-9A-F]{2}(:[0-9A-F]{2}){31}$'))]);
    }

    // The offer and the answer each went through the server as a `call`
    // blob, never as chat.
    expect(
      aliceLog.where((e) => e['event'] == 'offer-sent' && e['call'] == call.id),
      hasLength(1),
    );
    expect(
      bobLog.where((e) => e['event'] == 'answer-sent' && e['call'] == call.id),
      hasLength(1),
    );

    await call.hangUp();
    await _until(
      () => bobLog.any(
        (e) => e['event'] == 'call-ended' && e['why'] == 'remote-hangup',
      ),
    );
    await aliceCalls.close();
    await bobCalls.close();
  });

  testWidgets(
    "the far phone's connection vanishes: the caller tries to reconnect, "
    'then ends the call as lost',
    (_) async {
      final aliceCalls = Calls(alice);
      final bobCalls = Calls(bob);
      final bobsCall = Completer<Call>();
      bobCalls.ringing.listen((c) async {
        await c.answer();
        bobsCall.complete(c);
      });
      final call = await aliceCalls.start(conversation);
      await call.connected.timeout(const Duration(seconds: 30));
      final answered = await bobsCall.future;
      await answered.connected.timeout(const Duration(seconds: 30));

      // Bob's connection goes with no hang-up, as when his phone dies.
      await answered.connection!.close();

      final why = await call.ended.timeout(const Duration(seconds: 150));
      expect(why, 'lost');
      expect(
        aliceLog.where(
          (e) => e['event'] == 'reconnecting' && e['call'] == call.id,
        ),
        hasLength(1),
      );
      expect(
        aliceLog.where(
          (e) => e['event'] == 'restart-sent' && e['call'] == call.id,
        ),
        isNotEmpty,
      );
      await aliceCalls.close();
      await bobCalls.close();
    },
  );

  testWidgets(
    'a restart on a working call is answered and the call carries on',
    (_) async {
      final aliceCalls = Calls(alice);
      final bobCalls = Calls(bob);
      final (call, answered) = await _connect(
        aliceCalls,
        bobCalls,
        conversation,
      );

      call.debugLinkLost();
      await _until(
        () => aliceLog.any(
          (e) => e['event'] == 'answer-applied' && e['n'] == 1,
        ),
      );
      expect(
        aliceLog.where(
          (e) => e['event'] == 'reconnected' && e['call'] == call.id,
        ),
        hasLength(1),
      );
      // Offer 1 went out and Bob answered offer 1, both through the mailbox.
      expect(
        aliceLog.where(
          (e) => e['event'] == 'offer-sent' && e['n'] == 1,
        ),
        hasLength(1),
      );
      expect(
        bobLog.where(
          (e) => e['event'] == 'answer-sent' && e['n'] == 1,
        ),
        hasLength(1),
      );
      final back = aliceLog.lastWhere((e) => e['event'] == 'reconnected');
      expect(back['control'], 'RTCDataChannelOpen');
      expect((await call.route())?.relayed, isFalse);

      // Still a call: the hang-up reaches Bob.
      await call.hangUp();
      expect(
        await answered.ended.timeout(const Duration(seconds: 30)),
        'remote-hangup',
      );
      await aliceCalls.close();
      await bobCalls.close();
    },
  );

  testWidgets(
    'a restart answer with a different certificate fingerprint ends the call',
    (_) async {
      // Bob's first answer arrives as sent; the answer to the restart has
      // one fingerprint digit changed, as a different phone's would.
      var answers = 0;
      final aliceCalls = Calls(
        alice,
        alterRemoteSdp: (sdp) => ++answers == 1 ? sdp : _changeFingerprint(sdp),
      );
      final bobCalls = Calls(bob);
      final (call, answered) = await _connect(
        aliceCalls,
        bobCalls,
        conversation,
      );

      call.debugLinkLost();
      expect(
        await call.ended.timeout(const Duration(seconds: 30)),
        'fingerprint-changed',
      );
      expect(
        await answered.ended.timeout(const Duration(seconds: 30)),
        'remote-hangup',
      );
      await aliceCalls.close();
      await bobCalls.close();
    },
  );

  testWidgets(
    'a restart offer with a different certificate fingerprint ends the call',
    (_) async {
      var offers = 0;
      final aliceCalls = Calls(alice);
      final bobCalls = Calls(
        bob,
        alterRemoteSdp: (sdp) => ++offers == 1 ? sdp : _changeFingerprint(sdp),
      );
      final (call, answered) = await _connect(
        aliceCalls,
        bobCalls,
        conversation,
      );

      call.debugLinkLost();
      expect(
        await answered.ended.timeout(const Duration(seconds: 30)),
        'fingerprint-changed',
      );
      expect(
        await call.ended.timeout(const Duration(seconds: 30)),
        'remote-hangup',
      );
      // Bob refused the offer, so he never answered it.
      expect(
        bobLog.where((e) => e['event'] == 'answer-sent' && e['n'] == 1),
        isEmpty,
      );
      await aliceCalls.close();
      await bobCalls.close();
    },
  );

  testWidgets(
    'a restart offer for a call this phone does not have does not ring',
    (_) async {
      final bobCalls = Calls(bob);
      final rang = <Call>[];
      bobCalls.ringing.listen(rang.add);

      await alice.sendCall(
        conversation,
        const Signal(
          type: SignalType.offer,
          call: 'no-such-call',
          sdp: 'v=0\r\n',
          number: 1,
        ).encode(),
      );
      await _until(
        () => bobLog.any(
          (e) => e['event'] == 'restart-ignored' && e['call'] == 'no-such-call',
        ),
      );
      expect(rang, isEmpty);
      await bobCalls.close();
    },
  );

  testWidgets(
    'a changed certificate fingerprint in the setup is refused',
    (_) async {
      // Alice reads Bob's answer with one hex digit of its fingerprint
      // changed, as a dishonest relay of the setup would deliver it. Bob's
      // real certificate then fails the check (RFC 8122 section 6.2).
      final aliceCalls = Calls(alice, alterRemoteSdp: _changeFingerprint);
      final bobCalls = Calls(bob);
      final answered = Completer<Call>();
      bobCalls.ringing.listen((c) {
        unawaited(c.answer());
        answered.complete(c);
      });

      final call = await aliceCalls.start(conversation);
      await expectLater(
        call.connected.timeout(const Duration(seconds: 30)),
        throwsA(isA<StateError>()),
      );
      // It ends at once as failed: a call that cannot be set up for want
      // of a route keeps trying for Calls.setupDeadline (90 s), one whose
      // other end is the wrong certificate must not.
      expect(await call.ended.timeout(const Duration(seconds: 5)), 'failed');
      expect(
        aliceLog.where((e) => e['event'] == 'reconnecting'),
        isEmpty,
        reason: 'no retry after a refused certificate',
      );
      expect(
        aliceLog.where((e) => e['event'] == 'setup-deadline'),
        isEmpty,
      );
      // The handshake failed, read from the transport's own state (W3C
      // WebRTC 1.0, RTCDtlsTransportState "failed": "failure to validate
      // the remote fingerprint").
      final why = aliceLog.singleWhere((e) => e['event'] == 'setup-failed');
      expect(why['dtls'], contains('failed'));
      expect(why['why'], 'handshake');
      // The description was accepted and the handshake tried: the failure
      // is the certificate check, not a garbled description.
      final states = [
        for (final e in aliceLog)
          if (e['event'] == 'call-state') e['state'],
      ];
      expect(states, contains('RTCPeerConnectionStateConnecting'));
      expect(states.last, 'RTCPeerConnectionStateFailed');
      expect(states, isNot(contains('RTCPeerConnectionStateConnected')));
      // Bob's side. His handshake can finish before Alice refuses his
      // certificate, so his connection may show "connected" for a moment
      // (the lab, calls49: about 30 ms) before it fails. A failed DTLS
      // transport is not repaired by our restarts: a new DTLS association
      // needs changed fingerprints, setup roles or tls-id in a new
      // offer/answer (RFC 8842 section 3.1), and "an ICE restart does not by
      // default require a new DTLS association" (section 6). So he ends the
      // call at once as failed too, not 90 s later as lost.
      final bobCall = await answered.future;
      expect(
        await bobCall.ended.timeout(const Duration(seconds: 5)),
        'failed',
      );
      expect(
        bobLog.where((e) => e['event'] == 'reconnecting'),
        isEmpty,
        reason: 'no wait for a link that cannot come back',
      );
      final bobWhy = bobLog.singleWhere(
        (e) =>
            e['event'] == 'setup-failed' || e['event'] == 'connection-failed',
      );
      expect(bobWhy['dtls'], contains('failed'));
      expect(bobWhy['why'], 'handshake');
      await aliceCalls.close();
      await bobCalls.close();
    },
  );

  testWidgets(
    "an offer sent while the caller's link is down is sent again and the "
    'call connects',
    (_) async {
      final aliceCalls = Calls(
        alice,
        sendRetry: const Duration(milliseconds: 200),
      );
      final bobCalls = Calls(bob);
      final bobsCall = Completer<Call>();
      bobCalls.ringing.listen((c) async {
        await c.answer();
        bobsCall.complete(c);
      });

      aliceLink.down = true;
      final call = await aliceCalls.start(conversation);
      await _until(
        () => aliceLog.any(
          (e) => e['event'] == 'send-failed' && e['type'] == 'offer',
        ),
      );
      aliceLink.down = false;

      await call.connected.timeout(const Duration(seconds: 30));
      await (await bobsCall.future).connected.timeout(
        const Duration(seconds: 30),
      );
      final sent = aliceLog.singleWhere((e) => e['event'] == 'offer-sent');
      expect(sent['attempt'], greaterThan(1));
      expect(sent['n'], 0);
      await aliceCalls.close();
      await bobCalls.close();
    },
  );

  testWidgets(
    "an answer sent while the callee's link is down is sent again and the "
    'call connects',
    (_) async {
      final aliceCalls = Calls(alice);
      final bobCalls = Calls(
        bob,
        sendRetry: const Duration(milliseconds: 200),
      );
      final bobsCall = Completer<Call>();
      bobCalls.ringing.listen((c) async {
        bobLink.down = true;
        await c.answer();
        bobsCall.complete(c);
      });

      final call = await aliceCalls.start(conversation);
      await _until(
        () => bobLog.any(
          (e) => e['event'] == 'send-failed' && e['type'] == 'answer',
        ),
      );
      bobLink.down = false;

      await call.connected.timeout(const Duration(seconds: 30));
      await (await bobsCall.future).connected.timeout(
        const Duration(seconds: 30),
      );
      final sent = bobLog.singleWhere((e) => e['event'] == 'answer-sent');
      expect(sent['attempt'], greaterThan(1));
      expect(sent['n'], 0);
      await aliceCalls.close();
      await bobCalls.close();
    },
  );

  // Offer lifetime (Calls.offerLifetime; Matrix client-server API v1.13,
  // m.call.invite lifetime; Signal ringrtc MAX_MESSAGE_AGE and
  // TIME_OUT_PERIOD). Found by the twenty-seventh review.
  testWidgets(
    'an offer the phone reads two minutes after the server stored it does '
    'not ring, and is reported missed',
    (_) async {
      final aliceCalls = Calls(alice);
      final bobCalls = Calls(bob);
      final rang = <Call>[];
      bobCalls.ringing.listen(rang.add);
      final missed = bobCalls.missed.first;
      bobLink.dateShift = const Duration(minutes: 2);
      final call = await aliceCalls.start(conversation);
      final m = await missed.timeout(const Duration(seconds: 30));
      expect(m.id, call.id);
      expect(rang, isEmpty);
      expect(bobLog.where((e) => e['event'] == 'offer-expired'), hasLength(1));
      call.connected.ignore();
      await aliceCalls.close();
      await bobCalls.close();
    },
  );

  // Two setups sent close together can arrive in either order, and one a
  // key change got in front of is sent again (Client.sendCall; found by the
  // forty-eighth review).
  testWidgets(
    'an offer that comes after its own hang-up, twice, does not ring and is '
    'reported missed once; the next call rings',
    (_) async {
      final bobCalls = Calls(bob);
      final rang = <Call>[];
      final missed = <MissedCall>[];
      bobCalls.ringing.listen(rang.add);
      bobCalls.missed.listen(missed.add);
      String offer(String id) => Signal(
        type: SignalType.offer,
        call: id,
        sdp: 'v=0',
        number: 0,
      ).encode();
      await alice.sendCall(
        conversation,
        const Signal(type: SignalType.hangup, call: 'over').encode(),
      );
      await _until(() => bobLog.any((e) => e['type'] == 'hangup'));
      await alice.sendCall(conversation, offer('over'));
      await alice.sendCall(conversation, offer('over'));
      await alice.sendCall(conversation, offer('next'));
      await _until(() => rang.isNotEmpty);
      expect([for (final c in rang) c.id], ['next']);
      expect([for (final m in missed) m.id], ['over']);
      expect(bobLog.where((e) => e['event'] == 'offer-over'), hasLength(2));
      await bobCalls.close();
    },
  );

  testWidgets(
    'a ringing call nobody answers stops ringing when its offer reaches '
    'the lifetime, and is reported missed',
    (_) async {
      final aliceCalls = Calls(alice);
      final bobCalls = Calls(bob, offerLifetime: const Duration(seconds: 6));
      final ringing = bobCalls.ringing.first;
      final missed = bobCalls.missed.first;
      final call = await aliceCalls.start(conversation);
      final bobsCall = await ringing.timeout(const Duration(seconds: 30));
      final rangAt = DateTime.now();
      expect(
        await bobsCall.ended.timeout(const Duration(seconds: 30)),
        'missed',
      );
      // At the offer's lifetime, counted from when it was stored: it rang
      // within a couple of seconds of being stored, so between 4 s and 7 s.
      final rang = DateTime.now().difference(rangAt);
      expect(rang, greaterThanOrEqualTo(const Duration(seconds: 4)));
      expect(rang, lessThanOrEqualTo(const Duration(seconds: 7)));
      expect((await missed.timeout(const Duration(seconds: 1))).id, call.id);
      call.connected.ignore();
      await aliceCalls.close();
      await bobCalls.close();
    },
  );

  // Found by the twenty-eighth review: answer() on a call the ring timer
  // had ended opened a connection nothing would close.
  testWidgets(
    'answering a call that already ended as missed is refused and opens '
    'nothing',
    (_) async {
      final aliceCalls = Calls(alice);
      final bobCalls = Calls(bob, offerLifetime: const Duration(seconds: 3));
      final ringing = bobCalls.ringing.first;
      final call = await aliceCalls.start(conversation);
      call.connected.ignore();
      final bobsCall = await ringing.timeout(const Duration(seconds: 30));
      expect(
        await bobsCall.ended.timeout(const Duration(seconds: 30)),
        'missed',
      );
      await expectLater(bobsCall.answer(), throwsA(isA<StateError>()));
      expect(bobsCall.connection, isNull);
      await aliceCalls.close();
      await bobCalls.close();
    },
  );

  // Found by the twenty-ninth review: a hang-up handled while answer() was
  // opening the connection ended the call before the connection existed,
  // so nothing closed it.
  testWidgets(
    'a hang-up handled while answer() opens the connection leaves no open '
    'connection',
    (_) async {
      final aliceCalls = Calls(alice);
      Call? bobsCall;
      Future<void>? answering;
      final bobCalls = Calls(
        bob,
        report: (e) {
          bobLog.add(e);
          // The tap lands just as the caller's hang-up arrives: it runs
          // before the hang-up is applied.
          if (e['event'] == 'signal-received' &&
              e['type'] == 'hangup' &&
              bobsCall != null) {
            answering = bobsCall.answer();
          }
        },
      );
      final ringing = bobCalls.ringing.first;
      final call = await aliceCalls.start(conversation);
      call.connected.ignore();
      bobsCall = await ringing.timeout(const Duration(seconds: 30));
      bobsCall.connected.ignore();
      await call.hangUp();
      expect(
        await bobsCall.ended.timeout(const Duration(seconds: 30)),
        'remote-hangup',
      );
      expect(answering, isNotNull, reason: 'the tap ran');
      await expectLater(answering, throwsA(isA<StateError>()));
      await Future<void>.delayed(const Duration(seconds: 2));
      final pc = bobsCall.connection;
      expect(pc == null || !await _isOpen(pc), isTrue);
      await aliceCalls.close();
      await bobCalls.close();
    },
  );

  testWidgets(
    'a call answered before the hang-up has its connection closed (the '
    'open-connection probe reads closed when closed)',
    (_) async {
      final aliceCalls = Calls(alice);
      final bobCalls = Calls(bob);
      final ringing = bobCalls.ringing.first;
      final call = await aliceCalls.start(conversation);
      call.connected.ignore();
      final bobsCall = await ringing.timeout(const Duration(seconds: 30));
      bobsCall.connected.ignore();
      await bobsCall.answer();
      await call.hangUp();
      await bobsCall.ended.timeout(const Duration(seconds: 30));
      await Future<void>.delayed(const Duration(seconds: 2));
      final pc = bobsCall.connection;
      expect(pc, isNotNull);
      expect(await _isOpen(pc!), isFalse);
      await aliceCalls.close();
      await bobCalls.close();
    },
  );

  testWidgets(
    'a hang-up the phone reads two minutes late still stops the ringing',
    (_) async {
      final aliceCalls = Calls(alice);
      final bobCalls = Calls(bob);
      final ringing = bobCalls.ringing.first;
      final call = await aliceCalls.start(conversation);
      final bobsCall = await ringing.timeout(const Duration(seconds: 30));
      call.connected.ignore();
      bobLink.dateShift = const Duration(minutes: 2);
      await call.hangUp();
      expect(
        await bobsCall.ended.timeout(const Duration(seconds: 30)),
        'remote-hangup',
      );
      await aliceCalls.close();
      await bobCalls.close();
    },
  );

  testWidgets(
    'a hang-up sent while the link is down is sent again and reaches the '
    'other phone',
    (_) async {
      // Bob's phone rings and he has not answered, so there is no control
      // channel: only the mailbox can carry Alice's hang-up.
      final aliceCalls = Calls(
        alice,
        sendRetry: const Duration(milliseconds: 200),
      );
      final bobCalls = Calls(bob);
      final ringing = bobCalls.ringing.first;
      final call = await aliceCalls.start(conversation);
      final bobsCall = await ringing.timeout(const Duration(seconds: 30));
      // Hung up before it connected: `connected` fails with the reason.
      final neverConnected = expectLater(
        call.connected,
        throwsA(isA<StateError>()),
      );

      aliceLink.down = true;
      final hangingUp = aliceCalls.close();
      await _until(
        () => aliceLog.any((e) => e['event'] == 'hangup-not-sent'),
      );
      aliceLink.down = false;
      await hangingUp;
      await neverConnected;

      expect(
        await bobsCall.ended.timeout(const Duration(seconds: 30)),
        'remote-hangup',
      );
      final sent = aliceLog.singleWhere((e) => e['event'] == 'hangup-sent');
      expect(sent['attempt'], greaterThan(1));
      await bobCalls.close();
    },
  );

  testWidgets(
    'on a slow link the caller stops its video, the other phone is told and '
    'stops receiving it, it stays off when the link recovers, and a tap '
    'brings it back',
    (_) async {
      // The round trip is played: 0.4 s, then 9 s (a queue, as P1 built in
      // calls8), then 0.4 s again. Times shortened for the test.
      var slow = false;
      final aliceCalls = Calls(
        alice,
        videoGuard: () => VideoGuard(startHold: const Duration(seconds: 3)),
        guardEvery: const Duration(milliseconds: 200),
        roundTrip: (_) async => slow ? 9.0 : 0.4,
      );
      final bobCalls = Calls(bob, videoGuard: null);
      final screen = await navigator.mediaDevices.getDisplayMedia({
        'video': {
          'deviceId': {'exact': '0'},
          'mandatory': {'frameRate': 30.0},
        },
        'audio': false,
      });
      final bobsCall = Completer<Call>();
      bobCalls.ringing.listen((c) async {
        await c.answer();
        bobsCall.complete(c);
      });
      final call = await aliceCalls.start(conversation, media: screen);
      await call.connected.timeout(const Duration(seconds: 30));
      final answered = await bobsCall.future;
      await answered.connected.timeout(const Duration(seconds: 30));
      final bobSays = <bool>[];
      answered.video.listen((c) {
        expect(c.local, isFalse);
        bobSays.add(c.sending);
      });

      Future<int> framesAtBob() async {
        for (final r in await answered.stats()) {
          if (r.type == 'inbound-rtp' && r.values['kind'] == 'video') {
            return (r.values['framesReceived'] as num?)?.toInt() ?? 0;
          }
        }
        return 0;
      }

      Future<bool> framesFlow() async {
        final before = await framesAtBob();
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        return await framesAtBob() > before;
      }

      // Sound first: no video until the round trip has been quiet for the
      // start hold.
      expect(await framesAtBob(), 0, reason: 'no video at the start');
      for (var i = 0; i < 100 && await framesAtBob() == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(await framesFlow(), isTrue, reason: 'video flows at first');

      expect(
        aliceLog.where((e) => e['event'] == 'video-sending').single['sending'],
        isTrue,
      );
      slow = true;
      await _until(() => bobSays.contains(false));
      final off = aliceLog.lastWhere((e) => e['event'] == 'video-sending');
      expect(off['sending'], isFalse);
      // Frames already on the way may still land; then none.
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(await framesFlow(), isFalse, reason: 'video stopped');

      slow = false;
      // Three seconds of a good link: still off, and nothing said.
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(bobSays, [true, false]);
      expect(await framesFlow(), isFalse, reason: 'no tap, no video');

      await call.retryVideo();
      await _until(() => bobSays.length == 3);
      expect(
        aliceLog.lastWhere((e) => e['event'] == 'video-sending')['by'],
        'tap',
      );
      expect(bobSays, [true, false, true]);
      expect(await framesFlow(), isTrue, reason: 'video back');
      expect(
        aliceLog.where((e) => e['event'] == 'video-guard-failed'),
        isEmpty,
      );

      await aliceCalls.close();
      await bobCalls.close();
      for (final t in screen.getTracks()) {
        await t.stop();
      }
    },
  );

  testWidgets(
    'holdCountsVideo: through the start hold the video encoding stays '
    'active and keeps encoding (black frames), then the picture starts; '
    'a stop by the guard still sets it inactive, and a tap brings it back',
    (_) async {
      // libwebrtc counts a video stream in the most the call may use only
      // while it is active and its encoder has produced a frame in the last
      // 2 s (video_send_stream_impl.cc, branch-heads/7871,
      // SignalEncoderTimedOut); a disabled track renders black frames (W3C
      // Media Capture and Streams). So: active, and frames encoded across
      // more than 2 s of the hold, with no video-sending event yet.
      var slow = false;
      final aliceCalls = Calls(
        alice,
        holdCountsVideo: true,
        videoGuard: () => VideoGuard(startHold: const Duration(seconds: 8)),
        guardEvery: const Duration(milliseconds: 200),
        roundTrip: (_) async => slow ? 9.0 : 0.4,
      );
      final bobCalls = Calls(bob, videoGuard: null);
      final screen = await navigator.mediaDevices.getDisplayMedia({
        'video': {
          'deviceId': {'exact': '0'},
          'mandatory': {'frameRate': 30.0},
        },
        'audio': false,
      });
      final bobsCall = Completer<Call>();
      bobCalls.ringing.listen((c) async {
        await c.answer();
        bobsCall.complete(c);
      });
      final call = await aliceCalls.start(conversation, media: screen);
      await call.connected.timeout(const Duration(seconds: 30));
      final answered = await bobsCall.future;
      await answered.connected.timeout(const Duration(seconds: 30));

      Future<num> outbound(String key) async {
        num n = 0;
        for (final r in await call.stats()) {
          if (r.type == 'outbound-rtp' && r.values['kind'] == 'video') {
            n += (r.values[key] as num?) ?? 0;
          }
        }
        return n;
      }

      Future<List<bool?>> active() async => [
        for (final s in await call.connection!.getSenders())
          if (s.track?.kind == 'video')
            for (final e in s.parameters.encodings ?? <RTCRtpEncoding>[])
              e.active,
      ];

      bool started() => aliceLog.any((e) => e['event'] == 'video-sending');

      await Future<void>.delayed(const Duration(seconds: 1));
      expect(await active(), [true], reason: 'active in the hold');
      final frames0 = await outbound('framesEncoded');
      final bytes0 = await outbound('bytesSent');
      await Future<void>.delayed(const Duration(milliseconds: 3500));
      final frames1 = await outbound('framesEncoded');
      final bytes1 = await outbound('bytesSent');
      expect(started(), isFalse, reason: 'still held when measured');
      expect(frames1, greaterThan(frames0), reason: 'encoding in the hold');
      expect(
        await _videoFrames(answered),
        greaterThan(0),
        reason: 'the black frames reach Bob',
      );

      await _until(started);
      expect(
        aliceLog.where((e) => e['event'] == 'video-sending').single,
        allOf(containsPair('sending', true), containsPair('by', 'guard')),
      );
      final bytes2 = await outbound('bytesSent');
      await Future<void>.delayed(const Duration(milliseconds: 3500));
      final bytes3 = await outbound('bytesSent');
      // ignore: avoid_print
      print(
        'holdCountsVideo bytes in 3.5 s: hold ${bytes1 - bytes0}, '
        'after start ${bytes3 - bytes2}; frames in hold ${frames1 - frames0}',
      );
      expect(await active(), [true], reason: 'active once started');
      // Black frames cost less than the picture: 5,484 bytes against
      // 14,281 over 3.5 s on the test's screen (lab/e5/hcv_calls_test.log).
      expect(
        bytes1 - bytes0,
        lessThan(bytes3 - bytes2),
        reason: 'black frames in the hold',
      );

      slow = true;
      await _until(
        () =>
            aliceLog.lastWhere(
              (e) => e['event'] == 'video-sending',
            )['sending'] ==
            false,
      );
      expect(await active(), [false], reason: 'inactive after a stop');

      slow = false;
      await call.retryVideo();
      expect(await active(), [true], reason: 'active after a tap');
      final frames = await _videoFrames(answered);
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(
        await _videoFrames(answered),
        greaterThan(frames),
        reason: 'video back',
      );
      expect(
        aliceLog.where((e) => e['event'] == 'video-guard-failed'),
        isEmpty,
      );

      await aliceCalls.close();
      await bobCalls.close();
      for (final t in screen.getTracks()) {
        await t.stop();
      }
    },
  );

  testWidgets(
    'video that is not sent sends no packets at all, padding included, '
    'before it starts and after it stops',
    (_) async {
      // E5 e5r3 P1: Alice's video sent no frames all call but sent
      // header-only packets at 17-19 kbit/s, on a 50 kbit/s link
      // (lab/e5/RESULTS.md). A stream that is not sending is silent:
      // RTCRtpEncodingParameters.active false, "the encoding is not being
      // sent" (W3C WebRTC 1.0).
      // The guard holds the video for its start hold of a steady round
      // trip (VideoGuard.startHold), 20 s here; then a 9 s round trip stops
      // it, as in the test before.
      var slow = false;
      final aliceCalls = Calls(
        alice,
        videoGuard: () => VideoGuard(startHold: const Duration(seconds: 20)),
        guardEvery: const Duration(milliseconds: 200),
        roundTrip: (_) async => slow ? 9.0 : 0.4,
      );
      final bobCalls = Calls(bob, videoGuard: null);
      final screen = await navigator.mediaDevices.getDisplayMedia({
        'video': {
          'deviceId': {'exact': '0'},
          'mandatory': {'frameRate': 30.0},
        },
        'audio': false,
      });
      final bobsCall = Completer<Call>();
      bobCalls.ringing.listen((c) async {
        await c.answer();
        bobsCall.complete(c);
      });
      final call = await aliceCalls.start(conversation, media: screen);
      await call.connected.timeout(const Duration(seconds: 30));
      await (await bobsCall.future).connected.timeout(
        const Duration(seconds: 30),
      );

      // Every video packet Alice sent: media, padding and resends.
      Future<int> videoPackets() async {
        var n = 0;
        for (final r in await call.stats()) {
          if (r.type == 'outbound-rtp' && r.values['kind'] == 'video') {
            n += (r.values['packetsSent'] as num?)?.toInt() ?? 0;
          }
        }
        return n;
      }

      Future<int> sentOver10s(String phase) async {
        final before = await videoPackets();
        await Future<void>.delayed(const Duration(seconds: 10));
        final after = await videoPackets();
        return after - before;
      }

      expect(await sentOver10s('held'), 0, reason: 'held at the start');
      expect(
        aliceLog.where((e) => e['event'] == 'video-sending'),
        isEmpty,
        reason: 'still held when measured',
      );

      await _until(
        () => aliceLog.any(
          (e) => e['event'] == 'video-sending' && e['sending'] == true,
        ),
      );
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(await videoPackets(), greaterThan(0), reason: 'video flowed');

      slow = true;
      await _until(
        () =>
            aliceLog.lastWhere(
              (e) => e['event'] == 'video-sending',
            )['sending'] ==
            false,
      );
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(await sentOver10s('stopped'), 0, reason: 'stopped');

      await aliceCalls.close();
      await bobCalls.close();
      for (final t in screen.getTracks()) {
        await t.stop();
      }
    },
  );

  for (final guarded in [true, false]) {
    testWidgets(
      'videoMinBitrate and videoMaxBitrate are the lowest and highest '
      'rates on every video encoding, '
      '${guarded ? 'held and sent with the guard' : 'with no guard'}',
      (_) async {
        // E5e: libwebrtc's own lowest rate (an encoder target of 30,000
        // bit/s) and the sound overfilled P1's 50 kbit/s link
        // (lab/e5/RESULTS-E5e.md). Read back from the plugin, fresh.
        const min = 10000;
        // The stuck-video test's cap (lab/e5/RESULTS-stuck-video.md).
        const max = 600000;
        final aliceCalls = Calls(
          alice,
          videoMinBitrate: min,
          videoMaxBitrate: max,
          videoGuard: guarded
              ? () => VideoGuard(startHold: const Duration(seconds: 2))
              : null,
          guardEvery: const Duration(milliseconds: 200),
          roundTrip: (_) async => 0.4,
        );
        final bobCalls = Calls(bob, videoGuard: null);
        final screen = await navigator.mediaDevices.getDisplayMedia({
          'video': {
            'deviceId': {'exact': '0'},
            'mandatory': {'frameRate': 30.0},
          },
          'audio': false,
        });
        final bobsCall = Completer<Call>();
        bobCalls.ringing.listen((c) async {
          await c.answer();
          bobsCall.complete(c);
        });
        final call = await aliceCalls.start(conversation, media: screen);
        await call.connected.timeout(const Duration(seconds: 30));
        await (await bobsCall.future).connected.timeout(
          const Duration(seconds: 30),
        );

        Future<void> expectMin(String when) async {
          final encodings = await call.debugVideoEncodings();
          expect(encodings, isNotEmpty, reason: when);
          for (final e in encodings) {
            expect(e.minBitrate, min, reason: when);
            expect(e.maxBitrate, max, reason: when);
          }
        }

        if (guarded) {
          await expectMin('held');
          await _until(
            () => aliceLog.any(
              (e) => e['event'] == 'video-sending' && e['sending'] == true,
            ),
          );
        }
        await expectMin('sending');

        await aliceCalls.close();
        await bobCalls.close();
        for (final t in screen.getTracks()) {
          await t.stop();
        }
      },
    );
  }

  // null: the default, which is two streams (docs/DECISIONS.md D17).
  for (final separate in <bool?>[null, false]) {
    final apart = separate ?? true;
    testWidgets(
      apart
          ? 'by default the sound and the picture go in two streams'
          : 'with separateStreams off the sound and the picture go in one '
                'stream',
      (_) async {
        // RFC 8830 section 2: "a=msid:<stream id> <track id>" on each media
        // section names the stream its track is in.
        String? offer;
        final aliceCalls = separate == null
            ? Calls(alice, videoGuard: null)
            : Calls(alice, separateStreams: separate, videoGuard: null);
        final bobCalls = Calls(
          bob,
          alterRemoteSdp: (sdp) {
            offer ??= sdp;
            return sdp;
          },
        );
        final media = await navigator.mediaDevices.getUserMedia({
          'audio': true,
          'video': false,
        });
        final screen = await navigator.mediaDevices.getDisplayMedia({
          'video': {
            'deviceId': {'exact': '0'},
            'mandatory': {'frameRate': 30.0},
          },
          'audio': false,
        });
        for (final t in screen.getVideoTracks()) {
          await media.addTrack(t);
        }
        // remoteMedia does not hold events for a late listener: listen
        // before answering, when the tracks arrive.
        final arrived = <MediaStream>[];
        final bobsCall = Completer<Call>();
        bobCalls.ringing.listen((c) async {
          c.remoteMedia.listen(arrived.add);
          await c.answer();
          bobsCall.complete(c);
        });
        final call = await aliceCalls.start(conversation, media: media);
        final answered = await bobsCall.future;
        await answered.connected.timeout(const Duration(seconds: 30));

        final ids = _streamIds(offer!);
        expect(ids.keys, containsAll(['audio', 'video']));
        if (apart) {
          expect(ids['audio'], isNot(ids['video']));
        } else {
          expect(ids['audio'], ids['video']);
        }
        // What Bob's phone builds from it: the picture's stream holds no
        // sound when they are apart.
        await _until(
          () => arrived.any((s) => s.getVideoTracks().isNotEmpty),
        );
        final picture = arrived.firstWhere(
          (s) => s.getVideoTracks().isNotEmpty,
        );
        expect(picture.getAudioTracks(), apart ? isEmpty : isNotEmpty);

        await call.hangUp();
        await aliceCalls.close();
        await bobCalls.close();
        for (final t in [...media.getTracks(), ...screen.getTracks()]) {
          await t.stop();
        }
      },
    );
  }

  for (final suspend in [true, false]) {
    testWidgets(
      suspend
          ? 'with suspendVideoBelowMinimum on, video stops when the link '
                'allows less than its lowest rate, and sound flows on'
          : 'with suspendVideoBelowMinimum off, video is sent at its lowest '
                'rate whatever the link allows',
      (_) async {
        // Bob's answer limits what Alice may send to 20 kbit/s for video
        // ("b=AS", RFC 8866 section 5.8), below libwebrtc's lowest video
        // rate of 30 kbit/s (kDefaultMinVideoBitrateBps).
        final aliceCalls = Calls(
          alice,
          suspendVideoBelowMinimum: suspend,
          videoGuard: null,
          alterRemoteSdp: _limitVideo,
        );
        final bobCalls = Calls(bob, videoGuard: null);
        final media = await navigator.mediaDevices.getUserMedia({
          'audio': true,
          'video': false,
        });
        final screen = await navigator.mediaDevices.getDisplayMedia({
          'video': {
            'deviceId': {'exact': '0'},
            'mandatory': {'frameRate': 30.0},
          },
          'audio': false,
        });
        for (final t in screen.getVideoTracks()) {
          await media.addTrack(t);
        }
        final bobsCall = Completer<Call>();
        bobCalls.ringing.listen((c) async {
          await c.answer();
          bobsCall.complete(c);
        });
        final call = await aliceCalls.start(conversation, media: media);
        final answered = await bobsCall.future;
        await answered.connected.timeout(const Duration(seconds: 30));

        // Let the estimate settle, then watch three seconds.
        await Future<void>.delayed(const Duration(seconds: 5));
        final frames = await _videoFrames(answered);
        final sound = await _audioPackets(answered);
        await Future<void>.delayed(const Duration(seconds: 3));
        final framesGrew = await _videoFrames(answered) - frames;
        expect(await _audioPackets(answered), greaterThan(sound));
        if (suspend) {
          expect(framesGrew, 0, reason: 'video suspended');
        } else {
          expect(framesGrew, greaterThan(0), reason: 'video at its floor');
        }

        await call.hangUp();
        await aliceCalls.close();
        await bobCalls.close();
        for (final t in [...media.getTracks(), ...screen.getTracks()]) {
          await t.stop();
        }
      },
    );
  }

  for (final suspend in [true, false]) {
    testWidgets(
      suspend
          ? 'video held back below its lowest rate is reported on both phones'
          : 'video sent at its lowest rate is never reported held',
      (_) async {
        final aliceCalls = Calls(
          alice,
          suspendVideoBelowMinimum: suspend,
          videoGuard: () => VideoGuard(startSending: true),
          guardEvery: const Duration(milliseconds: 200),
          roundTrip: (_) async => 0.4,
          heldAfter: const Duration(seconds: 2),
          alterRemoteSdp: _limitVideo,
        );
        final bobCalls = Calls(bob, videoGuard: null);
        // Sound as well as video, as in the suspend test above: with video
        // alone under the same limit the engine sent it (183 frames in
        // about 8 s, 2026-11-09), so the test needs both.
        final media = await navigator.mediaDevices.getUserMedia({
          'audio': true,
          'video': false,
        });
        final screen = await navigator.mediaDevices.getDisplayMedia({
          'video': {
            'deviceId': {'exact': '0'},
            'mandatory': {'frameRate': 30.0},
          },
          'audio': false,
        });
        for (final t in screen.getVideoTracks()) {
          await media.addTrack(t);
        }
        final bobsCall = Completer<Call>();
        final bobSays = <VideoChange>[];
        bobCalls.ringing.listen((c) async {
          c.video.listen(bobSays.add);
          await c.answer();
          bobsCall.complete(c);
        });
        final call = await aliceCalls.start(conversation, media: media);
        final aliceSays = <VideoChange>[];
        call.video.listen(aliceSays.add);
        final answered = await bobsCall.future;
        await answered.connected.timeout(const Duration(seconds: 30));

        await Future<void>.delayed(const Duration(seconds: 8));
        final aliceHeld = aliceSays.where((c) => c.held).toList();
        final bobHeld = bobSays.where((c) => c.held).toList();
        if (suspend) {
          expect(aliceHeld, isNotEmpty, reason: 'Alice told she is held');
          expect(aliceHeld.first.local, isTrue);
          expect(aliceHeld.first.sending, isTrue);
          expect(bobHeld, isNotEmpty, reason: 'Bob told Alice is held');
          expect(bobHeld.first.local, isFalse);
          expect(
            aliceLog.where((e) => e['event'] == 'video-held'),
            isNotEmpty,
          );
        } else {
          expect(aliceHeld, isEmpty);
          expect(bobHeld, isEmpty);
        }

        await call.hangUp();
        await aliceCalls.close();
        await bobCalls.close();
        for (final t in [...media.getTracks(), ...screen.getTracks()]) {
          await t.stop();
        }
      },
    );
  }

  testWidgets(
    'stopped video stays open on the other phone, sound flows on, '
    'and a tap brings the picture back',
    (_) async {
      // The guard stops video by replacing the track with none; the video
      // section stays, and the sound, in its own stream (D17), keeps
      // flowing.
      var slow = false;
      final aliceCalls = Calls(
        alice,
        videoGuard: () => VideoGuard(startHold: const Duration(seconds: 3)),
        guardEvery: const Duration(milliseconds: 200),
        roundTrip: (_) async => slow ? 9.0 : 0.4,
      );
      final bobCalls = Calls(bob, videoGuard: null);
      final media = await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': false,
      });
      final screen = await navigator.mediaDevices.getDisplayMedia({
        'video': {
          'deviceId': {'exact': '0'},
          'mandatory': {'frameRate': 30.0},
        },
        'audio': false,
      });
      for (final t in screen.getVideoTracks()) {
        await media.addTrack(t);
      }
      final bobsCall = Completer<Call>();
      bobCalls.ringing.listen((c) async {
        await c.answer();
        bobsCall.complete(c);
      });
      final call = await aliceCalls.start(conversation, media: media);
      await call.connected.timeout(const Duration(seconds: 30));
      final answered = await bobsCall.future;
      await answered.connected.timeout(const Duration(seconds: 30));
      final bobSays = <bool>[];
      answered.video.listen((c) => bobSays.add(c.sending));

      await _until(() => bobSays.contains(true));
      expect(
        await _videoDirection(answered),
        TransceiverDirection.RecvOnly,
        reason: 'Bob receives the video',
      );
      slow = true;
      await _until(() => bobSays.contains(false));
      // Alice's track is replaced by none; both descriptions still agree
      // Bob receives video (W3C WebRTC 1.0 currentDirection).
      expect(await _videoDirection(answered), TransceiverDirection.RecvOnly);
      final heard = await _audioPackets(answered);
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(
        await _audioPackets(answered),
        greaterThan(heard),
        reason: 'sound flows on',
      );

      slow = false;
      await call.retryVideo();
      await _until(() => bobSays.length == 3);
      await _untilAsync(
        () async =>
            await _videoDirection(answered) == TransceiverDirection.RecvOnly,
      );
      final frames = await _videoFrames(answered);
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(
        await _videoFrames(answered),
        greaterThan(frames),
        reason: 'video back',
      );

      await call.hangUp();
      await aliceCalls.close();
      await bobCalls.close();
      for (final t in [...media.getTracks(), ...screen.getTracks()]) {
        await t.stop();
      }
    },
  );

  // E3 (d). The relay below answers every allocation with 401, as a TURN
  // server does when the credentials are wrong (RFC 8656 section 7.3; RFC
  // 8489 section 9.2.4). With the direct route open the call connects and
  // nothing is said about the relay; with no direct route (every address
  // taken out of the description each phone reads) the call fails, and
  // says the relay is why only when a relay was set. Wrong credentials
  // with the real relay: the lab's e3d-wrong run.
  for (final (relayed, direct) in [
    (true, true),
    (true, false),
    (false, false),
  ]) {
    final given = relayed ? 'a relay that refuses the credentials' : 'no relay';
    final then = direct
        ? 'direct route open: the call connects, nothing said of the relay'
        : relayed
        ? 'no direct route: the call fails and says the relay was unavailable'
        : 'no direct route: the call fails, nothing said of a relay';
    testWidgets(
      '$given, $then',
      (_) async {
        final relay = await _RefusingRelay.start();
        final servers = [
          if (relayed)
            {
              'urls': 'turn:127.0.0.1:${relay.port}?transport=udp',
              'username': 'lab',
              'credential': 'not-the-password',
            },
        ];
        final aliceCalls = Calls(
          alice,
          iceServers: servers,
          setupDeadline: const Duration(seconds: 10),
          alterRemoteSdp: direct ? null : _withoutAddresses,
        );
        final bobCalls = Calls(
          bob,
          iceServers: servers,
          setupDeadline: const Duration(seconds: 10),
          alterRemoteSdp: direct ? null : _withoutAddresses,
        );
        final bobsCall = Completer<Call>();
        bobCalls.ringing.listen((c) async {
          await c.answer();
          bobsCall.complete(c);
        });

        final call = await aliceCalls.start(conversation);
        if (direct) {
          await call.connected.timeout(const Duration(seconds: 30));
          final answered = await bobsCall.future;
          await answered.connected.timeout(const Duration(seconds: 30));
          expect(answered.relayUnavailable, isFalse);
          await call.hangUp();
        } else {
          expect(
            await call.ended.timeout(const Duration(seconds: 30)),
            'failed',
          );
        }
        expect(call.relayUnavailable, relayed && !direct);
        expect(
          aliceLog.where((e) => e['event'] == 'relay-unavailable'),
          hasLength(relayed && !direct ? 1 : 0),
        );
        if (!direct) {
          final why = aliceLog.lastWhere(
            (e) =>
                e['event'] == 'setup-deadline' || e['event'] == 'setup-failed',
          );
          expect(why['relay-unavailable'], relayed);
        }
        expect(
          bobLog.where((e) => e['event'] == 'relay-unavailable' && direct),
          isEmpty,
        );
        if (relayed) {
          // The relay was asked, again with the credentials, and refused
          // both: the case under test, not a relay never reached.
          expect(relay.allocations, greaterThan(0));
          expect(relay.withCredentials, greaterThan(0));
          for (final log in [aliceLog, bobLog]) {
            for (final g in log.where((e) => e['event'] == 'gathered')) {
              expect(g['relay-candidates'], 0);
            }
          }
        }
        await aliceCalls.close();
        await bobCalls.close();
        relay.close();
      },
    );
  }
}

/// The agreed direction of [call]'s video transceiver.
Future<TransceiverDirection?> _videoDirection(Call call) async {
  for (final t in await call.connection!.getTransceivers()) {
    if (t.receiver.track?.kind == 'video') {
      return t.getCurrentDirection();
    }
  }
  return null;
}

Future<int> _inbound(Call call, String kind, String key) async {
  for (final r in await call.stats()) {
    if (r.type == 'inbound-rtp' && r.values['kind'] == kind) {
      return (r.values[key] as num?)?.toInt() ?? 0;
    }
  }
  return 0;
}

/// Adds "b=AS:20" to the video section of [sdp]: at most 20 kbit/s.
/// RFC 8866 section 5: b= comes after c= and before a= lines.
String _limitVideo(String sdp) {
  final lines = sdp.split('\r\n');
  final out = <String>[];
  var inVideo = false;
  for (final l in lines) {
    if (l.startsWith('m=')) inVideo = l.startsWith('m=video');
    if (inVideo && l.startsWith('b=')) continue;
    out.add(l);
    if (inVideo && l.startsWith('c=')) out.add('b=AS:20');
  }
  return out.join('\r\n');
}

Future<int> _audioPackets(Call call) =>
    _inbound(call, 'audio', 'packetsReceived');

Future<int> _videoFrames(Call call) =>
    _inbound(call, 'video', 'framesReceived');

Future<void> _untilAsync(Future<bool> Function() done) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (!await done()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('condition not met in 30 s');
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

/// The stream id in each media section's msid line, by kind (RFC 8830).
Map<String, String> _streamIds(String sdp) {
  final out = <String, String>{};
  String? kind;
  for (final line in sdp.split(RegExp(r'\r?\n'))) {
    if (line.startsWith('m=')) {
      kind = line.substring(2).split(' ').first;
    } else if (line.startsWith('a=msid:') && kind != null) {
      out[kind] = line.substring('a=msid:'.length).split(' ').first;
    }
  }
  return out;
}

/// A connection to the server that can be cut: while [down], every request
/// fails as a dead link's would. The wake-up connection is a web socket,
/// outside it, and stays up.
class _Link extends http.BaseClient {
  final http.Client _inner = http.Client();
  bool down = false;

  /// Added to every answer's Date: the server's time as this phone reads
  /// it, moved on, as when a phone collects long after the server stored.
  Duration dateShift = Duration.zero;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (down) {
      throw http.ClientException('link down', request.url);
    }
    final r = await _inner.send(request);
    final date = r.headers['date'];
    if (dateShift == Duration.zero || date == null) {
      return r;
    }
    return http.StreamedResponse(
      r.stream,
      r.statusCode,
      contentLength: r.contentLength,
      request: r.request,
      headers: {
        ...r.headers,
        'date': HttpDate.format(HttpDate.parse(date).add(dateShift)),
      },
      reasonPhrase: r.reasonPhrase,
    );
  }
}

/// Alice calls Bob and he answers; both are connected.
Future<(Call, Call)> _connect(
  Calls aliceCalls,
  Calls bobCalls,
  Conversation conversation,
) async {
  final bobsCall = Completer<Call>();
  bobCalls.ringing.listen((c) async {
    await c.answer();
    bobsCall.complete(c);
  });
  final call = await aliceCalls.start(conversation);
  await call.connected.timeout(const Duration(seconds: 30));
  final answered = await bobsCall.future;
  await answered.connected.timeout(const Duration(seconds: 30));
  return (call, answered);
}

Future<Client> _phone(
  String name,
  Uri base,
  List<Map<String, Object?>> log,
  http.Client link,
) async {
  final rng = Random.secure();
  return Client.start(
    history: memoryHistory(),
    keys: await KeyStore.open(
      dbPath: ':memory:',
      storageKey: Uint8List.fromList(
        List.generate(32, (_) => rng.nextInt(256)),
      ),
      identity: await Identity.create(name),
    ),
    mailbox: Mailbox(base: base, client: link),
    report: log.add,
  );
}

/// Whether the plugin still holds [pc] open: getStats on a closed
/// connection fails (the plugin no longer has a connection by its id).
Future<bool> _isOpen(RTCPeerConnection pc) async {
  try {
    await pc.getStats();
    final s = await pc.getConnectionState();
    return s != RTCPeerConnectionState.RTCPeerConnectionStateClosed;
  } on Object {
    return false;
  }
}

/// Changes the last hex digit of the first fingerprint line's first byte.
String _changeFingerprint(String sdp) {
  final line = RegExp(
    r'^a=fingerprint:(\S+) ([0-9A-F]{2})',
    multiLine: true,
    caseSensitive: false,
  ).firstMatch(sdp);
  if (line == null) {
    throw StateError('no fingerprint in the session description');
  }
  final byte = line.group(2)!;
  final changed = byte[0] + (byte[1].toUpperCase() == 'A' ? 'B' : 'A');
  return sdp.replaceRange(line.end - 2, line.end, changed);
}

Future<void> _until(bool Function() done) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('condition not met in 30 s');
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

/// [sdp] with every address (a=candidate line, RFC 8839 section 5.1) taken
/// out, so the phone reading it has nowhere to send its checks.
String _withoutAddresses(String sdp) {
  final nl = sdp.contains('\r\n') ? '\r\n' : '\n';
  return sdp.split(nl).where((l) => !l.startsWith('a=candidate:')).join(nl);
}

/// A TURN server that refuses every allocation with 401 Unauthorized, as
/// one does to a client whose credentials it cannot verify (RFC 8656
/// section 7.3, RFC 8489 section 9.2.4: the first request, without
/// credentials, is answered 401 with a realm and nonce; the retry with
/// them is answered 401 again when the password is wrong). STUN header
/// (RFC 8489 section 5): type, length, magic cookie 0x2112A442, 12-byte
/// transaction id; Allocate request 0x0003, its error response 0x0113.
class _RefusingRelay {
  _RefusingRelay._(this._socket) {
    _socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final d = _socket.receive();
      if (d == null || d.data.length < 20) return;
      final m = d.data;
      if (m[0] != 0x00 || m[1] != 0x03) return; // not an Allocate request
      allocations++;
      if (_hasAttribute(m, 0x0006)) withCredentials++; // USERNAME
      _socket.send(_unauthorized(m.sublist(8, 20)), d.address, d.port);
    });
  }

  static Future<_RefusingRelay> start() async => _RefusingRelay._(
    await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
  );

  final RawDatagramSocket _socket;

  /// Allocate requests received.
  int allocations = 0;

  /// Of those, the ones carrying a USERNAME (the retry with credentials).
  int withCredentials = 0;

  int get port => _socket.port;

  void close() => _socket.close();

  static bool _hasAttribute(Uint8List m, int type) {
    for (var at = 20; at + 4 <= m.length;) {
      final t = (m[at] << 8) | m[at + 1];
      final len = (m[at + 2] << 8) | m[at + 3];
      if (t == type) return true;
      at += 4 + ((len + 3) & ~3);
    }
    return false;
  }

  static Uint8List _unauthorized(Uint8List transaction) {
    final attrs =
        (BytesBuilder()
              ..add(
                _attribute(0x0009, [0, 0, 4, 1, ...'Unauthorized'.codeUnits]),
              )
              ..add(_attribute(0x0014, 'tremulator.test'.codeUnits)) // REALM
              ..add(_attribute(0x0015, 'nonce-0123456789'.codeUnits))) // NONCE
            .toBytes();
    return Uint8List.fromList([
      0x01, 0x13, attrs.length >> 8, attrs.length & 0xFF, //
      0x21, 0x12, 0xA4, 0x42, ...transaction, ...attrs,
    ]);
  }

  static List<int> _attribute(int type, List<int> value) => [
    type >> 8, type & 0xFF, value.length >> 8, value.length & 0xFF, //
    ...value,
    ...List.filled((4 - value.length % 4) % 4, 0),
  ];
}
