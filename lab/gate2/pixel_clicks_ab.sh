#!/usr/bin/env bash
# One variable: Bob's clicks. pxe1-3 (3-minute P2-blocked calls with clicks)
# froze 7.80/59.85/7.56 s/min; pxs1-24 (265 s, silent, after a factory
# reset) median 5.20. Same 3-minute P2-blocked call as pxe (pixel_e5.sh),
# clicks on or off, order c s s c c s so neither arm runs all first.
# Call volume 1 of 15 in both arms (Grey agreed to faint clicks, 2026-12-07),
# set back after. Measure: frozen_alice_view_placed_to_hangup, as pxe.
#
#     bash lab/gate2/pixel_clicks_ab.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
code=0
n=0
for arm in clicks silent silent clicks clicks silent; do
  n=$((n + 1))
  label="pxk$n-$arm"
  if [ -s "lab/gate2/results/$label.jsonl" ]; then
    echo "pixel_clicks_ab.sh $label: done before, skipped"; continue
  fi
  extra=""
  [ "$arm" = silent ] && extra="--no-clicks"
  timeout 1200 python3 lab/gate2/pixel_call.py --label "$label" --profile P2-blocked --call-s 180 \
    --webrtc-log info --call-volume 1 $extra || code=$?
  echo "pixel_clicks_ab.sh $label: done (code so far $code)"
done
echo "pixel_clicks_ab.sh exit $code"
exit "$code"
