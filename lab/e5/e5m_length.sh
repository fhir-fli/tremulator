#!/usr/bin/env bash
# E5 matched, call length matched too. WhatsApp's P2 call ran 268 s and its
# P3 call 188 s, tap to hang-up (lab/baseline/results/whatsapp_frozen_check.txt);
# E5 matched ran every call 180 s from connect, a placed-to-hang-up window
# of about 183 s. Nearly all our frozen time is in the call's first 25 s,
# so the length changes the per-minute figure. Same arguments as
# e5m_run.sh's video passes, relayed rows only (the judged ones), with
# --call-s set so the window matches: P2 265 s, P3 185 s (connect comes
# about 3 s after placing). Three passes; a pass already measured is skipped.
#
#     bash lab/e5/e5m_length.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
M="--shape-only alice --clicks-from bob --alice-speech --split-screen --bob-video --skip-build"
code=0
done_() { [ -s "lab/gate2/results/$1.jsonl" ] && grep -q '"clicks_sent"' "lab/gate2/results/$1.jsonl"; }
for n in 1 2 3; do
  for pc in P2-blocked:265 P3-blocked:185; do
    p=${pc%%:*}; s=${pc##*:}; label="e5ml${p%%-*}r$n"
    if done_ "$label"; then echo "e5m_length.sh $label: done before, skipped"; continue; fi
    python3 lab/gate2/calls.py --label "$label" --profiles "$p" --call-s "$s" $M || code=$?
    echo "e5m_length.sh $label: done (code so far $code)"
  done
done
exit "$code"
