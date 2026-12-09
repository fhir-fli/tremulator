// The lab's LiveKit phone (docs/LIVEKIT-PLAN.md). One call through a
// LiveKit server, driven by the same flags and inputs as the tremulator
// app's lab mode (app/lib/src/lab_call.dart), logging the same events, so
// lab/gate2/calls.py measures both the same way:
//
// - `call-started` (the caller, as it joins), `waiting-for-call` (the
//   callee, once in the room with its media published), `signal-received`
//   (the callee, when the caller joins), `connected` (either, when the
//   other's sound is subscribed), `stats` (inbound-rtp per remote track,
//   every second), `call-ended` (the caller as it leaves; the callee on
//   the caller's hang-up message), `done`.
//
// A participant leaving the room is not a hang-up: LiveKit drops and
// rejoins a participant whose connection fails (lkl1 P2-blocked,
// 2026-12-08: the server closed Alice with PEER_CONNECTION_DISCONNECTED
// 50 s in, and this app, then ending on any leave, hung up a call the SDK
// was about to rebuild). The caller hangs up with a reliable data message
// `hangup`, as our app sends its hang-up through the mailbox; the callee
// also ends if the caller has been out of the room for [_callerGone]
// (the lab's own bound, so a lost hang-up cannot hold the callee), or
// when the SDK gives up (RoomDisconnectedEvent). Reconnects are logged.
//
// The room's encryption is LiveKit's own end-to-end frame encryption with a
// shared key (`--key`), as its Flutter README and E2EEOptions.sharedKey
// describe. Without `--key` the call is not end-to-end encrypted (the
// eavesdropper check's known positive).
//
// Settings: every one our app sets is set here to the same value, and each
// LiveKit default that differs from ours is set to ours
// (lab/livekit/PARITY.md, Grey 2026-12-09: "same numbers, same amounts,
// same speeds"). The video guard and the field trials are our app's own
// code (lib/shared links to packages/tremulator_calls), not copies.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:flutter/widgets.dart' hide ConnectionState;
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart';
// ignore: implementation_imports, Engine is how a Room is given its own peer connection constraints (googSuspendBelowMinBitrate, as our app sets).
import 'package:livekit_client/src/core/engine.dart';

import 'package:tremulator_livekit_lab/shared/field_trials.dart';
import 'package:tremulator_livekit_lab/shared/video_guard.dart';

/// How long the callee waits for a caller who has left the room to come
/// back before ending the call (lab bound, not LiveKit's).
const _callerGone = Duration(seconds: 60);

void main(List<String> argv) {
  WidgetsFlutterBinding.ensureInitialized();
  final p = ArgParser()
    ..addFlag('lab')
    ..addOption('url', mandatory: true, help: 'ws://host:7880')
    ..addOption('token', mandatory: true, help: 'join token for this phone')
    ..addOption('name', mandatory: true)
    ..addOption('out', mandatory: true, help: 'JSON lines log, appended')
    ..addOption('peer', help: 'call (join after) this phone; else answer')
    ..addOption('call-s', defaultsTo: '60')
    ..addFlag('video', help: 'send a window or the screen as the picture')
    ..addOption('video-window', help: 'the exact title of the window sent')
    ..addFlag('audio', help: 'send the default microphone')
    ..addMultiOption(
      'audio-processing-off',
      allowed: ['echoCancellation', 'noiseSuppression', 'autoGainControl'],
    )
    ..addOption('key', help: 'shared end-to-end key; none: not encrypted')
    ..addFlag('listen-only', help: 'publish nothing (the eavesdropper)')
    ..addOption('stats-ms', defaultsTo: '1000')
    ..addOption('until-file', help: 'the callee stays until this file exists')
    // Whole entries: a trial's value holds commas (check_trials.sh's first
    // LiveKit run split one into three, as our app's option does not).
    ..addMultiOption(
      'webrtc-field-trial',
      help: 'added to our defaults',
      splitCommas: false,
    )
    ..addFlag('default-field-trials', defaultsTo: true)
    // A tuning arm (RESULTS-fair.md, "Tuning"): the highest layer this
    // phone asks of the other's video for the whole call. LiveKit merges
    // it with adaptive stream's size and sends the smaller
    // (RemoteTrackPublication.setVideoQuality, livekit_client 2.15.0).
    ..addOption(
      'subscribe-quality',
      allowed: ['low', 'medium', 'high'],
      help: 'cap on the layer asked of the remote video; none: no cap',
    )
    ..addFlag(
      'video-guard',
      defaultsTo: true,
      help: "our app's video guard on both links (PARITY.md)",
    );
  final o = p.parse(argv);
  runApp(_LabApp(o));
}

class _LabApp extends StatefulWidget {
  const _LabApp(this.o);

  final ArgResults o;

  @override
  State<_LabApp> createState() => _LabAppState();
}

class _LabAppState extends State<_LabApp> {
  VideoTrack? _remote;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    final log = _Log(widget.o['out'] as String);
    try {
      await _run(widget.o, log, (t) => setState(() => _remote = t));
      log({'event': 'done'});
      log.close();
      exit(0);
    } catch (e, st) {
      log({'event': 'run-failed', 'error': '$e', 'stack': '$st'});
      log.close();
      exit(2);
    }
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    // Dark grey, as the tremulator app: a still tells the window from the
    // bare screen.
    child: ColoredBox(
      color: const Color(0xFF303030),
      child: _remote == null
          ? const SizedBox.expand()
          : VideoTrackRenderer(_remote!),
    ),
  );
}

// The room's connections and its engine are LiveKit internals: the lab
// reads them for the same statistics and round trip our app reads.
// ignore_for_file: invalid_use_of_internal_member

Future<void> _run(
  ArgResults o,
  _Log log,
  void Function(VideoTrack) show,
) async {
  final key = o['key'] as String?;
  final listenOnly = o['listen-only'] as bool;
  final caller = o['peer'] != null;
  final trials = [
    if (o['default-field-trials'] as bool) ...defaultFieldTrials,
    ...o['webrtc-field-trial'] as List<String>,
  ];
  // Before anything touches the plugin, as our app does (initializeWebRtc).
  await initializeWebRtc(fieldTrials: trials);
  final keyProvider = key == null ? null : await BaseKeyProvider.create();
  if (keyProvider != null) {
    await keyProvider.setSharedKey(key!);
  }
  // LiveKit's own adaptive stream and dynacast stay on: our app has
  // nothing in their place (PARITY.md). The rest matches our app:
  // - sound: no DTX, no RED, at most 32 kbit/s (ours asks nothing, and
  //   libwebrtc's Opus sent 28 kbit/s of payload in lko5 P3);
  // - video: at most 2.5 Mbit/s at 30 frames/s, libwebrtc's own top for
  //   1280x720 (calls.dart videoMaxBitrate), keeping the frame rate
  //   (libwebrtc's default when none is set, webrtc_video_engine.cc
  //   GetDegradationPreference, branch-heads/7871);
  // - sound and video in separate streams (D17);
  // - video suspended below its lowest rate (googSuspendBelowMinBitrate).
  const audioPublish = AudioPublishOptions(
    encoding: AudioEncoding(maxBitrate: 32000),
    dtx: false,
    red: false,
    stream: 'tremulator-audio',
  );
  const videoPublish = VideoPublishOptions(
    videoEncoding: VideoEncoding(maxBitrate: 2500000, maxFramerate: 30),
    degradationPreference: DegradationPreference.maintainFramerate,
    stream: 'tremulator-video',
  );
  final roomOptions = RoomOptions(
    adaptiveStream: true,
    dynacast: true,
    defaultAudioPublishOptions: audioPublish,
    defaultVideoPublishOptions: videoPublish,
    encryption: keyProvider == null
        ? null
        : E2EEOptions(keyProvider: keyProvider),
  );
  final room = Room(
    engine: Engine(
      // LiveKit's timeouts set to ours (PARITY.md row "Timeouts"): its
      // defaults are 10 s each (livekit_client constants.dart), and on P1 a
      // publish that waited 10 s failed while the server answered later
      // (lkl9 P1: client failed 06:36:24, server "publish time out"
      // 06:36:45). Ours gives call setup 90 s (Calls.setupDeadline) and
      // retries an ICE restart after 30 s (Calls.restartRetry).
      connectOptions: const ConnectOptions(
        timeouts: Timeouts(
          connection: Duration(seconds: 90),
          debounce: Duration(milliseconds: 20),
          publish: Duration(seconds: 90),
          subscribe: Duration(seconds: 90),
          peerConnection: Duration(seconds: 90),
          iceRestart: Duration(seconds: 30),
        ),
      ),
      roomOptions: roomOptions,
      peerConnectionCreate: (config, [constraints = const {}]) =>
          rtc.createPeerConnection(config, {
            ...constraints,
            'mandatory': {'googSuspendBelowMinBitrate': 'true'},
          }),
    ),
  );
  final guarded = (o['video-guard'] as bool) && !listenOnly;
  log({
    'event': 'livekit-options',
    'adaptive-stream': true,
    'dynacast': true,
    'e2ee': keyProvider != null,
    'listen-only': listenOnly,
    'webrtc-field-trials': trials,
    'audio-max-bitrate': audioPublish.encoding?.maxBitrate,
    'audio-dtx': audioPublish.dtx,
    'audio-red': audioPublish.red,
    'video-max-bitrate': videoPublish.videoEncoding?.maxBitrate,
    'video-max-framerate': videoPublish.videoEncoding?.maxFramerate,
    'simulcast': videoPublish.simulcast,
    'degradation': videoPublish.degradationPreference?.name,
    'suspend-video': true,
    'video-guard': guarded,
    'subscribe-quality': o['subscribe-quality'],
    'key-options': keyProvider == null
        ? null
        : {
            'shared-key': keyProvider.options.sharedKey,
            'failure-tolerance': keyProvider.options.failureTolerance,
            'key-ring-size': keyProvider.options.keyRingSize,
            'discard-frame-when-cryptor-not-ready':
                keyProvider.options.discardFrameWhenCryptorNotReady,
          },
  });

  final tracks = listenOnly ? <LocalTrack>[] : await _media(o, log);

  final connected = Completer<void>();
  final callerJoined = Completer<void>();
  final ended = Completer<String>();
  Timer? callerGoneTimer;
  // Our app's video guard, run where each link is measured
  // (PARITY.md): `sendGuard` on this phone's publisher connection decides
  // its own video, as our guard decides each phone's sending; `viewGuard`
  // on its subscriber connection decides whether the server forwards the
  // other's video to it. In our app the sender's guard sees the receiver's
  // link, since the round trip runs end to end; here the server stands
  // between, so only the receiver's connections see its link.
  final sendGuard = guarded ? VideoGuard() : null;
  final viewGuard = guarded ? VideoGuard() : null;
  RemoteTrackPublication? remoteVideo;
  Timer? holdTimer;
  final listener = room.createListener()
    ..on<ParticipantConnectedEvent>((e) {
      log({'event': 'participant-joined', 'who': e.participant.identity});
      // A caller back in the room is no longer gone (review of lkl4-6:
      // lkl4 P2's Bob ended 83 s before Alice hung up).
      callerGoneTimer?.cancel();
      if (!callerJoined.isCompleted) {
        callerJoined.complete();
      }
    })
    ..on<TrackSubscribedEvent>((e) {
      final t = e.track;
      final cap = o['subscribe-quality'] as String?;
      if (t is VideoTrack && cap != null) {
        final q = VideoQuality.values.byName(cap.toUpperCase());
        unawaited(e.publication.setVideoQuality(q));
        log({'event': 'subscribe-quality-set', 'quality': q.name});
      }
      if (t is VideoTrack && viewGuard != null) {
        remoteVideo = e.publication;
        if (!viewGuard.sending) {
          unawaited(e.publication.disable());
          // The server clears the hold when it binds the track (see
          // `_reassertHold`), about 0.5 s after subscription, before the
          // stats timer's first tick (lkh4: bound 0.49 s after `connected`,
          // Bob's video active at 2.2 s, first stats tick at 3.2 s, 7
          // frames decoded). Re-send every 200 ms for the first 10 s after
          // subscription (the bind came 0.46-0.51 s after `connected` in
          // lkh1-9) while the hold stands and the room is connected: the
          // client queues signalling while it reconnects and flushes the
          // queue at once (signal_client.dart `_sendRequest`), which on a
          // weak link would be a burst. After that the stats tick and the
          // stream-state / frames-decoded triggers keep the hold.
          final pub = e.publication;
          final from = DateTime.now();
          holdTimer?.cancel();
          holdTimer = Timer.periodic(const Duration(milliseconds: 200), (
            timer,
          ) {
            if (viewGuard.sending ||
                !identical(remoteVideo, pub) ||
                DateTime.now().difference(from) > const Duration(seconds: 10)) {
              timer.cancel();
              return;
            }
            if (room.connectionState == ConnectionState.connected) {
              _reassertHold(pub, null, 'timer');
            }
          });
          log({'event': 'view-hold-timer', 'every-ms': 200, 'for-s': 10});
        }
      }
      log({
        'event': 'remote-media',
        'who': e.participant.identity,
        'kind': t.kind.name,
        'source': e.publication.source.name,
        'encryption': e.publication.encryptionType.name,
      });
      if (t is VideoTrack) {
        show(t);
      }
      if (t is AudioTrack && !connected.isCompleted) {
        // Logged here, not after room.connect returns (review of lkl4-6:
        // logged 0.5-2.2 s after the sound arrived).
        log({'event': 'connected', 'route': 'livekit-server'});
        connected.complete();
      }
    })
    // The server's pauses of a forwarded track (its allow_pause setting):
    // logged so a tuning arm can show the setting acted.
    ..on<TrackStreamStateUpdatedEvent>((e) {
      log({
        'event': 'stream-state',
        'who': e.participant.identity,
        'kind': e.publication.kind.name,
        'state': e.streamState.name,
      });
      // The server forwards video the guard holds: re-send the hold.
      if (e.streamState == StreamState.active &&
          identical(e.publication, remoteVideo) &&
          viewGuard != null &&
          !viewGuard.sending) {
        _reassertHold(e.publication, log, 'stream-active');
      }
    })
    ..on<TrackUnsubscribedEvent>((e) {
      // Bob's video gone (he left, or a re-subscribe follows): stop holding
      // a dead publication (review of lkh7-9).
      if (identical(e.publication, remoteVideo)) {
        remoteVideo = null;
        holdTimer?.cancel();
      }
    })
    ..on<TrackSubscriptionExceptionEvent>((e) {
      log({'event': 'subscribe-failed', 'reason': '${e.reason}'});
    })
    ..on<TrackE2EEStateEvent>((e) {
      log({
        'event': 'e2ee-state',
        'who': e.participant.identity,
        'state': e.state.name,
      });
    })
    ..on<ParticipantDisconnectedEvent>((e) {
      log({'event': 'participant-left', 'who': e.participant.identity});
      if (!caller) {
        callerGoneTimer?.cancel();
        callerGoneTimer = Timer(_callerGone, () {
          if (!ended.isCompleted) {
            ended.complete('caller-gone');
          }
        });
      }
    })
    ..on<DataReceivedEvent>((e) {
      if (e.topic == 'hangup' && !ended.isCompleted) {
        log({'event': 'hangup-received'});
        ended.complete('remote-hung-up');
      }
    })
    ..on<RoomReconnectingEvent>((_) => log({'event': 'reconnecting'}))
    ..on<RoomResumingEvent>((_) => log({'event': 'resuming'}))
    ..on<RoomAttemptReconnectEvent>(
      (e) => log({'event': 'reconnect-attempt', 'attempt': e.attempt}),
    )
    ..on<RoomReconnectedEvent>((_) => log({'event': 'reconnected'}))
    ..on<RoomDisconnectedEvent>((e) {
      log({'event': 'room-disconnected', 'reason': '${e.reason}'});
      if (!ended.isCompleted) {
        ended.complete('disconnected: ${e.reason}');
      }
    });

  if (caller) {
    log({'event': 'call-started', 'peer': o['peer']});
  }
  await room.connect(o['url'] as String, o['token'] as String);
  // Publishing runs beside the call, not before it. `connected` is when
  // the other side's sound track is subscribed. That is not the same step
  // as our app's `connected` (its peer connection Connected after Bob
  // answers), so connect times are not compared; until 2026-12-08 this app published first, so a
  // publish that timed out (about 10 s each) delayed `connected`, the
  // clicks and the caller's 180 s timer (review of lkl1-3: Bob's sound
  // reached Alice at 3.1 s, `connected` logged at 18.0 s). A track that
  // fails to publish is logged and the call goes on without it, as a
  // calling app would (lkl1 P1-blocked's video publish timed out at
  // 50 kbit/s).
  unawaited(() async {
    final published = <String>[];
    for (final t in tracks) {
      try {
        if (t is LocalAudioTrack) {
          await room.localParticipant!.publishAudioTrack(t);
          published.add(t.kind.name);
        } else if (t is LocalVideoTrack) {
          await room.localParticipant!.publishVideoTrack(t);
          published.add(t.kind.name);
          if (sendGuard != null && !sendGuard.sending) {
            await _sendVideo(t, false, log, 'start-hold');
          }
        }
      } catch (e) {
        log({'event': 'publish-failed', 'kind': t.kind.name, 'error': '$e'});
      }
    }
    log({
      'event': 'joined',
      'published': published,
    });
  }());
  // The callee is ready once in the room. The eavesdropper joins a call
  // already under way: no one joins after it.
  if (!caller && !listenOnly) {
    log({'event': 'waiting-for-call'});
    unawaited(
      callerJoined.future.then((_) => log({'event': 'signal-received'})),
    );
  }
  // The callee does not wait on `connected` to watch for the end: lkl3
  // P1-blocked's Bob never heard Alice (her audio did not publish), sat
  // at that wait, and his caller-gone timer completed `ended` with no one
  // waiting on it until he heard the next call's Alice 13 min later.
  if (caller || listenOnly) {
    final first = await Future.any([
      connected.future.then((_) => ''),
      ended.future,
    ]);
    if (first.isNotEmpty) {
      log({'event': 'never-connected', 'why': first});
    }
  }

  final every = Duration(milliseconds: int.parse(o['stats-ms'] as String));
  // Read from the room's current connections each time: after a full
  // reconnect the old receivers are gone (review of lkl4-6: every stats
  // read failed from Alice's first reconnect on).
  var statsBusy = false;
  var lastDecoded = 0;
  var holdLogged = false;
  final stats = Timer.periodic(every, (_) async {
    if (statsBusy) {
      return;
    }
    statsBusy = true;
    try {
      final reports = <Map<String, Object?>>[];
      for (final (name, t) in [
        ('publisher', room.engine.publisher),
        ('subscriber', room.engine.subscriber),
      ]) {
        if (t == null) {
          continue;
        }
        for (final r in await t.pc.getStats()) {
          if (const {
            'inbound-rtp',
            'outbound-rtp',
            'candidate-pair',
            'transport',
          }.contains(r.type)) {
            reports.add({
              'type': r.type,
              'id': r.id,
              'pc': name,
              ...jsonDecode(jsonEncode(r.values, toEncodable: (v) => '$v'))
                  as Map<String, Object?>,
            });
          }
        }
      }
      log({'event': 'stats', 'reports': reports});
      if (room.connectionState == ConnectionState.connected) {
        final now = DateTime.now();
        final send = sendGuard;
        final sendRtt = _roundTrip(reports, 'publisher');
        if (send != null && sendRtt != null) {
          final change = send.sample(now, sendRtt);
          final video = tracks.whereType<LocalVideoTrack>().firstOrNull;
          if (change != null && video != null) {
            await _sendVideo(video, change, log, 'guard', sendRtt);
          } else if (!send.sending && video != null) {
            // LiveKit's layer control (dynacast) turns layers back on when
            // the server says someone watches (LocalVideoTrack
            // setPublishingLayersForSender sets encoding.active); lkl9 P3
            // kept sending 715-807 kbit/s after the guard stopped it. Keep
            // it stopped, as our app's video stays stopped.
            await _keepVideoOff(video, log, reports);
          }
        }
        final view = viewGuard;
        final held = remoteVideo;
        final decoded = _framesDecoded(reports);
        if (view != null && !view.sending && held != null) {
          // Re-send the hold every tick while it stands: the server clears
          // it when it binds the track, which can come after the
          // subscription (lkh1: bound 0.46 s after `connected`, Bob's video
          // arrived 2 s later and 12 frames decoded before re-sends caught
          // up). Logged when frames decoded under the hold, and once per
          // hold otherwise.
          if (decoded != null && decoded > lastDecoded) {
            _reassertHold(held, log, 'frames-decoded');
          } else {
            _reassertHold(held, holdLogged ? null : log, 'tick');
          }
          holdLogged = true;
        } else {
          holdLogged = false;
        }
        if (decoded != null) {
          lastDecoded = decoded;
        }
        final viewRtt = _roundTrip(reports, 'subscriber');
        if (view != null && viewRtt != null) {
          final change = view.sample(now, viewRtt);
          final pub = remoteVideo;
          if (change != null) {
            log({
              'event': 'remote-video-guard',
              'sending': change,
              'rtt': viewRtt,
            });
            if (pub != null) {
              await (change ? pub.enable() : pub.disable());
            }
          }
        }
      }
    } catch (e) {
      log({'event': 'stats-failed', 'error': '$e'});
    } finally {
      statsBusy = false;
    }
  });
  if (sendGuard != null) {
    sendGuard.onRoute('livekit-server');
    viewGuard!.onRoute('livekit-server');
  }

  final String why;
  if (caller) {
    final callLength = Duration(seconds: int.parse(o['call-s'] as String));
    why = await Future.any([
      Future<String>.delayed(callLength, () => 'hung-up'),
      ended.future,
    ]);
  } else {
    why = await ended.future;
  }
  stats.cancel();
  holdTimer?.cancel();
  callerGoneTimer?.cancel();
  // Read at the end: the offer that carries video is made after publishing
  // returns (LiveKit debounces negotiation), so at `joined` it was not
  // there yet (ftchk-l-with: none found).
  log({'event': 'start-bitrate', 'kbps': await _startBitrate(room)});
  if (caller) {
    // The hang-up message gets 2 s: a reliable send waits while the SDK
    // is reconnecting, and lkl2 P2-blocked's call, due to end at 182.5 s,
    // ended at 274.5 s, 0.3 s after `reconnected` (review of lkl1-3). The
    // callee's caller-gone bound covers a message that does not arrive.
    try {
      await room.localParticipant
          ?.publishData(utf8.encode('hangup'), reliable: true, topic: 'hangup')
          .timeout(const Duration(seconds: 2));
    } catch (e) {
      log({'event': 'hangup-send-failed', 'error': '$e'});
    }
    await room.disconnect();
  }
  log({'event': 'call-ended', 'why': why});
  final untilFile = o['until-file'] as String?;
  if (!caller && untilFile != null) {
    while (!File(untilFile).existsSync()) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    await room.disconnect();
  }
  await listener.dispose();
  for (final t in tracks) {
    await t.stop();
  }
}

/// Re-sends this phone's hold on the other side's video. livekit-server
/// 1.13.11 clears a subscriber's `disabled` setting when it binds the track
/// with adaptive stream on (pkg/rtc/subscribedtrack.go `Bound`: "remove
/// `disabled` flag to force a visibility update"), and livekit_client
/// 2.15.0's `disable()` sends nothing when already disabled
/// (publication/remote.dart), so a hold sent before the bind was lost for
/// the rest of the call (lab/livekit/view_hold_check.txt: 20 of 45 guarded
/// calls).
/// `sendUpdateTrackSettings` re-sends the settings built from the
/// publication's own state, in which the app's disable stands.
void _reassertHold(
  RemoteTrackPublication publication,
  _Log? log,
  String why,
) {
  publication.sendUpdateTrackSettings();
  log?.call({'event': 'view-hold-reasserted', 'why': why});
}

/// Frames decoded so far on the subscriber's video, or null without one.
int? _framesDecoded(List<Map<String, Object?>> reports) {
  int? n;
  for (final r in reports) {
    if (r['type'] == 'inbound-rtp' && r['kind'] == 'video') {
      final v = r['framesDecoded'];
      final f = v is num ? v.toInt() : int.tryParse('$v');
      if (f != null) {
        n = (n ?? 0) + f;
      }
    }
  }
  return n;
}

/// The connected pair's current round trip in seconds on [pc]'s
/// connection, as our app reads it (calls.dart `_roundTrip`: transport,
/// selectedCandidatePairId, currentRoundTripTime), or null.
double? _roundTrip(List<Map<String, Object?>> reports, String pc) {
  final byId = {
    for (final r in reports)
      if (r['pc'] == pc) r['id']: r,
  };
  for (final r in byId.values) {
    if (r['type'] == 'transport') {
      final pair = byId[r['selectedCandidatePairId']];
      final rtt = num.tryParse('${pair?['currentRoundTripTime']}');
      if (rtt != null) {
        return rtt.toDouble();
      }
    }
  }
  return null;
}

/// Stops or starts this phone's video as our app does: each encoding's
/// `active` (calls.dart `_sendVideo`), here after LiveKit's own mute so
/// the server and the other phone know. The track stays captured
/// (stopOnMute false: the picture is a window, not a camera to reopen).
Future<void> _sendVideo(
  LocalVideoTrack video,
  bool on,
  _Log log,
  String why, [
  double? rtt,
]) async {
  if (on) {
    await video.unmute(stopOnMute: false);
  } else {
    await video.mute(stopOnMute: false);
  }
  final sender = video.sender;
  bool? ok;
  if (sender != null) {
    ok = await sender.setParameters(_activeOnly(sender, on));
  }
  log({
    'event': 'video-sending',
    'sending': on,
    'why': why,
    'rtt': ?rtt,
    'set-ok': ok,
  });
}

/// Parameters that change only each encoding's `active`. flutter_webrtc
/// keeps the parameters the sender was made with (rid null, and the
/// encoding defaults numTemporalLayers 1 and scaleResolutionDownBy 1.0) and
/// sends them whole; its native side writes every field given over the live
/// encodings, and libwebrtc refused that every time (lkl13 P3: 169 of 169
/// `set-ok: false`, layers still encoding). Here only `active` is given
/// (numTemporalLayers and scaleResolutionDownBy null, so left out of the
/// map), one entry per live encoding, in order.
rtc.RTCRtpParameters _activeOnly(rtc.RTCRtpSender sender, bool on) {
  final n = sender.parameters.encodings?.length ?? 1;
  return rtc.RTCRtpParameters(
    encodings: [
      for (var i = 0; i < n; i++)
        rtc.RTCRtpEncoding(
          active: on,
          numTemporalLayers: null,
          scaleResolutionDownBy: null,
        ),
    ],
  );
}

/// Sets every encoding inactive again when the stats show a video layer
/// of this phone's still active, and logs it. Read from the stats, not
/// from `sender.parameters`: lkl10 P1 showed layers q and h active and
/// encoding in the stats while the parameters this app reads said all off
/// (no `video-kept-off` logged), so the parameters held here are not what
/// the engine runs.
Future<void> _keepVideoOff(
  LocalVideoTrack video,
  _Log log,
  List<Map<String, Object?>> reports,
) async {
  final on = [
    for (final r in reports)
      if (r['type'] == 'outbound-rtp' &&
          r['pc'] == 'publisher' &&
          r['kind'] == 'video' &&
          '${r['active']}' == 'true')
        '${r['rid'] ?? ''}',
  ];
  final sender = video.sender;
  if (on.isEmpty || sender == null) {
    // lkl11 P3: no video-kept-off while the stats showed q and h active;
    // say which of the two stopped it.
    final kinds = {
      for (final r in reports)
        if (r['type'] == 'outbound-rtp')
          '${r['pc']}/${r['kind']}/${r['active']}',
    };
    log({
      'event': 'video-keep-off-skipped',
      'active-in-stats': on,
      'sender': sender != null,
      'outbound': kinds.toList(),
    });
    return;
  }
  final held = [
    for (final e in sender.parameters.encodings ?? <rtc.RTCRtpEncoding>[])
      '${e.rid}:${e.active}',
  ];
  final ok = await sender.setParameters(_activeOnly(sender, false));
  log({
    'event': 'video-kept-off',
    'active-in-stats': on,
    'parameters-held': held,
    'set-ok': ok,
  });
}

/// The `x-google-start-bitrate` LiveKit put in the publisher's offer, if
/// any (its own start hint, livekit_client core/transport.dart), in kbit/s.
Future<List<String>> _startBitrate(Room room) async {
  final sdp = (await room.engine.publisher?.pc.getLocalDescription())?.sdp;
  return RegExp(r'x-google-start-bitrate=(\d+)')
      .allMatches(sdp ?? '')
      .map((m) => m.group(1)!)
      .toList();
}

/// The microphone with LiveKit's default processing (less any turned off),
/// and the picture: the window titled `--video-window`, or the whole
/// screen, published as a camera, as the tremulator app sends it.
Future<List<LocalTrack>> _media(ArgResults o, _Log log) async {
  final out = <LocalTrack>[];
  if (o['audio'] as bool) {
    final off = (o['audio-processing-off'] as List<String>).toSet();
    final audio = await LocalAudioTrack.create(
      AudioCaptureOptions(
        echoCancellation: !off.contains('echoCancellation'),
        noiseSuppression: !off.contains('noiseSuppression'),
        autoGainControl: !off.contains('autoGainControl'),
      ),
    );
    log({
      'event': 'audio-settings',
      'off': off.toList(),
      'settings': audio.mediaStreamTrack.getSettings(),
    });
    out.add(audio);
  }
  if (o['video'] as bool) {
    final title = o['video-window'] as String?;
    var source = '0';
    if (title != null) {
      final windows = await rtc.desktopCapturer.getSources(
        types: [rtc.SourceType.Window],
      );
      final match = [
        for (final w in windows)
          if (w.name == title) w,
      ];
      log({
        'event': 'video-source',
        'title': title,
        'windows': [
          for (final w in windows) {'id': w.id, 'name': w.name},
        ],
      });
      if (match.length != 1) {
        throw StateError('--video-window $title: ${match.length} windows');
      }
      source = match.single.id;
    }
    final stream = await rtc.navigator.mediaDevices.getDisplayMedia({
      'video': {
        'deviceId': {'exact': source},
        'mandatory': {'frameRate': 30.0},
      },
      'audio': false,
    });
    // The lab sends a window as its camera; LiveKit's own constructors
    // capture a camera or a screen share (an internal constructor: see the
    // file-wide ignore).
    final video = LocalVideoTrack(
      TrackSource.camera,
      stream,
      stream.getVideoTracks().first,
      // The default parameters are 720p at 16:9, the pattern's size.
      const CameraCaptureOptions(stopCameraCaptureOnMute: false),
    );
    out.add(video);
  }
  log({
    'event': 'media',
    'tracks': [for (final t in out) t.kind.name],
  });
  return out;
}

/// JSON lines with the UTC time as `t`, flushed per line, as the
/// tremulator app's LabLog writes them.
class _Log {
  _Log(String path) : _out = File(path).openSync(mode: FileMode.append);

  final RandomAccessFile _out;

  void call(Map<String, Object?> event) {
    final line = jsonEncode({
      't': DateTime.now().toUtc().toIso8601String(),
      ...event,
    }, toEncodable: (v) => '$v');
    _out
      ..writeStringSync('$line\n')
      ..flushSync();
  }

  void close() => _out.closeSync();
}
