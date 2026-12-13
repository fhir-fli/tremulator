#!/usr/bin/env bash
# The reruns after the view-hold fix (Grey's go 2026-12-09). Alice's hold on
# Bob's video was lost in 25 of 45 guarded LiveKit calls
# (view_hold_check.txt); the app now re-sends it every 200 ms from
# subscription (main.dart, proved on lkh7-9). Three blocks, each started
# only once the laptop is quiet (wait_quiet.sh):
#   1. LiveKit against ours on P1-P3 relayed, as run_fair.sh: lko/lkl18-20
#   2. the Q arm on P3 (Alice asks LOW of Bob's video), as run_tuning.sh:
#      lktq4-6
#   3. one camp round, U0 and U1, as run_camp.sh: lkoc5 / lklc5
# Then the checks: view_hold_check.txt (no held decoding), cpu-limited calls
# (lab/e5/table.py's lab_fault), camp_check_round5.txt.
#
#     bash lab/livekit/run_after_hold_fix.sh   (log: run_after_hold_fix.log)
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
code=0
bash lab/livekit/wait_quiet.sh || exit 1
bash lab/livekit/run_fair.sh 18 19 20 || code=$?
bash lab/livekit/wait_quiet.sh || exit 1
M="--call-s 180 --shape-only alice --clicks-from bob --alice-speech --split-screen --bob-video --media livekit"
for n in 4 5 6; do
  r=lab/gate2/results/lktq$n/P3-blocked
  [ -e "$r" ] && mv "$r" "$r-incomplete-$(date +%Y%m%d%H%M%S)"
  python3 lab/gate2/calls.py --label "lktq$n" --profiles P3-blocked $M --lk-subscribe-quality low --skip-build || code=$?
  echo "run_after_hold_fix.sh lktq$n: done (code so far $code)"
done
python3 lab/e5/table.py --name=lktq456 lktq4 lktq5 lktq6 || code=$?
bash lab/livekit/wait_quiet.sh || exit 1
bash lab/livekit/run_camp.sh 5 || code=$?
python3 lab/livekit/camp_check.py lkoc5 lklc5 > lab/livekit/camp_check_round5.txt || code=$?
python3 lab/livekit/view_hold_check.py > lab/livekit/view_hold_check.txt || code=$?
echo "run_after_hold_fix.sh: done (code $code)"
exit "$code"
