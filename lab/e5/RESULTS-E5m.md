# E5 matched: our calls in Gate 1's arrangement (2026-11-28)

The corrected plan of `REVIEW-2026-11-25.md` section 5, run on Grey's go.
Script `e5m_run.sh`; table `results/e5m.md` (`table.py --name=e5m`); raw
files `lab/gate2/results/e5mv1-3` (sound-only) and `e5mp1-3` (video).

## Arrangement

App's shipped defaults (20 ms sound packets, video pause on, no video floor,
no field trial). Only Alice's link shaped, both ways. Bob's clicks timed at
Alice's speaker (consultant to field phone, Gate 1's clap direction), with
ITU-T P.501 speech into Alice's microphone throughout. Video calls: both
phones send a moving pattern (Bob's hue-turned), each sent as its own window;
the app's half of Alice's screen is recorded, so her recording is Bob's
picture as it arrived. Frozen window: Alice placing the call to Alice's
hang-up, as WhatsApp's numbers were recomputed; the connected window is
reported beside it. Three passes; 3-minute calls; 24 calls.

## Instrument checks (before the run)

| Check | Result |
|---|---|
| Voice: 500 ms one way on Alice's link (`plus500`) against none | 572 ms against 59 ms: +513 (`e5m-check-voice`) |
| Video: stills | Alice's recorded half shows Bob's hue-turned pattern; each whole screen shows app left, own pattern right (`e5m-check-video*/none/*_whole_screen.png`) |
| Video: unshaped link, two-way | 3 of 4 calls froze only during the 12-16 s before video starts (the guard holds video at first); 1 call (the first, `e5m-check-video`) also froze mid-call, 35 s/min, every frame decoded; cause unmeasured. Each phone's own pattern is now recorded as a control: 0.0 frozen in all 18 run video calls |
| Window capture | libwebrtc lists only windows marked WM_STATE normal; the lab has no window manager, so calls.py sets it (`e5m-check-video-nowindows`: 0 windows) |

## Results (relayed rows judged, direct reported)

| | WhatsApp (one call each) | Ours, relayed, 3 calls | Median | Verdict |
|---|---|---|---|---|
| P1 frozen | 11.68 | 60, 60, 60 | 60 | Gate 5 policy: met. Video never started; Alice's screen says "Their video is off: weak connection. Sound continues." (stills), voice heard |
| P2 frozen | 4.14 | 7.28, 6.45, 7.59 | 7.28 | fail (connected window: 6.36, 5.47, 6.80) |
| P3 frozen | 5.61 | 5.75, 5.83, 5.63 | 5.75 | fail by 0.14 s/min (connected window: 4.06, 3.72, 3.72) |
| P1 voice, sound-only | none | 8,252, 741, 4,493 ms | 4,493 | reported (no WhatsApp number) |

Call length matched to WhatsApp's (P2 268 s, P3 188 s), RESULTS-E5m-length.md:
P2 4.90, 59.97, 5.09; P3 5.73, 5.68, 5.70; both still fail.

Direct rows: P1 sound-only voice 2,813 / 18,488 / 534 ms; P1 video 60 frozen
all three; P2 frozen 6.38 / 6.12 / 7.09; P3 5.81 / 5.75 / 5.60.

The placed window counts the setup and the guard's hold (no picture yet) as
frozen. WhatsApp's recording showed something during its setup (not
measured here); so on P3 the verdict turns on that gap.

## Found on the way

1. The first click (5 s after connect) from Bob was lost in 22 of 24 calls;
   later clicks 38 of 384. In the checks it reached Alice's decoder about
   5,000 times weaker than later clicks (audio energy 1.8e-5 against 0.083)
   while packets flowed. Cause measured 2026-11-29 (RESULTS-first-click.md):
   Bob's echo canceller, while Alice's speech plays at Bob. Corrected
   2026-12-08: that A/B ran on an unshaped direct link only; that the same
   cause acts in these shaped, mostly relayed calls is inferred, not
   measured.
2. P1 voice down Alice's link swings from 0.5 s to 18.5 s between calls of
   one setting; cause unmeasured.
3. The direct-route block was half undone on every `--shape-only alice
   -blocked` call from E5b to E5g: `netem_in` replaced Alice's ingress qdisc
   and its drop filter. Bob's drop held, so those calls were still relayed.
   Fixed (block after shaping, each phone's drop counted: 1 and 1 here).
4. e5mp1's first try left Bob's pattern running between profiles; his app
   found two windows and refused to call (4 of 6 lost, kept as
   `e5mp1-incomplete-20261128213749`). Fixed; pass rerun whole.

**2026-12-04: WhatsApp frozen references changed to 14.14 / 6.13 / 6.93** (P1 / P2 / P3). The 11.68 / 4.14 / 5.61 crop counted WhatsApp's own ringing camera, self-view, timer and buttons as motion before its remote picture came; ours count that time as frozen. Reread like ours: lab/baseline/whatsapp_frozen_remote_only.py, lab/e5/RESULTS-video-start.md (last sections). table.py reads the new numbers; every E5 table was rebuilt. Verdicts above are as judged at the time.
Against them: E5 matched P2 (7.28) still fails; P3 (5.75) passes.

**2026-12-08 correction (fourth independent review).** WhatsApp's P2 hang-up line was written by hand ("hangup_manual_tap", whole seconds) 5 s after the hang-up seen on its recording: end button pressed at 271.89 s, picture gone at 272.24 s, chat screen from about 272.4 s; the old end, 277.09 s, counted the chat screen. Ended at 271.89 s, WhatsApp P2 read like ours is 5.55 s/min (was 6.13); the reference crop 3.64 (was 4.14). P1 (14.14) and P3 (6.93) are unchanged; their hang-up lines come from the driver and match their stills (lab/baseline/whatsapp_frozen_check.py, HANGUP_SEEN). Frozen time is heaviest at a call's start, so a shorter call reads higher: table.py now compares each call with WhatsApp over the same length from its tap, and gives no verdict when our call is longer than WhatsApp's (wa_frozen_same_length; refusal shown on a 300 s P2 call). WhatsApp P2 over 183 s is 7.55 s/min; P3 over 186 s about 7.0. Every E5 table rebuilt by lab/e5/rebuild_tables.sh (results/rebuild_2026-12-08.log).
Same length, E5 matched passes P2: 7.28, 6.45, 7.59 against WhatsApp's 7.55, 7.54, 7.56 (median 7.28
against 7.55; the 7.59 call is over by 0.03). P3: 5.75, 5.83, 5.63 against 7.01, 6.96, 6.99, all three under (range corrected the same day; first written 6.99-7.01).
"P2 still fails" (2026-12-04 line) is withdrawn. The length-matched runs (e5ml) are longer than WhatsApp's
corrected calls (P2 268 s against 263 s, P3 191 s against 188 s), so table.py gives them no verdict; cut to
WhatsApp's length (lab/e5/e5ml_same_length.py, results/e5ml_same_length.txt): P2 5.01, 59.97, 5.19 against
5.55 (median passes, 2 of 3 under); P3 5.83, 5.79, 5.81 against 6.93, all three under.
