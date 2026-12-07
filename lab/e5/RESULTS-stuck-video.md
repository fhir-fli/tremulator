# Video that stops and never comes back (2026-12-04)

The defect: e5mlP2r2 (RESULTS-E5m-length.md), Bob's encoder made 5 frames
when the guard started video and none for the rest of a 4-minute P2-blocked
call; his estimate sat at 121,281 bit/s on a 300 kbit/s link.

## How often (lab/e5/vr_stalls.py, stall_census_before_vr.jsonl)

Every P2-blocked call on disk (139; 79 started video), read for a run of
no new frames that lasts to the end of the call (20 s or more): 4 stuck.
e5mlP2r2 and vlb2, vlb3, vlb4 (the loss-based estimator v2 switched off,
RESULTS-video-start.md, 3 of 4 calls). e5mlP2r2 ran with no field trials
at all (its opus-asked line: "webrtc-field-trials":[]), before the
2026-12-03 defaults; the 75 calls with loss v2 on mix four probing-trial
sets. (Corrected 2026-12-05 after review: this said "1 in 75 calls with
libwebrtc's own estimator settings" as if they were one setting.) The reader was checked
both ways: it flags e5mlP2r2 (252 s, 5 frames) and passes e5mlP2r1,
vs1, vs2 and vdef1.

## What the stuck calls show (libwebrtc log at info; e5mlP2r2 had none)

vlb2-4, Bob: libwebrtc paused the video 0.5-0.8 s after it started (as in
22 of 24 vs calls), asked for padding of 70-75 kbit/s
("total_requested_padding_bitrate"), and its estimate ("Current BWE") then
climbed to 118-125 kbit/s and stayed there to the end, to the bit for
tens of seconds (vlb2: 118,329 from 34.8 s to 59.0 s). In vs4 and vs9 the
same pause ended at 24.29 s and 31.57 s after connect (vr_stalls.py's zero;
first written 25.1 and 32.4); vs9 sat at 119.8-120.3 kbit/s for 10 s first.

e5mlP2r2's capture of Bob's side (stuck_video_pcap.py,
stuck_video_pcap_e5mlP2r2_bob.jsonl) shows the same state on the wire for
the whole call: audio (pt 111, 50 packets/s) plus 293-byte packets with no
picture in them on the video's retransmission stream (pt 97, ssrc
d09750ae; not the video's own pt 119), median 12 per second (mostly 14 or
7; first written as a steady 14 on "the video stream"), 4,102 bytes/s at
14/s; Alice's transport feedback kept coming (17-20 per second).

## Why it cannot come back on its own: libwebrtc's rules (branch-heads/7871)

- Resume (call/bitrate_allocator.cc, LowRateAllocation,
  MinBitrateWithHysteresis): audio's minimum is always given first (here
  54,400 bit/s: 32 kbit/s Opus plus packet overhead, "total_requested_min_bitrate");
  a paused video gets an allocation again only when what remains reaches
  its minimum plus max(10%, 20 kbit/s), raised by the share protection
  took before the pause: 50 kbit/s or more, 70-75 kbit/s in vlb2-4 (that
  same number is what it asks the pacer to pad to, UpdateAllocationLimits).
  So it resumes at about 54.4 + 70 = 124-129 kbit/s.
- The estimate (modules/remote_bitrate_estimator/aimd_rate_control.cc,
  line 252): it may not rise above 1.5 times the measured throughput plus
  10 kbit/s. While the video is paused, what is sent is the padding
  target, about 70-75 kbit/s with overhead, so the estimate stops at about
  1.5 x 72-77 + 10 = 118-125 kbit/s: the plateaus seen.
- So the estimate stops just short of what resume needs, and nothing in
  the delay-based path moves it. What does move it is outside that path:
  the loss-based estimator v2 can raise the padding (goog_cc
  "kIncreaseUsingPadding"), which fits 3 of 4 stuck with it off and 1 in
  75 with it on; and probing. libwebrtc probes periodically while the
  sender is application-limited only for screen share by default
  (rtc_base/experiments/alr_experiment.cc); for camera video it needs
  WebRTC-VideoRateControl/alr_probing:true/.

This is read from the source and matched to the logs; the cap and the
threshold were not logged directly (info level does not print them).

## Test (lab/e5/vr_then_alr.sh; result below)

Baseline vr1-24: 24 calls as video_stall.sh, current defaults. Arm vap1-24:
the same plus WebRTC-VideoRateControl/alr_probing:true/, one change.
Hypothesis: with periodic probing, a pause ends within about one probe
interval (5 s) of the estimate settling, so no call stays stuck and long
pauses (vs4 12 s, vs9 19 s) shorten. Risk to measure: the probes (2x the
estimate) are bursts on a 300 kbit/s link, the kind that tripped the
delay back-off at video start; frozen time on Alice's screen is compared
too.

## Result: probing while application-limited, discarded (vap_compare.py, vap_compare.jsonl)

24 calls each, 60 s, P2-blocked. vr24 never connected (Bob's pattern window
never mapped, a lab setup failure); vr25 took its place.

| | Defaults (vr) | alr_probing (vap) |
|---|---|---|
| Stuck to the end | 0 of 24 | 0 of 24 |
| Video paused after it first ran | 17 of 24; 5 over 3 s (5.4-8.4 s) | 0 of 24 |
| libwebrtc first lets video run, s after connect (median; range) | 11.1 (11.1-18.6) | 15.8 (11.1-34.8) |
| Alice frozen, placed window, s/min (median) | 18.74 | 20.67 |
| Frozen after the picture first moved, s (median; worst) | 1.39; 8.17 | 1.14; 19.93 |

The change is applied (vap1: 8 probe clusters on Bob's phone against 3 in
vr1), and it does lift a stuck estimate (vap1: a probe at 20.1 s, then
"Resuming observer ... current allocation 122044"). But it also probes
during the guard's sound-only hold, when only sound is sent: those probes
are capped near twice the sound's rate (108,800-121,600 bit/s), measure
about 85-90 kbit/s, and the estimate drops from 300 to about 85 kbit/s
before video is switched on (vap1, vap10). Video then starts paused and
first runs 34.8 s and 33.8 s after connect in vap10 and vap22, with no
probe before it: each logged 4 probe clusters in all (900k and 1,800k at
connect, 108,800 twice in the hold) and none after 9.5 s, while libwebrtc
refused probes 921 and 483 times ("Not sending probe in bandwidth limited
state. 1": the loss-based estimator limiting). (Corrected after review:
this said they "waited for a later probe".) Worse start, more frozen time:
not kept.

Stuck calls with the loss-based estimator v2 on: e5mlP2r2 only, on no
field trials. (The "1 in 99" first written here mixed settings; see the
review section.) The mechanism stands; a fix must lift the estimate only once video
is paused, not during the hold. The loss-based v2 off arm stuck 3 of 4 and
is a test bed that reproduces it.

## Result: probing only while paused (vas_run.sh, 2026-12-05; vap_compare.py, vap_compare.jsonl)

Change: alr_probing plus skip_if_est_larger_than_fraction_of_max:0.25 in
WebRTC-Bwe-ProbingConfiguration (with the shipped probe_max_allocation:false
in the same trial string). The first try (two calls) reached libwebrtc split
at the comma by the lab app's option parser: discarded and rerun after the
fix (0f2f2d1a, app/test/lab_options_test.dart); no earlier run had a split
trial (1,353 phone logs read).

"Held or paused over 3 s" counts both video held before it first ran (from
the moment libwebrtc's allocation counts video to its first "not
suspended") and paused after; the first version of this table counted only
the second and missed 2 calls in vr and 4 in vas (review, 2026-12-05).

| | Defaults (vr) | alr_probing (vap) | Probe when paused (vas) | Loss v2 off (vlbb) | Loss v2 off + probe when paused (vls) |
|---|---|---|---|---|---|
| Calls | 24 | 24 | 24 | 8 | 8 |
| Stuck to the end | 0 | 0 | 0 | 1 (vlbb6) | 0 |
| Held or paused over 3 s | 7 | 20 | 13 | 0 | 3 (4.75-4.79 s) |
| Video first runs, s after connect (median) | 11.1 | 15.8 | 11.1 | 11.1 | 11.1 |
| Alice frozen, placed window, s/min (median) | 18.74 | 20.67 | 19.92 | 17.01 | 16.84 |

- vlbb6 is the defect again, on the 2026-12-03 defaults with loss v2 off:
  estimate 123,230 at 20.9 s, then fixed at 124,756 from 31.4 s to the end;
  padding asked 74,947 bit/s, so resume needed 54,400 + 74,947 = 129,347.
- With loss v2 off, probing while paused works as meant: each of vls's
  three long pauses ended about 0.3 s after a probe near 16.05 s, and vls
  logged no refused probe. 0 of 8 stuck against 1 of 8: too few calls to
  call that a difference alone.
- With loss v2 on (the shipped setting) it cannot work. libwebrtc refuses
  to probe while the loss-based estimator is limiting ("Not sending probe
  in bandwidth limited state. 1", kLossLimitedBwe; probe_controller.cc
  576-582; goog_cc_network_control.cc 76-81 maps both kDecreasing and
  kIncreaseUsingPadding to it): 808 refusals across 10 vas calls, 0 in vls.
  8 of vas's 9 long pauses had refusals from about 16 s to the resume; only
  vas22 got a probe out. So the two ways out of a pause shut each other
  out: when loss v2 is raising padding, probes are refused.
- The start probe is the periodic application-limited probe, overdue: a
  skipped probe returns before its timer is reset (probe_controller.cc
  547-561, 615), so at video start one fires at 2x the estimate, 0.01-0.06
  s after the allocation counts video (2,554,400 at 1280x720), in 22 of 24
  calls; 19 at 495,390-606,832 bit/s. It does not explain the long holds
  and pauses: 9 of those 19 had one, and 4 of the other 5 too (vas2, vas9,
  vas14 after small probes of 134,800-155,600; vas21 after none). First
  written as "every one of the 9 long pauses follows a 515-533 kbit/s probe;
  none of the 5 without one paused long": wrong on the range and on the 5.
- Not kept.

## Review (2026-12-05) and what it changes

An independent read of this file against the raw logs and libwebrtc's
source found the errors corrected above, and confirmed: the stuck rule
(flags exactly e5mlP2r2, vlb2-4, vlbb6), the census (139/79/4),
vap_compare's frozen totals against calls.py on all 88 calls, and the
mechanism (bitrate_allocator.cc resume = min + max(10%, 20k) raised by
protection, padding the same; aimd_rate_control.cc 1.5 x throughput +
10 kbit/s). vap_compare.py now counts holds at start and the start probe.

Stuck on the shipped settings (2026-12-03 defaults, loss v2 on, no other
change): 0 of 31 calls (vr 24; e5def and e5np 7). Every stuck call so far
ran either no field trials (e5mlP2r2) or loss v2 off (vlb2-4, vlbb6).

The planned next test (video top rate capped at 600 kbit/s from the start,
so the skip rule would spare the start but probe in a pause) is not run:
on the shipped settings the probes it would let through in a pause are
the ones the loss-based estimator refuses. Its code stays (04b84650,
Calls.videoMaxBitrate, tested both ways). Its one trial call (vcap1)
never ran: the lab's server image builds FROM fhirant:latest, rebuilt
2026-12-05 12:26 on an empty base by fhirant #140, and apt-get fails in it
(lab/e5/vcap_check.log). The lab server image of 2026-12-04 23:40 is
intact; runs must use --keep-server until the lab's Dockerfile.server no
longer depends on fhirant's runtime image.

## Census on the shipped settings (stuck_census.sh, stuck_census.jsonl, 2026-12-05)

24 P2-blocked calls of 265 s (e5mlP2r2's length), shipped trials only
(opus-asked: min_packet_size:0, probe_max_allocation:false), libwebrtc log
at info, app and server images of 2026-12-04 23:40. Stuck: 0 of 24. With
the earlier 31, 0 of 55 on these settings: by the rule of three the rate is
under 3/55, about 1 in 18, at 95%.

Video first ran 11.1-11.5 s after connect in 20 calls, scs7 at 11.82,
scs10 at 14.64, scs20 at 15.47 (corrected 2026-12-07: first written "in
23 calls"); scs5's ran at 38.5 s (held about 27 s at start, then ran to the end): its frozen time is
the worst of the 24, 10.52 s/min. Alice frozen, placed window: median 4.28
s/min (4.03-10.52). Two calls paused about 7 s just after start (scs1,
scs11), as in vr.

Stuck video for a whole call has been seen only with no field trials or
loss v2 off. On the shipped settings what remains is video held or paused
for seconds near the start (7 of 24 vr calls over 3 s; scs5 27 s).

### Late starts on the shipped settings go with a small probe in the hold

vr1-23, vr25 and scs1-24 (48 calls), Bob's libwebrtc log before the
allocation counts video. 8 calls sent a probe cluster at 108,800 bit/s
(twice sound's 54,400, the cap while only sound is allocated) 0.69-2.66 s
after connect, besides the two at connect every call sends. Of those 8,
all 8 had an estimate under 200 kbit/s when video was let in (80,172-198,493
by late_start.py; vr19 137,770, scs20 80,172; first written "7 of 8,
70,662-179,880", stale log lines, corrected below and 2026-12-07) and 4
first ran video after 13 s (vr13 18.5, scs5 38.5, scs10 14.6, scs20 15.5).
Of the 40 without it: 3 low (vr2 66,817, vr22 81,057, scs13 179,797) and
1 late (vr22 15.9). The 200 kbit/s and 13 s cut-offs are this file's
choices, no outside source; at 130k (the resume point measured here,
124-129k) 6 of the 8 are low, and scs9 counts as low at 198,493. Which rule sends it, read from the log and the source: in all 8 the line
before it is "Detected big bandwidth drop, start probing."
(the binary logs probe_controller.cc:394; the source copy read, not the
running revision, has it at 408; RequestProbe). goog_cc calls it when the
delay-based estimator recovers from overuse while the sender is
application-limited (goog_cc_network_control.cc 521-526); it probes at 0.85
of the estimate before the drop, but every probe is capped at twice what
is allocated (probe_controller.cc, about 565-573 in the copy read, which
is not the running revision; the cap is confirmed by the data: 108,800
exactly, twice the logged 54,400, in all 8), and in the sound-only hold
that is 2 x 54,400 = 108,800. The probe is received at about 84-86 kbit/s
(vr13, scs5: 461 bytes in 44 ms = 83.8 kbit/s).

Corrected 2026-12-07 (independent review): this section said the capped
probe "measures low and pulls the estimate down". The logs do not show
that. In the 6 of the 8 calls with an app stats line just before the
probe, the estimate had already fallen (vr19 65,800, scs5 67,800, scs7
57,072, scs9 69,800, scs10 67,800, scs16 55,210), and the probe raised it
(vr19 to 110,714, scs16 to 107,932); in 4 (vr19, scs7, scs9, scs10) the
estimate sits at libwebrtc's loss-based "Switch to HOLD. Bounded BWE"
value, not at what the probe measured; vr22 had the same low estimate
with no probe. The drop probe and late starts go together; the earlier
fall in the estimate, which triggers the probe, is the likelier common
cause, unmeasured. The same probe fired in 29 more of the 48 calls, all at
12.2-12.9 s, after video was counted, so capped far higher; it fired in
the hold in exactly these 8.

### Black frames through the hold (Calls.holdCountsVideo): not kept

Built on the probe-cap hypothesis above, which the 2026-12-07 review found
unsupported (the estimate fell before the probe). Hypothesis: if libwebrtc
counts video during the guard's sound-only hold,
the probe it sends after a drop there is no longer capped at 108,800, and
fewer calls start video late or on a low estimate. Change: through the
start hold the video encoding stays active with the track disabled (black
frames) instead of inactive (b6adc9ab; off by default, lab
`--hold-counts-video`; integration test fails with the option planted off
and with the track left enabled). vhc1-48 (hcv_run.sh): 60 s P2-blocked,
shipped settings plus the option, against the 48 shipped calls (vr1-23,
vr25, scs1-24). Read by late_start.py (late_start.jsonl), which is now the
measure for both arms: estimate at the app's video-sending (its stats line
each second), late = picture first encoding after 13 s from connect.

| | shipped (48) | shipped 60 s only (vr, 24) | black hold (48) | Fisher p, two-sided: vs 48 / vs vr 24 |
|---|---|---|---|---|
| drop probe in the hold | 8 | 2 | 31 | <0.001 / <0.001 |
| estimate under 200k at video start | 11 | 4 | 24 | 0.010 / 0.0096 |
| late start (>13 s) | 5 | 2 | 11 | 0.17 / 0.20 |
| stuck all call | 0 | 0 | 2 (vhc13, vhc45) | 0.49 / 0.55 |

Not like for like in the 48 shipped: 24 calls of 60 s (vr, 2026-12-04,
before the 23:40 app and server builds) and 24 of 265 s (scs); vhc was 60 s
on a fresh build at b6adc9ab. The vr-only column (shipped60 in
late_start.jsonl) is the closer match in length; the direction holds.
(Column and two-sided labels added 2026-12-07.)

The mechanism worked: video was counted from before connect
(total_requested_max_bitrate 1,760,800) and the drop probes in the hold
went at 104,154-233,148, not 108,800. But the hold now sent black frames
and libwebrtc asked for padding up to 30,000-75,130 bit/s (median of each
call's highest, 50,000) while it lasted, and the drop probe fired in the hold in 31 calls instead
of 8 (first written "the estimate dropped", which counts probes; calls
whose estimate fell under 200k in the hold: 35 of 48 against 11 of 48). Both stuck calls paused video in the hold
(1.69 s, 2.75 s) and the estimate never rose again (vhc13 117,822, vhc45
89,724 for the rest of the call), the shape of e5mlP2r2. Frozen time in
the 60 s calls: median 17.92 s/min placed, 10.10 connected, against vr's
18.74 and 11.11; the 265 s scs calls are left out of that comparison, as
their per-minute figures are diluted by length.

Correction from this script: on the definition above, 8 of 8 hold-probe
calls were low at video start (the earlier count, 7 of 8, read the
estimate when libwebrtc first counted video: scs20 was 300,000 then and
80,172 at video-sending), and 3 of the other 40 (vr2 66,817 added).

The P1 and P3 cost check planned for the option was not run, on the
ground that P2 was "worse on every count". Corrected 2026-12-07: not on
every count. Frozen time while connected was lower with black frames
(median 10.10 against vr's 11.11 s/min; the reviewer's Mann-Whitney,
normal approximation, p<0.001), placed-window medians 17.92 against 18.74
(means 20.94 against 19.35); late and stuck are not significant (0.17,
0.49), and with the late cut-off at 12 s it is 10 against 11. Whether the
black frames themselves count as frozen on Alice's screen is unmeasured.
Not kept rests on the low estimate at video start (24 against 11, p 0.010)
and the drop probes; the P1/P3 check stays not run. The option stays
in Calls, off, for reproduction.

### Closed (Grey, 2026-12-05)

Late-start work on P2 closed on the shipped settings: 0 of 55 calls stuck,
5 of 48 started video after 13 s (late_start.py), P2 passes against
WhatsApp (RESULTS-video-start.md). Open from this file: the lab server
image builds FROM fhirant:latest, now an empty base, so runs use
--keep-server until Dockerfile.server is fixed.
