#!/usr/bin/env bash
# E5 matched's relayed video rows (RESULTS-E5m.md) on the shipped defaults of 2026-12-03
# (faa60607 no probe at video start, 600165ad guard tick slack): no
# bandwidth probe when video starts (RESULTS-video-start.md). libwebrtc's
# first probes are let out at connect, on the sound, instead of waiting for
# the first video packet (WebRTC-Bwe-ProbingBehavior min_packet_size:0),
# and the probe sent when video is added is off
# (WebRTC-Bwe-ProbingConfiguration probe_max_allocation:false). Everything
# else as e5m_run.sh's video passes: P1-P3 relay-forced, three passes,
# 3-minute calls. Then the table, against WhatsApp's numbers.
#
#     bash lab/e5/e5def_run.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
M="--call-s 180 --shape-only alice --clicks-from bob --alice-speech --split-screen --bob-video"
T=""
P=P1-blocked,P2-blocked,P3-blocked
complete() {
  python3 - "$1" "$2" <<'PY'
import json, os, sys
p = f"lab/gate2/results/{sys.argv[1]}.jsonl"
want = set(sys.argv[2].split(","))
got = set()
if os.path.exists(p):
    for l in open(p):
        r = json.loads(l)
        if "voice" in r and (r.get("voice") or {}).get("clicks_sent"):
            got.add(r["profile"])
sys.exit(0 if want <= got else 1)
PY
}
code=0
build=""  # the first call builds the app from this tree (600165ad changed the guard)
for n in 1 2 3; do
  label="e5def$n"
  if complete "$label" "$P"; then echo "e5_noprobe_run.sh $label: already complete, skipped"; continue; fi
  r=lab/gate2/results stamp=$(date +%Y%m%d%H%M%S)
  [ -e "$r/$label.jsonl" ] && mv "$r/$label.jsonl" "$r/$label-incomplete-$stamp.jsonl"
  [ -e "$r/$label" ] && mv "$r/$label" "$r/$label-incomplete-$stamp"
  python3 lab/gate2/calls.py --label "$label" --profiles "$P" $M $T $build || code=$?
  build="--skip-build"
  echo "e5_noprobe_run.sh $label: done (code so far $code)"
done
python3 lab/e5/table.py --name=e5def e5def1 e5def2 e5def3 || code=$?
echo "e5_noprobe_run.sh table: done (code $code)"
exit "$code"
