# Why Bob's first click was lost (2026-11-29)

E5 matched (RESULTS-E5m.md, found 1): Bob's first click, 5 s after the call
connects, was lost in 22 of 24 calls. Across every earlier run it was lost
in 51 of 492 calls clicked from Alice with Bob silent (6 of them calls where
every click was lost), and 30 of 33 clicked from Bob with Alice talking
(first_click_census.py, results/first_click_census.jsonl). Corrected
2026-12-08: first written "26 of 315", which no script produced and no split
of the raw data reproduces. The 33 are 24 E5 matched calls, 2 from an
incomplete run and 7 check calls, across profiles.

Script `first_click_ab.sh`; raw files `lab/gate2/results/fc*`. Unshaped
link, sound-only, 60 s calls (5 clicks), clicks from Bob, one variable per
arm. Corrected 2026-12-08: the arms did not all alternate. The script ran two
phases: fcS1-4 alternating with fcQ1-4, then, on a rebuilt app, fcE1-4
alternating with fcS5-8. So Q is compared with S1-4 (first click lost 4 of 4
against 0 of 4; Fisher exact, one-sided, p = 1/70 = 0.014) and E with S5-8
(the same, p = 0.014); "8 of 8" pools two builds. Four calls per arm.
calls.py was also edited between fcS2 and fcQ2 (an uncommitted change, later
in bf19d209); with no `--bob-audio-off` it adds nothing to Bob's command, so
it does not change the S/Q comparison.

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

Corrected 2026-12-08 (independent review): "heard" here is the detector's,
which passes a click at 0.25 of its sent level or more. Measured as the
click's own tone at Alice over what Bob sent (first_click_levels.py,
results/first_click_levels.jsonl), the first click is turned down in every
arm, not only S:
- S: 0.008-0.012 (about 40 dB down: near silence), all 8.
- Q (no speech): 0.31, 0.32, 0.34, 0.68.
- E (echo canceller off): 0.31, 0.37, 0.61, 1.01.
- Later clicks, all arms: 0.87-1.09.
So what is measured is: Alice's speech with Bob's echo canceller on takes
the first click to near silence; without either, the first click still
arrives at about a third of its level in 6 of 8 calls. That second loss is
not explained; its cause is unmeasured (one candidate, the gain control left
on in every arm, is untested). At a 0.4 bar the "0 of 4" rows would read Q
3 of 4 and E 2 of 4 lost.

## It is the first sound, not a stretch of time (`first_click_lead.sh`)

Arm S again, 40 s calls, with the click track started 0-10 s after connect
(`--click-lead`), three calls each (first click 5.41-5.78 s after Bob's
connected event, so lead + 5.5 s). `first_click_farend.py` reads how loud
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
arm S all 32 later clicks were heard over speech at 0.25-0.81 (0.26-0.81
on recheck, 2026-12-08). The second
click at 19.5 s lost 2 of 3 times is the one exception; why is unmeasured.

Corrected 2026-12-08 (independent review, first_click_levels.jsonl):
- The lead calls are not arm S's condition for later clicks: the lead-0
  second click (15.5 s) arrived at 0.51-0.85 of sent, arm S's second click at
  1.03-1.04. Comparing the lead table with arm S's later clicks, as above,
  is not like for like.
- Muting depth varies: lost first clicks arrive at 0.003-0.012 at leads 0, 2
  and 4, 0.13-0.16 at lead 8 (13.5 s) and 0.03-0.04 at lead 10 (15.5 s).
- Alice's speech is the same loop in every call, so each lead puts the
  click at one fixed point in it. "Heard when it lands in her pause" rests
  on that one point (lead 6, 3 calls; first clicks at 0.34-0.68 there, so
  turned down even then).

Not measured: whether a real phone does the same. The lab's speaker and
microphone are separate null sinks, so there is no echo for the canceller
to find; phones use the platform's own echo canceller.

## Is it Bob's gain control? Not shown (2026-12-08, `first_click_agc.sh`)

Hypothesis written before the run (in the script): with Bob's
autoGainControl off, the first click in a no-speech call arrives at about
the later clicks' level (0.87 of sent or more); with it on, at 0.31-0.68 as
in arm Q. One variable, arms alternating on one build, four calls each,
no speech, everything else as arm Q's script. Bob's app logged the settings it
applied: autoGainControl false, echoCancellation and noiseSuppression true
in arm G. Levels: `first_click_levels.py` (results/first_click_agc_levels.jsonl).

| Arm | First click, heard / sent | Later clicks | Clicks heard |
|---|---|---|---|
| G, gain control off (fcG1-4) | 0.91, 0.91, 0.91, 0.22 | 0.95-0.98 | 5, 5, 5, 4 of 5 (fcG4's first lost) |
| Q again, gain control on (fcQ21-24) | 0.99, 0.31, 0.58, 0.39 | 1.02-1.09 | 5 of 5 each |

First click at 0.87 or more: 3 of 4 with gain control off, 1 of 4 with it
on (Fisher exact, one-sided, p = 17/70 = 0.24). Not shown either way: each
arm has a call that goes against the hypothesis (fcG4 at 0.22, fcQ21 at
0.99). The first click's turn-down with no speech stays unexplained; more
calls per arm would be needed to tell, and that is not run. Gain control off
also left later clicks a little lower (0.95-0.98 against 1.02-1.09).

During this work, the first attempt (before any call) started rebuilding
fhirant's own server image from its working tree, because the lab's build
step did that whenever `--keep-server` was not given. It was stopped before
the build finished; fhirant:latest is unchanged (968bddd153ac). The lab now
never rebuilds that image (labkit.py build_server, 683f6e44).

Correction (review 8, 2026-12-08): "Q again" is not a replicate of arm Q.
fcQ1-4 ran on the 2026-11-30 build, which logged no audio-settings line
(gain control on there is the default, not logged), without the default
field trials added 2026-12-03, at 61-80 ms click delay. fcG1-4 and
fcQ21-24 ran on the 2026-12-08 build at 108-203 ms. Only G against Q2x is
like for like. The hypothesis took its 0.31-0.68 range from old Q, which
turned the first click down in 4 of 4 calls against 3 of 4 in Q2x; that
difference may come from the build, the trials or the delay, and is not
measured. The reviewer's own reading of the click tone (30 ms frames)
gave the same split, 3 of 4 against 1 of 4, with fcG3 at 0.875, on the bar.
