// Seventy-first fresh review (2027-01-02, against r70-fixes): the call code
// over a stand-in for the plugin that joins two phones. What the stand-in
// does is from W3C WebRTC 1.0 and the plugin's own source in
// third_party/flutter_webrtc: a connection is connected while the network is
// up and each side holds the other's current ICE credentials, and is then
// disconnected and, a little later, failed.
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:tremulator_calls/tremulator_calls.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';

const _plugin = MethodChannel('FlutterWebRTC.Method');

TestDefaultBinaryMessenger get _messenger =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

/// One connection of the stand-in.
class _Pc {
  _Pc(this.world, this.id);
  final _World world;
  final String id;
  MockStreamHandlerEventSink? events;
  MockStreamHandlerEventSink? channel;
  final List<Map<String, Object?>> senders = [];

  String? local;
  String? remote;

  /// The credentials both descriptions of the last finished exchange carry.
  (String, String)? agreed;
  bool offering = false;
  bool restart = false;
  bool closed = false;
  bool disposed = false;
  String state = 'new';
  DateTime? lostAt;
  bool opened = false;

  void emit(Map<String, Object?> e) {
    if (!closed) {
      events?.success(e);
    }
  }

  void go(String s) {
    if (state != s) {
      state = s;
      emit({'event': 'peerConnectionState', 'state': s});
    }
  }
}

/// The stand-in for the plugin, and the network between its connections.
class _World {
  final List<_Pc> pcs = [];
  final List<(String, String?)> log = [];
  bool up = true;
  Timer? _tick;
  int _n = 0;

  /// Throws to fail a call to the plugin; or takes its time.
  FutureOr<void> Function(String method, _Pc? pc)? on;

  /// Its gathering does not end by itself.
  _Pc? neverGathered;

  /// Seconds.
  double rtt = 0.05;

  String sdp(String ufrag) =>
      'v=0\r\na=ice-ufrag:$ufrag\r\na=fingerprint:sha-256 AA\r\n';
  static String ufragOf(String sdp) =>
      RegExp(r'ice-ufrag:(\w+)').firstMatch(sdp)!.group(1)!;

  void start() {
    _messenger
      ..setMockMethodCallHandler(_plugin, _call)
      ..setMockStreamHandler(
        const EventChannel('FlutterWebRTC.Event'),
        MockStreamHandler.inline(onListen: (_, _) {}),
      );
    _tick = Timer.periodic(const Duration(milliseconds: 10), (_) => _look());
  }

  void stop() => _tick?.cancel();

  List<_Pc> get open => [
    for (final p in pcs)
      if (!p.closed) p,
  ];

  void _look() {
    for (final p in pcs) {
      final a = p.agreed;
      if (p.closed || a == null) {
        continue;
      }
      final joined =
          up && pcs.any((q) => !q.closed && q.agreed == (a.$2, a.$1));
      if (joined) {
        p
          ..lostAt = null
          ..go('connected');
        if (!p.opened) {
          p.opened = true;
          p.channel?.success({
            'event': 'dataChannelStateChanged',
            'id': 1,
            'state': 'open',
          });
        }
      } else if (p.state == 'connected' || p.lostAt != null) {
        final lost = p.lostAt ??= DateTime.now();
        final ms = DateTime.now().difference(lost).inMilliseconds;
        if (ms > 400) {
          p.go('failed');
        } else if (ms > 50) {
          p.go('disconnected');
        }
      }
    }
  }

  Map<String, Object?> _parameters(List<Object?> encodings) => {
    'transactionId': 't',
    'rtcp': {'cname': 'c', 'reducedSize': true},
    'headerExtensions': <Object>[],
    'encodings': encodings,
    'codecs': <Object>[],
  };

  Future<Object?> _call(MethodCall call) async {
    final args = call.arguments is Map
        ? call.arguments as Map
        : const <Object?, Object?>{};
    final id = args['peerConnectionId'] as String?;
    final pc = pcs.where((p) => p.id == id).firstOrNull;
    log.add((call.method, id));
    await on?.call(call.method, pc);
    if (pc != null &&
        pc.closed &&
        !call.method.startsWith('peerConnection') &&
        call.method != 'dataChannelClose') {
      throw PlatformException(code: call.method, message: 'closed');
    }
    switch (call.method) {
      case 'createPeerConnection':
        final made = _Pc(this, 'pc${_n++}');
        pcs.add(made);
        _messenger
          ..setMockStreamHandler(
            EventChannel('FlutterWebRTC/peerConnectionEvent${made.id}'),
            MockStreamHandler.inline(onListen: (_, s) => made.events = s),
          )
          ..setMockStreamHandler(
            EventChannel('FlutterWebRTC/dataChannelEvent${made.id}f'),
            MockStreamHandler.inline(onListen: (_, s) => made.channel = s),
          );
        return {'peerConnectionId': made.id};
      case 'createLocalMediaStream':
        return {'streamId': 's${_n++}'};
      case 'createDataChannel':
        return {'id': 1, 'flutterId': 'f'};
      case 'addTrack':
        final s = {
          'senderId': 'sender${_n++}',
          'track': {
            'id': args['trackId'],
            'label': '',
            'kind': '${args['trackId']}'.startsWith('v') ? 'video' : 'audio',
            'enabled': true,
          },
          'rtpParameters': _parameters([
            {'active': true},
          ]),
          'ownsTrack': true,
        };
        pc!.senders.add(s);
        return s;
      case 'getSenders':
        return {'senders': pc!.senders};
      case 'rtpSenderSetParameters':
        final s = pc!.senders.firstWhere(
          (s) => s['senderId'] == args['rtpSenderId'],
        );
        s['rtpParameters'] = _parameters(
          (args['parameters']! as Map)['encodings'] as List,
        );
        return {'result': true};
      case 'restartIce':
        pc!.restart = true;
      case 'createOffer':
        final u = pc!.local == null || pc.restart ? 'u${_n++}' : pc.local!;
        pc.restart = false;
        return {'sdp': sdp(u), 'type': 'offer'};
      case 'createAnswer':
        // New credentials for an offer with new ones (RFC 8839 4.4.1.1.1).
        final u = pc!.agreed?.$2 == pc.remote ? pc.local! : 'u${_n++}';
        return {'sdp': sdp(u), 'type': 'answer'};
      case 'setLocalDescription':
        final d = args['description']! as Map;
        final u = ufragOf('${d['sdp']}');
        final fresh = u != pc!.local;
        pc
          ..local = u
          ..offering = d['type'] == 'offer';
        if (d['type'] == 'answer') {
          pc.agreed = (u, pc.remote!);
        }
        if (fresh && neverGathered != pc) {
          Timer(const Duration(milliseconds: 15), () {
            pc.emit({'event': 'iceGatheringState', 'state': 'complete'});
          });
        }
      case 'getLocalDescription':
        return {
          'sdp': sdp(pc!.local!),
          'type': pc.offering ? 'offer' : 'answer',
        };
      case 'setRemoteDescription':
        final d = args['description']! as Map;
        if (d['type'] == 'answer') {
          if (!pc!.offering) {
            throw PlatformException(
              code: 'setRemoteDescription',
              message: 'Called in wrong state: stable',
            );
          }
          pc
            ..offering = false
            ..remote = ufragOf('${d['sdp']}')
            ..agreed = (pc.local!, pc.remote!);
        } else {
          pc!.remote = ufragOf('${d['sdp']}');
        }
      case 'getStats':
        return {
          'stats': [
            {
              'id': 't',
              'type': 'transport',
              'timestamp': 1.0,
              'values': {
                'dtlsState': 'connected',
                'selectedCandidatePairId': 'p',
              },
            },
            {
              'id': 'p',
              'type': 'candidate-pair',
              'timestamp': 1.0,
              'values': {
                'currentRoundTripTime': rtt,
                'localCandidateId': 'l',
                'remoteCandidateId': 'r',
              },
            },
            for (final i in ['l', 'r'])
              {
                'id': i,
                'type': 'candidate',
                'timestamp': 1.0,
                'values': {'candidateType': 'host'},
              },
          ],
        };
      case 'peerConnectionClose':
        pc!
          ..closed = true
          ..state = 'closed';
      case 'peerConnectionDispose':
        pc!
          ..closed = true
          ..disposed = true;
    }
    return null;
  }
}

class _Keys implements KeyStore {
  @override
  Conversation conversation(Uint8List id) => _Conv();
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

class _Conv implements Conversation {
  @override
  Uint8List get id => Uint8List(16);
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

/// A phone's mailbox: what it sends reaches [peer] after [takes].
class _Client implements Client {
  _Client(this.name);
  final String name;
  _Client? peer;
  final ctl = StreamController<Incoming>.broadcast();

  /// Throws to fail a send.
  void Function()? fault;
  Duration Function() takes = () => const Duration(milliseconds: 20);
  final sent = <Signal>[];
  final _keys = _Keys();

  @override
  KeyStore get keys => _keys;
  @override
  Stream<Incoming> get incoming => ctl.stream;
  @override
  void Function(Map<String, Object?>) get report => (_) {};

  void hear(String text, {Duration age = Duration.zero}) => ctl.add(
    Incoming(
      conversation: Uint8List(16),
      from: 'x',
      text: text,
      label: Label.call,
      age: age,
    ),
  );

  @override
  Future<void> sendCall(Conversation c, String t) async {
    final wait = takes();
    await Future<void>.delayed(wait);
    fault?.call();
    sent.add(Signal.decode(t));
    final to = peer;
    unawaited(
      Future<void>.delayed(wait, () {
        to?.hear(t);
      }),
    );
  }

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

class _Track implements MediaStreamTrack {
  _Track(this.id, this.kind);
  @override
  final String id;
  @override
  final String kind;
  @override
  bool enabled = true;
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

class _Media implements MediaStream {
  _Media({bool video = false})
    : tracks = [_Track('a1', 'audio'), if (video) _Track('v1', 'video')];
  final List<MediaStreamTrack> tracks;
  @override
  String get id => 'media';
  @override
  List<MediaStreamTrack> getTracks() => tracks;
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _World w;
  late _Client a;
  late _Client b;
  final log = <String>[];
  final all = <Calls>[];
  var grace = const Duration(seconds: 6);
  setUp(() {
    grace = const Duration(seconds: 6);
    log.clear();
    w = _World()..start();
    a = _Client('a');
    b = _Client('b')..peer = a;
    a.peer = b;
  });
  tearDown(() async {
    w
      ..on = null
      ..up = true;
    a.fault = null;
    b.fault = null;
    await Future.wait([for (final c in all) c.close()]);
    all.clear();
    w.stop();
  });

  Calls callsOn(_Client c, {VideoGuard Function()? guard}) {
    final calls = Calls(
      c,
      gatherTimeout: const Duration(milliseconds: 300),
      reconnectGrace: grace,
      restartDelay: const Duration(milliseconds: 100),
      restartRetry: const Duration(seconds: 1),
      setupDeadline: const Duration(seconds: 8),
      offerLifetime: const Duration(seconds: 8),
      sendRetry: const Duration(milliseconds: 100),
      guardEvery: const Duration(milliseconds: 50),
      videoGuard: guard,
      report: (e) => log.add('${c.name} $e'),
    );
    all.add(calls);
    return calls;
  }

  Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

  Future<bool> until(bool Function() done, {int ms = 5000}) async {
    final s = Stopwatch()..start();
    while (!done() && s.elapsedMilliseconds < ms) {
      await wait(10);
    }
    return done();
  }

  /// Why a call ended, or null while it goes on.
  String? Function() endOf(Call c) {
    String? why;
    unawaited(c.ended.then((x) => why = x));
    return () => why;
  }

  /// Anna calls Ben, who answers at once.
  Future<(Call, Call)> connected({
    bool video = false,
    VideoGuard Function()? guard,
  }) async {
    final ca = callsOn(a, guard: guard);
    final cb = callsOn(b, guard: guard);
    final rings = cb.ringing.first;
    final x = await ca.start(_Conv(), media: _Media(video: video));
    final y = await rings;
    await y.answer(media: _Media(video: video));
    await Future.wait([x.connected, y.connected]).timeout(
      const Duration(seconds: 5),
    );
    return (x, y);
  }

  group('one call', () {
    test('E1 after a call each connection is given back to the plugin. Its '
        'Android side stops the audio session (communication mode, audio '
        'focus) only in peerConnectionDispose, when no connection is left '
        '(third_party/flutter_webrtc, MethodCallHandlerImpl.java, '
        'peerConnectionDispose: "if (mPeerConnectionObservers.size() == 0) '
        '{ AudioSwitchManager.instance.stop(); }")', () async {
      final (x, y) = await connected();
      await x.hangUp();
      await y.ended;
      await wait(1500);
      expect(w.open, isEmpty);
      expect([for (final p in w.pcs) p.disposed], [true, true]);
    });

    test('E2 Answer tapped twice. One connection is made and answered: the '
        'second tap is refused (Call.answer: "only a ringing incoming call '
        'can be answered"), and after the hang-up none is left open', () async {
      final ca = callsOn(a);
      final cb = callsOn(b);
      final rings = cb.ringing.first;
      final x = await ca.start(_Conv(), media: _Media());
      final y = await rings;
      final taps = [
        for (var i = 0; i < 2; i++)
          y
              .answer(media: _Media())
              .then<Object>((_) => 'answered', onError: (Object e) => e),
      ];
      final came = await Future.wait(taps);
      await x.connected.timeout(const Duration(seconds: 5));
      final made = w.pcs.length;
      await y.hangUp();
      await x.ended;
      await wait(1500);
      expect(w.open.map((p) => p.id), isEmpty, reason: '$came, $made made');
      expect(made, 2);
      expect(came.whereType<StateError>(), hasLength(1));
    });

    test('E3 she hangs up on a slow link just as the call connects. '
        'Call.connected "fails if ... the call ends first": it does not say '
        'connected after her hang-up', () async {
      final ca = callsOn(a);
      final cb = callsOn(b);
      final rings = cb.ringing.first;
      final x = await ca.start(_Conv(), media: _Media());
      final y = await rings;
      w.up = false;
      await y.answer(media: _Media());
      await until(() => w.pcs.first.agreed != null);
      a.takes = () => const Duration(milliseconds: 700);
      final how = x.connected.then<Object>(
        (_) => 'connected',
        onError: (Object e) => e,
      );
      final over = x.hangUp();
      w.up = true;
      await over;
      expect(await how, isA<StateError>(), reason: log.join('\n'));
    });

    for (final who in ['she hangs up', 'he is hung up on']) {
      test('E4 $who at each step of his answering in turn. Nothing but the '
          'StateError answer() names comes out, both calls end, and no '
          'connection is left open (Call.answer: "a connection opened now '
          'would never be closed")', () async {
        final bad = <String>[];
        var steps = 1;
        for (var at = 0; at < steps; at++) {
          log.clear();
          w
            ..pcs.clear()
            ..on = null;
          final errors = <Object>[];
          await runZonedGuarded(() async {
            final ca = callsOn(a);
            final cb = callsOn(b);
            final rings = cb.ringing.first;
            final x = await ca.start(_Conv(), media: _Media(video: true));
            final y = await rings;
            final (ex, ey) = (endOf(x), endOf(y));
            var seen = 0;
            w.on = (m, pc) async {
              if (pc != w.pcs.first && seen++ == at) {
                if (who == 'she hangs up') {
                  unawaited(x.hangUp());
                  await wait(80);
                } else {
                  b.hear(
                    Signal(type: SignalType.hangup, call: x.id).encode(),
                  );
                  await wait(5);
                }
              }
            };
            Object? threw;
            try {
              await y.answer(media: _Media(video: true));
            } on Object catch (e) {
              threw = e;
            }
            await wait(100);
            w.on = null;
            steps = max(steps, seen);
            if (who != 'she hangs up' || at >= seen) {
              await x.hangUp();
            }
            await wait(1300);
            if (threw != null && threw is! StateError) {
              bad.add('at $at answer threw $threw');
            }
            if (w.open.isNotEmpty) {
              bad.add('at $at open ${w.open.map((p) => p.id)}');
            }
            if (at < seen && (ex() == null || ey() == null)) {
              bad.add('at $at ended ${ex()} ${ey()}');
            }
            await ca.close();
            await cb.close();
            all.clear();
          }, (e, _) => errors.add(e));
          if (errors.isNotEmpty) {
            bad.add('at $at uncaught $errors');
          }
        }
        // ignore: avoid_print
        print('E4 $steps steps');
        expect(bad, isEmpty);
      });
    }

    for (final step in [
      'createDataChannel',
      'addTrack',
      'createOffer',
      'setLocalDescription',
      'getLocalDescription',
    ]) {
      test('E5 the plugin refuses $step as she calls. start() throws, so the '
          'app has no call to hang up: the connection it made, holding her '
          'microphone, is closed at once and not after the setup deadline '
          '(ours: 1 s; Calls.setupDeadline is 90 s)', () async {
        final ca = callsOn(a);
        w.on = (m, _) => m == step
            ? throw PlatformException(code: step, message: 'refused')
            : null;
        final r = await ca
            .start(_Conv(), media: _Media())
            .then<Object>((c) => c, onError: (Object e) => e);
        expect(r, isNot(isA<Call>()), reason: 'the harness');
        w.on = null;
        await wait(1000);
        expect(w.open, isEmpty);
      });
    }

    test('E6 both call each other at the same moment and each answers the '
        "other's. Hanging up one ends that one on both phones and not the "
        'other', () async {
      final ca = callsOn(a);
      final cb = callsOn(b);
      final (ra, rb) = (ca.ringing.first, cb.ringing.first);
      final made = await Future.wait([ca.start(_Conv()), cb.start(_Conv())]);
      final (x2, y1) = (await ra, await rb);
      await Future.wait([x2.answer(), y1.answer()]);
      final four = [made[0], y1, made[1], x2];
      await Future.wait([for (final c in four) c.connected]);
      final ends = [for (final c in four) endOf(c)];
      await made[0].hangUp();
      await wait(1000);
      expect(
        [for (final e in ends) e()],
        [
          'hangup',
          'remote-hangup',
          null,
          null,
        ],
      );
      expect(w.open, hasLength(2));
    });

    test('E7 a hang-up heard before its offer, an offer twice, a hang-up '
        'twice, a restart for a call over. He rings once for the call that '
        'is on and is told once of the one that never rang (Calls._over, '
        'Calls.missed)', () async {
      final cb = callsOn(b);
      final (rang, missed) = (<String>[], <String>[]);
      cb.ringing.listen((c) => rang.add(c.id));
      cb.missed.listen((m) => missed.add(m.id));
      String s(SignalType t, String id, [int? n]) => Signal(
        type: t,
        call: id,
        sdp: n == null ? null : w.sdp('u$id$n'),
        number: n,
      ).encode();
      for (final t in [
        s(SignalType.hangup, 'x'),
        s(SignalType.hangup, 'x'),
        s(SignalType.offer, 'x', 0),
        s(SignalType.offer, 'x', 0),
        s(SignalType.offer, 'x', 1),
        s(SignalType.offer, 'y', 0),
        s(SignalType.offer, 'y', 0),
        'junk',
      ]) {
        b.hear(t);
        await wait(5);
      }
      expect(rang, ['y']);
      expect(missed, ['x']);
    });
  });

  group('video', () {
    VideoGuard quick() => VideoGuard(
      weakSamples: 3,
      startHold: const Duration(milliseconds: 200),
    );

    bool active(_Pc p) => p.senders.any(
      (s) =>
          '${(s['track']! as Map)['id']}'.startsWith('v') &&
          (((s['rtpParameters']! as Map)['encodings'] as List).first
                  as Map)['active'] ==
              true,
    );

    for (final (what, method, stop) in [
      ('the plugin refuses to stop her video', 'rtpSenderSetParameters', true),
      (
        'the plugin refuses to start her video',
        'rtpSenderSetParameters',
        false,
      ),
      ('telling the other phone of a stop fails', 'dataChannelSend', true),
    ]) {
      test('V1 $what, once. After that a tap sends it again, and on a link '
          'too weak for it it stops (docs/SUCCESS.md, Gate 5: "when bandwidth '
          'falls below the floor, the call drops to audio and says so, rather '
          'than freezing"; Call.retryVideo)', () async {
        final (x, _) = await connected(video: true, guard: quick);
        final pc = w.pcs.first;
        expect(await until(() => active(pc)), isTrue, reason: 'the harness');
        var failed = 0;
        void arm() => w.on = (m, p) => m == method && p == pc && failed++ == 0
            ? throw PlatformException(code: m, message: 'refused')
            : null;
        if (stop) {
          arm();
        }
        w.rtt = 3;
        await wait(400);
        w.rtt = 0.05;
        await wait(200);
        if (!stop) {
          arm();
          await x.retryVideo().then((_) {}, onError: (_) {});
          // The guard takes it for sent, and stops it on a weak link.
          w.rtt = 3;
          await wait(400);
          w.rtt = 0.05;
          await wait(200);
        }
        expect(failed, greaterThan(0), reason: 'the harness');
        final tap = await x.retryVideo().then<Object>(
          (_) => 'sent',
          onError: (Object e) => e,
        );
        final back = active(pc);
        w.rtt = 3;
        final stopped = await until(() => !active(pc), ms: 2000);
        expect((tap, back, stopped), ('sent', true, true));
      });
    }

    test('V2 he hangs up at each step of the video being started, as the call '
        'connects. Nothing is thrown that nobody catches', () async {
      final bad = <String>[];
      var steps = 1;
      for (var at = 0; at < steps; at++) {
        w
          ..pcs.clear()
          ..on = null;
        final errors = <Object>[];
        await runZonedGuarded(() async {
          final ca = callsOn(a, guard: () => VideoGuard(startSending: true));
          final cb = callsOn(b, guard: () => VideoGuard(startSending: true));
          final rings = cb.ringing.first;
          final x = await ca.start(_Conv(), media: _Media(video: true));
          final y = await rings;
          await y.answer(media: _Media(video: true));
          var seen = 0;
          w.on = (m, pc) async {
            if (pc == w.pcs[1] && seen++ == at) {
              unawaited(y.hangUp());
              await wait(200);
            }
          };
          await wait(800);
          w.on = null;
          steps = max(steps, min(seen, 12));
          await x.hangUp();
          await ca.close();
          await cb.close();
          all.clear();
        }, (e, _) => errors.add(e));
        if (errors.isNotEmpty) {
          bad.add('at $at $errors');
        }
      }
      // ignore: avoid_print
      print('V2 $steps steps');
      expect(bad, isEmpty);
    });
  });

  group('the link comes and goes', () {
    test('R1 her relay does not answer, so each gathering takes its whole '
        'time (Calls.gatherTimeout), and in that time the link comes back for '
        'a moment and goes again, three times. She then makes one try for each '
        'Calls.restartRetry, not several side by side', () async {
      grace = const Duration(seconds: 15);
      final (x, y) = await connected();
      final (ex, ey) = (endOf(x), endOf(y));
      w.neverGathered = w.pcs.first;
      for (var i = 0; i < 3; i++) {
        w.up = false;
        await wait(190);
        w.up = true;
        await wait(40);
      }
      w.up = false;
      await wait(700);
      final before = log.where((l) => l.contains('restart-sent')).length;
      await wait(6000);
      final tries =
          log.where((l) => l.contains('restart-sent')).length - before;
      w
        ..neverGathered = null
        ..up = true;
      // ignore: avoid_print
      print('R1 $tries tries in 6 s');
      final back = await until(
        () => w.open.length == 2 && w.open.every((p) => p.state == 'connected'),
        ms: 3000,
      );
      expect((back, ex(), ey()), (true, null, null), reason: log.join('\n'));
      expect(tries, lessThanOrEqualTo(6));
    });

    for (final part in [0, 1, 2]) {
      test('R2 random, part $part: outages shorter than a third of the grace, '
          'the mailbox out with them, setup messages slow, twice, or sent '
          'with the answer lost. With the link good the call is back on both '
          'phones and neither has ended (Calls.reconnectGrace), and a '
          'hang-up then ends it on both', () async {
        final bad = <String>[];
        for (var round = 0; round < 8; round++) {
          final rnd = Random(7100 + 100 * part + round);
          log.clear();
          w
            ..pcs.clear()
            ..up = true;
          final (x, y) = await connected();
          final (ex, ey) = (endOf(x), endOf(y));
          for (final c in [a, b]) {
            c
              ..takes = (() => Duration(milliseconds: 5 + rnd.nextInt(150)))
              ..fault = () {
                if (!w.up || rnd.nextInt(8) == 0) {
                  if (rnd.nextInt(4) == 0 && c.sent.isNotEmpty) {
                    c.peer!.hear(c.sent.last.encode());
                  }
                  throw StateError('link down');
                }
              };
          }
          for (var i = 0; i < 6; i++) {
            w.up = false;
            await wait(20 + rnd.nextInt(1500));
            w.up = true;
            await wait(20 + rnd.nextInt(700));
          }
          final back = await until(
            () =>
                w.open.length == 2 &&
                w.open.every((p) => p.state == 'connected'),
            ms: 5500,
          );
          final ends = '${ex()} ${ey()}';
          for (final c in [a, b]) {
            c
              ..fault = null
              ..takes = () => const Duration(milliseconds: 5);
          }
          await (rnd.nextBool() ? x : y).hangUp();
          final over = await until(() => ex() != null && ey() != null);
          await wait(100);
          if (!back || ends != 'null null' || !over || w.open.isNotEmpty) {
            bad.add(
              'round $round back $back ends $ends over $over '
              'open ${w.open.length}\n${log.join('\n')}',
            );
          }
          await Future.wait([for (final c in all) c.close()]);
          all.clear();
        }
        // ignore: avoid_print
        print('R2 $part: ${bad.length} bad');
        expect(bad, isEmpty, reason: bad.take(1).join('\n\n'));
      });
    }

    test('R3 the link goes for good. Each phone ends the call as lost after '
        'the grace, by itself, with nothing left open', () async {
      final (x, y) = await connected();
      w.up = false;
      a.fault = () => throw StateError('down');
      b.fault = () => throw StateError('down');
      final s = Stopwatch()..start();
      expect(await Future.wait([x.ended, y.ended]), ['lost', 'lost']);
      expect(s.elapsed, lessThan(const Duration(seconds: 8)));
      await wait(1300);
      expect(w.open, isEmpty);
    });

    test('R4 she hangs up with the link down while the call is trying to '
        'connect again, and it comes back: he is told, and nothing she sends '
        'after is an offer', () async {
      final (x, y) = await connected();
      w.up = false;
      a.fault = () => throw StateError('down');
      b.fault = () => throw StateError('down');
      await wait(900);
      await x.hangUp();
      final n = a.sent.length;
      await wait(500);
      w.up = true;
      a.fault = null;
      b.fault = null;
      expect(
        await y.ended.timeout(const Duration(seconds: 3)),
        'remote-hangup',
      );
      expect([for (final s in a.sent.skip(n)) s.type], [SignalType.hangup]);
      await wait(200);
      expect(w.open, isEmpty);
    });
  });
}
