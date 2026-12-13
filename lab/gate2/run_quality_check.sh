#!/usr/bin/env bash
# The call-quality record (D21) checked against a known link: one unshaped
# call, one on P2 relayed, and one direct on A1 (1% loss out, 4% in: a
# swapped in/out record fails), Alice's link shaped both ways (as run_fair.sh),
# then lab/gate2/quality_check.py, whose rules were written before this ran.
#
#     bash lab/gate2/run_quality_check.sh [LABEL]   (default qc2; qc1 ran without A1)
#
# The laptop is checked quiet first (lab/livekit/wait_quiet.sh).
set -uo pipefail
cd "$(dirname "$0")/../.."
label=${1:-qc2}
bash lab/livekit/wait_quiet.sh || exit 1
python3 lab/gate2/calls.py --label "$label" --profiles none,P2-blocked,A1 \
  --call-s 120 --shape-only alice --clicks-from bob --alice-speech \
  --split-screen --bob-video
code=$?
echo "calls.py exit $code"
python3 lab/gate2/quality_check.py "$label" none P2-blocked A1 \
  > "lab/gate2/results/$label-quality_check.txt"
check=$?
cat "lab/gate2/results/$label-quality_check.txt"
echo "quality_check exit $check"
[ "$code" = 0 ] && [ "$check" = 0 ]
