#!/usr/bin/env bash
# How long Bob's echo canceller mutes him while Alice talks. Arm S of
# first_click_ab.sh (Alice's speech on, app defaults, unshaped, clicks from
# Bob) with the click track started LEAD s after connect, so the first
# click lands about LEAD + 5.5 s in (measured 5.41-5.78 s after Bob's
# connected event; first written "LEAD + 6 s", corrected 2026-12-08). The
# first version of RESULTS-first-click.md read this as a time after connect
# ("muted 7 s after connect, not 17 s"); its second version withdrew that. Leads 0-10 s, three rounds, interleaved;
# a label already holding a measured call is skipped.
#
#     bash lab/e5/first_click_lead.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
B="--profiles none --call-s 40 --shape-only alice --clicks-from bob --alice-speech --no-video --skip-build"
code=0
done_() { [ -s "lab/gate2/results/$1.jsonl" ] && grep -q '"clicks_sent"' "lab/gate2/results/$1.jsonl"; }
for n in 1 2 3; do
  for lead in 0 2 4 6 8 10; do
    label="fcL${lead}r$n"
    if done_ "$label"; then echo "first_click_lead.sh $label: done before, skipped"; continue; fi
    python3 lab/gate2/calls.py --label "$label" $B --click-lead "$lead" || code=$?
    echo "first_click_lead.sh $label: done (code so far $code)"
  done
done
exit "$code"
