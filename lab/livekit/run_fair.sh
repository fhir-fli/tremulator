#!/usr/bin/env bash
# LiveKit against ours with the settings matched row by row
# (lab/livekit/PARITY.md, branch livekit-fair): both apps on our patched
# flutter_webrtc 1.7.0 with our field trials, LiveKit's sound and video
# settings set to ours, and our video guard in the LiveKit app. Otherwise
# as run.sh: P1-P3 relayed (`-blocked`), e5def's arrangement, three calls
# per arm per profile, the arms alternating call by call. Labels lko7-9 /
# lkl7-9; then both tables against WhatsApp's same-length numbers.
#
#     bash lab/livekit/run_fair.sh [n n n]   (label numbers; default 7 8 9)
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
  if done_call "$label" "$prof"; then echo "run_fair.sh $label $prof: already done, skipped"; return; fi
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
  echo "run_fair.sh $label $prof: done (code so far $code)"
}
k=0
NS=${*:-7 8 9}
for n in $NS; do
  for prof in P1-blocked P2-blocked P3-blocked; do
    if [ $((k % 2)) = 0 ]; then
      one O "lko$n" "$prof"; one L "lkl$n" "$prof"
    else
      one L "lkl$n" "$prof"; one O "lko$n" "$prof"
    fi
    k=$((k + 1))
  done
done
suffix=$(echo $NS | tr -d ' ')
[ "$suffix" = 789 ] && suffix=""
python3 lab/e5/table.py --name=lkofair$suffix $(for n in $NS; do echo lko$n; done) || code=$?
python3 lab/e5/table.py --name=lklfair$suffix $(for n in $NS; do echo lkl$n; done) || code=$?
echo "run_fair.sh tables: done (code $code)"
exit "$code"
