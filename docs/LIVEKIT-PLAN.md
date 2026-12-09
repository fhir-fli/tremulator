# Plan: LiveKit calls measured against ours and WhatsApp

Written 2026-12-08, after Grey agreed LiveKit should be tested. **Awaiting
Grey's go; nothing below has run.**

## The question

Do LiveKit's calls, end-to-end encrypted, hold up on bad links at least as
well as ours and WhatsApp's? If they do, our own call code could give way to
LiveKit's, with our MLS keys feeding its encryption.

**Hypothesis, written before any run:** on P1-P3, relay position, 3-minute
calls, LiveKit's frozen video per minute at WhatsApp's same length is at or
under ours (e5def: P2 6.53, 4.93, 4.80; P3 5.42, 5.40, 6.03) and its voice
delay is no worse than ours. No direction is predicted for P1, where ours
stays frozen at 60 s/min (stills policy).

## What is compared, like for like

| | Ours (arm O) | LiveKit (arm L) |
|---|---|---|
| Package | tremulator_calls as shipped 2026-12-03 defaults | livekit_client 2.15.0 (read 2026-12-08), E2EE on, shared key |
| Calling engine | flutter_webrtc 1.6.3, our patch | flutter_webrtc 1.7.0 (pinned by livekit_client) |
| Where media goes | through the TURN relay (relay-forced, as e5def) | through the LiveKit server, run where the TURN relay runs |
| Network | P1-blocked, P2-blocked, P3-blocked, Alice's link shaped | same |
| Inputs | Bob clicks, Alice speech, split screen, Bob video, 180 s | same |
| Measures | frozen s/min (Alice's screen, placed window), WhatsApp same-length verdict (table.py), voice delay, clicks heard, time to connect | same, same scripts |

Known confound: the calling engine version differs (1.6.3 vs 1.7.0). If
LiveKit wins, a follow-up runs ours on 1.7.0 to see how much of the gap is
the engine. LiveKit runs with its own defaults; our field trials are not
applied to it.

The encryption key in the lab is a random 32 bytes per call, given to both
phones. Feeding it from our MLS group is built only if LiveKit wins.

## Steps

1. **Can it run here at all.** A lab app (lab/livekit/app, Flutter Linux,
   livekit_client 2.15.0) joins a LiveKit server in Docker with E2EE on.
   Frame encryption for Linux lives in flutter_webrtc's shared C++
   (common/cpp/src/flutter_frame_cryptor.cc); whether it works on Linux
   desktop is unknown until this step. If it does not, stop and report.
2. **Prove the encryption check catches plain frames.** One call with E2EE
   off: the lab's plaintext scan of the server-side capture must find the
   test pattern. Then one with E2EE on: it must not.
3. **Wire it into the lab.** calls.py gains `--media livekit`: starts the
   pinned livekit-server image in the relay's place, makes join tokens, and
   runs the lab app on both phones with the same click, speech and pattern
   inputs. Shaping, recording and analysis are unchanged.
4. **Runs.** P1-P3, three passes per arm, arms alternating call by call on
   one build day (the video-start runs in blocks taught this): 18 calls,
   about 3 hours.
5. **Table and review.** table.py rows for both arms against WhatsApp's
   same-length numbers; an independent reviewer checks before I report.

## Files

New: lab/livekit/app/ (lab app), lab/livekit/Dockerfile.livekit,
lab/livekit/run.sh, lab/livekit/RESULTS.md. Changed: lab/gate2/calls.py
(`--media livekit`), lab/gate2/labkit.py (start and stop the LiveKit
container). The shipped packages are not touched.

## Decision rule

LiveKit replaces our call layer only if arm L is at or under arm O and
WhatsApp's same-length figure on P2 and P3 frozen time, with voice delay no
worse. Otherwise ours stays and the result is recorded in DECISIONS.md.

## Constraints

Docker runs reuse the lab's existing networks. fhirant's image is not
touched. Nothing plays on the laptop. Downloads: the livekit-server Docker
image and the livekit_client package.

## Rerun with the settings matched (2026-12-09)

Grey, on lkl1-6: "it doesn't sound at all fair... same numbers, same
amounts, same speeds". The table above matched the network, inputs and
scoring but not the settings: ours ran as tuned on these links, LiveKit on
its factory settings, and only the engine version was named as a
confound. lab/livekit/PARITY.md now lists every knob either app sets and
matches each one, or names it as an architecture difference with what
LiveKit does in its place. Both apps run on flutter_webrtc 1.7.0 with our
patch (the engine confound above is gone). Runner lab/livekit/run_fair.sh,
labels lko7-9 / lkl7-9, same design and decision rule as step 4.
