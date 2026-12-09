# LiveKit against ours: the settings, row by row

Grey, 2026-12-09, on the first comparison (lab/livekit/RESULTS.md): "it
doesn't sound at all fair... We have to test it the same way we test ours,
in the same fashion, same numbers, same amounts, same speeds." lkl1-6 ran
LiveKit on its factory settings against ours as tuned on these same links.

Rule for this table: every knob either app sets has a row. A row is
**equal**, or it is an **architecture** row: a difference that comes from
where LiveKit's server sits and cannot be set away, with what LiveKit does in
its place. Nothing is left on a default that differs from ours without a
row saying so. Branch `livekit-fair`; runner lab/livekit/run_fair.sh.

| # | Knob | Ours (arm O) | LiveKit (arm L) | Status |
|---|---|---|---|---|
| 1 | Calling engine | flutter_webrtc 1.7.0 + our `fieldTrials` patch (moved from 1.6.3 for this test) | the same copy (dependency_overrides to third_party/flutter_webrtc) | equal; both prebuilt libwebrtc m150.7871.09 |
| 2 | Field trials | `defaultFieldTrials`: probing at connect on sound, no probe when video is added | the same list, from the same file (lib/shared links to packages/tremulator_calls) | equal; proven by check_trials.sh |
| 3 | Picture sent | 1280x720 window at 30 frames/s | the same window, same capture call | equal |
| 4 | Video codec | VP8 (libvpx) | VP8 (LiveKit's default) | equal, both seen in lkl/lko stats |
| 5 | Video top rate | libwebrtc's own for 1280x720, 2.5 Mbit/s (calls.dart `videoMaxBitrate` null) | 2.5 Mbit/s at 30 frames/s (LiveKit's default was 1.7) | equal |
| 6 | Video lowest rate | libwebrtc's own | libwebrtc's own on each layer | equal |
| 7 | Keep frame rate or picture size under strain | unset, so libwebrtc's MAINTAIN_FRAMERATE (webrtc_video_engine.cc GetDegradationPreference, branch-heads/7871; ours scaled the picture down, 960x540 in lko5 P3, so it is not MAINTAIN_RESOLUTION) | maintainFramerate set explicitly (LiveKit's default for a camera) | equal |
| 8 | Video stops below its lowest rate | `googSuspendBelowMinBitrate` on the connection | the same constraint on both of LiveKit's connections | equal |
| 9 | Video guard: sound only until the round trip stays quiet 10 s; video stops after 5 weak samples, back only on a tap | `VideoGuard()` on the one connection, each phone deciding its own video | `VideoGuard()` from the same file, twice per phone: on its publisher connection (its own video, muted and set inactive as ours) and on its subscriber connection (the other's video forwarded to it, through LiveKit's subscription enable/disable) | architecture: ours measures the round trip end to end, so Bob's guard sees Alice's link; with a server between, only Alice's own connections see her link, so the guard for Bob's video runs on her side |
| 10 | Sound codec | Opus, in-band FEC, 20 ms | Opus, in-band FEC, 20 ms | equal (fmtp `minptime=10;useinbandfec=1` in both) |
| 11 | Sound rate | nothing asked; libwebrtc's Opus sent 28 kbit/s of payload (lko5 P3, Bob's receive side) | capped at 32 kbit/s (LiveKit's default cap was 48) | equal as far as settable; measured after the run |
| 12 | Sound DTX (silence not sent) | off | off (LiveKit's default was on: Alice got Bob's sound at 4.7 kbit/s in lkl4 P3) | equal |
| 13 | Sound redundancy (RED) | not negotiated | off (LiveKit's default was on) | equal |
| 14 | Sound and video streams | separate (D17) | separate stream names | equal |
| 15 | Start rate | libwebrtc's 300 kbit/s | LiveKit's `x-google-start-bitrate` hint: 300 on a slow setup, up to 1,000 on a fast one (core/transport.dart); logged at `joined` | architecture-adjacent: LiveKit's own rule; the log shows what each call got |
| 16 | Who decides what reaches Alice | Bob's sender, from Alice's feedback over the relay (send-side estimate) | the server's stream allocator, choosing a simulcast layer from its estimate of Alice's link; it gives the best layer until it sees congestion (pkg/sfu/streamallocator/streamallocator.go `allocateTrack`, v1.13.11) | architecture; the server's settings are left at LiveKit's defaults, as no row of ours sets them |
| 17 | Layers | one stream | simulcast (LiveKit's default, its way of serving each receiver) | architecture |
| 18 | Adaptive stream, dynacast | none | on (LiveKit's recommended settings). Dynacast also turns layers back ON when the server says someone watches (livekit_client video.dart `setPublishingLayersForSender`): lkl9 P3 kept sending 715-807 kbit/s after our guard stopped Alice's video. From 2026-12-09 the app sets them inactive again each second while the guard has video off (`_keepVideoOff`) | architecture; the hold is being checked in lkl10 |
| 19 | Encryption | DTLS-SRTP, keys from the call setup | LiveKit end-to-end frame encryption, shared key | as lkl1-6 |
| 20 | Route | relay-forced through the TURN relay container | through livekit-server in the same container | as lkl1-6 |
| 21 | Build | `flutter build linux` on the laptop | the same Flutter in an Ubuntu 24.04 container (the phones' glibc) | differs; same sources, compilers differ |
| 22 | Timeouts | call setup 90 s (Calls.setupDeadline), ICE restart retried after 30 s (Calls.restartRetry), reconnect grace 90 s | LiveKit's defaults were 10 s for connection, publish, subscribe, peer connection and ICE restart (constants.dart); set from 2026-12-09 to 90, 90, 90, 90 and 30 s. Missed in lkl7-9: on P1 Alice's video publish gave up at 10 s in all 3 calls | equal from lkl10 |
| 23 | Reconnect attempts | none counted; a restart is retried every 30 s within the 90 s grace | 10 attempts, delays 0 s to 7 s (engine.dart `defaultRetryDelaysInMs`, not settable), then the call ends (`reconnectAttemptsExceeded`, seen in lkl7 P1) | differs, cannot be set |

Not set in either: WARP, zero playout delay (LiveKit turns these on only
through `LiveKitClient.initialize`, which the lab app does not call; ours
never sets them).

Lab-app fixes made with this table (review of lkl4-6): statistics read
from the room's current connections each second (they had stopped for
good at the first reconnect); `connected` logged when Bob's sound
arrives, not after `room.connect` returns; the caller-gone timer cancelled
when the caller comes back.
