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
code=0
for n in 1 2 3; do
  python3 lab/gate2/calls.py --label "e5mv$n" --profiles P1,P1-blocked --no-video $M --skip-build || code=$?
  echo "e5m_run.sh e5mv$n: done (code so far $code)"
  python3 lab/gate2/calls.py --label "e5mp$n" --profiles P1,P2,P3,P1-blocked,P2-blocked,P3-blocked \
    --split-screen --bob-video $M --skip-build || code=$?
  echo "e5m_run.sh e5mp$n: done (code so far $code)"
done
python3 lab/e5/table.py --name=e5m e5mv1 e5mv2 e5mv3 e5mp1 e5mp2 e5mp3 || code=$?
echo "e5m_run.sh table: done (code $code)"
exit "$code"
