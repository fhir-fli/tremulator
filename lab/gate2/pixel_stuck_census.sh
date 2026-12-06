#!/usr/bin/env bash
# How often Bob's video to the Pixel stops for good on P2 (RESULTS-pixel.md:
# pxe2 P2 stuck, 1 of 3). The Linux-only count is 0 of 55 on the shipped
# settings (lab/e5/stuck_census.sh, 265 s P2-blocked calls), so this is that
# call with the Pixel as Alice: 24 x 265 s P2-blocked, libwebrtc log at info
# (verbose breaks these calls, pxd1-6). Earpiece, not loudspeaker (Grey 2026-12-06:
# the beeps disturbed the room; screenrecord has no sound, so nothing measured
# hears them). Stuck = vr_stalls.py's rule (found
# pxe2, the known positive). Results: lab/e5/pixel_stuck_census.jsonl.
#
#     bash lab/gate2/pixel_stuck_census.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
OUT=lab/e5/pixel_stuck_census.jsonl
code=0
for n in $(seq 1 24); do
  label="pxs$n"
  if [ -s "lab/gate2/results/$label.jsonl" ]; then echo "pixel_stuck_census.sh $label: done before, skipped"; continue; fi
  timeout 1500 python3 lab/gate2/pixel_call.py --label "$label" --profile P2-blocked --call-s 265 --webrtc-log info --earpiece || code=$?
  python3 lab/e5/vr_stalls.py "$label" >> "$OUT"
  echo "pixel_stuck_census.sh $label: done (code so far $code) $(tail -n 1 "$OUT" | grep -o '"stuck": [a-z]*')"
done
docker rm -f g2c-srv g2c-turn g2c-bob > /dev/null 2>&1
echo "pixel_stuck_census.sh exit $code"
exit "$code"
