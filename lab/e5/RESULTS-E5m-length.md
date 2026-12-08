# E5 matched: where the P2 and P3 frozen time is, and call length matched (2026-11-29)

## Where the frozen time is (E5 matched, e5mp1-3)

Frozen seconds in each minute of the placed-to-hang-up window, Bob's
picture on Alice's screen:

| | Minute 1 | Minutes 2-4 |
|---|---|---|
| Ours P2 relayed (3 calls) | 21.6, 19.7, 23.1 | 0.0-0.6 |
| Ours P2 direct | 19.4, 18.6, 21.6 | 0.0 |
| Ours P3 relayed | 17.8, 18.2, 17.5 | 0.0 |
| Ours P3 direct | 18.1, 17.8, 16.8 | 0.0-0.5 |
| WhatsApp P2 (one call, 268 s) | 10.0 | 2.3, 2.4, 0.0, then 8.2 over the last 28 s |
| WhatsApp P3 (one call, 188 s) | 3.7 | 5.3, 7.5, 8.0 |

All our frozen time is the call's start. The picture first shows about 15 s
after placing on P2 and 18 s on P3: the call connects 3-6 s after placing,
and Bob's video guard (`video_guard.dart`, `startHold` 10 s, written down
there as a choice, not a measurement) sends video only after the round trip
has stayed steady 10 s, which with the first sample comes 12 s after
connecting (e5mp1 P2-blocked: connected 02:55:31.1, video sent 02:55:43.2).
On P2 the picture then stutters for 5-7 s more (freezes of 0.7-4.3 s
between 15 and 22 s after placing).

## Call length matched (`e5m_length.sh`, e5mlP2r1-3, e5mlP3r1-3)

WhatsApp's P2 call ran 268 s, its P3 call 188 s; E5 matched ran about 183 s.
Rerun relayed with the window matched (P2 268-269 s, P3 191 s), the rest
as E5 matched; both phones' direct-route drops counted 1 and 1 each call.

| | WhatsApp | Ours, 3 calls | Connected window | Verdict |
|---|---|---|---|---|
| P2 | 4.14 | 4.90, 59.97, 5.09 | 4.11, 59.97, 4.45 | fail |
| P3 | 5.61 | 5.73, 5.68, 5.70 | 3.85, 3.79, 3.84 | fail by 0.07-0.12 |

## Found: Bob's video stopped for the whole call (e5mlP2r2)

Bob's encoder made 5 frames when the guard started video (12 s after
connecting) and none after, for 4 minutes. His video stream kept sending
packets (2,266 by the end) with no picture in them: its media bytes stayed
at 4,139 while only header bytes grew. Alice asked once for a fresh picture
(one PLI, counted on both sides); none came. Bob's bandwidth estimate fell
from 304 to 57 kbit/s the moment video started, rose to 121 kbit/s by 20 s,
then stayed at exactly 121,281 bit/s to the end, on a 300 kbit/s link with
a steady 0.21-0.24 s round trip. The app said "held" (no new frames) from
17 s and never cleared; the guard never stopped the video, because the
round trip stayed normal. Alice's own video stalled the same way at the
same moment (10 frames, 13-20 s after connecting) and came back by 30 s.

The app asks libwebrtc to pause video when the estimate is below the
video's minimum (`googSuspendBelowMinBitrate`). Pausing and never resuming
fits these numbers, but the stats do not say whether the video was paused;
unmeasured. Seen in 1 of 24 window-capture video calls on P2 and P3 (E5
matched and these). Correction: calls51nat (whole-screen capture) is not
the same thing; its video went held 18 s before hang-up after flowing, so
no earlier call stalled from the start.

## Not measured

Whether a shorter `startHold` keeps P1 safe. On P1 the guard's sound-only
verdict ("weak") came 6-20 s after connecting in 46 of 135 phone-calls, and
in 89 it started video instead (all runs, all arrangements; in the E5
shape-only-Alice runs, Alice's guard 18 of 49 and Bob's 0 of 7). P4's 19 of
51 calls ending held are not examined.

**2026-12-04: WhatsApp frozen references changed to 14.14 / 6.13 / 6.93** (P1 / P2 / P3). The 11.68 / 4.14 / 5.61 crop counted WhatsApp's own ringing camera, self-view, timer and buttons as motion before its remote picture came; ours count that time as frozen. Reread like ours: lab/baseline/whatsapp_frozen_remote_only.py, lab/e5/RESULTS-video-start.md (last sections). table.py reads the new numbers; every E5 table was rebuilt. Verdicts above are as judged at the time.
Against them: P2 4.90 and 5.09 pass, the 59.97 call fails (median 5.09, pass); P3 5.68-5.73 pass.

**2026-12-08 correction (fourth independent review).** WhatsApp's P2 hang-up line was written by hand ("hangup_manual_tap", whole seconds) 5 s after the hang-up seen on its recording: end button pressed at 271.89 s, picture gone at 272.24 s, chat screen from about 272.4 s; the old end, 277.09 s, counted the chat screen. Ended at 271.89 s, WhatsApp P2 read like ours is 5.55 s/min (was 6.13); the reference crop 3.64 (was 4.14). P1 (14.14) and P3 (6.93) are unchanged; their hang-up lines come from the driver and match their stills (lab/baseline/whatsapp_frozen_check.py, HANGUP_SEEN). Frozen time is heaviest at a call's start, so a shorter call reads higher: table.py now compares each call with WhatsApp over the same length from its tap, and gives no verdict when our call is longer than WhatsApp's (wa_frozen_same_length; refusal shown on a 300 s P2 call). WhatsApp P2 over 183 s is 7.55 s/min; P3 over 186 s about 7.0. Every E5 table rebuilt by lab/e5/rebuild_tables.sh (results/rebuild_2026-12-08.log).
In the minute table, WhatsApp P2 ran 263 s, not 268 s; its last part is 23 s at 3.3 s/min, not 28 s at
8.2 (the extra 5 s held a 2.57 s freeze of the chat screen after hang-up; whatsapp_frozen_check.txt).
The length-matched calls were made to the old lengths and are longer than WhatsApp's (P2 268 s against
263 s, P3 191 s against 188 s), so table.py gives no verdict (results/e5ml.md). Cut to WhatsApp's length
from the placed time (lab/e5/e5ml_same_length.py, results/e5ml_same_length.txt): P2 5.01, 59.97, 5.19
against 5.55 (median 5.19 passes; 2 of 3 under); P3 5.83, 5.79, 5.81 against 6.93 (all three under).
The 2026-12-04 line's "4.90 and 5.09 pass" compared 268 s calls with a 268 s window that ran past
WhatsApp's hang-up.
