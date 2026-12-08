#!/usr/bin/env bash
# Why Bob's first click is lost (RESULTS-E5m.md, found 1). Across every past
# run the first click was lost in 51 of 492 calls clicked from Alice with
# Bob silent, and 30 of 33 clicked from Bob with Alice talking (E5 matched;
# first_click_census.py, 2026-12-08; first written "26 of 315", which no
# script produced and no split of the data reproduces).
# Hypothesis: speech arriving at Bob from Alice (what Bob's echo canceller
# hears as far-end sound) mutes Bob's first click. One variable: Alice's
# speech on (arm S) or off (arm Q); everything else as E5 matched, but an
# unshaped link and 60 s sound-only calls (5 clicks). Arms alternate, four
# calls each; a label already holding a measured call is skipped.
#
#     bash lab/e5/first_click_ab.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
B="--profiles none --call-s 60 --shape-only alice --clicks-from bob --no-video --skip-build"
code=0
done_() { [ -s "lab/gate2/results/$1.jsonl" ] && grep -q '"clicks_sent"' "lab/gate2/results/$1.jsonl"; }
for n in 1 2 3 4; do
  for arm in S Q; do
    label="fc$arm$n"
    if done_ "$label"; then echo "first_click_ab.sh $label: done before, skipped"; continue; fi
    extra=""; [ "$arm" = S ] && extra="--alice-speech"
    python3 lab/gate2/calls.py --label "$label" $B $extra || code=$?
    echo "first_click_ab.sh $label: done (code so far $code)"
  done
done
# Phase 2 (phase 1: lost 4 of 4 with Alice's speech, 0 of 4 without):
# is it Bob's echo canceller? Arm E: Alice's speech on, Bob's echo
# cancellation off (--bob-audio-off echoCancellation); arm S again beside
# it on the same build (fcS5-8). The first call builds the app, which now
# logs the microphone settings it applied (audio-settings).
build="--no-skip"
for n in 1 2 3 4; do
  for arm in E S; do
    if [ "$arm" = E ]; then label="fcE$n"; extra="--alice-speech --bob-audio-off echoCancellation"
    else label="fcS$((n + 4))"; extra="--alice-speech"; fi
    if done_ "$label"; then echo "first_click_ab.sh $label: done before, skipped"; build=""; continue; fi
    args=$B; [ -n "$build" ] && args=${B/--skip-build/}; build=""
    python3 lab/gate2/calls.py --label "$label" $args $extra || code=$?
    echo "first_click_ab.sh $label: done (code so far $code)"
  done
done
exit "$code"
