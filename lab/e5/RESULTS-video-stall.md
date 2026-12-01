# Video pausing at its start on P2 (2026-11-29)

Chasing e5mlP2r2 (Bob's video stopped for the whole call,
RESULTS-E5m-length.md). `video_stall.sh`: 24 calls as E5 matched's
P2-blocked, 60 s each, with libwebrtc's own log at info on both phones
(lab_call.dart `--webrtc-log`, calls.py `--webrtc-log`). With the logger
package's default filter the first try wrote 0 bytes on both phones; with
its production filter the same call wrote 276-287 kB each, so the lab sets
the production filter. Raw: `lab/gate2/results/vs1-24`; pauses read from
the logs into `video_stall_pauses.jsonl`.

The whole-call stall did not recur: 0 of 24 (1 of 48 window-capture P2 and
P3 video calls so far).

What did recur: libwebrtc paused the video (its own log: "Video suspend
state changed to: suspended") within 0.5-0.8 s of the guard starting it, in
22 of 24 calls on Bob's phone and 22 of 24 on Alice's.

| Phone | Paused at start | Pause length, s | Median |
|---|---|---|---|
| Bob (the picture Alice's screen is judged on) | 22 of 24 | 0.7-18.9 | 5.9 |
| Alice | 22 of 24 | 0.7-10.0 | 1.0 |

The sequence, the same in each (vs1, Bob): the encoder starts on the
1280x720 window at libwebrtc's start rate of 300 kbit/s and drops its first
frames as too large, stepping down to 320x180 within 0.5 s; libwebrtc sends
its first probe bursts at 600-900 kbit/s on the 300 kbit/s link (probe
result 268 kbit/s); then its estimate falls to 54-93 kbit/s (54,400 bit/s,
the sum of the audio's and video's minimums, in 10 of 22 on Bob's phone),
under what the video needs (minimum 30 kbit/s plus 15 kbit/s protection
over the audio), and the video is paused until the estimate climbs back.
The pauses fall where the 5-7 s stutter after the picture first shows on
P2 does (RESULTS-E5m-length.md); the two were not timed against each other
call by call.

Why the estimate falls right after a probe that measured 268 kbit/s is not
measured; the log shows the fall, not its cause. Whether e5mlP2r2 was this
pause never ending, or something else, is unknown: it ran without the log.

Followed up in RESULTS-video-start.md (2026-11-30): what trips the pause,
and one change (no probe at video start) that shortens it.
