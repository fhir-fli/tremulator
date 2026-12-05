# Video that stops and never comes back (2026-12-04)

The defect: e5mlP2r2 (RESULTS-E5m-length.md), Bob's encoder made 5 frames
when the guard started video and none for the rest of a 4-minute P2-blocked
call; his estimate sat at 121,281 bit/s on a 300 kbit/s link.

## How often (lab/e5/vr_stalls.py, stall_census_before_vr.jsonl)

Every P2-blocked call on disk (139; 79 started video), read for a run of
no new frames that lasts to the end of the call (20 s or more): 4 stuck.
e5mlP2r2 (defaults of the day) and vlb2, vlb3, vlb4 (the loss-based
estimator v2 switched off, RESULTS-video-start.md, 3 of 4 calls). So 1 in
75 calls with libwebrtc's own estimator settings. The reader was checked
both ways: it flags e5mlP2r2 (252 s, 5 frames) and passes e5mlP2r1,
vs1, vs2 and vdef1.

## What the stuck calls show (libwebrtc log at info; e5mlP2r2 had none)

vlb2-4, Bob: libwebrtc paused the video 0.5-0.8 s after it started (as in
22 of 24 vs calls), asked for padding of 70-75 kbit/s
("total_requested_padding_bitrate"), and its estimate ("Current BWE") then
climbed to 118-125 kbit/s and stayed there to the end, to the bit for
tens of seconds (vlb2: 118,329 from 34.8 s to 59.0 s). In vs4 and vs9 the
same pause ended at 25.1 s and 32.4 s; vs9 sat at 119.8-120.3 kbit/s for
10 s first.

e5mlP2r2's capture of Bob's side (stuck_video_pcap.py,
stuck_video_pcap_e5mlP2r2_bob.jsonl) shows the same state on the wire for
the whole call: audio (pt 111, 50 packets/s) plus about 14 packets/s of
293-byte packets on the video stream with no picture in them, 4,102
bytes/s; Alice's transport feedback kept coming (17-20 per second).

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
waits for a later probe: 34.8 s and 33.8 s after connect in vap10 and
vap22. Worse start, more frozen time: not kept.

Stuck calls on libwebrtc's estimator settings are now 1 in 99 (e5mlP2r2
only). The mechanism stands; a fix must lift the estimate only once video
is paused, not during the hold. The loss-based v2 off arm stuck 3 of 4 and
is a test bed that reproduces it.
