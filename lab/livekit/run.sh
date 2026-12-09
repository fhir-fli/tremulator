#!/usr/bin/env bash
# LiveKit against ours (docs/LIVEKIT-PLAN.md step 4). Three passes; in
# each, P1-P3 relayed (`-blocked`), one 3-minute call per arm per profile,
# e5def's arrangement (lab/e5/e5def_run.sh): Alice's link shaped, Bob
# clicks, Alice talks, split screen, both cameras. Arm O is our app on its
# shipped defaults; arm L is the LiveKit lab app through livekit-server
# with end-to-end encryption on. The arms alternate call by call, as the
# plan says, and which goes first alternates by profile (O L, L O, O L,
# ...). Then both tables against WhatsApp's same-length numbers.
#
# Labels lko4-6 / lkl4-6: the first set (lko1-3, lkl1-3) alternated by
# pass and its LiveKit app published before logging `connected` and could
# hang at hang-up (lab/livekit/RESULTS.md, review 2026-12-08).
#
#     bash lab/livekit/run.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
M="--call-s 180 --shape-only alice --clicks-from bob --alice-speech --split-screen --bob-video"
done_call() {  # label profile: that call has a measured voice result
  python3 - "$1" "$2" <<'PY'
import json, os, sys
p = f"lab/gate2/results/{sys.argv[1]}.jsonl"
ok = False
if os.path.exists(p):
    for l in open(p):
        r = json.loads(l)
        if r.get("profile") == sys.argv[2] and (r.get("voice") or {}).get("clicks_sent"):
            ok = True
sys.exit(0 if ok else 1)
PY
}
code=0
build_o=""  # the first arm O call builds our app and the phone image
build_l=""  # the first arm L call builds the LiveKit app on that image
one() {  # arm label profile
  local arm=$1 label=$2 prof=$3 extra=""
  if done_call "$label" "$prof"; then echo "run.sh $label $prof: already done, skipped"; return; fi
  local r=lab/gate2/results/$label/$prof
  [ -e "$r" ] && mv "$r" "$r-incomplete-$(date +%Y%m%d%H%M%S)"
  if [ "$arm" = L ]; then
    extra="--media livekit $build_l"
    build_l="--skip-build"
  else
    extra="$build_o"
    build_o="--skip-build"
  fi
  python3 lab/gate2/calls.py --label "$label" --profiles "$prof" $M $extra || code=$?
  echo "run.sh $label $prof: done (code so far $code)"
}
k=0
for n in 4 5 6; do
  for prof in P1-blocked P2-blocked P3-blocked; do
    if [ $((k % 2)) = 0 ]; then
      one O "lko$n" "$prof"; one L "lkl$n" "$prof"
    else
      one L "lkl$n" "$prof"; one O "lko$n" "$prof"
    fi
    k=$((k + 1))
  done
done
python3 lab/e5/table.py --name=lko2nd lko4 lko5 lko6 || code=$?
python3 lab/e5/table.py --name=lkl2nd lkl4 lkl5 lkl6 || code=$?
echo "run.sh tables: done (code $code)"
exit "$code"
