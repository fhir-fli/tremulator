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

## Numbers (medians of 3)

| Profile | Measure | Ours | LiveKit | WhatsApp, same length |
|---|---|---|---|---|
| P1 | clicks heard | 14, 15, 17 of 17 | 0 of 13, 0 of 17, 0 of 16 | - |
| P1 | voice delay ms | 3,666 | none measured | - |
| P2 | Alice frozen s/min (Bob's picture) | 4.95 (pass, 3 of 3) | 57.74 (fail, 0 of 3) | 7.54 |
| P2 | Bob frozen s/min | 4.86 | 57.83 | - |
| P2 | voice delay ms | 310 | 9,137 (18,273, 228, 9,137) | - |
| P2 | clicks heard | 16, 15, 16 of 17 | 5, 2, 10 of 17 | - |
| P3 | Alice frozen s/min | 6.26 (pass, 2 of 3) | 59.05 (fail, 0 of 3; one call 8.44) | 6.97 |
| P3 | Bob frozen s/min | 6.16 | 58.33 | - |
| P3 | voice delay ms | 593 | 469 | - |
| P3 | clicks heard | 15, 16, 16 of 17 | 15, 14, 15 of 17 | - |

Our app's P2 now passes against WhatsApp (it failed in the first set, D19).

## What happened in LiveKit's calls

**P1.** Alice's video never published: "TrackPublishException: Failed to
publish track" in all 3 calls (lkl8 her sound too). Her connection to the
server reconnected 10-13 times per call. No click reached Bob.

**P2.** 19-24 reconnect attempts per call on Alice's side; Bob left and
rejoined her view 2-3 times in 2 of the 3 calls. The calls never settled.

**P3** (no reconnects). Measured in lkl8 and lkl9, from the capture on
Alice's side ([in_breakdown_fair_p3.txt](in_breakdown_fair_p3.txt),
[out_breakdown.py](out_breakdown.py)):

1. About 10 s in, both guards let video start (as ours do).
2. The server then sent Bob's video to Alice at 1.5-2.2 Mbit/s for about
   10 s (lkl9: 2,280 packets of about 1,160 bytes in one 10 s window, 2.2
   Mbit/s; lkl8: 1.5 Mbit/s), into
   her 1 Mbit/s link. In our call the most in any 10 s window at that point
   was 529 kbit/s.
3. Alice's round trip went from 0.70 s to 4.2-5.6 s. Both guards stopped
   video (lkl9 06:53:49-50, lkl8 06:20:12-15).
4. Our guard does not restart video by itself; the person taps to retry
   (video_guard.dart `retry`). In the lab nobody taps, so Bob's picture
   stayed off for the rest of the call: 59 s/min frozen. The round trip was
   back at 0.70 s within 10 s.

So the P3 failure is one burst at video start, sent by the server, and our
guard's no-restart rule turning it into a whole call. Ours did not send
that burst; why (who sets the rate in each design) is not measured here.

## A defect in the LiveKit app (mine)

When the guard stops Alice's own video, `_sendVideo(false)` mutes the track
and sets every encoding inactive. Her stats afterwards (lkl9) still show
layers q and h `active: true` and still encoding: h's frames went 200 to
2,389 and its target rose to 450 kbit/s; she kept sending 715-807 kbit/s on payload type 97
(video or its resends; the SDP was not read) in 60-150 s (
[out_breakdown_fair_p3.txt](out_breakdown_fair_p3.txt)).
Something set the layers active again. LiveKit's own layer control
(dynacast) is the candidate, not tested. Our app does not have this.
It touches what Bob sees of Alice (Bob frozen), not Bob's picture at Alice
(Alice frozen), which is the measure judged against WhatsApp.

## What is not settled

- Why P1 publishing fails and P2 reconnects: not measured yet.
- Whether the server's burst can be set away (the "tune on their end"
  question): next, the server's congestion settings one at a time on P3,
  e.g. `use_send_side_bwe`, probe settings, `min_channel_capacity`.
- The send-guard defect above: fix, prove on one call, then rerun.
