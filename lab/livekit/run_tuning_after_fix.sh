#!/usr/bin/env bash
# Reruns the S and P tuning arms (run_tuning.sh) with the view-hold fix, as
# lkts4-6 and lktp4-6: Alice's hold leaked in lkts2, lktp2 and lktp3, so
# those arms' results are void (RESULTS-fair.md, "Hold fixed, rerun"). Q was
# rerun as lktq4-6 in run_after_hold_fix.sh. Waits for a quiet laptop
# (wait_quiet.sh) first; the arms alternate call by call; the first call
# rebuilds the app and image. Then tables lkts456/lktp456 and the hold check.
#
# lkts4-6/lktp4-6 result: encoders CPU-limited in 5 of 6 calls (the laptop
# was quiet at the start only), and the hold leaked in lkts4 (video active
# 1.5 s after connect, 3 s decoded while held) and lktp5 (1 s); the server
# log was at info, so why is not seen. So from lkts7/lktp7 the script waits
# for a quiet laptop before EVERY call and runs the server at debug level.
#
#     bash lab/livekit/run_tuning_after_fix.sh [n n n]   (default 4 5 6)
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
M="--call-s 180 --shape-only alice --clicks-from bob --alice-speech --split-screen --bob-video --media livekit --lk-log-level debug"
PROF=P3-blocked
arm_args() {
  case $1 in
    S) echo "--lk-cc use_send_side_bwe=true" ;;
    P) echo "--lk-cc allow_pause=true" ;;
  esac
}
code=0
nums=(${*:-4 5 6})
build=""
for n in "${nums[@]}"; do
  case $n in "${nums[1]}") order="P S" ;; *) order="S P" ;; esac
  for arm in $order; do
    label=lkt$(echo "$arm" | tr SP sp)$n
    bash lab/livekit/wait_quiet.sh || exit 1
    r=lab/gate2/results/$label/$PROF
    [ -e "$r" ] && mv "$r" "$r-incomplete-$(date +%Y%m%d%H%M%S)"
    python3 lab/gate2/calls.py --label "$label" --profiles "$PROF" $M $(arm_args "$arm") $build || code=$?
    build="--skip-build"
    echo "run_tuning_after_fix.sh $label: done (code so far $code)"
    echo "  server bind-enable lines: $(grep -c 'enabling subscriber track settings on bind' "lab/gate2/results/$label/$PROF/livekit.log" 2>/dev/null)"
  done
done
tag=$(printf %s "${nums[@]}")
for a in s p; do
  python3 lab/e5/table.py --name=lkt${a}$tag $(for n in "${nums[@]}"; do echo lkt${a}$n; done) || code=$?
done
python3 lab/livekit/view_hold_check.py > lab/livekit/view_hold_check.txt || code=$?
echo "run_tuning_after_fix.sh: done (code $code)"
exit "$code"
