# The app on a real phone: Pixel 7 as the field phone (2026-12-05/06)

Gate 2 order step 4 (docs/GATE2-CALLS-PLAN.md), on Grey's Pixel 7 (Android
17; the OnePlus was in use). Script: pixel_call.py; batch: pixel_e5.sh;
raw: results/px1, px1-plant, pxv, pxe1-3.

## Set-up, and where it differs from Gate 1

- Pixel = Alice, the field phone: front camera (pointed at the ceiling),
  microphone, loudspeaker. Bob = the lab's Linux app in Docker on the
  laptop, sending his moving pattern. Server and relay in Docker too,
  ports published on the laptop.
- Only the Pixel's traffic is shaped, both ways, on the laptop, with Gate
  1's numbers. Gate 1's Android was on the laptop's own hotspot; the laptop
  has no Ethernet now, so the hotspot would cut its only uplink. The Pixel
  stays on the home Wi-Fi and the laptop shapes packets to and from its
  address (one more radio hop). Checked with pings (results/pxv.jsonl):
  unshaped 60-74 ms; P2 229, P1 517, P3 764: added 162-168, 449-458 and
  690-704 ms against the profiles' 200, 400 and 700 (corrected 2026-12-07,
  first written as matching). Inside the P2 calls Bob's round trip read
  221-224 ms, so the shaping looks right and the ping baseline is
  probably what is off (unmeasured).
- Relay forced (`-blocked`), as E5 matched's video rows: Bob drops what
  arrives from the Pixel's address. Every call reported host→relay.
- The Pixel's screen is recorded with Android's screenrecord, which has no
  sound: Bob's clicks were sent but NOT timed at the Pixel. Voice delay on
  the real phone is unmeasured. Corrected 2026-12-06: scrcpy 4.0 does not
  crash because of the phone. The crash is in scrcpy's own `--time-limit`
  timer on the laptop (gdb: SIGSEGV in run_timeout, thread
  "scrcpy-timeout"); every attempt on 2026-12-05 passed --time-limit. Without
  it, scrcpy recorded the Pixel's screen (1080x2400 h264) and sound (opus)
  for 9.7 s, stopped by SIGINT. (The gdb trace and that recording were not
  kept; only one scrcpy command line is committed, 2e796b60, and it does
  pass --time-limit.)
- Frozen video: Gate 1's freezedetect (n=-60dB, d=0.5) on the band of the
  Pixel's screen that shows Bob's picture, call placed to hang-up, the
  window WhatsApp's numbers were recomputed over. Bob's view of the Pixel
  is recorded but not a measure: the camera films a still ceiling. Whether
  the Pixel's video reaches Bob at all is still read, from Bob's frames
  decoded (added 2026-12-07: pxe3 P2, below).

## Proof first

- px1 (no shaping, 60 s): connected, Bob's pattern on the Pixel (960x540
  decoded, 1,344 frames), the Pixel's camera on Bob (1280x720, 1,178).
- px1-plant: the Pixel reads Bob's description with one fingerprint digit
  changed: "connection failed", both phones end as failed, no media.

## Nine calls, 3 minutes, relayed (pxe1-3)

| | call 1 | call 2 | call 3 | WhatsApp | Linux lab (e5def) |
|---|---|---|---|---|---|
| P2 frozen s/min | 7.80 | 59.85 | 7.56 | 7.19, 7.19, 7.20 over the same length (5.55 whole call; 6.13 before 2026-12-08) | 6.53, 4.93, 4.80 |
| P3 frozen s/min | 29.39 | 8.68 | 8.45 | 6.93 (ours cut to its 187.85 s: 30.44, 8.93, 8.54) | 5.42, 5.40, 6.03 |
| P1 | video off, said so | same | same | 14.14 | video off |
| connect s (P2, P3, P1) | 12.1, 14.6, 16.0 | 12.1, 13.2, 16.3 | 11.9, 14.0, 16.5 | no number | |

All 9 connected and ended by hang-up. On P1 the guard stopped video on
both phones (6-10 s after connect) and the Pixel showed "Their video is
off: weak connection. Sound continues." (still at 90 s, pxe1 P1).

P3 fails against WhatsApp on every call, including the good ones (8.45,
8.68); like for like in length (pxe's 188 s window against WhatsApp's
~195 s) and direction (field phone viewing the far side). P2's verdict is
NOT like for like: WhatsApp's P2 window is 268 s, pxe's 192 s, and the
census shows length alone flips it (cut to 192 s all 24 are over 6.13; at
their full ~276 s 20 of 24 are under; below). Corrected 2026-12-07; first
written as "P2 and P3 fail on every call".
Corrected again 2026-12-08 (fourth independent review): WhatsApp's P3
window is 187.85 s, not ~195 s, and pxe's P3 calls ran 193-195 s, so P3
was not like for like in length either; cut to WhatsApp's 187.85 s they
read 30.44, 8.93, 8.54, still all over 6.93. WhatsApp's P2 window ran 5 s
past its hang-up (hand-written log; ended at the hang-up seen on its
recording it is 263 s, 5.55 s/min). Over the same length as pxe's P2
calls (192 s) WhatsApp reads 7.19-7.20, and pxe P2 is over it on every
call (7.80, 59.85, 7.56). lab/gate2/pixel_same_length.py,
results/pixel_same_length.jsonl. Three calls were far worse:
- pxe2 P2: stuck all call. Bob's estimate fixed at 104,168 bit/s from
  26.6 s after connect (first written "about 12 s") to the end; video paused just after it started and never
  resumed (13 frames reached the Pixel). The e5mlP2r2 shape, seen 0 of 55
  times between two Linux phones on the shipped settings.
- pxe1 P3: Bob's video held 80 s after the start, then flowed.
- pxe3 P2, the other direction, missed until the 2026-12-07 review: the
  Pixel's own video never reached Bob. The Pixel sent 0 video frames all
  call though its guard turned sending on; its libwebrtc estimate read
  97,060 bit/s in every log line from 3 s before that to the end; Bob
  decoded 0 frames. vr_stalls.py reads only Bob's side, so the stuck rule
  could not see it. In the census Bob decoded the Pixel's video in all 24.
What differs from the Linux lab: the receiver is Android's libwebrtc (its
feedback drives Bob's estimate), and the Wi-Fi hop. Which one causes it is
unmeasured.

Not done here: voice delay (above); P4's outage and P5/P0 (P5 and P0 need
the phone cut off from the internet, which the home Wi-Fi cannot do
without cutting the laptop's too); the Pixel as the caller's camera
picture quality.

## Why pxe2 P2 stuck (Bob's libwebrtc log at info)

Video started 11.1 s after connect (04:46:15.56; first written "15.5 s
after Bob's log began", which was 34.0 s); 0.5 s later Bob's estimate was
62,808 bit/s and libwebrtc paused the video ("Pausing observer ... current
estimate of 62808"). A drop probe went at 225,415, loss-based v2 held the
estimate at 54-99k for 10 s, then the estimate settled at 104,168 and
stayed there to the end, below what resuming video needs. No later probe
(none after 35.7 s) and no probe refusal in the log. Corrected 2026-12-07:
this was first written as "1.5 x 62.8k + 10k, the cap while only sound
flows". The arithmetic is wrong (that gives 104,212; 104,168 needs 62,779),
the cap in aimd_rate_control.cc is on measured throughput, not on the
estimate at the pause, and sound was not all that flowed: from 04:46:40 to
the end Bob sent 47.4 kbit/s, of it sound 17.4 payload + 11.2 headers and
video 9.5 kbit/s of packet headers with no video payload. What holds is
"a flat estimate and no later probe", as in e5mlP2r2 (there padding set
the plateau); the cap's input here is unmeasured. Pausing at the start
within 20 s of connect: 19 of 24 Pixel census calls against 12 of 24 in
the Linux scs census (Fisher's exact p 0.069): not shown to be more
frequent with the Pixel.

Tried and dropped: six more P2 calls with libwebrtc's log at verbose on
both phones (pxd1-6, 2026-12-06). None connected (the surviving
summaries, commit 01991a5e: the Pixel failed in all 6, Bob never
connected). The rest was written from data since deleted and cannot be
audited: Bob's app taking 13.7 s to gather, "Failed to respond to a
message", verbose on both phones, and that the logging itself broke the
call (the nearest info-level call, pxe3 P1, connected).

## How often Bob's video sticks with the Pixel: 0 of 24 (pxs1-24, 2026-12-06)

pixel_stuck_census.sh: 24 x 265 s P2-blocked calls, the Linux lab census's
call (lab/e5/stuck_census.sh), Pixel as Alice. Raw: results/pxs1-24;
stuck rule: lab/e5/pixel_stuck_census.jsonl (vr_stalls.py; it flags pxe2,
the known positive, and not pxe1 or pxe3).

Changed from pxe1-3, all at once (not separable from these runs):
- No clicks from Bob (`--no-clicks`): Grey 2026-12-06, the Pixel's loudspeaker
  beeped through the room. The earpiece attempt only left out --speaker; the
  app never sets the speaker off, so "the call can't go to the earpiece"
  was not shown (the plugin's AudioSwitchManager.java lines 136-140 prefer
  the loudspeaker, read, not tested). "Call volume at its floor (1 of 15)"
  was wrong: pxa1's reading the same day was 5 of 15 (corrected 2026-12-07).
- The Pixel was factory reset by Grey before these runs; the profile APK was
  rebuilt from HEAD (79817569) and reinstalled; pxr1 (60 s, no shaping)
  proved it both ways.
- 265 s calls, not 180 s.

Results: all 24 connected and ended by hang-up; 0 stuck (longest no-frames
run 8 s, pxs21). All 24 relayed (below): pxs11's reported route,
prflx→host, was a mislabel.

## Every Pixel call went through the relay; pxs11's "direct" was a label

pixel_relay_check.py reads the relay's own log (coturn's "peer usage" bytes
per allocation) instead of the app's route label. All 35 Pixel calls (px1,
pxr1, pxe1-3, pxs1-24) relayed; the allocation that carried each call moved
1.6 MB or more, the other at most 90 kB (pxe2 P1, the Pixel's allocation;
first written "1.0 MB"; pxs11 3.5 kB). Results: lab/e5/pixel_relay_check.jsonl.

pxs11: coturn relayed 13.2 MB for the Pixel's allocation. Bob, who shares
the relay's Docker network, reached that allocation's address
(172.18.0.3:30044) from his host candidate; libwebrtc learned it from the
incoming packets and named it peer-reflexive (prflx), not relay, so the
app's label, which reads candidate types, said direct. In the other 23 the
media went through Bob's own allocation and the label said relay.

Also from this check: px1 and pxr1, with no block, relayed too. It was
written here that the Pixel therefore has no direct path to Bob and that
`-blocked` and plain profiles are the same. Wrong (2026-12-07 review):
pxa1 and pxvo2, unblocked, went direct (coturn moved 0-192 B for either
allocation; pxa1's media, ~160-173 kB, crossed the selected pair), pxvo1
relayed (lab/e5/pixel_relay_check_unblocked.jsonl). Bob's drop filter is
what forces the relay; an unblocked call can go either way.

Frozen on the Pixel, placed to hang-up (window 275-277 s; WhatsApp's P2 call
was 268 s): median 5.20 s/min, 4.83-7.05; 20 of 24 under WhatsApp's 6.13
(over: pxs2 6.36, pxs8 6.52, pxs15 6.44, pxs21 7.05). The same calls cut to
pxe's 192 s window: median 7.44, 6.93-10.13, all 24 over 6.13
(pixel_stuck_census_window.txt): the start freeze (~23 s) weighs more in a
shorter window, so call length decides the verdict near the bar.
Corrected 2026-12-08: WhatsApp's P2 call is 263 s, 5.55 s/min (its log
ran 5 s past the hang-up), so these ~276 s calls are longer than it and
have no same-length number uncut. Cut to 263 s: median 5.44, 5.06-7.40,
16 of 24 at or under 5.55. Cut to 192 s: 3 of 24 at or under WhatsApp's
7.19 over the same length (pixel_stuck_census_window.txt, rebuilt).

On the Pixel, then: Bob's video stuck in 1 of 27 P2 calls (pxe2), but the
27 pool 3 calls (old install, with clicks, 180 s) with 24 (after the
reset, silent, 265 s), which this section says cannot be separated.
Linux lab 0 of 55.

## Can scrcpy record the Pixel's call sound silently? Not with its default (pxa1, 2026-12-06)

scrcpy's default sound source ("output", as Gate 1 used) forwards the
phone's whole output and turns playback off on the phone. Test (Grey
allowed one click): scrcpy recording, then a 15 s unshaped call with one
click from Bob (pxa1: connected, 1 click sent). scrcpy's sound track,
54.8 s, peaked at 0: completely silent. Not a finding about scrcpy, and
the cause is unknown. It was put down to Grey having turned the phone's
sound down (read after the test: media 0 of 25, notifications 0, alarm 1,
call 5 of 15), but call volume 5 is not muted and the media volume may not
govern a call's sound (unverified, 2026-12-07 review). pxa1 also went
direct, not relayed. The recording and the volume readings were not kept. Voice delay needs the phone to play the click, as
Gate 1's phone played WhatsApp's; that test is set up only when Grey says
the noise is acceptable.
Recording: scratchpad only (sca.mkv), not kept.

## Voice delay at the Pixel, Gate 1's way: first call (pxvo1, 2026-12-06)

Grey agreed to the noise. pixel_call.py --voice: the laptop's own
microphone hears the Pixel's loudspeaker (Gate 1's clap test: the laptop's
microphone heard the Android's loudspeaker); Bob's microphone input is
"sent". Both recorded on the laptop's clock. voice_delay.py gained an
acoustic mode for a recording made through the air (high-pass, the opening
pop silenced, a bar from the band's noise floor, the quiet around a beep
looked for in its own band); the self-check's air copy, made to the
laptop microphone's measured noise, reads every full beep at 302-306 ms of
a known 300 and invents none. Acoustic mode refuses speech: there a beep
made of speech read as a click.

pxvo1 (no shaping, 60 s, call volume 10 of 15, relayed): 4 of the 5
clicks reached the Pixel's player (its received sound energy rose about
0.084 four times, ~1 s after clicks 2-5; after click 1 by 4e-6), corrected
2026-12-07 from "all 5". At the laptop's microphone 0 clicks read. The run
summary (pxvo1.jsonl, the instrument then) says 0 beeps; a re-read with
the acoustic mode in progress (voice_acoustic.json, made by hand, no
script) said 4 room sounds taken as beeps; "about 5 times the room's
noise" is in no file. voice_delay_tonal.jsonl is
`voice_delay.py --acoustic SENT HEARD OUT` with the tone rule (0 read). Next:
volume 15 and the Pixel beside the laptop's microphone.

## Voice delay at the Pixel through the air: nine calls (pxvo2, pxvd1-3, 2026-12-07)

Set-up: the Pixel beside the laptop's microphone (Grey placed it), call
volume 15 during each call (the run summary records it), 5 again after
(read after the first call and after the batch; no reading was kept for
the others, corrected 2026-12-07 by the review below; pixel_call.py now
prints the volume read back after every restore).
Bob sends a click every 10 s; the laptop's own microphone hears the
Pixel's loudspeaker. Calls: pixel_voice.sh, 3-minute calls, P2, P3, P1
blocked, three passes; all nine relayed (host→relay), exit 0.

The instrument changed three times on this data, each change proved on the
self-check in both directions (passes with it, fails without it):
1. One band only (ACOUSTIC_TONAL_X = 2.5). pxvo2 had 13 room sounds read
   as clicks: a click fills one band (3.4-4.9 times the next), the room
   sounds filled all (1.1-1.7). Self-check: broadband bursts after each
   click; without the rule 9 bursts read as beeps, 8 left unpaired and
   one paired at 3,301 ms.
   The air copy's level went from 4% to 7%: at 4% a full beep stood
   exactly on the 8-times floor bar and the bursts moved the floor enough
   to lose one.
2. Lost samples (lag). In pxvd2 P1 and P3 the laptop's microphone
   recording dropped 0.35 and 0.39 s of sound partway through (the packet
   stamps step up and never come back), so later clicks read early: 216 ms
   on P3, under the unshaped 256. Click times now add what was lost before
   them. Bob's recording lost nothing. Self-check: 0.3 s cut at 48 s; without
   the correction two clicks went unpaired. Why the laptop dropped sound
   is unmeasured.
3. Ordered best pairing (pair). A stray tone 32 s after a lost click took
   it and blocked the next three clicks. Pairing now keeps the order and
   pairs the most clicks, then the least total delay. Self-check: a stray
   at 37 s; first-match pairing read 12.3 s and lost click 4.

All calls re-read with the instrument as it stands
(pixel_voice_reanalyse.py; results/pixel_voice_reanalysed.jsonl; each
click in results/<run>/<profile>/voice_delay_now.jsonl). The runs' own
summaries keep the first reading.

| Profile | pxvd1 | pxvd2 | pxvd3 | Median of the three | Linux lab, inside the phone (e5def) |
|---|---|---|---|---|---|
| none (pxvo2, 60 s) | | | | 256 (4 of 5 clicks) | |
| P2-blocked | 325 (15/17) | 369 (16/17) | 406 (13/17) | 369 | 225 |
| P3-blocked | 623 (15/17) | 561 (15/17)* | 584 (13/17) | 584 | 451 |
| P1-blocked | 497 (16/17) | 618 (13/17)* | 758 (12/17) | 618 | 3,329 |

Median ms per call (clicks heard of sent). *Recording dropped sound,
corrected (lag). pxvd2 P3 still has two clicks far off (945 ms; 11,128 ms,
a stray 2,700 Hz tone paired with a lost last click); its median holds.
On P1 the first 2-5 clicks heard in each call took 1.4-4.0 s; after them
432-1,009 ms.

Five of the nine calls had no picture at the Pixel (0 frames decoded):
all three P1 calls (the guard keeps video off on P1, as designed) and
pxvd1 P2 and pxvd2 P3. In those two Bob's video never sent a frame and his
estimate sat at 103 and 93 kbit/s all call: the paused-video trap pxe2 hit
(section "Bob's video stuck all call"). The P2 column mixes one call
without video (325) and two with (369, 406); the P3 column two with video
(623, 584) and one without (561). Found by the review below.

Not like for like with the Linux lab. The Pixel is timed at the laptop's
microphone: its loudspeaker's output delay is inside every number above,
and the Linux lab timed the sound inside the phone. The unshaped call
(256 ms) carries that output delay plus the network and the receiver's
buffer; how much of it is the loudspeaker is unmeasured. And the unshaped
call went direct (coturn moved 0-192 B; pixel_relay_check_unblocked.jsonl)
while the nine went through the relay, so it is not their baseline either. No WhatsApp voice
number exists to compare with (Gate 1's only one, P1, was withdrawn
2026-11-25, its clicks before the call's media).

## Do Bob's clicks add frozen video? (pxk1-6, 2026-12-07)

Question: pxe1-3 (3-minute P2-blocked calls, clicks) froze 7.80/59.85/7.56
s/min against the census's 5.20 (pxs, 265 s, silent, after the factory
reset). One variable: clicks on or off, everything else as pxe
(pixel_clicks_ab.sh, order c s s c c s, call volume 1 in both arms, read
as 1 during every call, 5 after; Grey agreed to the faint clicks).

| Arm | Frozen s/min, placed to hang-up | Median |
|---|---|---|
| clicks | pxk1 14.35, pxk4 15.54, pxk5 9.09 | 14.35 |
| silent | pxk2 9.56, pxk3 7.84, pxk6 7.31 | 7.84 |

The two high click calls:
- pxk1 took 33.3 s from placing to connected; the other 35 Pixel
  P2-blocked calls took 10.4-15.4 s (corrected: first written as 32 calls,
  10.4-12.1). Clicks start only after connect (pixel_call.py), so they
  cannot cause it. The wait was on Bob's side: he had the Pixel's offer
  32 s before connecting and answered 25 s later (4 s in pxk6), his app
  taking 6 s to add the Pixel's sound and 18 s to add its video. Why is
  unmeasured. Once connected, Bob sent video all call (estimate 168-284 kbit/s)
  and the Pixel decoded from ~15 s. Why the connection was slow is
  unmeasured.
- pxk4: Bob's estimate fell to 54 kbit/s at ~70 s, video paused 64-83 s
  (pxk_bob_timeline.txt), the Pixel's screen frozen 83-103 s of its
  recording. Nothing measured says whether the clicks played a part. None
  of the silent calls paused mid-call, but 1 of 3 against 0 of 3 says
  nothing.

Silent 3-minute calls (7.31-9.56) sit where the census does when cut to
its first 192 s (6.93-10.13, pixel_stuck_census_window.txt). So the gap
between pxe and the census is call length (the start's frozen seconds
spread over fewer minutes) and pxe2's stuck call; these six calls do not
show the clicks adding frozen time.
Every 3-minute P2 call on the Pixel, clicks or not, is over WhatsApp's
6.13 (and, corrected 2026-12-08, over WhatsApp's same-length 6.48-7.24:
pxk6 7.31 is closest; pixel_same_length.jsonl): the frozen time is the start (the guard's hold, then video's
first seconds), as in the Linux lab.

## Independent review of the voice and clicks work (2026-12-07)

A fresh reviewer (given the commits and data, not the conclusions) re-ran
the self-checks, compared pair() with a brute-force search (60,000 random
cases, 0 mismatches; the old pairing failed 3,637 of 20,000), ran lag()
over all 2,300 recording logs, and checked every number in the two
sections above against the files. Corrected in place: the volume-after
claim, the burst counts, 217 to 216 ms, the P1 sentence, the connect-time
range, the pxk4 wording, and the missing no-picture calls. Fixed in code:
pixel_call.py did not restore the volume when `timeout` killed it
(SIGTERM skips atexit; now turned into a normal exit, tested), and
--call-volume is checked to be 1-15. Documented: the tone rule is not a
clean split (voice_delay.py, ACOUSTIC_TONAL_X; voice_tonal_diag.py), lag()
does not correct a fast sample clock (at most ~6 ms here).

New from the review, Bob's video stuck to the end of the call (pxe2: 13
frames, then none for its last 66 s; pxvd1 P2 and pxvd2 P3: 0 frames all
call), Pixel P2 and P3 calls with Bob's clicks against silent ones (no
other of the 42 had its picture frozen 20 s or more to the end):

| | Calls | Video stuck to the end, either direction |
|---|---|---|
| clicks (pxe1-3, pxk1/4/5, pxvd1-3 P2 and P3) | 15 | 4 (pxe2 P2, pxe3 P2 the Pixel's own, pxvd1 P2, pxvd2 P3) |
| silent (pxs1-24, pxk2/3/6) | 27 | 0 |

pxe3 P2 added after the second review (the Pixel's video to Bob, 0
frames). If clicks made no difference, all four falling among the 15 has
a chance of 1,365 in 111,930 (1.2%). Not a finding yet: the arms differ in more than
clicks (pxe ran before the factory reset; pxvd at call volume 15 with two
extra recordings running; the census's calls were 265 s, longer than the
others' 180 s, which if anything gives more time to get stuck).

## Second independent review: the Pixel work of 2026-12-05/06 (2026-12-07)

A second fresh reviewer checked every number and claim in the sections
from the top to pxvo1 against the raw files. Corrected in place, each
marked with the date: the ping additions, P2's verdict (not like for like
in length), pxe2's start time and cap arithmetic (the "1.5 x 62.8k + 10k"
explanation withdrawn), the missed pxe3 P2 stuck direction, the
no-direct-path claim (wrong: unblocked calls can go direct), the 1.0 MB
figure, the earpiece and volume-floor claims, the pooled 1 of 27, the
pxa1 muting explanation (unverified), pxvo1's click count, and which
statements rest on files that were not kept. Added
pixel_census_window.py, which rebuilds pixel_stuck_census_window.txt
(same cut values). Confirmed: every frozen value and connect time in the
nine-call table, the census numbers, the relay check for 35 calls, the
shaping logic, and the frozen windows' clock handling.
