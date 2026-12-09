#!/usr/bin/env bash
# The encryption check (docs/LIVEKIT-PLAN.md step 2): unshaped 60 s calls
# through LiveKit with an eavesdropper on the server's own container.
#   lkchk-nokey  encryption on, eavesdropper without the key: must hear none
#   lkchk-key    encryption on, eavesdropper with the key: must hear them
#   lkchk-plain  encryption off, eavesdropper with no key: must hear them
# The first run builds the LiveKit app and image. Then check_summary.py.
#
#     bash lab/livekit/check_run.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
M="--media livekit --profiles none --call-s 60 --clicks-from bob --split-screen --bob-video"
code=0
build=""
for run in "lkchk-nokey --eavesdrop nokey" "lkchk-key --eavesdrop key" "lkchk-plain --no-e2ee --eavesdrop nokey"; do
  set -- $run
  label=$1; shift
  rm -rf "lab/gate2/results/$label" "lab/gate2/results/$label.jsonl"
  python3 lab/gate2/calls.py --label "$label" $M "$@" $build || code=$?
  build="--skip-build"
  echo "check_run.sh $label: done (code so far $code)"
done
python3 lab/livekit/check_summary.py lkchk-nokey lkchk-key lkchk-plain > lab/livekit/results_check.jsonl || code=$?
exit "$code"
