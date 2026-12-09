#!/usr/bin/env bash
# LiveKit tuning on P3 relayed: three arms, each ONE change from the fair
# rerun's LiveKit arm (lkl15-17, the baseline), three calls each, the arms
# alternating call by call (lab/livekit/RESULTS-fair.md, "Tuning"):
#   S  lkts1-3  server judges the link from the sender's side
#               (rtc.congestion_control.use_send_side_bwe: true)
#   P  lktp1-3  server may pause forwarded video
#               (rtc.congestion_control.allow_pause: true)
#   Q  lktq1-3  Alice's app caps the layer it asks of Bob's video at LOW
#               (RemoteTrackPublication.setVideoQuality)
# Everything else as run_fair.sh's LiveKit arm. The first call builds the
# app and the image (calls.py bakes the app in; --skip-build keeps the old
# image, which is how lkl10-12 ran without their fixes).
#
#     bash lab/livekit/run_tuning.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
M="--call-s 180 --shape-only alice --clicks-from bob --alice-speech --split-screen --bob-video --media livekit"
PROF=P3-blocked
done_call() {  # label: that call has a measured voice result
  python3 - "$1" "$PROF" <<'PY'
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
arm_args() {
  case $1 in
    S) echo "--lk-cc use_send_side_bwe=true" ;;
    P) echo "--lk-cc allow_pause=true" ;;
    Q) echo "--lk-subscribe-quality low" ;;
  esac
}
code=0
build=""
for n in 1 2 3; do
  case $n in 1) order="S P Q" ;; 2) order="P Q S" ;; 3) order="Q S P" ;; esac
  for arm in $order; do
    label=lkt$(echo "$arm" | tr SPQ spq)$n
    if done_call "$label"; then echo "run_tuning.sh $label: already done, skipped"; continue; fi
    r=lab/gate2/results/$label/$PROF
    [ -e "$r" ] && mv "$r" "$r-incomplete-$(date +%Y%m%d%H%M%S)"
    python3 lab/gate2/calls.py --label "$label" --profiles "$PROF" $M $(arm_args "$arm") $build || code=$?
    build="--skip-build"
    echo "run_tuning.sh $label: done (code so far $code)"
  done
done
for a in s p q; do
  python3 lab/e5/table.py --name=lkt$a lkt${a}1 lkt${a}2 lkt${a}3 || code=$?
done
echo "run_tuning.sh tables: done (code $code)"
exit "$code"
