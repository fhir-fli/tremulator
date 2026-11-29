#!/usr/bin/env bash
# E5 matched (lab/e5/REVIEW-2026-11-25.md section 5, Grey's go 2026-11-28):
# Gate 1's arrangement on the app's shipped defaults (20 ms sound packets,
# video pause on, no video floor, no field trial). Only Alice's link is
# shaped, both ways; Bob's clicks are timed at Alice's speaker while
# ITU-T P.501 speech plays into Alice's microphone throughout.
#   voice: sound-only calls, P1 direct and relay-forced;
#   video: both phones send their pattern (split screen) and Bob's picture
#          on Alice's screen is measured, P1-P3 direct and relay-forced.
# Three passes of each, 3-minute calls: 6 + 18 = 24 calls. Then the table.
# The instruments were proved first: e5m-check-voice (plus500 against
# none) and e5m-check-video (stills, unshaped freeze).
#
#     bash lab/e5/e5m_run.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
M="--call-s 180 --shape-only alice --clicks-from bob --alice-speech"
V=P1,P1-blocked
P=P1,P2,P3,P1-blocked,P2-blocked,P3-blocked
# Resumable: a pass whose summary already holds a measured call (one with
# a voice result) for every profile is skipped; any other summary is moved
# aside to <label>-incomplete-<time> with its files, and the pass runs again.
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
pass_() {  # label profiles args...
  local label=$1 profiles=$2; shift 2
  if complete "$label" "$profiles"; then echo "e5m_run.sh $label: already complete, skipped"; return; fi
  local r=lab/gate2/results stamp; stamp=$(date +%Y%m%d%H%M%S)
  [ -e "$r/$label.jsonl" ] && mv "$r/$label.jsonl" "$r/$label-incomplete-$stamp.jsonl"
  [ -e "$r/$label" ] && mv "$r/$label" "$r/$label-incomplete-$stamp"
  python3 lab/gate2/calls.py --label "$label" --profiles "$profiles" "$@" $M --skip-build || code=$?
  echo "e5m_run.sh $label: done (code so far $code)"
}
code=0
for n in 1 2 3; do
  pass_ "e5mv$n" "$V" --no-video
  pass_ "e5mp$n" "$P" --split-screen --bob-video
done
python3 lab/e5/table.py --name=e5m e5mv1 e5mv2 e5mv3 e5mp1 e5mp2 e5mp3 || code=$?
echo "e5m_run.sh table: done (code $code)"
exit "$code"
