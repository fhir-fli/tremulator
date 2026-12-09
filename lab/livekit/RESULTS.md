# LiveKit against ours (2026-12-08)

Plan: docs/LIVEKIT-PLAN.md. Runner: lab/livekit/run.sh. Tables:
lab/e5/results/lko.md (ours), lab/e5/results/lkl.md (LiveKit as run),
lab/e5/results/lkl3fix.md (LiveKit with lkl3's P2 call replaced by lkl3r,
below). Arrangement e5def's: 3-minute calls, Alice's link shaped, P1-P3
`-blocked`, Bob clicks, Alice talks, both cameras, split screen. Three
passes per arm, alternating O L / L O / O L.

Arm O: our app on its shipped defaults (the two probing field trials, as
e5def; same opus-asked line). Arm L: the LiveKit lab app
(lab/livekit/app, livekit_client 2.15.0, adaptive stream and dynacast on,
camera options the SDK's defaults) through livekit-server 1.13.11 running
in the relay's container, with LiveKit's end-to-end encryption on
(shared key). No LiveKit setting was tuned.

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
encryption on, no key, 0 of 17 (lkchk-p2-nokey, results_check_p2.jsonl).
The one encryption error seen in the comparison (lkl1 P2-blocked, Alice's
app: "Unable to FrameCryptorFactory::createFrameCryptorForRtpSender",
during a reconnect) did not recur in that check, so what happens to her
media after it is NOT tested.

## Results (medians; per call in brackets)

| Profile | Measure | Ours | LiveKit |
|---|---|---|---|
| P1-blocked (50 kbit/s) | clicks heard | 46/51 | 0/50 |
| | voice delay ms | 3,039 | none heard |
| | connect ms | 10,173 | 18,002 |
| | Bob's picture frozen s/min | 60.0 (never shown) | 59.5 |
| P2-blocked (300 kbit/s) | clicks heard | 50/51 | 15/51 |
| | voice delay ms | 307 | 23,155 |
| | connect ms | 2,986 | 7,348 |
| | frozen s/min | 44.1 [60.0, 44.1, 9.8] | 54.9 [58.5, 52.5, 54.9] |
| P3-blocked (1 Mbit/s, 700 ms) | clicks heard | 47/51 | 47/51 |
| | voice delay ms | 591 | 663 |
| | connect ms | 5,925 | 8,073 |
| | frozen s/min | 8.6 [5.5, 18.4, 8.6] | 28.0 [15.3, 28.0, 29.1] |

WhatsApp over the same lengths: P2 7.55, P3 7.0 s/min. Several LiveKit
calls ran longer than WhatsApp's longest (P2 274 s, P3 189 s), so the
table has no WhatsApp number for them.

By the plan's rule (LiveKit at or under ours on P2/P3 frozen time, voice
no worse) LiveKit fails on every profile. On P1 and P2 Alice's connection
to the server was dropped and rebuilt again and again: 11-22 reconnects
or resumes per call on Alice's side; Bob's unshaped side none while the
call ran (lkl3 P1's Bob 8, all after Alice had left). Alice's publish
timed out on P1 in 2 of 3 calls: video in lkl1, audio and video in lkl3. Whether
LiveKit's own settings (ping timeouts, simulcast, resolution) would
change that is unmeasured.

## Our own P2 is worse than e5def's

Same settings logged, but P2 frozen [60.0, 44.1, 9.8] against e5def's
[6.5, 4.9, 4.8] (2026-12-03). lko1 P2 is the known stuck-video defect
(lab/e5/RESULTS-stuck-video.md): Bob sent 0 video frames for the whole
call (vr_stalls.py, lab/livekit/stalls_ours.jsonl). lko2 P2: Bob sent
3,758 frames yet Alice's picture was frozen 44 s/min; cause unknown,
not investigated here. So "defaults pass P2" (e5def) did not hold in
this run.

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
