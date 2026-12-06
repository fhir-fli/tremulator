#!/usr/bin/env bash
# E5 matched's relayed video rows (lab/e5/e5def_run.sh: P1-P3 blocked, 3
# passes, 3-minute calls, clicks from Bob) with the field phone a real
# Android phone, the Pixel 7, through pixel_call.py. Shaping checked first
# (pixel_call.py --validate, results/pxv.jsonl: pings 168-690 ms over the
# unshaped 60-74 ms for P2, P1, P3's 200, 400, 700).
#
#     bash lab/gate2/pixel_e5.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
code=0
for n in 1 2 3; do
  for p in P2-blocked P3-blocked P1-blocked; do
    label="pxe$n"
    if [ -s "lab/gate2/results/$label.jsonl" ] && grep -q "\"profile\": \"$p\"" "lab/gate2/results/$label.jsonl"; then
      echo "pixel_e5.sh $label $p: done before, skipped"; continue
    fi
    timeout 1200 python3 lab/gate2/pixel_call.py --label "$label" --profile "$p" --call-s 180 --webrtc-log info || code=$?
    echo "pixel_e5.sh $label $p: done (code so far $code)"
  done
done
echo "pixel_e5.sh exit $code"
exit "$code"
