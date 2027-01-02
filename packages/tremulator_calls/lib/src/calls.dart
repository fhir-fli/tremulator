import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:tremulator_calls/src/audio_extensions.dart';
import 'package:tremulator_calls/src/call_quality.dart';
import 'package:tremulator_calls/src/opus.dart';
import 'package:tremulator_calls/src/signal.dart';
import 'package:tremulator_calls/src/video_guard.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';

/// How the media of a connected call travels.
class Route {
  /// The two ends of the connected pair, by ICE candidate type (RFC 8445
  /// section 5.1.1: host, srflx, prflx, relay).
  const Route({required this.local, required this.remote});

  /// This phone's end.
  final String local;

  /// The other phone's end.
  final String remote;

  /// True when either end is a relay (TURN) address.
  bool get relayed => local == 'relay' || remote == 'relay';

  @override
  String toString() => '$local→$remote';
}

/// Starts and answers calls for one [Client].
class Calls {
  /// Calls over [client]. [iceServers] are STUN and TURN servers in the
  /// WebRTC configuration shape (`{'urls': ..., 'username': ...,
  /// 'credential': ...}`).
  Calls(
    this.client, {
    this.iceServers = const [],
    this.gatherTimeout = const Duration(seconds: 5),
    this.reconnectGrace = const Duration(seconds: 90),
    this.restartDelay = const Duration(seconds: 2),
    this.restartRetry = const Duration(seconds: 30),
    this.setupDeadline = const Duration(seconds: 90),
    this.offerLifetime = const Duration(seconds: 90),
    this.sendRetry = const Duration(seconds: 2),
    this.opus = const OpusReceive(),
    this.audioExtensions = const AudioExtensions(),
    this.separateStreams = true,
    this.suspendVideoBelowMinimum = true,
    this.videoMinBitrate,
    this.videoMaxBitrate,
    this.holdCountsVideo = false,
    this.videoGuard = VideoGuard.new,
    this.guardEvery = const Duration(seconds: 1),
    this.heldAfter = const Duration(seconds: 3),
    this.qualityEvery = const Duration(seconds: 5),
    Report? report,
    @visibleForTesting this.alterRemoteSdp,
    @visibleForTesting this.roundTrip,
  }) : report = report ?? client.report {
    _subscription = client.incoming
        .where((m) => m.label == Label.call)
        .listen(_onSignal);
  }

  /// The client the setup travels through.
  final Client client;

  /// STUN and TURN servers.
  final List<Map<String, Object?>> iceServers;

  /// Whether [iceServers] names a relay: a `turn:` or `turns:` URL (RFC
  /// 7065 section 3.1), in `urls` as one string or a list.
  bool get _hasRelay => iceServers.any((s) {
    final urls = s['urls'];
    return [
      if (urls is String) urls,
      if (urls is List) ...urls.whereType<String>(),
    ].any((u) => u.startsWith('turn:') || u.startsWith('turns:'));
  });

  /// How long to wait for this phone's own addresses before sending what it
  /// has.
  final Duration gatherTimeout;

  /// How long a connected call that has lost its link keeps trying to
  /// reconnect before both phones end it as `lost`. 90 s outlasts the
  /// longest outage in the lab's network profiles (P4: 60 s of no link,
  /// docs/SUCCESS.md).
  final Duration reconnectGrace;

  /// How long the link must stay "disconnected" before the caller restarts
  /// the connection. Source, W3C WebRTC 1.0, the note under
  /// RTCOfferOptions.iceRestart (read whole from w3.org/TR/webrtc,
  /// 2026-10-17): a restart "is recommended when iceConnectionState
  /// transitions to failed", and an application "may additionally choose to
  /// listen for the iceConnectionState transition to disconnected and then
  /// use other sources of information" to decide. Still disconnected after
  /// this long is that information.
  final Duration restartDelay;

  /// How long the caller waits for a restart to reconnect before sending
  /// another. Long enough for an offer and an answer to cross the mailbox on
  /// the slowest profile (call setup took 23.7 s on P1 relayed, calls8).
  final Duration restartRetry;

  /// How long a call that has never connected keeps trying, from when this
  /// phone placed or answered it, before it ends as `failed` on both
  /// phones. 90 s, as [reconnectGrace]: it outlasts P4's 60 s outage, so a
  /// call placed just before one still connects (calls11 P4: placed, then
  /// the link went, and setup was never retried). It runs from the start of
  /// setup, so time spent ringing on a phone a person must answer counts
  /// against it; the lab's callee answers at once.
  final Duration setupDeadline;

  /// How long an offer is good for, counted from when the server stored
  /// it. An offer handed on older than this, or with no age, never rings
  /// and is reported on [missed]; a ringing call stops ringing, and is
  /// reported on [missed], when its offer reaches this age unanswered.
  /// Source: Matrix client-server API v1.13, m.call.invite lifetime:
  /// "Once the invite age exceeds this value, clients should discard it.
  /// They should also no longer show the call as awaiting an answer in the
  /// UI", and "The minimal recommended lifetime is 90 seconds". Signal
  /// ringrtc (call_manager.rs) refuses an offer older than MAX_MESSAGE_AGE,
  /// 60 s, and ends an unanswered incoming call after TIME_OUT_PERIOD,
  /// 60 s. 90 s here is Matrix's minimum and the caller's own
  /// [setupDeadline], after which the caller has given up. Only the offer
  /// has a lifetime: a hang-up is applied whatever its age (Matrix gives
  /// none to m.call.hangup; ringrtc checks no age on a received hang-up).
  final Duration offerLifetime;

  /// How long after a failed send of an offer or answer it is sent again,
  /// until it gets through, the call ends, or a newer one replaces it.
  /// The value is a choice, unmeasured: a failed request costs one more
  /// request. A repeat is harmless: the number on it marks it as one
  /// already seen.
  final Duration sendRetry;

  /// How this phone asks the other to send its sound, put into every offer
  /// and answer this phone sends.
  final OpusReceive opus;

  /// Header extensions left out of the audio section of every offer and
  /// answer this phone sends.
  final AudioExtensions audioExtensions;

  /// Sends the video track in a stream of its own rather than in the sound's
  /// (docs/DECISIONS.md D17). "A MediaStream is defined to impose
  /// synchronization on its members" (RFC 8830 appendix A), so with the two
  /// in one stream the other phone holds the sound back to match the
  /// picture, and libwebrtc keeps the last hold once video stops: calls29
  /// and calls31, 466-1,375 ms where the network needed 40-100 ms, past
  /// ITU-T G.114's 400 ms. Apart, the picture trails the sound by 93-199 ms
  /// while video plays (calls30). Off: one stream, kept for the lab's
  /// comparison.
  final bool separateStreams;

  /// Lets the video engine stop sending video while the link's estimated
  /// rate is below the video's lowest rate, and resume it when the estimate
  /// rises, so voice keeps the link. Without it libwebrtc sends video at its
  /// lowest rate (30 kbit/s) whatever the estimate: calls33 on P1 (50
  /// kbit/s), video at 30 plus voice at about 20 filled the link after
  /// every tap. 3GPP TS 26.114 V19.3.0 clause 10.3.5: raising the rate must
  /// add no delay and no loss. The switch is libwebrtc's
  /// `googSuspendBelowMinBitrate` peer-connection constraint, copied into
  /// RTCConfiguration.media_config.video.suspend_below_min_bitrate by
  /// CopyConstraintsIntoRtcConfiguration on Linux (flutter-webrtc
  /// libwebrtc rtc_peerconnection_impl.cc), Android (sdk jni
  /// peer_connection_factory.cc) and iOS/macOS (RTCPeerConnection.mm).
  /// libwebrtc marks the switch for removal (media_config.h, crbug
  /// 1315564); the integration test fails if it stops working.
  ///
  /// On by default (Grey, 2026-11-09), from calls34 and calls35
  /// (docs/DECISIONS.md D17): on P1 relayed, voice median 702 ms against
  /// 2,001 and no video at all; on P2 and P3 video flowed and nothing
  /// measured changed. While the engine holds video back, [Call.video]
  /// says so ([VideoChange.held]). Off: video at its lowest rate whatever
  /// the link, kept for the lab's comparison.
  final bool suspendVideoBelowMinimum;

  /// The video's lowest rate, in bit/s, on each encoding of this phone's
  /// video (RTCRtpEncodingParameters min_bitrate_bps in libwebrtc, not in
  /// the W3C dictionary; flutter_webrtc passes it as `minBitrate`). Null
  /// keeps libwebrtc's own: E5e measured the encoder's target held at
  /// 30,000 on P1, which with the sound overfilled the 50 kbit/s link
  /// (lab/e5/RESULTS-E5e.md). The lab's E5f tests a lower one.
  final int? videoMinBitrate;

  /// The video's highest rate, in bit/s, on each encoding of this phone's
  /// video (RTCRtpEncodingParameters max_bitrate_bps in libwebrtc;
  /// flutter_webrtc passes it as `maxBitrate`). libwebrtc copies it into
  /// the encoder's layer settings (webrtc_video_engine.cc, branch-heads/7871,
  /// "simulcast_layers[i].max_bitrate_bps"). Null keeps libwebrtc's own,
  /// which follows the picture size: the lab logged 2,554,400 bit/s as the
  /// most the call could use at 1280x720 and 654,400 at 320x180, sound's
  /// 54,400 included ("total_requested_max_bitrate", vlbb6). The lab tests
  /// a cap set from the start (lab/e5/RESULTS-stuck-video.md).
  final int? videoMaxBitrate;

  /// Whether, while the [videoGuard] holds video back at the start of a
  /// call, each video encoding stays active with the track disabled (W3C
  /// Media Capture and Streams: a disabled video track renders black
  /// frames) instead of each encoding being set inactive. libwebrtc counts a
  /// video stream in the most the call may use only while the stream is
  /// active and its encoder has produced a frame in the last 2 s
  /// (video_send_stream_impl.cc, branch-heads/7871, StartupVideoSendStream
  /// and SignalEncoderTimedOut), and caps every speed test it sends at twice
  /// that most (probe_controller.cc). With video inactive the most is
  /// sound's 54,400 bit/s, and the speed test libwebrtc sends after a drop
  /// in its estimate during the hold was capped at 108,800: it fired in 8 of
  /// 48 lab calls and video then started on too low an estimate in all 8
  /// (lab/e5/RESULTS-stuck-video.md). That goes with late starts; the
  /// estimate had already fallen before the probe, so the cap is not shown
  /// to cause them (review, 2026-12-07). A stop by the guard
  /// after the start, or at the start on a weak link, still sets the
  /// encodings inactive. The cost: black frames, and libwebrtc's padding
  /// up to the video's lowest rate, during the hold. Off by default: in 48
  /// lab calls on P2 the estimate was low at video start in 24 against 11
  /// of 48 shipped (p 0.01); late starts 11 against 5 and video stuck all
  /// call 2 against 0 were not significant, and frozen time while connected
  /// was lower (lab/e5/RESULTS-stuck-video.md). Kept for the lab's
  /// reproduction.
  final bool holdCountsVideo;

  /// Makes the guard that stops this phone's video when the link cannot
  /// carry it (one per call); null sends video whatever the link.
  final VideoGuard Function()? videoGuard;

  /// How often a connected call sending video reads its round trip for the
  /// guard.
  final Duration guardEvery;

  /// How long this phone's video, while meant to be sent, may encode no new
  /// frame before the call reports it held back ([VideoChange.held]). A
  /// choice, unmeasured: calls34 encoded no frame all call; a sending
  /// camera makes frames many times a second.
  final Duration heldAfter;

  /// How often a connected call reports how its link behaved, as a
  /// `call-quality` event ([QualitySample]): rates, round trip, loss and
  /// jitter, never who or what. Null reports none. 5 s is a choice: the
  /// field record needs the shape of a call, not each second of it
  /// (docs/DECISIONS.md D21).
  final Duration? qualityEvery;

  /// Where events go.
  final Report report;

  /// Changes the other side's session description before it is used. Only
  /// for tests that play a dishonest relay of the setup.
  final String Function(String sdp)? alterRemoteSdp;

  /// Replaces the round trip read from the call's statistics, in seconds.
  /// Only for tests that play a slow link.
  final Future<double?> Function(Call call)? roundTrip;

  late final StreamSubscription<Incoming> _subscription;
  final Map<String, Call> _calls = {};

  /// Calls that are over, in this run: two setups sent close
  /// together can arrive in either order, and one sent again can come twice
  /// (`Client.sendCall`), so an offer may come after its own hang-up and
  /// must not ring for a call that is over (C3, forty-eighth fresh review
  /// 2027-01-01).
  final Set<String> _over = {};

  /// Those of [_over] this phone had no call for when the hang-up came.
  final Set<String> _neverRang = {};
  final Set<Future<void>> _ending = {};
  final StreamController<Call> _ringing = StreamController.broadcast();
  final StreamController<MissedCall> _missed = StreamController.broadcast();

  /// Calls arriving, not yet answered.
  Stream<Call> get ringing => _ringing.stream;

  /// Calls this phone did not answer in time: an offer past
  /// [offerLifetime] when it arrived, or one that rang that long
  /// unanswered.
  Stream<MissedCall> get missed => _missed.stream;

  /// Calls the other members of [conversation], sending [media] if given.
  /// With no media the call carries only its control channel.
  Future<Call> start(Conversation conversation, {MediaStream? media}) async {
    final call = Call._(this, conversation, _newId(), outgoing: true);
    _calls[call.id] = call;
    report({'event': 'call-started', 'call': call.id});
    call._startSetupClock();
    await call._open(media);
    await call._offer();
    return call;
  }

  /// Stops listening and ends every call, all at once. Returns when the other
  /// phones have been told, or after [reconnectGrace] with the link down.
  Future<void> close() async {
    await _subscription.cancel();
    await Future.wait([for (final c in _calls.values.toList()) c.hangUp()]);
    // Those that have ended may still be sending their hang-up.
    await Future.wait(_ending.toList());
    await _ringing.close();
    await _missed.close();
  }

  Future<void> _onSignal(Incoming m) async {
    final Signal s;
    try {
      s = Signal.decode(m.text);
    } on FormatException catch (e) {
      report({'event': 'bad-signal', 'error': e.message});
      return;
    }
    report({'event': 'signal-received', 'call': s.call, 'type': s.type.name});
    final known = _calls[s.call];
    switch (s.type) {
      case SignalType.offer:
        if (known != null) {
          // A repeat of an offer already seen, or a restart of a call this
          // phone has: never a new ring.
          if (!known.outgoing) {
            await known._serial(() => known._restartOffer(s.sdp!, s.number!));
          }
          return;
        }
        if (s.number != 0) {
          // A restart for a call this phone does not have (ended, or never
          // rang here) must not ring as a new call.
          report({'event': 'restart-ignored', 'call': s.call, 'n': s.number});
          return;
        }
        if (_over.contains(s.call)) {
          report({'event': 'offer-over', 'call': s.call});
          // Told once, and only if it never rang here.
          if (_neverRang.remove(s.call)) {
            _missed.add(
              MissedCall(
                conversation: m.conversation,
                from: m.from,
                id: s.call,
              ),
            );
          }
          return;
        }
        final age = m.age;
        if (age == null || age >= offerLifetime) {
          report({
            'event': 'offer-expired',
            'call': s.call,
            'age-ms': age?.inMilliseconds,
          });
          // A copy of it is not another call missed.
          _over.add(s.call);
          _missed.add(
            MissedCall(conversation: m.conversation, from: m.from, id: s.call),
          );
          return;
        }
        final call = Call._(
          this,
          client.keys.conversation(m.conversation),
          s.call,
          outgoing: false,
          remoteOffer: s.sdp,
        );
        _calls[call.id] = call;
        call._startRingClock(offerLifetime - age, m.from);
        _ringing.add(call);
      case SignalType.answer:
        if (known == null || !known.outgoing) {
          return;
        }
        await known._serial(() => known._answer(s.sdp!, s.number!));
      case SignalType.hangup:
        if (_over.add(s.call) && known == null) {
          _neverRang.add(s.call);
        }
        await known?._end('remote-hangup', tell: false);
    }
  }

  static String _newId() {
    final rng = Random.secure();
    return List.generate(
      16,
      (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
}

/// A call this phone did not answer in time.
class MissedCall {
  /// The call [id] in [conversation], from Device [from].
  const MissedCall({
    required this.conversation,
    required this.from,
    required this.id,
  });

  /// The conversation id.
  final Uint8List conversation;

  /// The caller's Device id, if the envelope said.
  final String? from;

  /// The call id.
  final String id;
}

/// One call, outgoing or incoming.
class Call {
  Call._(
    this._calls,
    this.conversation,
    this.id, {
    required this.outgoing,
    String? remoteOffer,
  }) : _remoteOffer = remoteOffer {
    // A call can end before it connects (hung up while ringing) with no one
    // waiting on [connected]; its failure must not then surface as an
    // unhandled error. Whoever does wait on it still gets the error.
    _connected.future.ignore();
  }

  final Calls _calls;

  /// The conversation whose members are called.
  final Conversation conversation;

  /// The call id.
  final String id;

  /// True if this phone placed the call.
  final bool outgoing;

  RTCPeerConnection? _pc;
  RTCDataChannel? _control;

  /// The offer a ringing call will answer: the first, or a restart that
  /// replaced it before this phone answered.
  String? _remoteOffer;
  final Completer<void> _connected = Completer();
  Timer? _setupTimer;
  Timer? _ringTimer;
  RTCIceConnectionState? _ice;

  /// The caller's latest offer number; the callee's latest answered one.
  int _number = 0;

  /// The number of the offer whose answer the caller has applied.
  int _answered = -1;

  /// The other phone's certificate fingerprints, from its first
  /// description; every later description must carry the same.
  String? _remoteFingerprints;

  /// The ICE username fragment of this phone's last description.
  String? _localUfrag;

  /// True when this call ended without ever connecting, a relay (TURN)
  /// server was configured, and no gathering ever got a relay address
  /// from it: the relay could not be reached, or refused this phone's
  /// credentials (RFC 8656 section 7.3: a request with the wrong
  /// credentials is answered 401 and no allocation is made). The plugin
  /// passes on no relay error (webrtc_interface 1.5.1 has no
  /// icecandidateerror event), so the two cannot be told apart here.
  ///
  /// Only a call that failed is judged. A phone answering on an open
  /// network can finish gathering with one host address and no relay one
  /// while the relay works (lab e3-gather, 2026-11-21: the answering phone
  /// 1 host address, complete at 46 ms; the caller 3 relay addresses from
  /// the same relay), so no relay address on a call that connects says
  /// nothing about the relay.
  bool get relayUnavailable => _relayUnavailable;
  bool _relayUnavailable = false;

  /// The most relay addresses any one gathering of this call got.
  int _relayAddresses = 0;

  /// Settles [relayUnavailable] for a call ending without having
  /// connected, before its failure is reported.
  void _judgeRelay() {
    if (_connected.isCompleted || _relayUnavailable) return;
    if (_calls._hasRelay && _relayAddresses == 0) {
      _relayUnavailable = true;
      _calls.report({'event': 'relay-unavailable', 'call': id});
    }
  }

  /// Set while a call that had connected has lost its link.
  DateTime? _lostAt;
  Timer? _grace;
  Timer? _restartTimer;
  Completer<void>? _back;
  Future<void> _queue = Future.value();
  final Completer<String> _ended = Completer();
  final StreamController<MediaStream> _remoteMedia =
      StreamController.broadcast();
  final StreamController<VideoChange> _video = StreamController.broadcast();
  VideoGuard? _guard;
  Timer? _guardTimer;
  Timer? _qualityTimer;

  /// Whether this phone's video is held back by the video engine now, the
  /// frames it had encoded at the last look, and since when that count has
  /// not grown while video is meant to be sent.
  bool _held = false;
  int? _framesSeen;
  DateTime? _flatSince;

  /// This phone's video senders.
  final List<RTCRtpSender> _videoSenders = [];
  bool _guardBusy = false;

  /// Video stops and starts, one after another: a tap can land while the
  /// guard's own change is still replacing tracks.
  Future<void> _videoSends = Future.value();

  /// Completes when media can flow; fails if the connection fails (a
  /// certificate that does not match the fingerprint in the setup ends here,
  /// RFC 8122 section 6.2) or the call ends first.
  Future<void> get connected => _connected.future;

  /// Completes with why the call ended: `hangup` (this phone),
  /// `remote-hangup`, `failed` (it never connected: the other phone's
  /// certificate did not match its fingerprint, or [Calls.setupDeadline]
  /// passed), `lost`
  /// (it connected, lost its link and did not reconnect within
  /// [Calls.reconnectGrace]) or `fingerprint-changed` (a later description
  /// carried a different certificate fingerprint from the first).
  Future<String> get ended => _ended.future;

  /// The other side's media, as it arrives.
  Stream<MediaStream> get remoteMedia => _remoteMedia.stream;

  /// This phone's video stopping when the link cannot carry it
  /// ([VideoGuard]) and starting again on a tap ([retryVideo]), and the
  /// other phone's, as it reports them over the
  /// control channel. The screen says so from these (Gate 5: "drops to
  /// audio and says so").
  Stream<VideoChange> get video => _video.stream;

  /// Sends this phone's video again after the guard stopped it, because the
  /// person tapped to try again. Video never comes back on its own
  /// ([VideoGuard]). Does nothing if video is already sent, or this phone
  /// sends none.
  Future<void> retryVideo() async {
    final guard = _guard;
    if (guard == null || _ended.isCompleted || !guard.retry()) {
      return;
    }
    await _sendVideo(true, null, 'tap');
  }

  /// The underlying connection, for statistics.
  RTCPeerConnection? get connection => _pc;

  /// Answers an incoming call, sending [media] if given.
  Future<void> answer({MediaStream? media}) async {
    final offer = _remoteOffer;
    if (outgoing || offer == null) {
      throw StateError('only a ringing incoming call can be answered');
    }
    if (_ended.isCompleted) {
      // Missed, or hung up by the caller, before the tap: a connection
      // opened now would never be closed (Matrix client-server API v1.13,
      // m.call.invite lifetime: "no longer show the call as awaiting an
      // answer").
      throw StateError('the call has ended');
    }
    _ringTimer?.cancel();
    _startSetupClock();
    await _open(media);
    if (!await _remote(RTCSessionDescription(offer, 'offer'))) {
      return;
    }
    final answer = await _pc!.createAnswer();
    await _sendDescription(answer, SignalType.answer);
  }

  /// The connection's statistics (W3C webrtc-stats).
  Future<List<StatsReport>> stats() async => await _pc?.getStats() ?? [];

  /// The connected candidate pair, or null before connection.
  Future<Route?> route() async => _routeOf(await stats());

  static Route? _routeOf(List<StatsReport> reports) {
    final byId = {for (final r in reports) r.id: r};
    String? pairId;
    for (final r in reports) {
      if (r.type == 'transport') {
        pairId = r.values['selectedCandidatePairId'] as String?;
      }
    }
    var pair = pairId == null ? null : byId[pairId];
    pair ??= reports
        .where(
          (r) =>
              r.type == 'candidate-pair' &&
              r.values['state'] == 'succeeded' &&
              r.values['nominated'] == true,
        )
        .firstOrNull;
    if (pair == null) {
      return null;
    }
    final local = byId[pair.values['localCandidateId']];
    final remote = byId[pair.values['remoteCandidateId']];
    if (local == null || remote == null) {
      return null;
    }
    return Route(
      local: '${local.values['candidateType']}',
      remote: '${remote.values['candidateType']}',
    );
  }

  /// Ends the call and tells the other side.
  Future<void> hangUp() => _end('hangup', tell: true);

  Future<void> _open(MediaStream? media) async {
    final pc = await createPeerConnection(
      {
        'iceServers': _calls.iceServers,
        'sdpSemantics': 'unified-plan',
      },
      {
        if (_calls.suspendVideoBelowMinimum)
          'mandatory': {'googSuspendBelowMinBitrate': 'true'},
      },
    );
    if (_ended.isCompleted) {
      // Ended (hung up, missed) while the connection was being made: _finish
      // has run and found none to close, so close it here.
      await pc.close();
      throw StateError('the call has ended');
    }
    _pc = pc;
    pc
      ..onConnectionState = _onState
      ..onIceConnectionState = (s) {
        _ice = s;
        _calls.report({'event': 'ice-state', 'call': id, 'state': s.name});
      }
      ..onTrack = (e) {
        if (e.streams.isNotEmpty) {
          _remoteMedia.add(e.streams.first);
        }
      }
      ..onDataChannel = _adopt;
    if (media != null) {
      final guarded = _calls.videoGuard != null;
      final video = _calls.separateStreams
          ? await createLocalMediaStream('${media.id}-video')
          : media;
      for (final t in media.getTracks()) {
        final sender = await pc.addTrack(t, t.kind == 'video' ? video : media);
        if (t.kind != 'video') {
          continue;
        }
        _videoSenders.add(sender);
        if (guarded && _calls.holdCountsVideo) {
          // Sound first, with the video's frames black and still sent, so
          // libwebrtc counts the video (Calls.holdCountsVideo).
          // flutter_webrtc's setter sends mediaStreamTrackSetEnable and
          // does not wait; the platform channel keeps it before the
          // setParameters below.
          t.enabled = false;
          await _setVideoActive(pc, sender, true, _calls);
        } else if (guarded) {
          // Sound first: the video is held back until the guard starts it
          // (VideoGuard.startSending). The sender, its track, and the video
          // in the offer or answer, stay.
          await _setVideoActive(pc, sender, false, _calls);
        } else if (_calls.videoMinBitrate != null ||
            _calls.videoMaxBitrate != null) {
          await _setVideoActive(pc, sender, true, _calls);
        }
      }
    }
    if (outgoing) {
      // The caller opens the control channel: it makes a media-less call
      // possible and carries the hang-up straight to the other phone.
      _adopt(await pc.createDataChannel('control', RTCDataChannelInit()));
    }
  }

  void _adopt(RTCDataChannel channel) {
    _control = channel;
    channel.onMessage = (m) {
      switch (m.text) {
        case 'hangup':
          unawaited(_end('remote-hangup', tell: false));
        case 'video-held' || 'video-flowing':
          final held = m.text == 'video-held';
          _calls.report({
            'event': 'remote-video-held',
            'call': id,
            'held': held,
          });
          if (!_video.isClosed) {
            _video.add(VideoChange(local: false, sending: true, held: held));
          }
        case 'video-off' || 'video-on':
          final sending = m.text == 'video-on';
          _calls.report({
            'event': 'remote-video',
            'call': id,
            'sending': sending,
          });
          if (!_video.isClosed) {
            _video.add(VideoChange(local: false, sending: sending));
          }
      }
    };
  }

  Future<void> _offer() async {
    final offer = await _pc!.createOffer();
    await _sendDescription(offer, SignalType.offer);
  }

  /// Ends a ringing call as `missed` on this phone if it is not answered
  /// within [left], what remains of its offer's [Calls.offerLifetime]. The
  /// caller has given up by then, so nothing is sent.
  void _startRingClock(Duration left, String? from) {
    _ringTimer = Timer(left, () {
      if (_ended.isCompleted) {
        return;
      }
      _calls._missed.add(
        MissedCall(conversation: conversation.id, from: from, id: id),
      );
      unawaited(_end('missed', tell: false));
    });
  }

  /// Ends the call as `failed` on both phones if it has not connected
  /// within [Calls.setupDeadline].
  void _startSetupClock() {
    _setupTimer = Timer(_calls.setupDeadline, () {
      if (!_connected.isCompleted) {
        _judgeRelay();
        _calls.report({
          'event': 'setup-deadline',
          'call': id,
          'relay-unavailable': _relayUnavailable,
        });
        unawaited(_end('failed', tell: true));
      }
    });
  }

  /// Sets [description] locally, waits for this phone's addresses (or
  /// [Calls.gatherTimeout]), and starts sending the description with them
  /// in it (see [_deliver]); returns before it has got through. A
  /// description with the same ICE username fragment as this phone's last
  /// is not a restart ("To restart ICE, an agent MUST change both the
  /// "ice-pwd" and the "ice-ufrag"", RFC 8839 section 4.4.1.1.1, read
  /// 2026-10-21) and starts no new gathering, so no gathering event would
  /// come: it goes at once with the addresses already found.
  Future<void> _sendDescription(
    RTCSessionDescription description,
    SignalType type,
  ) async {
    final pc = _pc!;
    final gathered = Completer<void>();
    final asked = DateTime.now();
    // Each gathering state and each address as it comes, timed from
    // setLocalDescription: 2026-11-21 the answering phone on an open lab
    // network finished gathering in 11 ms with no relay address while the
    // caller got three in 104 ms (lab/e3/RESULTS.md); these say why.
    pc
      ..onIceCandidate = (c) {
        final typ = RegExp(r' typ (\w+)').firstMatch(c.candidate ?? '');
        _calls.report({
          'event': 'candidate',
          'call': id,
          'ms': DateTime.now().difference(asked).inMilliseconds,
          'type': typ?.group(1),
        });
      }
      ..onIceGatheringState = (s) {
        _calls.report({
          'event': 'gathering-state',
          'call': id,
          'ms': DateTime.now().difference(asked).inMilliseconds,
          'state': s.name,
        });
        if (s == RTCIceGatheringState.RTCIceGatheringStateComplete &&
            !gathered.isCompleted) {
          gathered.complete();
        }
      };
    await pc.setLocalDescription(description);
    final started = DateTime.now();
    final ufrag = _ufrag(description.sdp!);
    final regather = ufrag == null || ufrag != _localUfrag;
    _localUfrag = ufrag;
    var timedOut = false;
    if (regather) {
      await gathered.future.timeout(
        _calls.gatherTimeout,
        onTimeout: () => timedOut = true,
      );
    }
    // The call can end while this phone gathers (the caller gave up, the
    // other phone hung up): its connection is then closed, and asking it
    // for the description threw out of answer() (calls_test, 2026-11-21).
    if (_ended.isCompleted) return;
    final RTCSessionDescription? full;
    try {
      full = await pc.getLocalDescription();
    } on Object {
      if (_ended.isCompleted) return;
      rethrow;
    }
    final relays = _relayCandidates(full!.sdp!);
    _calls.report({
      'event': 'gathered',
      'call': id,
      'ms': DateTime.now().difference(started).inMilliseconds,
      'timed-out': timedOut,
      'regather': regather,
      'relay-candidates': relays,
      // This phone's own certificate fingerprints, as its description
      // carries them (RFC 8122 section 5): the lab hunts them on the server
      // even when a call never connects and its statistics name none. Each
      // media section repeats the same one, so each is listed once.
      'fingerprints': {
        for (final l in _fingerprints(full.sdp!).split('\n'))
          if (l.isNotEmpty) l.split(' ').last,
      }.toList(),
    });
    _relayAddresses = max(_relayAddresses, relays);
    unawaited(
      _deliver(
        type,
        _calls.audioExtensions.applyTo(_calls.opus.applyTo(full.sdp!)),
        _number,
      ),
    );
  }

  /// Sends an offer or answer through the mailbox, again every
  /// [Calls.sendRetry] while the send fails (the link is down, and with it
  /// the mailbox), until it gets through, the call ends, or a newer number
  /// replaces it. calls11 P4: the answer's one send fell in the outage and
  /// the call never connected.
  Future<void> _deliver(SignalType type, String sdp, int number) async {
    final text = Signal(
      type: type,
      call: id,
      sdp: sdp,
      number: number,
    ).encode();
    for (var attempt = 1; ; attempt++) {
      if (_ended.isCompleted || number != _number) {
        return;
      }
      try {
        await _calls.client.sendCall(conversation, text);
        _calls.report({
          'event': '${type.name}-sent',
          'call': id,
          'n': number,
          'attempt': attempt,
        });
        return;
      } on Object catch (e) {
        // A send can time out here yet reach the server (calls11 P1); the
        // repeat is then a duplicate, which the number marks.
        _calls.report({
          'event': 'send-failed',
          'call': id,
          'type': type.name,
          'n': number,
          'attempt': attempt,
          'error': '$e',
        });
      }
      await Future<void>.delayed(_calls.sendRetry);
    }
  }

  /// Applies the other phone's [description]. Returns false, having ended
  /// the call, if its certificate fingerprints differ from the first
  /// description's. A restart replaces only the ICE credentials (the
  /// restartIce() steps, W3C WebRTC 1.0, read whole 2026-10-17), so the
  /// same phone sends the same fingerprint; a new one means a different
  /// certificate answering.
  Future<bool> _remote(RTCSessionDescription description) async {
    final alter = _calls.alterRemoteSdp;
    final sdp = alter == null ? description.sdp! : alter(description.sdp!);
    final fingerprints = _fingerprints(sdp);
    _remoteFingerprints ??= fingerprints;
    if (fingerprints != _remoteFingerprints) {
      _calls.report({'event': 'fingerprint-changed', 'call': id});
      await _end('fingerprint-changed', tell: true);
      return false;
    }
    await _pc!.setRemoteDescription(
      RTCSessionDescription(sdp, description.type),
    );
    return true;
  }

  /// The first a=ice-ufrag value in [sdp] (RFC 8839 section 5.4), or null.
  static String? _ufrag(String sdp) {
    for (final l in sdp.split(RegExp(r'\r?\n'))) {
      if (l.startsWith('a=ice-ufrag:')) {
        return l.substring('a=ice-ufrag:'.length).trim();
      }
    }
    return null;
  }

  /// The relay addresses in [sdp]: a=candidate lines whose type is relay
  /// (RFC 8839 section 5.1: `typ relay`).
  static int _relayCandidates(String sdp) => [
    for (final l in sdp.split(RegExp(r'\r?\n')))
      if (l.startsWith('a=candidate:') && l.contains(' typ relay')) l,
  ].length;

  static String _fingerprints(String sdp) {
    final lines = [
      for (final l in sdp.split(RegExp(r'\r?\n')))
        if (l.toLowerCase().startsWith('a=fingerprint:')) l.trim(),
    ]..sort();
    return lines.join('\n');
  }

  /// Runs [step] after every earlier one for this call, so two setup
  /// messages arriving together are applied in order.
  Future<void> _serial(Future<void> Function() step) {
    final next = _queue.then((_) => _ended.isCompleted ? null : step());
    return _queue = next.catchError((Object e) {
      _calls.report({'event': 'setup-failed', 'call': id, 'error': '$e'});
    });
  }

  /// The caller: applies the answer to its latest offer, ignoring any
  /// answer to an offer since replaced.
  Future<void> _answer(String sdp, int number) async {
    if (number != _number || number == _answered) {
      _calls.report({'event': 'answer-ignored', 'call': id, 'n': number});
      return;
    }
    if (await _remote(RTCSessionDescription(sdp, 'answer'))) {
      _answered = number;
      _calls.report({'event': 'answer-applied', 'call': id, 'n': number});
      // A restart applied while the transport still works brings no state
      // change, so no "connected" event would end the grace period.
      if (_pc?.connectionState ==
          RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        _reconnected();
      }
    }
  }

  /// The callee: answers a restart offer newer than any it has answered.
  /// Before this phone has answered, a newer offer replaces the one it will
  /// answer.
  Future<void> _restartOffer(String sdp, int number) async {
    if (number <= _number) {
      _calls.report({'event': 'offer-ignored', 'call': id, 'n': number});
      return;
    }
    if (_pc == null) {
      _remoteOffer = sdp;
      _number = number;
      _calls.report({'event': 'offer-replaced', 'call': id, 'n': number});
      return;
    }
    _number = number;
    if (!await _remote(RTCSessionDescription(sdp, 'offer'))) {
      return;
    }
    await _sendDescription(await _pc!.createAnswer(), SignalType.answer);
    if (_pc?.connectionState ==
        RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
      _reconnected();
    }
  }

  /// The link is gone: the caller restarts the connection, and a call
  /// that had connected starts the grace period on both phones (one that
  /// never connected is bounded by [Calls.setupDeadline] instead). Only the
  /// caller offers, so the two never offer at once.
  void _onLost(RTCPeerConnectionState s) {
    if (_lostAt != null || _ended.isCompleted) {
      return;
    }
    _lostAt = DateTime.now();
    _calls.report({
      'event': 'reconnecting',
      'call': id,
      'state': s.name,
      'ever-connected': _connected.isCompleted,
    });
    if (_connected.isCompleted) {
      _grace = Timer(_calls.reconnectGrace, () {
        unawaited(_end('lost', tell: true));
      });
    }
    if (outgoing) {
      unawaited(_restartLoop());
    }
  }

  /// The link is back: ends the grace period and the caller's restarts.
  void _reconnected() {
    final lostAt = _lostAt;
    if (lostAt == null) {
      return;
    }
    _lostAt = null;
    _grace?.cancel();
    unawaited(_routeToGuard());
    _calls.report({
      'event': 'reconnected',
      'call': id,
      'ms': DateTime.now().difference(lostAt).inMilliseconds,
      'control': _control?.state?.name,
    });
    if (_back?.isCompleted == false) {
      _back!.complete();
    }
  }

  /// The encodings of this phone's video senders as the plugin reports them
  /// now, read fresh from the connection, for tests.
  @visibleForTesting
  Future<List<RTCRtpEncoding>> debugVideoEncodings() async => [
    for (final s in await _pc?.getSenders() ?? <RTCRtpSender>[])
      if (s.track?.kind == 'video') ...?s.parameters.encodings,
  ];

  /// Acts as if the link had just been lost, so a test on a working
  /// connection can drive a restart.
  @visibleForTesting
  void debugLinkLost() =>
      _onLost(RTCPeerConnectionState.RTCPeerConnectionStateDisconnected);

  Future<void> _restartLoop() async {
    var attempt = 0;
    while (_lostAt != null && !_ended.isCompleted) {
      attempt++;
      _number++;
      final back = _back = Completer<void>();
      try {
        // restartIce(), W3C WebRTC 1.0 (read whole 2026-10-17): "Subsequent
        // calls to createOffer will create descriptions that will restart
        // ICE".
        await _pc!.restartIce();
        _calls.report({
          'event': 'restart-sent',
          'call': id,
          'n': _number,
          'attempt': attempt,
        });
        await _sendDescription(await _pc!.createOffer(), SignalType.offer);
      } on Object catch (e) {
        // While the link is down the mailbox is out of reach as well.
        _calls.report({
          'event': 'restart-failed',
          'call': id,
          'n': _number,
          'error': '$e',
        });
      }
      if (_lostAt == null || _ended.isCompleted) {
        return;
      }
      await back.future.timeout(_calls.restartRetry, onTimeout: () {});
    }
  }

  void _onState(RTCPeerConnectionState s) {
    _calls.report({'event': 'call-state', 'call': id, 'state': s.name});
    switch (s) {
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        _restartTimer?.cancel();
        _setupTimer?.cancel();
        if (!_connected.isCompleted) {
          _connected.complete();
          unawaited(_startGuard());
          _startQuality();
        }
        _reconnected();
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        _restartTimer?.cancel();
        unawaited(_failed(s));
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        if (_lostAt == null) {
          _restartTimer?.cancel();
          _restartTimer = Timer(_calls.restartDelay, () => _onLost(s));
        }
      case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
      case RTCPeerConnectionState.RTCPeerConnectionStateNew:
      case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
        break;
    }
  }

  /// The connection has failed. W3C WebRTC 1.0 (read whole 2026-10-17): a
  /// connection is "failed" when "either [[IceConnectionState]] is "failed"
  /// or any RTCDtlsTransports are in the "failed" state"
  /// (RTCPeerConnectionState), and a DTLS transport fails on "failure to
  /// validate the remote fingerprint" (RTCDtlsTransportState). So a failed
  /// DTLS transport is the other end's certificate (RFC 8122 section 6.2)
  /// and ends the call at once; otherwise the route failed, and the call
  /// keeps trying: until [Calls.setupDeadline] if it never connected, for
  /// [Calls.reconnectGrace] if it had.
  ///
  /// The same holds after "connected": our restarts cannot repair a failed
  /// DTLS transport. A new DTLS association needs a new offer/answer that
  /// changes the fingerprints, the setup roles or the tls-id (RFC 8842
  /// section 3.1, read 2026-11-19), and "an ICE restart does not by default
  /// require a new DTLS association" (section 6); our restarts keep all
  /// three. The phone whose certificate the other refuses can finish its
  /// own side of the handshake first and show "connected" for a moment:
  /// calls49 and calls50pa, Bob connected about 30 ms, then waited 90 s and
  /// ended as lost before this.
  ///
  /// The DTLS state is read from the transport's statistics (`dtlsState`,
  /// required in RTCTransportStats, W3C webrtc-stats, read whole
  /// 2026-10-17), not from state events: with a refused certificate the
  /// plugin reported the connection failed while its last ICE event still
  /// said "checking" (calls_test, 2026-10-17). Before "connected",
  /// unreadable statistics end the call as a refused certificate would;
  /// after it, they count as a lost route, as before 2026-11-19. The event
  /// is `setup-failed` before "connected" and `connection-failed` after.
  Future<void> _failed(RTCPeerConnectionState s) async {
    List<String>? dtls;
    try {
      dtls = [
        for (final r in await stats())
          if (r.type == 'transport') '${r.values['dtlsState']}',
      ];
    } on Object catch (e) {
      _calls.report({'event': 'stats-failed', 'call': id, 'error': '$e'});
    }
    final wasConnected = _connected.isCompleted;
    _judgeRelay();
    final refused =
        (dtls?.contains('failed') ?? false) ||
        (!wasConnected && (dtls == null || dtls.isEmpty));
    _calls.report({
      'event': wasConnected ? 'connection-failed' : 'setup-failed',
      'call': id,
      'dtls': dtls,
      'ice': _ice?.name,
      'why': refused ? 'handshake' : 'route',
      'relay-unavailable': _relayUnavailable,
    });
    if (_ended.isCompleted) {
      return;
    }
    if (refused) {
      if (!wasConnected) {
        _connected.completeError(StateError('connection failed'));
      }
      await _end('failed', tell: false);
    } else {
      _onLost(s);
    }
  }

  Future<void> _end(String why, {required bool tell}) async {
    if (_ended.isCompleted) {
      return;
    }
    _calls._calls.remove(id);
    _calls._over.add(id);
    _calls.report({'event': 'call-ended', 'call': id, 'why': why});
    _ended.complete(why);
    final done = Completer<void>();
    _calls._ending.add(done.future);
    try {
      await _finish(why, tell: tell);
    } finally {
      _calls._ending.remove(done.future);
      done.complete();
    }
  }

  /// Sends the hang-up through the mailbox as well, in case the control
  /// channel never opened or the link drops the message: again every
  /// [Calls.sendRetry] while the send fails, for up to
  /// [Calls.reconnectGrace], after which the other phone has ended the call
  /// as `lost` by itself. calls12 P4: the one send fell in an outage and Bob
  /// heard the hang-up 70 s late, as `lost`.
  Future<void> _deliverHangUp() async {
    final text = Signal(type: SignalType.hangup, call: id).encode();
    final since = Stopwatch()..start();
    for (var attempt = 1; ; attempt++) {
      try {
        await _calls.client.sendCall(conversation, text);
        _calls.report({'event': 'hangup-sent', 'call': id, 'attempt': attempt});
        return;
      } on Object catch (e) {
        _calls.report({
          'event': 'hangup-not-sent',
          'call': id,
          'attempt': attempt,
          'error': '$e',
        });
      }
      if (since.elapsed > _calls.reconnectGrace) {
        return;
      }
      await Future<void>.delayed(_calls.sendRetry);
    }
  }

  Future<void> _finish(String why, {required bool tell}) async {
    _guardTimer?.cancel();
    _qualityTimer?.cancel();
    _grace?.cancel();
    _restartTimer?.cancel();
    _setupTimer?.cancel();
    _ringTimer?.cancel();
    _lostAt = null;
    if (_back?.isCompleted == false) {
      _back!.complete();
    }
    if (tell) {
      try {
        final control = _control;
        if (control?.state == RTCDataChannelState.RTCDataChannelOpen) {
          await control!.send(RTCDataChannelMessage('hangup'));
        }
      } on Object catch (e) {
        _calls.report({'event': 'hangup-not-sent', 'call': id, 'error': '$e'});
      }
      // Beside the closing below: waited for, a call hung up with the link
      // down stayed connected until [Calls.reconnectGrace] was over
      // (seventieth fresh review 2027-01-02, measured).
      final told = _deliverHangUp();
      _calls._ending.add(told);
      unawaited(told.whenComplete(() => _calls._ending.remove(told)));
      // A moment, for the one on the control channel to leave. Ours.
      await told.timeout(const Duration(seconds: 1), onTimeout: () {});
    }
    if (!_connected.isCompleted) {
      _connected.completeError(StateError('call ended: $why'));
    }
    try {
      await _pc?.close();
    } on Object catch (e) {
      // Already closed underneath the call (the plugin then has no
      // connection by this id); the call is over either way.
      _calls.report({'event': 'close-failed', 'call': id, 'error': '$e'});
    }
    await _remoteMedia.close();
    await _video.close();
  }

  /// Reports a [QualitySample] every [Calls.qualityEvery] until the call
  /// ends, from one read of the statistics each time.
  void _startQuality() {
    final every = _calls.qualityEvery;
    if (every == null || _ended.isCompleted) {
      return;
    }
    final meter = QualityMeter();
    var busy = false;
    Future<void> tick() async {
      if (busy || _ended.isCompleted) {
        return;
      }
      busy = true;
      try {
        final reports = await stats();
        final q = meter.sample(
          reports,
          DateTime.now(),
          relayed: _routeOf(reports)?.relayed ?? false,
        );
        if (q != null && !_ended.isCompleted) {
          _calls.report({'event': 'call-quality', 'call': id, ...q.toJson()});
        }
      } on Object catch (e) {
        // A read cut short by the call ending is not a failure to report.
        if (_ended.isCompleted) return;
        _calls.report({
          'event': 'call-quality-failed',
          'call': id,
          'error': '$e',
        });
      } finally {
        busy = false;
      }
    }

    unawaited(tick());
    _qualityTimer = Timer.periodic(every, (_) => tick());
  }

  /// Starts the [VideoGuard] if this phone sends video.
  Future<void> _startGuard() async {
    final make = _calls.videoGuard;
    final pc = _pc;
    if (make == null || pc == null || _ended.isCompleted) {
      return;
    }
    if (_videoSenders.isEmpty) {
      return;
    }
    final guard = _guard = make();
    if (guard.startSending) {
      await _sendVideo(true, null, 'start');
    }
    await _routeToGuard();
    _guardTimer = Timer.periodic(_calls.guardEvery, (_) async {
      if (_guardBusy || _ended.isCompleted || _lostAt != null) {
        return;
      }
      _guardBusy = true;
      try {
        final rtt = await (_calls.roundTrip?.call(this) ?? _roundTrip());
        if (rtt == null || _ended.isCompleted) {
          return;
        }
        final now = DateTime.now();
        final change = guard.sample(now, rtt);
        if (change != null) {
          await _sendVideo(change, rtt, 'guard');
        }
        await _checkHeld(now, sending: guard.sending);
      } on Object catch (e) {
        _calls.report({
          'event': 'video-guard-failed',
          'call': id,
          'error': '$e',
        });
      } finally {
        _guardBusy = false;
      }
    });
  }

  /// Reports this phone's video held back when, while meant to be sent, the
  /// video engine has encoded no new frame for [Calls.heldAfter]
  /// (outbound-rtp framesEncoded, W3C webrtc-stats), and flowing again when
  /// the count grows. Tells the other phone over the control channel.
  Future<void> _checkHeld(DateTime now, {required bool sending}) async {
    if (!sending) {
      // Stopped by the guard: what the screen shows is "video off".
      _framesSeen = null;
      _flatSince = null;
      _held = false;
      return;
    }
    var frames = 0;
    for (final r in await stats()) {
      if (r.type == 'outbound-rtp' && r.values['kind'] == 'video') {
        frames += (r.values['framesEncoded'] as num?)?.toInt() ?? 0;
      }
    }
    final seen = _framesSeen;
    _framesSeen = frames;
    if (seen == null) {
      _flatSince = now;
      return;
    }
    if (frames > seen) {
      _flatSince = null;
      if (_held) {
        await _setHeld(false);
      }
      return;
    }
    final flat = _flatSince ??= now;
    if (!_held && now.difference(flat) >= _calls.heldAfter) {
      await _setHeld(true);
    }
  }

  Future<void> _setHeld(bool held) async {
    _held = held;
    _calls.report({'event': 'video-held', 'call': id, 'held': held});
    if (!_video.isClosed) {
      _video.add(VideoChange(local: true, sending: true, held: held));
    }
    final control = _control;
    if (control?.state == RTCDataChannelState.RTCDataChannelOpen) {
      await control!.send(
        RTCDataChannelMessage(held ? 'video-held' : 'video-flowing'),
      );
    }
  }

  /// Tells the guard which route the connection is on now.
  Future<void> _routeToGuard() async {
    final guard = _guard;
    if (guard == null) {
      return;
    }
    try {
      final r = await route();
      if (r != null) {
        guard.onRoute('$r');
      }
    } on Object catch (e) {
      _calls.report({'event': 'video-guard-failed', 'call': id, 'error': '$e'});
    }
  }

  /// The connected pair's current round trip in seconds (W3C webrtc-stats,
  /// RTCIceCandidatePairStats.currentRoundTripTime), or null if none yet.
  Future<double?> _roundTrip() async {
    final reports = await stats();
    final byId = {for (final r in reports) r.id: r};
    for (final r in reports) {
      if (r.type == 'transport') {
        final pair = byId[r.values['selectedCandidatePairId']];
        final rtt = pair?.values['currentRoundTripTime'];
        if (rtt is num) {
          return rtt.toDouble();
        }
      }
    }
    return null;
  }

  /// Stops or starts this phone's video, and tells the other phone.
  /// Each encoding's `active` (W3C WebRTC 1.0, RTCRtpEncodingParameters: false
  /// means "the encoding is not being sent"), with no new offer or answer. Not
  /// replaceTrack(null): that stops the frames but the stream stays open and
  /// sends header-only padding, 17-19 kbit/s on a 50 kbit/s link
  /// (lab/e5/RESULTS.md, e5r3 P1), 18 packets in 10 s on loopback (calls_test,
  /// 2026-11-22). On a lossy link the inactive stream still carries libwebrtc's
  /// loss-based padding (lab/e5/PADDING.md; E5g A/B): `active` stops the
  /// encoder, not the stream's RTP module, so calls_test's no-packets check
  /// holds on loopback only. `active` needs flutter_webrtc 1.6.3 on Linux:
  /// before it, setParameters changed a copy of the encodings and never set
  /// them back (calls_test 2026-10-18; fixed upstream, #2211).
  ///
  /// [by] is who decided: `start`, `guard` or `tap`; [rtt] is the round trip
  /// the guard decided on, if it did.
  Future<void> _sendVideo(bool sending, double? rtt, String by) =>
      _videoSends = _videoSends.then((_) async {
        for (final sender in _videoSenders) {
          final track = sender.track;
          if (sending && _calls.holdCountsVideo && track != null) {
            // Frames again after the hold's black ones.
            track.enabled = true;
          }
          await _setVideoActive(_pc!, sender, sending, _calls);
        }
        _calls.report({
          'event': 'video-sending',
          'call': id,
          'sending': sending,
          'by': by,
          'rtt': rtt,
        });
        if (!_video.isClosed) {
          _video.add(VideoChange(local: true, sending: sending));
        }
        final control = _control;
        if (control?.state == RTCDataChannelState.RTCDataChannelOpen) {
          await control!.send(
            RTCDataChannelMessage(sending ? 'video-on' : 'video-off'),
          );
        }
      });
}

/// Sets every encoding of [sender] to [active] (and its lowest rate to
/// [Calls.videoMinBitrate] and its highest to [Calls.videoMaxBitrate],
/// each unless null), and reads it back from [pc]; throws if the
/// plugin refuses, the sender has no encodings, or the change did not take
/// (flutter_webrtc 1.6.2+hotfix.4 accepted `active` and kept the encodings
/// active: calls_test, 2026-10-18).
///
/// Only `active`, the lowest and highest rates if given, and each encoding's
/// rid (which says which encoding it is) are sent; flutter_peerconnection.cc
/// in flutter_webrtc 1.6.3 reads `minBitrate` into set_min_bitrate_bps and
/// `maxBitrate` into set_max_bitrate_bps (read in
/// third_party/flutter_webrtc/common/cpp/src/flutter_peerconnection.cc).
/// flutter_webrtc 1.6.3 on Linux reads back unset values as zeros and empty
/// strings (maxBitrate 0, maxFramerate 0, scalabilityMode "",
/// ssrc 0), and sending them all back was refused (calls_test, 2026-11-22;
/// which field it refused is not known). Its native side changes only the
/// fields it is given.
Future<void> _setVideoActive(
  RTCPeerConnection pc,
  RTCRtpSender sender,
  bool active,
  Calls calls,
) async {
  final minBitrate = calls.videoMinBitrate;
  final maxBitrate = calls.videoMaxBitrate;
  final read = sender.parameters;
  final encodings = read.encodings;
  if (encodings == null || encodings.isEmpty) {
    throw StateError('video sender ${sender.senderId} has no encodings');
  }
  final parameters = RTCRtpParameters(
    transactionId: read.transactionId,
    encodings: [
      for (final e in encodings)
        RTCRtpEncoding(
          rid: (e.rid?.isEmpty ?? true) ? null : e.rid,
          active: active,
          minBitrate: minBitrate,
          maxBitrate: maxBitrate,
          numTemporalLayers: null,
          scaleResolutionDownBy: null,
        ),
    ],
  );
  if (!await sender.setParameters(parameters)) {
    throw StateError(
      'setParameters(active: $active) refused: ${parameters.toMap()}',
    );
  }
  final now = (await pc.getSenders())
      .where((s) => s.senderId == sender.senderId)
      .single
      .parameters;
  if (now.encodings?.any(
        (e) =>
            e.active != active ||
            (minBitrate != null && e.minBitrate != minBitrate) ||
            (maxBitrate != null && e.maxBitrate != maxBitrate),
      ) ??
      true) {
    throw StateError(
      'setParameters(active: $active, minBitrate: $minBitrate, '
      'maxBitrate: $maxBitrate) did not take: '
      '${now.toMap()}',
    );
  }
}

/// Video stopped or started, on this phone ([local]) or the other, or held
/// back by the video engine while it is meant to be sent ([held]).
class VideoChange {
  /// A change.
  const VideoChange({
    required this.local,
    required this.sending,
    this.held = false,
  });

  /// True for this phone's own video, false for the other phone's.
  final bool local;

  /// Whether that video is being sent now.
  final bool sending;

  /// True while that video is meant to be sent but the video engine makes
  /// no frames, because the link allows less than video's lowest rate
  /// ([Calls.suspendVideoBelowMinimum]); false when frames flow again.
  final bool held;
}
