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

## Hold fixed, rerun (lko18-20, lkl18-20, lktq4-6, lkoc5/lklc5), the result to use

**Defect, mine, now fixed.** In the LiveKit app, Alice's "don't send me
Bob's video" (her guard's hold) was lost when sent before the server had
bound Bob's track to her: livekit-server 1.13.11 clears it on bind with
adaptive stream on (pkg/rtc/subscribedtrack.go `Bound()`, "enabling
subscriber track settings on bind"), and livekit_client 2.15.0's
`disable()` does nothing if it thinks the hold is already set. The bind
came 0.46-0.51 s after `connected`. So Bob's video reached Alice while her
guard held it: 25 of the 45 guarded LiveKit calls before the fix decoded
1 s or more of it ([view_hold_check.txt](view_hold_check.txt),
[view_hold_check.py](view_hold_check.py)), lkts2 18 s and all three of
lktq1-3. The fix (app/lib/main.dart, `_reassertHold`) resends the hold
every 200 ms for the first 10 s after subscribing, when the stream turns
active while held, and on every stats tick while the hold stands. Proof calls lkh1-10 ([run_hold_check.sh](run_hold_check.sh)):
lkh1-6 (earlier versions) leaked, lkh7-9 and lkh10 P1/P3 held. lkh10 P2
leaked 14 s: Alice's signalling ran 4.9-7.2 s late around the stop (a ping sent 20:01:55.458
reached the server 20:02:00.397) and her resent hold never arrived, so
that one is LiveKit's design (the receiver's hold travels over the
receiver's own weak link), not the app. Caveat found later
(cpu_limited_sweep.txt, refreshed 2026-12-10): 11 of the 12 lkh calls had
CPU-limited encoders, lkh10 P2 the most (226 samples), so the laptop was
busy. So P2 was rerun on a quiet laptop (lkh11-13, 2026-12-10,
wait_quiet.sh before every call, server at debug, no CPU-limited
samples): the hold held in all three (0 s decoded while held, first frame
0.9-1.0 s after release), but no guard stop came mid-call, so the case
lkh10 P2 hit was not repeated. Alice's signalling was still late at times
on the quiet laptop ([signal_delay_check.txt](signal_delay_check.txt),
[signal_delay_check.py](signal_delay_check.py): server log time minus
the send time her app writes into each ping; one laptop, one clock):
lkh11 6 pings, median 0.28 s, two over 1 s (2.19, 9.02 s); lkh12 8
pings, all 0.11-0.12 s (the link's 100 ms one way); lkh13 6 pings,
median 0.11 s, one 3.32 s; lkh10 (busy) 7 pings, median 3.13 s, 5 over
1 s, max 7.19 s. So seconds-late signalling happens on P2 without a busy
laptop. Whether less often cannot be told: Alice pings every 5 s only
while connected, and in every P2 call her app was reconnecting most of
the time (reconnect-attempt events: lkh10 24, lkh11 24, lkh12 21, lkh13
23), so only 6-8 of about 36 pings per call arrived. lkh12, with on-time
pings, still reconnected every ~30 s and its voice ran 10.9 s late
(median). The hold results (frames decoded while
held) do not depend on the encoder.

**Rerun**, 2026-12-09 21:20-23:24 UTC, each block started only after the
laptop was quiet ([wait_quiet.sh](wait_quiet.sh): disk writes, iowait and
CPU idle, three one-minute samples in a row), driver
[run_after_hold_fix.sh](run_after_hold_fix.sh). No encoder was
CPU-limited in any of the 25 calls. All 14 guarded LiveKit calls decoded
0 s of Bob's video while held. Tables:
[lkofair181920.md](../e5/results/lkofair181920.md),
[lklfair181920.md](../e5/results/lklfair181920.md),
[lktq456.md](../e5/results/lktq456.md),
[lkocamp5.md](../e5/results/lkocamp5.md),
[lklcamp5.md](../e5/results/lklcamp5.md).

| Profile | Measure | Ours | LiveKit | WhatsApp, same length |
|---|---|---|---|---|
| P1 | clicks heard of 17 | 12, 14, 14 | 8, 9, 13 | - |
| P1 | voice delay ms (median) | 1,262 | 9,552 | - |
| P1 | calls ended by the network | 0 | 1 (lkl20, reconnectAttemptsExceeded) | - |
| P2 | Alice frozen s/min | 4.84 (pass, 3 of 3) | 54.78 (fail, 0 of 3) | 7.55 ours, 7.51 LiveKit's |
| P2 | voice delay ms | 264 | 15,641 | - |
| P2 | clicks heard of 17 | 17, 16, 15 | 1, 5, 1 | - |
| P3 | Alice frozen s/min, per call | 6.53, 6.01, 6.02 | 59.47, 59.18, 59.03 | 6.96-6.97 ours, 7.02-7.03 LiveKit's |
| P3 | voice delay ms | 478 | 441 | - |
| P3, LiveKit asking LOW (Q) | Alice frozen s/min, per call | - | 6.38, 9.42, 8.55 (fail, 1 of 3) | 7.0-7.03 |

- LiveKit still fails P2 and P3 by the same margins as lkl15-17 (P2
  55.29, P3 58.97 then). Few of those calls had leaked (no P2 call; lkl16
  P3, 4 s), so this shows the fix did not change P2-P3, not more.
- On P1 neither app showed a picture (Alice frozen 60.0 in every call of
  both); the difference is sound.
- **The Q arm's earlier pass (lktq1-3, 4.82, 4.14, 4.63) is void**: all
  three leaked. With the hold holding, Q fails P3 (median 8.55 against
  7.0).
- P1 changed after the fix: LiveKit's sound was heard (8-13 of 17
  clicks, 9.5-10.8 s late) where in lkl15-17 none was, and 2 of 3 calls
  lasted to hang-up where all 3 dropped before. All three lkl15-17 P1
  calls had leaked (7, 4 and 5 s decoded while held). Whether the leak
  caused the difference: not measured.
- Ours P3 call 1 (lko18) ran 187.86 s, 0.01 s longer than WhatsApp's
  recording, so table.py gives it no verdict; calls 2-3 pass (6.01, 6.02
  against 6.96-6.97).
- Camp round 5: see the camp section.

## Rerun with both fixes (lko15-17, lkl15-17): superseded by lko/lkl18-20 (the hold leaked in 4 of these 9 LiveKit calls: all three P1, and lkl16 P3)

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

## The Uganda camp link (lkoc1-3, lklc1-3)

Grey's go 2026-12-09. Alice's link set to the average of the ITU's Uganda
refugee-camp measurements (docs/NETWORK-CONDITIONS.md): 5.26 Mbit/s up,
19.15 down, 67 ms round trip (33.5 ms each way), U0 with 0% loss, U1
with 1%. Relayed, only Alice shaped. LiveKit as matched to ours (no tuning
arm). Script [run_camp.sh](run_camp.sh), 16:37-17:30 UTC; each round runs
ours, LiveKit, LiveKit, ours (U0 then U1). Tables: [lkocamp.md](../e5/results/lkocamp.md),
[lklcamp.md](../e5/results/lklcamp.md). Per-call freezes, picture and
events: [camp_check.txt](camp_check.txt) ([camp_check.py](camp_check.py));
rates at Alice: [rate_at_alice_camp.txt](rate_at_alice_camp.txt).
table.py now reports Alice's frozen time for field links (no WhatsApp
number, so no verdict).

| | Ours U0 | LiveKit U0 | Ours U1 | LiveKit U1 |
|---|---|---|---|---|
| Alice frozen s/min, per call | 25.17, 4.09, 4.09 | 6.17, 3.92, 3.93 | 5.44, 4.11, 4.13 | 20.34, 3.89, 3.91 |
| Bob frozen s/min | 23.04, 4.12, 4.11 | 6.52, 3.89, 3.90 | 5.31, 4.13, 4.13 | 20.25, 3.89, 3.88 |
| Voice delay ms (median per call) | 513, 146, 211 | 220, 178, 222 | 176, 153, 160 | 264, 184, 161 |
| Clicks heard of 17 | 16, 15, 16 | 15, 16, 16 | 16, 15, 16 | 15, 15, 17 |

- Every call but ours U0 round 1 starts with an 11.7-12.7 s frozen
  stretch while both apps hold video for the guard's start hold: about
  3.9 s/min for LiveKit (11.7-11.9 s) and 4.1-4.2 s/min for ours
  (12.4-12.7 s). Ours U0 round 1's first freeze ran 29.9 s.
- The bad calls were all in round 1 (the first four calls of the run):
  ours U0 (25.17; Bob's picture first arrived 27 s after connect, then 13
  more freezes of 1-8 s) and LiveKit U1 (20.34; 15 freezes of 1-6 s from
  68 s on; some are one stretch split by a single changed frame). LiveKit
  U0 in round 1 froze at 108-112 s. Rounds 2 and 3 were clean for both
  apps. Why round 1 differed: the laptop was busy. Every round-1 call's
  encoders flagged themselves CPU-limited (WebRTC's qualityLimitationReason
  "cpu": Bob 38-145 of 147-181 stats samples, Alice 0-141); in rounds 2-3
  no encoder did, in any of the 8 calls (camp_check.txt). Round 1 (11:37-11:57
  local) ran while something outside the run wrote 33-314 MB/s to disk
  (sar -b: 64,000-614,000 blocks/s per 2-minute sample, against
  4,000-28,000 in rounds 2-3), with 1.4-32% iowait against under 1%. CPU
  use was not higher in round 1 (18-83% user) than in rounds 2-3
  (75-83%). The
  writer was not identified (sar keeps no per-process record); at 12:56 a
  dart test run from another session's worktree was writing 50 MB/s.
  The tuning run's lktp3 and lktq3 (11:16-11:28) fall in the same period:
  Bob's encoder was CPU-limited in 35 and 95 samples; lkts3 (11:21, 58.53)
  was not, so the busy laptop does not explain lkts3. Round 1 is a lab
  fault, not a link result.
- Round 4 (lkoc4/lklc4, 18:12-18:30 UTC), the first rerun, waited for a
  quiet disk only. Another session's speech-model benchmarks started
  around then, CPU use was 90-94%, and every encoder in all four calls
  was CPU-limited again (94-153 samples per phone). Alice frozen: ours
  4.17 (U0) and 4.29 (U1); LiveKit 2.22 and 2.01, but LiveKit's start
  freeze on the recording was 3.7-4.3 s although its guard held video to
  11.4-11.6 s, as in rounds 2-3: the hold leaked in both (8 and 9 s decoded while
  held, view_hold_check.txt). Round 4 is a lab fault
  too ([lkocamp4.md](../e5/results/lkocamp4.md),
  [lklcamp4.md](../e5/results/lklcamp4.md),
  [camp_check_round4.txt](camp_check_round4.txt)).
- Round 5 (lkoc5/lklc5, 23:07-23:24 UTC), after the hold fix, waited for
  a quiet disk and CPU ([wait_quiet.sh](wait_quiet.sh)); no encoder was
  CPU-limited and LiveKit's hold held. Alice frozen: ours 4.05 (U0), 4.12
  (U1); LiveKit 3.93, 3.91. Voice 121 and 99 ms ours, 118 and 122
  LiveKit; 16 of 17 clicks in all four. Picture while decoding: LiveKit
  1280 px in 167 of 168 samples; ours 1280 px in 113 and 79 of 169 (the
  rest 320-960; 960-1280 in 141 and 133). Median frames/s: ours 27, 27;
  LiveKit 27, 22 ([camp_check_round5.txt](camp_check_round5.txt)). Close
  to rounds 2-3 (ours 960-1280 in 135-143 of 169, 24-25 frames/s).
- lab/e5/table.py now marks any call whose encoders were CPU-limited as a
  lab fault. [cpu_limited_sweep.txt](cpu_limited_sweep.txt) checks all
  1,106 call directories (refreshed 2026-12-10): 45 have CPU-limited
  samples. Besides the camp and tuning calls above (lkts5-7 and lktp4-7
  among the reruns below) and the hold proof calls lkh1-10 (11 of 12): lkl7, lkl8 and lkl10 (superseded LiveKit runs),
  e5r3 P5 (one call), and E2-era runs calls9, calls10, calls12, calls17,
  calls18, calls18c. None of lko15-17, lkl15-17 or the rerun after the hold fix (lko/lkl18-20, lktq4-6, lkoc5/lklc5), the results in use. Two further facts in the data: (a) in
  round 1 the rate reaching Alice in both LiveKit calls fell to 450-575
  kbit/s at 60-80 s, and in U1 also at 110-160 s, but U0 had no freeze
  of 1 s or more at 60-80 s, so a dip does not by itself mean a freeze;
  (b) Alice's download queue peaked at 335,243 bytes in ours U0 round 1,
  against 27,765-45,298 in the other 11 calls (g2c-alice_qdisc_in.log).
- Picture while frames decoded: in rounds 2-3, LiveKit 1280 px for 167
  of 168 decoding samples; ours 960-1280 px for 135-143 of 169. In round
  1, LiveKit was 1280 px for only 19 of 164 (U0, mostly 960) and 25 of
  136 (U1). Median
  frame rate: ours 24-25, LiveKit 19-25.
- Connect times (ours 1.2-2.6 s, LiveKit 0.44-0.48 s) are each app's
  call start to its `connected` event. Not the same step: ours logs it
  when its peer connection reaches Connected after Bob answers
  (app/lib/src/lab_call.dart line 470); LiveKit's when Bob's sound track
  is subscribed in a room Bob is already in (lab/livekit/app/lib/main.dart
  line 304). So they are not compared. Whether LiveKit's subscription
  comes before its media path is up: not checked.
- No WhatsApp number exists for this link.

## Tuning LiveKit on P3 (lkts, lktp, lktq 1-3)

**This tuning run is void where the hold leaked** (see "Hold fixed,
rerun"): all three Q calls (so Q's pass below is void; rerun as lktq4-6,
Q fails P3), lkts2 (18 s decoded while held, so its "video kept on"
below is the leak), lktp2 (4 s) and lktp3 (51 s: the video that "kept
arriving after Alice's guard had asked" below is the leak).

**S and P rerun with the fix** ([run_tuning_after_fix.sh](run_tuning_after_fix.sh)):

- lkts4-6/lktp4-6 (2026-12-10 04:46-05:15 UTC, laptop checked quiet at
  the start only): encoders CPU-limited in 5 of 6 calls, so a lab fault
  ([lkts456.md](../e5/results/lkts456.md),
  [lktp456.md](../e5/results/lktp456.md)). view_hold_check flags lkts4
  (3 s) and lktp5 (1 s). In lkts4, 1 s (3 frames) was at the start: Bob's
  video went active 1.5 s after connect although the 200 ms resend was
  running; the server logged at info only, so why is not seen. Its other
  2 s, and lktp5's 1 s, came 3-9 s after a guard stop mid-call, while
  video already queued on her link still arrived (as below).
- lkts7-9/lktp7-9 (05:19-06:16 UTC; quiet checked before every call,
  server at debug): encoders CPU-limited in lkts7 and lktp7 (149 and 147
  samples) though the check passed before each; none in the other 4.
  Alice frozen s/min: S 58.20, 57.89, 58.26 (connected window); P 57.53,
  58.51, 59.53; WhatsApp same length 7.02: both fail 0 of 3, also in
  the 4 calls without a CPU limit. Voice 477-527 ms, 15 of 17 clicks in
  every call ([lkts789.md](../e5/results/lkts789.md),
  [lktp789.md](../e5/results/lktp789.md)). No start leak in any of the 6.
- view_hold_check flags lkts7 (1 s), lkts8 (2 s) and lktp7 (2 s), all
  after a guard stop mid-call. [stop_drain_check.txt](stop_drain_check.txt)
  ([stop_drain_check.py](stop_drain_check.py); payload types from each
  call's own SDP) shows, for all 6 stops: the server got Alice's hold
  0.36-0.37 s after the stop and muted its forwarding of Bob's video to her
  at 0.46-0.47 s ("setting forwarder mute"); the last of Bob's video
  packets entered her link at 0.34-0.46 s. In lkts7 and lkts8 resends of
  earlier video packets (RTX) went on to 2.57 and 1.86 s, answering her
  requests for lost packets. Video already in her shaped link kept
  reaching her phone until 1.6-7.7 s after the stop (in lktp7-9, 6.9-7.7
  s: those packets had entered the link before the stop and sat up to
  about 8 s in its queue), and frames decoded until about 4 s after (stats
  are 1 s apart) in the three flagged calls. So these are video sent
  before the hold took effect, not a hold the server ignored;
  view_hold_check's 3 s allowance after a stop is shorter than that queue.
  Her incoming queue is limited to 1,000 packets: it peaked at 996 and 956
  packets in lktp8 and lktp9 and dropped 1,404 and 945 packets over the
  call, against 102-124 in lkts7-9 (about the 1% loss set); no frame
  decoded after the stop in lktp8, lktp9 or lkts9.

Grey's go 2026-12-09. Three arms, each ONE change from the rerun's LiveKit
arm (lkl15-17), three calls each on P3-blocked, the arms alternating call by
call ([run_tuning.sh](run_tuning.sh), 15:52-16:29 UTC, one image build on
the first call). The app also gained a stream-state log line (logging
only; its effect not measured), and the baseline ran about 7 hours earlier
(07:52-09:10 UTC), outside this alternation. Tables: [lkts.md](../e5/results/lkts.md),
[lktp.md](../e5/results/lktp.md), [lktq.md](../e5/results/lktq.md).
Settings acted, per call ([tuning_check.txt](tuning_check.txt)):

- **S**, server `rtc.congestion_control.use_send_side_bwe: true`: in each
  call's livekit.yaml, and the server logged "using send side BWE" twice
  per call (one per phone).
- **P**, server `allow_pause: true`: in each call's livekit.yaml
  (livekit-server parses its config strictly; a misspelt key stopped it in
  a check run). The server sent no `paused` stream state in any P call, so
  the setting never visibly acted.
- **Q**, Alice's app asks LOW of Bob's video for the whole call
  (`setVideoQuality`): logged once per call.

| Measure (P3) | LiveKit lkl15-17 | S | P | Q | Ours lko15-17 |
|---|---|---|---|---|---|
| Alice frozen s/min, per call | 58.97, 58.91, 59.28 | 10.96, 9.32, 58.53 | 57.29, 59.04, 47.47 | **4.82, 4.14, 4.63** | 6.01, 5.65, 5.78 |
| WhatsApp same length | 7.03 | 7.02-7.03 | 7.02-7.03 | 6.97-7.03 | 6.98 |
| Verdict | fail 0/3 | fail (2 of 3 under 11, none under 7.03) | fail 0/3 | **pass 3/3** | pass 3/3 |
| Bob frozen s/min (median) | 58.69 | 57.52 | 59.74 | 10.83 | 5.94 |
| Voice ms (median) | 413 | 513 | 465 (one call 7,192) | 419 | 449 |
| Clicks heard of 17 | 15, 14, 14 | 15, 15, 15 | 14, 15, 15 | 16, 15, 15 | 15, 15, 15 |
| Busiest 10 s arriving at Alice, kbit/s | 2,267-2,731 | 664-692 | 1,418-2,714 | 242-243 | 961-975 |
| Picture Alice got while frames were decoded: width px, frames/s (median) | 1280, 11-15, in only 2-3 s per call | 640, 19 (lkts1-2) | 640 (lktp3; 480-1280; frames in 50 of 173 s), 15 | **320 (lktq3 240), 15** | 480-960, 27-28 |

What it shows:

- (Void: leaked.) **Q passes P3**, and was the only arm to. Bob's picture reached Alice
  at 240-320 px wide and 15 frames/s; ours at 480-960 px and 27-28 frames/s.
  Nothing overfilled her link: 130-164 kbit/s in the first 10 s and
  216-243 after, against the baseline's busiest 10 s of 2.27-2.73 Mbit/s.
  The frozen-picture detector does see freezes in a picture this small: a
  10 s held frame planted in lktq1's recording was found as 10.0 s
  ([freeze_plant_check.txt](freeze_plant_check.txt)). Her
  guards turned video on at 13.2-13.4 s and never off. Her own video then
  went out at 715-966 kbit/s, so Bob's frozen time fell too (10.83).
  The cap was LOW for the whole call: a cap that rises later was not tried.
- **S cut the busiest 10 s to about a quarter** (664-692 against
  2,267-2,731 kbit/s); in lkts1-2 that rate then kept arriving all call. It kept Bob's video on
  for Alice in 2 of 3 calls (lkts1, lkts2, at 640 px, 19 frames/s, about
  546-630 kbit/s arriving), but still over WhatsApp's 7.03. In lkts3 her
  guard stopped it at 22.2 s.
- **P changed nothing measurable**: no pause was ever sent. In lktp3 Bob's
  video kept arriving after Alice's guard had asked at 9.2 s not to receive
  it: about 470 kbit/s of video from 20 to 50 s (decoded at 640 px from 24
  to 59 s, hence lktp3's 47.47), then 1.2-1.7 Mbit/s from about 60 s on
  (100-160 s: video 1,080 kbit/s plus its resends 357). Why it still came:
  not measured. lktp2 had
  the only reconnect (3 log lines).
- Not tried: S and Q together, and a cap of MEDIUM.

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
