#!/usr/bin/env bash
# Reruns the S and P tuning arms (run_tuning.sh) with the view-hold fix, as
# lkts4-6 and lktp4-6: Alice's hold leaked in lkts2, lktp2 and lktp3, so
# those arms' results are void (RESULTS-fair.md, "Hold fixed, rerun"). Q was
# rerun as lktq4-6 in run_after_hold_fix.sh. Waits for a quiet laptop
# (wait_quiet.sh) first; the arms alternate call by call; the first call
# rebuilds the app and image. Then tables lkts456/lktp456 and the hold check.
#
#     bash lab/livekit/run_tuning_after_fix.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
M="--call-s 180 --shape-only alice --clicks-from bob --alice-speech --split-screen --bob-video --media livekit"
PROF=P3-blocked
arm_args() {
  case $1 in
    S) echo "--lk-cc use_send_side_bwe=true" ;;
    P) echo "--lk-cc allow_pause=true" ;;
  esac
}
bash lab/livekit/wait_quiet.sh || exit 1
code=0
build=""
for n in 4 5 6; do
  case $n in 5) order="P S" ;; *) order="S P" ;; esac
  for arm in $order; do
    label=lkt$(echo "$arm" | tr SP sp)$n
    r=lab/gate2/results/$label/$PROF
    [ -e "$r" ] && mv "$r" "$r-incomplete-$(date +%Y%m%d%H%M%S)"
    python3 lab/gate2/calls.py --label "$label" --profiles "$PROF" $M $(arm_args "$arm") $build || code=$?
    build="--skip-build"
    echo "run_tuning_after_fix.sh $label: done (code so far $code)"
  done
done
for a in s p; do
  python3 lab/e5/table.py --name=lkt${a}456 lkt${a}4 lkt${a}5 lkt${a}6 || code=$?
done
python3 lab/livekit/view_hold_check.py > lab/livekit/view_hold_check.txt || code=$?
echo "run_tuning_after_fix.sh: done (code $code)"
exit "$code"
