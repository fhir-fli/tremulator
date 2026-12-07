#!/usr/bin/env bash
# Voice delay at the Pixel through the air (RESULTS-pixel.md): pixel_e5.sh's
# nine relayed calls (P1-P3 blocked, 3 passes, 3-minute calls, a click from
# Bob every 10 s) with --voice: the laptop's own microphone hears the
# Pixel's loudspeaker, call volume 15 during the call, restored after.
# Makes noise: run only with Grey's go and the Pixel beside the laptop's
# microphone (2026-12-07).
#
#     bash lab/gate2/pixel_voice.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
code=0
for n in 1 2 3; do
  for p in P2-blocked P3-blocked P1-blocked; do
    label="pxvd$n"
    if [ -s "lab/gate2/results/$label.jsonl" ] && grep -q "\"profile\": \"$p\"" "lab/gate2/results/$label.jsonl"; then
      echo "pixel_voice.sh $label $p: done before, skipped"; continue
    fi
    timeout 1200 python3 lab/gate2/pixel_call.py --label "$label" --profile "$p" --call-s 180 --webrtc-log info --voice || code=$?
    echo "pixel_voice.sh $label $p: done (code so far $code)"
  done
done
echo "pixel_voice.sh exit $code"
exit "$code"
