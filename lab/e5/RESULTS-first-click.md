# Why Bob's first click was lost (2026-11-29)

E5 matched (RESULTS-E5m.md, found 1): Bob's first click, 5 s after the call
connects, was lost in 22 of 24 calls. Across every earlier run it was lost
in 26 of 315 calls clicked from Alice with Bob silent, and 30 of 33 clicked
from Bob with Alice talking.

Script `first_click_ab.sh`; raw files `lab/gate2/results/fc*`. Unshaped
link, sound-only, 60 s calls (5 clicks), clicks from Bob, one variable per
arm, arms alternating:

| Arm | Alice's speech | Bob's echo canceller | First click lost | Later clicks lost | Delay, later clicks |
|---|---|---|---|---|---|
| S (fcS1-8) | on | on (app default) | 8 of 8 | 0 of 32 | 60-82 ms |
| Q (fcQ1-4) | off | on | 0 of 4 | 0 of 16 | 61-80 ms |
| E (fcE1-4) | on | off | 0 of 4 | 0 of 16 | 49-65 ms |

fcS5-8 and fcE1-4 ran on the same build; Bob's app logged the settings the
plugin applied (`audio-settings` in bob.jsonl: `echoCancellation: false`
in arm E, true in arm S).

So the cause is measured: Bob's software echo canceller (libwebrtc, on by
default for `audio: true`) silences Bob's first click while Alice's speech
is coming out of his speaker.

## It is the first sound, not a stretch of time (`first_click_lead.sh`)

Arm S again, 40 s calls, with the click track started 0-10 s after connect
(`--click-lead`), three calls each. `first_click_farend.py` reads how loud
Alice's speech was at Bob's speaker within 0.2 s of each click (peak,
fraction of full scale; `first_click_farend.jsonl`).

| First click, s after connect | First click | Alice's speech at that moment | Second click |
|---|---|---|---|
| 5.5 | lost 3 of 3 | 0.18-0.19 | heard 3 of 3 (0.40) |
| 7.5 | lost 3 of 3 | 0.50-0.57 | heard 3 of 3 (0.14-0.18) |
| 9.5 | lost 3 of 3 | 0.67-0.69 | lost 2 of 3 (0.63-0.67) |
| 11.5 | heard 3 of 3 | 0.04-0.06 (a pause) | heard 3 of 3 (0.77-0.81) |
| 13.5 | lost 3 of 3 | 0.26 | heard 3 of 3 (0.34-0.38) |
| 15.5 | lost 3 of 3 | 0.40-0.41 | heard 3 of 3 (0.75-0.79) |

At 15.5 s a first click was lost 3 of 3 while, in the 5.5 s calls, the
second click at the same 15.5 s, over the same speech, was heard 3 of 3.
So it is not a time after connect: Bob's first sound is muted when it
lands while Alice is talking, and heard when it lands in her pause. In
arm S all 32 later clicks were heard over speech at 0.25-0.81. The second
click at 19.5 s lost 2 of 3 times is the one exception; why is unmeasured.

Not measured: whether a real phone does the same. The lab's speaker and
microphone are separate null sinks, so there is no echo for the canceller
to find; phones use the platform's own echo canceller.
