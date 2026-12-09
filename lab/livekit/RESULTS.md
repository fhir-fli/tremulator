# LiveKit against ours (2026-12-08)

**Result: LiveKit fails. Our call layer stays (docs/DECISIONS.md D19).**

Plan: docs/LIVEKIT-PLAN.md. Runner: lab/livekit/run.sh. Tables of record:
lab/e5/results/lko2nd.md (ours) and lab/e5/results/lkl2nd.md (LiveKit),
calls lko4-6 and lkl4-6, run 2026-12-08 21:35 to 23:00 (log
lab/livekit/run2.log). Arrangement e5def's: 3-minute calls, Alice's link
shaped, P1-P3 `-blocked`, Bob clicks, Alice talks, both cameras, split
screen. Three calls per arm per profile, the arms alternating call by
call (the first arm swaps on every call). All 18 calls ran; no app was
left running after any call (`apps_left_running` empty in all 18).

Arm O: our app on its shipped defaults (the two probing field trials, as
e5def). Arm L: the LiveKit lab app (lab/livekit/app, livekit_client
2.15.0, adaptive stream and dynacast on, camera options the SDK's
defaults) through livekit-server 1.13.11 running in the relay's
container, with LiveKit's end-to-end encryption on (shared key). No
LiveKit setting was tuned.

## Results (medians; per call in brackets)

| Profile | Measure | Ours | LiveKit |
|---|---|---|---|
| P1-blocked (50 kbit/s) | clicks heard | 45/51 | 0/48 |
| | voice delay ms | 4,049 [2,958, 4,049, 6,717] | none heard |
| | connect ms | 12,423 | 5,521 |
| | Bob's picture frozen s/min | 60.0 | 59.9 |
| P2-blocked (300 kbit/s) | clicks heard | 49/51 | 14/51 |
| | voice delay ms | 291 [323, 291, 285] | 21,151 [24,503, 20,377, 21,151] |
| | connect ms | 3,177 | 1,818 |
| | frozen s/min | 4.78 [4.78, 4.88, 4.71] | 54.1 [55.74, 53.64, 54.1] |
| P3-blocked (1 Mbit/s, 700 ms) | clicks heard | 48/51 | 44/51 |
| | voice delay ms | 535 [597, 535, 512] | 1,720 [1,720, 5,431, 659] |
| | connect ms | 6,487 | 5,238 |
| | frozen s/min | 5.87 [5.7, 5.87, 6.04] | 27.55 [13.29, 43.15, 27.55] |

WhatsApp over the same lengths: P2 7.54 (ours), 7.51 (LiveKit); P3 6.98
(ours), 7.01 and 7.02 (LiveKit). One LiveKit P3 call (lkl5, 188.37 s)
ran longer than WhatsApp's 187.85 s, so it has no WhatsApp number; the
table therefore prints "not comparable" for LiveKit P3, but both of its
comparable calls (13.29, 27.55) are over WhatsApp's 7.0.

By the plan's rule (at or under ours and WhatsApp on P2/P3 frozen time,
voice no worse) LiveKit fails P2 and P3; ours passes both against
WhatsApp (3 of 3 calls each). On P1 neither shows Bob's picture; P1 is
judged by Gate 5's still-picture policy, not here. LiveKit connects
sooner on every profile.

Connect time is not the same event in the two apps. Ours: the WebRTC
connection reaches "connected" (packages/tremulator_calls calls.dart,
`_onState`). LiveKit: the later of Bob's sound track being subscribed at Alice and
`room.connect` returning, because the log callback is attached only
after `room.connect` (lab/livekit/app/lib/main.dart). On Alice that log
came 0.5-2.2 s after her `remote-media` audio event (P1 1.8-2.2 s, P2
0.5-0.8 s, P3 2.2 s), so LiveKit's connect times are overstated by that
much; LiveKit connects sooner either way.

## What went wrong in LiveKit's calls (alice.jsonl, bob.jsonl, qdisc logs)

- P1, all 3 calls: Alice's publishing failed (lkl4 video; lkl5 and lkl6
  both microphone and video), her app still listing both as published
  in its `joined` event. She went into reconnecting 9-10 times. Bob's
  60 s caller-gone timer ended his side first, and LiveKit later gave up
  on Alice by itself (DisconnectReason.reconnectAttemptsExceeded) 50, 36
  and 63 s after that. Alice heard no click in any.
- P2, all 3 calls: 17-20 reconnect attempts and 9-13 resumes on Alice's
  side; one video publish failure (lkl5); the server log for lkl4 also
  records a "publish time out" for Alice that her app did not log.
- P3: lkl5 had 2 reconnect attempts, 2 resumes and 1 reconnect.
- The queue in front of Alice's shaped link (netem, limit 1000 packets)
  was full, 1000 packets, in all 6 LiveKit P1/P2 calls and in lkl5 P3.
  At its fullest on P2 it held 1,077,798, 1,085,377 and 1,059,715 bytes
  (lkl4, 5, 6): 28.3-28.9 s of data at 300 kbit/s, against P2 voice
  delays of 20.4-24.5 s. The queue is consistent with the delay; that it
  causes it is an inference, not tested. Ours
  never filled it (peaks below).
- Bob, unshaped, had no reconnects in any LiveKit call.
- Lab-app defects found in review, not fixed, not affecting the
  deciding numbers (frozen time and voice are measured from the screen
  and sound recordings, not the app's logs): Alice's stats stopped for
  good at her first reconnect in all 6 P1/P2 calls (a stale receiver
  throws and one try/catch drops every report), so there is no LiveKit
  frames-sent or stuck-video check; Bob's caller-gone timer is not
  cancelled when Alice rejoins (lkl4 P2: Bob ended 83 s before Alice
  hung up); Alice's hang-up message timed out in every P1/P2 call, so
  Bob always ended on caller-gone there.
- Whether LiveKit's own settings (simulcast layers, resolution, ping
  timeouts) would change any of this is unmeasured.

Queue peaks, Alice inbound, packets: LiveKit P1 1000/1000/1000, P2
1000/1000/1000, P3 497 (lkl4), 1000 (lkl5), 804 (lkl6). Ours P1 294,
495, 536; P2 20, 27, 18; P3 92, 99, 86.

## How fast each server sends to Alice (lab/livekit/rate_at_alice.py)

UDP arriving at Alice's network card, before her link shaper (her eth0
capture), kbit/s (IP+UDP bytes) over the first three 10 s windows,
counted from the first UDP packet (about 12 s after the capture starts)
(lab/livekit/rate_at_alice.txt):

| Call | P2 (link 300) | P3 (link 1,000) |
|---|---|---|
| LiveKit 4 / 5 / 6 | 1324 1316 198 / 1705 1314 238 / 1396 233 315 | 1136 616 739 / 1271 510 527 / 1327 767 771 |
| Ours 4 / 5 / 6 | 57 115 225 / 60 119 247 / 59 182 248 | 45 200 724 / 47 363 811 / 47 369 793 |

LiveKit's server opens at 4-6 times Alice's P2 link and above her P3
link in every call; ours starts low and climbs to just under the link.
On P2 the opening burst (1.6-1.9 Mbit/s each second) ran from 13 to
27 s after the capture started in lkl5, overlapping Alice's first
reconnect attempt at 19.7 s; in lkl6 it ran 13-20 s, before her first
attempt at 27.3 s. The later bursts start at full reconnects: lkl5's
1,341 window opens at 03:19:46.3Z, "reconnected" 03:19:46.13Z; lkl6's
1,221 window at 03:44:09.9Z, "reconnecting" 03:44:10.35Z. That the burst
fills the queue and the full queue then breaks her connection to the
server is consistent with these timings but not tested. The server ran
with no congestion-control settings of its own (livekit.yaml), so its
defaults; its binary has settings for this (congestion_control,
use_send_side_bwe, probe_mode, allow_pause, min_channel_capacity) that
were not tried.

## The first set (lko1-3, lkl1-3, lkl3r): superseded

Run earlier on 2026-12-08, tables lab/e5/results/lko.md, lkl.md,
lkl3fix.md. Superseded because: the LiveKit app logged "connected" only
after its own publishing finished (connect times, click timing and the
stats timer were skewed); its hang-up waited on a reliable message that
blocked during reconnects (lkl2 P2 ran to 274.5 s); the callee never
waited on its caller-gone timer; the arms alternated per pass, not per
call; lko1 ran before the paplay fix (aa8380c7); lkl1 was rerun after
the app fix; lkl3 P2 was spoiled by a stale Bob and replaced by lkl3r,
run alone afterwards, which itself had a video publish failure. All
fixed in 8118171a before the second set. Its direction was the same:
LiveKit P2 frozen 54.9, voice 23,155 ms, clicks 15/51.

## Our own P2 in the first set

First set: ours P2 frozen [60.0, 44.1, 9.8] against e5def's [6.5, 4.9,
4.8] (2026-12-03). lko1 P2 was the known stuck-video defect
(lab/e5/RESULTS-stuck-video.md): Bob sent 0 frames
(lab/livekit/stalls_ours.jsonl). lko2 P2: Bob sent 3,758 frames yet
Alice's picture was frozen 44 s/min; cause unknown, not investigated.
Second set: [4.78, 4.88, 4.71], Bob sent 3,565, 4,013 and 4,043 frames,
none stuck (lab/livekit/stalls_ours_2nd.jsonl). Other notes on our
second set: lko6 P2 Alice held her video for 4 s, and Bob's frozen view
of her there was 7.78, the only Bob figure over WhatsApp's 7.54; in lko4
and lko6 P1 the first hang-up send failed ("No route to host") and the
retry succeeded. So the e5def result
held in 3 of 3 here, and the stuck-video defect is still open (1 of 6
P2 calls today).

## Deviations from the plan

- Step 2's plaintext scan of the server capture was not done
  (fingerprint_scan_blind true for LiveKit); the eavesdropper test
  stands in for it.
- The encryption check's 2 s rule was written after the first no-key
  run, which had one pairing at 4.5 s; that run's files were overwritten
  by check_run.sh.
- No P2 check was run with the key, and the P2 no-key check did not test
  Alice's media after a reconnect.

## Encryption check (lab/livekit/check_run.sh, results_check.jsonl)

Unshaped 60 s calls, an eavesdropper joining on the server's own container.
Rule written before the key and no-encryption runs: a click counts as heard
only when paired at under 2 s.

| Run | Eavesdropper heard |
|---|---|
| encryption on, no key | 0 of 5 |
| encryption on, with key | 5 of 5 |
| encryption off | 5 of 5 |

On P2-blocked with Alice reconnecting (9 full reconnects, 3 resumes):
encryption on, no key, 0 of 17 under the 2 s rule; the voice-delay
script paired 1 of 17, at 16,248 ms (lkchk-p2-nokey,
results_check_p2.jsonl).

The eavesdropper did receive the encrypted media: 6,459 and 7,177 video
packets with only 21 and 12 frames decoded, and 84% and 82% of its two
audio tracks concealed.
The one encryption error seen in the comparison (lkl1 P2-blocked, Alice's
app: "Unable to FrameCryptorFactory::createFrameCryptorForRtpSender",
during a reconnect) did not recur in that check, so what happens to her
media after it is NOT tested.

## Defects found and fixed on the way (all in the lab, not in either app)

- Built on the laptop the LiveKit plugin needed glibc 2.43; the phones
  are Ubuntu 24.04. Now built in 24.04 (build_app.sh, guarded).
- The SDK will not connect on Linux without NetworkManager on the system
  bus: nm_stub answers for it (lk_phone.sh).
- My lab app ended a call on any leave and on a failed publish (first
  lkl1, kept as results/lkl1-before-app-fix-2026-12-08.jsonl). Fixed
  aa8380c7.
- A click track from a call that ended early played on into the next
  call: calls.py now stops paplay after each call.
- lkl3 P1-blocked's Bob (LiveKit) was still running 13 min later, joined
  P2's server as "bob", and the server closed the new Bob as a duplicate:
  lkl3 P2 never connected. calls.py now stops any app still running and
  records it (`apps_left_running`). That call was rerun alone as lkl3r,
  after the three passes, not in the alternation. Why that Bob's 60 s
  caller-gone timer did not end it is unknown.
