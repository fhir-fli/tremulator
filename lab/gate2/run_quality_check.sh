#!/usr/bin/env bash
# The call-quality record (D21) checked against a known link: one unshaped
# call and one on P2 relayed, Alice's link shaped both ways (as run_fair.sh),
# then lab/gate2/quality_check.py, whose rules were written before this ran.
#
#     bash lab/gate2/run_quality_check.sh [LABEL]   (default qc1)
#
# The laptop is checked quiet first (lab/livekit/wait_quiet.sh).
set -uo pipefail
cd "$(dirname "$0")/../.."
label=${1:-qc1}
bash lab/livekit/wait_quiet.sh || exit 1
python3 lab/gate2/calls.py --label "$label" --profiles none,P2-blocked \
  --call-s 120 --shape-only alice --clicks-from bob --alice-speech \
  --split-screen --bob-video
code=$?
echo "calls.py exit $code"
python3 lab/gate2/quality_check.py "$label" none P2-blocked \
  > "lab/gate2/results/$label-quality_check.txt"
check=$?
cat "lab/gate2/results/$label-quality_check.txt"
echo "quality_check exit $check"
[ "$code" = 0 ] && [ "$check" = 0 ]
