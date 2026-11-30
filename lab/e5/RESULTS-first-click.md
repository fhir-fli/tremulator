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
default for `audio: true`) silences what Bob says in the first seconds of
the call while Alice's speech is coming out of his speaker. By the second
click (about 17 s after connecting) it no longer does.

Not measured: how long the silencing lasts (only that it covers 7 s and
not 17 s after connect); whether a real phone does the same (the lab's
speaker and microphone are separate null sinks, so there is no echo for
the canceller to find; phones use the platform's own echo canceller).
