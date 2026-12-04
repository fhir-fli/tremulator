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
