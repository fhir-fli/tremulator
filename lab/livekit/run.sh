#!/usr/bin/env bash
# LiveKit against ours (docs/LIVEKIT-PLAN.md step 4). Each pass is one call
# per profile per arm, P1-P3 relayed, 3-minute calls, e5def's arrangement
# (lab/e5/e5def_run.sh): Alice's link shaped, Bob clicks, Alice talks,
# split screen, both cameras. Arm O is our app on its shipped defaults;
# arm L is the LiveKit lab app through livekit-server with end-to-end
# encryption on. The arms alternate, and which goes first alternates by
# pass (O L, L O, O L), all on one build. Then both tables against
# WhatsApp's same-length numbers.
#
#     bash lab/livekit/run.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
M="--call-s 180 --shape-only alice --clicks-from bob --alice-speech --split-screen --bob-video"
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
build_o=""  # the first arm O call builds our app and the phone image
build_l=""  # the first arm L call builds the LiveKit app on that image
one() {  # arm label
  local arm=$1 label=$2 extra=""
  if complete "$label" "$P"; then echo "run.sh $label: already complete, skipped"; return; fi
  local r=lab/gate2/results stamp
  stamp=$(date +%Y%m%d%H%M%S)
  [ -e "$r/$label.jsonl" ] && mv "$r/$label.jsonl" "$r/$label-incomplete-$stamp.jsonl"
  [ -e "$r/$label" ] && mv "$r/$label" "$r/$label-incomplete-$stamp"
  if [ "$arm" = L ]; then
    extra="--media livekit $build_l"
    build_l="--skip-build"
  else
    extra="$build_o"
    build_o="--skip-build"
  fi
  python3 lab/gate2/calls.py --label "$label" --profiles "$P" $M $extra || code=$?
  echo "run.sh $label: done (code so far $code)"
}
for n in 1 2 3; do
  if [ "$n" = 2 ]; then
    one L "lkl$n"; one O "lko$n"
  else
    one O "lko$n"; one L "lkl$n"
  fi
done
python3 lab/e5/table.py --name=lko lko1 lko2 lko3 || code=$?
python3 lab/e5/table.py --name=lkl lkl1 lkl2 lkl3 || code=$?
echo "run.sh tables: done (code $code)"
exit "$code"
