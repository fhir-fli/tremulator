# LiveKit against ours, settings matched (2026-12-09)

Settings table: [PARITY.md](PARITY.md). Both apps on our patched
flutter_webrtc 1.7.0 with our field trials (proved to reach both:
[check_trials.txt](check_trials.txt)), LiveKit's sound and video set to ours,
and our video guard in the LiveKit app. Branch `livekit-fair`, script
[run_fair.sh](run_fair.sh), 2026-12-09 05:24-07:00 UTC, three calls per arm
per profile, the arms alternating call by call. Tables:
[lkofair.md](../e5/results/lkofair.md) (ours, lko7-9),
[lklfair.md](../e5/results/lklfair.md) (LiveKit, lkl7-9). All P1-P3 relayed
(`-blocked`); only Alice's link shaped.

## Rerun with both fixes (lko15-17, lkl15-17), the result to use

Run 2026-12-09 07:52-09:10 UTC, as the first run, with the LiveKit app's
timeouts set to ours and its video stop holding (PARITY.md rows 18 and 22;
proved on lkl14, below). The LiveKit phone image was rebuilt on the first
LiveKit call (image 07:57 UTC). Tables:
[lkofair151617.md](../e5/results/lkofair151617.md),
[lklfair151617.md](../e5/results/lklfair151617.md).

| Profile | Measure | Ours | LiveKit | WhatsApp, same length |
|---|---|---|---|---|
| P1 | clicks heard | 13, 14, 14 of 17 | 0 of 15, 0 of 17, 0 of 14 | - |
| P1 | voice delay ms | 2,356 | none measured | - |
| P2 | Alice frozen s/min | 5.75 (pass, 3 of 3) | 55.29 (fail, 0 of 3) | 7.55 ours, 7.52 LiveKit's |
| P2 | Bob frozen s/min | 6.08 | 50.96 | - |
| P2 | voice delay ms | 218 | 211 and 24,878 (one call none) | - |
| P2 | clicks heard | 16, 16, 16 of 17 | 0, 1, 1 of 17 | - |
| P3 | Alice frozen s/min | 5.78 (pass, 3 of 3) | 58.97 (fail, 0 of 3) | 6.98 ours, 7.03 LiveKit's |
| P3 | Bob frozen s/min | 5.94 | 58.69 | - |
| P3 | voice delay ms | 449 | 413 | - |
| P3 | clicks heard | 15, 15, 15 of 17 | 15, 14, 14 of 17 | - |

What the logs and captures show:

- The video stop now holds: every `setParameters` in lkl15-17 returned
  true. A reconnect turns the layers back on for about a second (lkl17 P3:
  all three active at 09:06:24.57, q 168 to 184 frames, h 0 to 21; reset
  at 09:06:24.59). From about 20 s after the stop Alice sent 66-70 kbit/s
  per 10 s on P3, sound only; in the first 20 s 81-182 kbit/s, part of it
  200-1,000-byte packets that are not encoded video (what they are: not
  measured; [rate_at_alice_fair2_p3.txt](rate_at_alice_fair2_p3.txt)).
- **P1**: Alice's connection to the server began reconnecting 7 s after
  connecting (lkl15 07:57:32 connected, 07:57:39.9 first attempt); her video
  publish failed 6 s into that (07:57:46), so not at the publish timeout
  (now 90 s). All three calls ended with `reconnectAttemptsExceeded` after
  10 reconnecting rounds. What starts the reconnect: not measured.
- **P2**: 20-22 reconnect attempts per call, 2-3 recovered. Clicks 0-1 of
  17 here against 14 of 17 in the one lkl13 call with the same timeouts:
  the spread is wide and the cause is not measured.
- **P3**: one reconnect in lkl15 and lkl17 (recovered in 7-10 s), none in
  lkl16; sound as good as ours. The burst is still there in all three:
  2.27, 2.50 and 2.73 Mbit/s of everything arriving at Alice (all UDP, so
  sound and any padding included) in the busiest 10 s bucket from capture
  start, into her 1 Mbit/s link; ours never passed 975 kbit/s. The guards
  stopped video at round trips of 2.9-8.5 s. In lkl16 Alice's send guard never allowed video (5.4 s
  round trip at the end of its start hold).

## First run (lko7-9, lkl7-9): superseded

Kept for the record; LiveKit here had 10 s timeouts and a video stop that
never held.

## Numbers (medians of 3)

| Profile | Measure | Ours | LiveKit | WhatsApp, same length |
|---|---|---|---|---|
| P1 | clicks heard | 14, 15, 17 of 17 | 0 of 13, 0 of 17, 0 of 16 | - |
| P1 | voice delay ms | 3,666 | none measured | - |
| P2 | Alice frozen s/min (Bob's picture) | 4.95 (pass, 3 of 3) | 57.74 (fail, 0 of 3) | 7.54 for ours, 7.52 for LiveKit's |
| P2 | Bob frozen s/min | 4.86 | 57.83 | - |
| P2 | voice delay ms | 310 | 9,137 (18,273, 228, 9,137) | - |
| P2 | clicks heard | 16, 15, 16 of 17 | 5, 2, 10 of 17 | - |
| P3 | Alice frozen s/min | 6.26 (pass, 2 of 3) | 59.05 (fail, 0 of 3; one call 8.44) | 6.97 for ours, 7.02 for LiveKit's |
| P3 | Bob frozen s/min | 6.16 | 58.33 | - |
| P3 | voice delay ms | 593 | 469 | - |
| P3 | clicks heard | 15, 16, 16 of 17 | 15, 14, 15 of 17 | - |

Our app's P2 now passes against WhatsApp (it failed in the first set, D19).

## What happened in LiveKit's calls

Checked by a fresh reviewer against the logs and captures (2026-12-09).

**P1.** Alice's video never published: "TrackPublishException: Failed to
publish track" in all 3 calls (lkl8 her sound too). The client waits 10 s
for the server's answer (livekit_client `Timeouts.publish`, default 10 s);
in lkl9 it gave up at 06:36:24 and the server logged "publish time out" at
06:36:45. Alice's connection started reconnecting 10, 13 and 10 times and
came back once in all (lkl8); lkl7 and lkl9 ended with
`reconnectAttemptsExceeded` (10 attempts, fixed in the client). No click
reached Bob. LiveKit's 10 s timeouts were a setting I had not matched (ours
allows 90 s); PARITY.md rows 22-23.

**P2.** 19, 21 and 24 reconnect attempts per call on Alice's side; she saw
Bob leave 3, 3 and 0 times. The calls never settled.

**P3** (no reconnects). From the captures on Alice's side
([in_breakdown_fair_p3.txt](in_breakdown_fair_p3.txt),
[out_breakdown.py](out_breakdown.py); best 10 s window):

- The server sent Bob's video to Alice at 1.9-2.2 Mbit/s for about 10 s in
  all 3 calls (lkl7 1.88, lkl8 1.86, lkl9 2.23), into her 1 Mbit/s link. In
  our calls the most in any 10 s window starting within 20 s of video start
  was 832-867 kbit/s.
- In lkl8 and lkl9 this came after both guards let video start. Alice's
  round trip rose from 0.70 s to 7.6-8.4 s at its peak; the guards stopped
  video at 4.1-5.6 s (lkl8 06:20:12-15, lkl9 06:53:49-50). The round trip
  was back at 0.70 s 11-12 s later. Our guard never restarts video by
  itself; the person taps to retry (video_guard.dart `retry`). Nobody taps
  in the lab, so Bob's picture stayed off: 58-60 s/min frozen.
- In lkl7 Alice's view guard never let Bob's video start (stopped at
  05:52:45, round trip 1.4 s), yet the server sent it anyway: about 2.6
  Mbit/s from 05:52:39 to 05:52:45, then about 500 kbit/s all call. Alice
  decoded 2,584 frames, hence 8.44 s/min. So `disable()` did not stop the
  server in lkl7, but did in lkl8 and lkl9 (14 and 33 frames decoded). Why:
  not measured.

Ours did not send that burst. Why (who sets the rate in each design) is not
measured here.

## A defect in the LiveKit app (mine)

`_sendVideo(false)` mutes Alice's video and sets each layer inactive. It
never held, from the start of the call: during the start hold (lkl9, before
the guard allowed video at 06:53:41.96) layers q and h were `active: true`
and encoding (q 142 frames, h 129 by 06:53:41); in lkl7, where her guard
never allowed video, h encoded 2,883 frames. After the guard stop in lkl9
she sent 715-807 kbit/s on payload type 97, every packet 1,127 bytes, which
looks like padding or probes; the SDP was not read. LiveKit's layer
control turns layers on when the server says someone watches
(livekit_client video.dart `setPublishingLayersForSender` sets
`encoding.active`); that this is what fired here is not measured. It
touches what Bob sees of Alice (Bob frozen) in every call, and adds load
on Alice's link.

## Fixes and how they were checked

- Timeouts: LiveKit's set to ours, 90 s for connection, publish, subscribe
  and peer connection, 30 s for ICE restart.
- Video stop: the app sent the whole parameter set flutter_webrtc held
  (rid null, numTemporalLayers 1, scaleResolutionDownBy 1.0 on every
  layer), and libwebrtc refused it every time (lkl13 P3: 169 of 169
  `set-ok: false`). It now sends only each layer's `active`; while the guard
  has video off it re-sends that each second if the stats show a layer
  active (`video-kept-off`). lkl14 P3: every set accepted; layers inactive
  after the stop except briefly after a reconnect (0 frames encoded);
  Alice sending about 68 kbit/s. That
  setParameters refusal also hits LiveKit's own layer switching, which
  sends the held parameters the same way; how often: not measured.

**lkl10-12 did not test them.** calls.py bakes the LiveKit app into the
phone image, and `--skip-build` (which run_fix_check.sh passed) keeps the
image as it was: built 2026-12-09 05:32 UTC, during lkl7, before either fix.
So lkl10-12 are three more calls of the lkl7-9 app; their numbers are not an
effect of the fixes, though I first reported them as one. run_fix_check.sh
now builds on its first call (lkl13, lkl14).

Next: the server's congestion settings and the starting quality, one at a
time on P3 (the "tune on their end" question), on Grey's go.
