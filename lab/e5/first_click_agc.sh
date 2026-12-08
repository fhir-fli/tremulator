#!/usr/bin/env bash
# Is Bob's automatic gain control what turns his first click down when
# nobody is talking? (2026-12-08, after the independent review of
# RESULTS-first-click.md: with no speech, or with the echo canceller off,
# the first click still arrived at 0.31-0.68 of its sent level in 6 of 8
# calls, later clicks at 0.87-1.09; first_click_levels.py.)
# Hypothesis, written before the run: with autoGainControl off on Bob, the
# first click arrives at about the later clicks' level (0.87 or more of
# sent) in no-speech calls; with it on (arm Q again), at 0.31-0.68.
# (Review 8, 2026-12-08: "arm Q again" is not a replicate of fcQ1-4. Those
# ran on the 2026-11-30 build, without the 2026-12-03 default field trials,
# at 61-80 ms click delay; fcG and fcQ2x ran on the 2026-12-08 build at
# 108-203 ms. G against Q2x is like for like; Q2x against Q is not.)
# One variable: Bob's autoGainControl (arm G off, arm Q2 on), Alice silent,
# everything else as first_click_ab.sh arm Q. Arms alternate on one build,
# four calls each; the first call builds the app. A label already holding a
# measured call is skipped. Levels afterwards:
#     python3 lab/e5/first_click_levels.py fcG1 ... fcQ24 > lab/e5/results/first_click_agc_levels.jsonl
#
#     bash lab/e5/first_click_agc.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
B="--profiles none --call-s 60 --shape-only alice --clicks-from bob --no-video --skip-build"
code=0
build=yes
done_() { [ -s "lab/gate2/results/$1.jsonl" ] && grep -q '"clicks_sent"' "lab/gate2/results/$1.jsonl"; }
for n in 1 2 3 4; do
  for arm in G Q; do
    if [ "$arm" = G ]; then label="fcG$n"; extra="--bob-audio-off autoGainControl"
    else label="fcQ2$n"; extra=""; fi
    if done_ "$label"; then echo "first_click_agc.sh $label: done before, skipped"; build=""; continue; fi
    args=$B; [ -n "$build" ] && args=${B/--skip-build/}; build=""
    python3 lab/gate2/calls.py --label "$label" $args $extra || code=$?
    echo "first_click_agc.sh $label: done (code so far $code)"
  done
done
exit "$code"
