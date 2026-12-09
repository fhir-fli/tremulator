#!/usr/bin/env bash
# One LiveKit call each on P1, P2 and P3 (relayed) with LiveKit's timeouts
# set to ours and the guard's video stop held (PARITY.md rows 18 and 22),
# label lkl10, as run_fair.sh otherwise. Proves the two fixes before a full
# rerun.
#     bash lab/livekit/run_fix_check.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
M="--call-s 180 --shape-only alice --clicks-from bob --alice-speech --split-screen --bob-video"
code=0
for prof in P1-blocked P3-blocked P2-blocked; do
  python3 lab/gate2/calls.py --label lkl10 --profiles "$prof" $M --media livekit --skip-build || code=$?
  echo "run_fix_check.sh lkl10 $prof: done (code so far $code)"
done
exit "$code"
