#!/usr/bin/env bash
# How often video stops for good on the shipped settings (2026-12-03
# defaults, loss-based estimator v2 on, nothing else changed). Every stuck
# call so far ran no field trials (e5mlP2r2) or loss v2 off (vlb2-4,
# vlbb6); on the shipped settings 0 of 31 (RESULTS-stuck-video.md, review
# section). e5mlP2r2 was a 265 s P2-blocked call (e5m_length.sh), so this is
# that call, 24 times: scs1-24, with libwebrtc's log at info so a stuck call
# can be read. 0 of 24 more would make 0 of 55 on these settings. App and
# lab server images as built 2026-12-04 23:40 (--skip-build, --keep-server).
# Read with: python3 lab/e5/vr_stalls.py scs1 ... scs24
#
#     bash lab/e5/stuck_census.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
M="--keep-server --skip-build --profiles P2-blocked --call-s 265 --shape-only alice --clicks-from bob --alice-speech --split-screen --bob-video --webrtc-log info"
code=0
done_() { [ -s "lab/gate2/results/$1.jsonl" ] && grep -q '"clicks_sent"' "lab/gate2/results/$1.jsonl"; }
for n in $(seq 1 24); do
  label="scs$n"
  if done_ "$label"; then echo "stuck_census.sh $label: done before, skipped"; continue; fi
  python3 lab/gate2/calls.py --label "$label" $M || code=$?
  python3 lab/e5/vr_stalls.py "$label" >> lab/e5/stuck_census.jsonl
  echo "stuck_census.sh $label: done (code so far $code) $(tail -n 1 lab/e5/stuck_census.jsonl | grep -o '"stuck": [a-z]*')"
done
echo "stuck_census.sh exit $code"
exit "$code"
