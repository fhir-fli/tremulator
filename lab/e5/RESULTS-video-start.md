# Why the video pauses at its start on P2, and one change that shortens it (2026-11-30)

Follows RESULTS-video-stall.md (libwebrtc pauses the video within 0.8 s
of starting it in 22 of 24 calls; Bob's pauses 0.7-18.9 s, median 5.9).
All calls are `video_stall.sh`'s: E5 matched's P2-blocked, 60 s, both
phones sending, libwebrtc's log at info. Baseline is vs1-24. Pauses are
read by `video_stall_pauses.py` (it reproduces the committed
`video_stall_pauses.jsonl` summary: 22 of 24, 0.7-18.9, median 5.9; its
times sit 0.0-0.1 s from the earlier hand reading). Arms are compared by
`video_start_arms.py` (`video_start_arms.txt`) and
`video_start_perm.py` (`video_start_perm.txt`).

## A new instrument: the queue on Alice's link

Alice's eth0 capture holds packets she received BEFORE her own incoming
shaper: in vs1 it held all 3,194 of Bob's sound packets that Bob's capture
sent, on a link set to lose 2%. So calls.py now also captures Alice's ifb0
(`g2c-alice_media_in.pcap`), whose tap sees each packet as it leaves the
shaper. `rtp_pcap.py` reads the RTP headers (sent in the clear under SRTP);
`queue_delay.py` matches Bob's sent packets to Alice's shaped ones.
Checked in vq1 before use: Bob's sound in the 10 s before video took
103.1-103.5 ms (median 103.5; the shaper adds 100 ms one way), and 9 of 475
were lost (1.9%, set to 2%).

## What happens when video starts

vq1 (baseline settings, `queue_delay_vq1.txt`): in the 0.3 s around the
first video packet Bob sent 5.6 kB of probe padding and 6.2 kB of video
into the 300 kbit/s link; the packets' time through the shaper rose from
103 ms to 244 ms. libwebrtc's three probes all ran then: its two first
probes (900 and 1,800 kbit/s), created at connect, wait for a packet of 200
bytes or more (bitrate_prober.cc, branch-heads/7871, lines 88-92), which
sound never sends, so they fire with the first video packet; and a third
probe at 606 kbit/s for the video being added. Its estimate went from
263,667 to 67,737 bit/s 14 ms after the second probe's result, and the video
was paused 8 ms later.

The paused estimate is close to the sound alone: Bob sends about 33 kbit/s
of sound before video starts (app stats, the second before the pause:
30-34 kbit/s in 20 of Bob's 22 pauses, 63 and 85 in the other two), and libwebrtc's delay-based back-off is 0.85 x the measured rate
minus 5 kbit/s, floored at the configured minimum (aimd_rate_control.cc,
branch-heads/7871, lines 285-293; our log: "back off factor 0.85"). In 11
of Bob's 22 pauses the estimate was exactly the floor, 54,400; the others
were 1.05-1.7 x the floor (`video_stall_backoff.jsonl`). That the back-off
used a rate measured mostly on sound is read from the source and fits these
numbers; libwebrtc's own throughput figure is not in its info log, so it is
not measured.

## Arms (one change each, against vs1-24)

| Arm (field trial) | Calls | Bob paused at start | Bob's pause, median s | Frozen on Alice's screen, connected window, median s | Placed window, median s |
|---|---|---|---|---|---|
| Baseline | 24 | 22 | 5.9 | 15.63 | 28.76 |
| Loss-based estimator v2 off (`WebRTC-Bwe-LossBasedBweV2/Enabled:false/`) | 4 | 4 | 3 of 4 never resumed | 59.70 | 71.71 |
| First probes at connect (`WebRTC-Bwe-ProbingBehavior/min_packet_size:0/`) | 12 | 8 | 2.3 (incl. unpaused as 0) | 12.23 | 25.34 |
| No probe for added video (`WebRTC-Bwe-ProbingConfiguration/probe_max_allocation:false/`) | 12 | 12 | 4.1 | 14.73 | 26.21 |
| Both: no probe at video start | 12 | 8 | 0.85 (incl. unpaused as 0) | 11.35 | 22.84 |

Pause medians in the table count an unpaused call as 0 (video_start_arms.py),
except the baseline's 5.9, which is over the 22 paused calls; with unpaused
calls as 0 the baseline's is also 5.9 (`video_start_arms.txt`).

Against the baseline (one-sided permutation test of means, 20,000
shuffles): both-probes-off lowered connected frozen by 3.16 s (p 0.010),
placed frozen by 4.04 s (p 0.004), Bob's pause by 2.98 s (p 0.013). First
probes at connect alone: 2.39 s (p 0.040), 2.75 s (p 0.034), 1.82 s (p
0.095). No added-video probe alone: 1.31 s (p 0.18), 1.89 s (p 0.10), 1.10 s
(p 0.22).

The loss-based arm was stopped after 4 calls: video paused at start in all
8 phone-sides and never came back in 7, so the loss-based estimator v2 is
what lets the estimate climb back on this 2%-loss link, not what lowers it.

With no probe at video start the video still paused in 8 of 12 calls. In
vnp1 the first 0.5 s of video alone (13.6 kB) raised the time through the
shaper from 103 to 160 ms, and the estimate fell to 60,561: so video's own
start is enough to trip the back-off; the probes make the pauses longer.

## In E5 matched's arrangement (e5_noprobe_run.sh, table results/e5np.md)

Both probe changes, relayed video rows, three passes, 3-minute calls,
placed window (judged), against E5 matched (RESULTS-E5m.md) and WhatsApp:

| Profile | E5 matched | No probe at video start | WhatsApp | Verdict |
|---|---|---|---|---|
| P1 frozen | 60, 60, 60 | 59.91, 60, 60 | 11.68 | Gate 5 policy: met (e5np2 still: "Their video is off: weak connection. Sound continues."; clicks heard 11, 14, 14 of 17) |
| P2 frozen | 7.28, 6.45, 7.59 | 5.36, 4.89, 5.06 | 4.14 | fail, 2.2 s/min better (connected window 4.38, 4.06, 4.23) |
| P3 frozen | 5.75, 5.83, 5.63 | 5.94, 5.95, 5.92 | 5.61 | fail, 0.19 s/min worse (connected window 4.23, 4.03, 4.04) |

P3 got worse in all three passes; see the next section.

## Why P3 looked worse (2026-12-03, p3_noprobe_check.py, p3_noprobe_check.txt)

It is not shown to be the change. In all six P3-blocked calls (e5mp1-3,
e5np1-3) almost all of the frozen time is one freeze: from placing the call
until Bob's picture first reaches Alice's screen. That picture comes 0.05-0.15
s after Bob's guard turns his video on, and the guard turned it on either 11.05
or 12.05 s after connect, never between: E5 matched 12, 11, 11; no probe 11,
12, 12. The round trip before it was 0.70-0.73 s every second in all six (no
weak sample), so nothing on the link held it back. The guard starts video at
the first 1 s tick at least 10.000 s after its first quiet sample; in all six,
the video came at 11 s when Bob's stats tick before it was logged at 11.03 s
(late) and at 12 s when it was logged at 11.01 s. So which second the picture
comes in is set by timer jitter at the 10 s boundary, a coin toss per call;
the guard's own sample times are not logged, so this is read from the stats
timer, which runs on the same 1 s period.

The rest is e5np1: three mid-call freezes of 0.50-0.56 s on the recording
(1.6 s). Alice's own receiver counted mid-call freezes in E5 matched too (2-3
per call, 1.1-1.6 s, none seen by the recording) and fewer in no-probe's other
two calls (1 and 0). The recording's freeze detector needs 0.5 s
(freezedetect d=0.5) and these freezes are 0.53-0.62 s, so whether one is
counted is near chance. Loss was alike (161-196 video packets lost per call).

Placed-window frozen per call: E5 matched 17.49, 17.79, 18.17 s; no probe
18.37, 18.40, 18.50 s. Remove one second for each 12 s start and e5np1's mid-call
freezes and the arms overlap. Not measured: a run large enough to settle a
0.2 s/min difference. One difference that is real but not judged: Bob's picture
ended larger with no probe (960, 640, 960 wide vs 480 in all three E5 matched
calls), since the estimate is no longer cut at video start.

## Not measured

What
the probes being earlier costs elsewhere (they now run on sound at
connect, while the guard holds video). One verbose-log call (vsv1) never
connected; whether verbose logging caused that is unmeasured, and verbose
was dropped. Real phones.

## Made the default (2026-12-03, Grey "yes")

Both trials are now `defaultFieldTrials` in
`packages/tremulator_calls/lib/src/field_trials.dart`, given to the plugin by
`initializeWebRtc()`; the lab app uses it, and `--no-default-field-trials`
(lab_call.dart, calls.py) leaves them out for comparison. The vendored
plugin now passes `fieldTrials` on Android too (TREMULATOR-PATCH.md); iOS
and macOS ignore it; a browser uses its own libwebrtc. Checked:
`default_trials_check.py` (`default_trials_check.txt`) reads one lab call
each way, made with no trial flag (`default_trials_run.log`): vdef1, both
phones applied the two trials, the first probes were created Active at
connect and no probe of ~607 kbit/s came with the video; vnodef1, the first
probes Inactive and a 606,766 / 606,788 bit/s probe 12.1 s after connect, as
in vq1. One call each: this shows the trials are in effect, not their size of
effect (in vdef1 Bob's video still paused once). Integration suite 24/24,
field-trial test 1/1 (lab/tool/results/default_trials_*.log), run against
fhirant main 863d7f8 because fhirant's working tree held another session's
uncommitted work. Android build compiles (flutter build apk --debug); not run
on a phone.

## Guard start no longer depends on tick jitter (2026-12-03)

VideoGuard.tickSlack (500 ms, half the 1 s guard tick): the 10 s start hold
counts as met on the tenth tick after the first quiet sample even when that
tick lands a few ms early. New unit test (first sample at 1.03 s, tenth tick
at 11.01 s) failed before the change and passes after; unit 24/24,
integration 24/24 (lab/tool/results/guard_slack_calls.log, against fhirant
main 863d7f8). Expected effect: Bob's video starts ~11 s after connect in
every call instead of 11 or 12; no lab call has measured it yet. Runs before
this change (E5 matched, e5np) started at 11 or 12.

## E5 matched relayed rows on the 2026-12-03 defaults (e5def_run.sh, results/e5def.md)

Both changes (no probe at video start, guard tick slack), no trial flags,
three passes, 3-minute calls, Alice's screen, placed window (judged):

| Profile | E5 matched | No probe (e5np) | Defaults now (e5def) | WhatsApp | Verdict |
|---|---|---|---|---|---|
| P1 frozen | 60, 60, 60 | 59.91, 60, 60 | 60, 60, 60 | 11.68 | Gate 5 policy (stills), clicks 12, 16, 14 of 17 |
| P2 frozen | 7.28, 6.45, 7.59 | 5.36, 4.89, 5.06 | 6.53, 4.93, 4.80 | 4.14 | fail, median 4.93 (connected window 5.64, 4.06, 3.87) |
| P3 frozen | 5.75, 5.83, 5.63 | 5.94, 5.95, 5.92 | 5.42, 5.40, 6.03 | 5.61 | pass, median 5.42 (connected 3.69, 3.70, 4.35) |

The guard started video 11.0-11.1 s after connect on all 12 phone-sides of
the P2 and P3 calls (it was 11 or 12 before the slack). P3's pass is by 0.19
s/min on three calls, one of which (6.03) was over WhatsApp's. Why
e5def1 P2 and e5def3 P3 were higher than the others is not measured.
P2 still fails, by 0.79 s/min.

## Where P2's frozen time falls, and WhatsApp's reference read like ours (2026-12-04)

lab/e5/p2_frozen_where.py (p2_frozen_where.txt) splits each P2-blocked call's
frozen time, placed to hang-up, into the start (until the remote picture first
moves) and the rest. lab/baseline/whatsapp_frozen_remote_only.py
(results/whatsapp_frozen_remote_only.txt) rereads WhatsApp's three calls.

Ours, seconds (s/min of the ~183 s window):

| Call | Start freeze | Frozen after the picture | Total s/min |
|---|---|---|---|
| e5mp1-3 | 15.32, 14.35, 14.92 | 6.90, 5.33, 8.20 | 7.28, 6.45, 7.59 |
| e5np1-3 | 15.45, 14.89, 14.92 | 0.93, 0, 0.50 | 5.36, 4.89, 5.06 |
| e5def1-3 | 14.21, 13.95, 14.13 | 5.69, 1.07, 0.50 | 6.53, 4.93, 4.80 |

The start is setup (~3 s) plus the guard's hold (video at 11 s after
connect). e5def1's 5.69 s is three freezes 11.8-17.4 s after connect, just
after video started (Bob bandwidth-limited, target 157 kbit/s); E5 matched
had the same in all three calls. Why it came back in e5def1 and not in
e5def2-3 or e5np1-3 is not measured (e5np started video at 12 s, e5def at
11 s; one call is not a finding).

WhatsApp's reference crop (whatsapp_frozen_check.py, x 0-360, y 60-1040)
counts its start as moving: while it rings, the caller's own camera fills the
screen, and for the first seconds after connect the large self-view, the
call timer and the buttons sit inside the crop (stills). Its P2 start freeze
is 0.04 s. Ours counts the same seconds as frozen, because our screen shows
nothing until Bob's picture comes. Read like ours (frozen from tap until the
remote picture first shows, read from stills every 0.25 s; then freezedetect
on a box holding only remote picture, checked on stills across each call):

| Profile | Reference (as used) | Tap to remote picture | Frozen after the picture | Like ours, s/min | Ours now (e5def) |
|---|---|---|---|---|---|
| P1 | 11.68 | 8.42 s | 34.33 s | 14.14 | 60 (Gate 5 policy) |
| P2 | 4.14 | 7.29 s | 20.09 s | 6.13 | 6.53, 4.93, 4.80 |
| P3 | 5.61 | 4.16 s | 17.53 s | 6.93 | 5.42, 5.40, 6.03 |

Against the like-for-like numbers, P2 and P3 pass in all three calls each.
Our picture comes ~14 s after the tap against WhatsApp's 4-7 s (the guard's
10 s hold), and after that we freeze less (P2: 0.16-1.87 s/min against 4.5).
Caveats: each WhatsApp number is one call, of a real face, 268 s (P2), 181 s
(P1) and 188 s (P3) long; ours are 183 s of a test pattern; a fixed start
cost weighs more in a shorter window. table.py now uses the like-for-like numbers
(Grey, 2026-12-04: compare only equivalent runs); every E5 table rebuilt
(results/rebuild_2026-12-04.log). Tables earlier in this file keep the verdicts
as judged then: on the new numbers e5np P2 and P3 pass, E5 matched P2 fails
and P3 passes, e5def P2 and P3 pass.

**2026-12-08 corrections (fourth independent review).**

1. WhatsApp's P2 hang-up line was written by hand ("hangup_manual_tap", whole seconds) 5 s after the hang-up seen on its recording: end button pressed at 271.89 s, picture gone at 272.24 s, chat screen from about 272.4 s; the old end, 277.09 s, counted the chat screen. Ended at 271.89 s, WhatsApp P2 read like ours is 5.55 s/min (was 6.13); the reference crop 3.64 (was 4.14). P1 (14.14) and P3 (6.93) are unchanged; their hang-up lines come from the driver and match their stills (lab/baseline/whatsapp_frozen_check.py, HANGUP_SEEN). Frozen time is heaviest at a call's start, so a shorter call reads higher: table.py now compares each call with WhatsApp over the same length from its tap, and gives no verdict when our call is longer than WhatsApp's (wa_frozen_same_length; refusal shown on a 300 s P2 call). WhatsApp P2 over 183 s is 7.55 s/min; P3 over 186 s about 7.0. Every E5 table rebuilt by lab/e5/rebuild_tables.sh (results/rebuild_2026-12-08.log). In the like-ours table, P2's row becomes: tap to remote picture 7.29 s, frozen after the
   picture 17.02 s (was 20.09), like ours 5.55 (was 6.13); WhatsApp's frozen after the picture is 3.88
   s/min of its window (was 4.5). Its caveat's "268 s (P2)" is 263 s. Over the same length as each call
   (table.py), every arm here passes P2 and P3: E5 matched P2 7.28, 6.45, 7.59 against 7.54-7.56 (median
   passes; one call over by 0.03); e5np P2 5.36, 4.89, 5.06 and e5def P2 6.53, 4.93, 4.80 against
   7.54-7.56; P3 all under 6.96-7.01. "E5 matched P2 fails" is withdrawn.
2. The arms' statistics are nine one-sided tests with no correction for multiple tests. With Holm's
   correction over the nine (0.05), only both-probes-off on the placed window holds (p 0.004, adjusted
   0.036); the next (0.010) adjusts to 0.08. The arms also ran in blocks, not interleaved: baseline vs1-24
   on 29 November 22:04-22:54, then on 30 November the loss-based arm (vlb 21:50-21:57), first probes at
   connect (vmp 22:02-22:27), no added-video probe (vna 22:29-22:52) and both (vnp 22:55-23:18) (file
   times; field trials read from vmp1, vna1, vnp1). A day-to-day or drift effect is not separated from
   the change. The shipped setting rests on that one adjusted result and on e5np/e5def, not on the
   other eight tests.
