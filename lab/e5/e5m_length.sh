#!/usr/bin/env bash
# E5 matched, call length matched too. WhatsApp's P2 call ran 263 s and its
# P3 call 188 s, tap to hang-up (lab/baseline/results/whatsapp_frozen_check.txt;
# P2 was read as 268 s until 2026-12-08, when its hand-written hang-up line
# was found 5 s late, and e5mlP2r1-3 were run at that length, so table.py
# gives them no verdict; lab/e5/e5ml_same_length.py cuts them to 263 s).
# A call longer than WhatsApp's gets no verdict, so --call-s is set to land
# just under it;
# E5 matched ran every call 180 s from connect, a placed-to-hang-up window
# of about 183 s. Nearly all our frozen time is in the call's first 25 s,
# so the length changes the per-minute figure. Same arguments as
# e5m_run.sh's video passes, relayed rows only (the judged ones), with
# --call-s set so the window ends just under WhatsApp's: P2 257 s, P3 182 s
# (connect comes 3-6 s after placing; e5mlP3 at 185 s ran 191 s placed to
# hang-up, over WhatsApp's 187.85). Three passes; a pass already measured is skipped.
#
#     bash lab/e5/e5m_length.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
M="--shape-only alice --clicks-from bob --alice-speech --split-screen --bob-video --skip-build"
code=0
done_() { [ -s "lab/gate2/results/$1.jsonl" ] && grep -q '"clicks_sent"' "lab/gate2/results/$1.jsonl"; }
for n in 1 2 3; do
  for pc in P2-blocked:257 P3-blocked:182; do
    p=${pc%%:*}; s=${pc##*:}; label="e5ml${p%%-*}r$n"
    if done_ "$label"; then echo "e5m_length.sh $label: done before, skipped"; continue; fi
    python3 lab/gate2/calls.py --label "$label" --profiles "$p" --call-s "$s" $M || code=$?
    echo "e5m_length.sh $label: done (code so far $code)"
  done
done
exit "$code"
