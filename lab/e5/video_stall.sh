#!/usr/bin/env bash
# Bob's video stopping for the whole call (RESULTS-E5m-length.md, e5mlP2r2):
# encoder at 5 frames for 4 minutes, bandwidth estimate fixed at 121 kbit/s.
# The same call as E5 matched's P2-blocked (split screen, both phones send,
# speech into Alice, clicks from Bob), 60 s long, with libwebrtc's own log
# at info on both phones (--webrtc-log), so a stall's cause can be read:
# whether libwebrtc paused the video for a low estimate, and why the
# estimate stayed. N calls (default 24: seen 1 in 24 so far); the first
# builds the app; a label already holding a measured call is skipped.
# PREFIX (default vs) names the calls PREFIX1..N; LEVEL (default info) is
# libwebrtc's log level (verbose shows which estimator lowered the estimate,
# RESULTS-video-stall.md). TRIAL, if given, is one libwebrtc field trial
# for both phones (calls.py --webrtc-field-trial). Pauses are read from the
# logs by video_stall_pauses.py. EXTRA (environment) is added to every
# calls.py line, e.g. EXTRA='--video-min-kbps 10'.
#
#     bash lab/e5/video_stall.sh [N] [PREFIX] [LEVEL] [TRIAL]
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
N=${1:-24}
PREFIX=${2:-vs}
LEVEL=${3:-info}
TRIAL=${4:-}
# --keep-server: every stall run from here uses the lab server image built
# 2026-12-04 23:40 (the one vas ran on), to keep fhirant out of the
# comparison. Rebuilding it failed on 2026-12-05 (lab/e5/vcap_check.log:
# apt-get "unable to find user root" in Dockerfile.server, which builds
# FROM fhirant:latest, rebuilt that day on an empty base by fhirant #140).
M="--keep-server --profiles P2-blocked --call-s 60 --shape-only alice --clicks-from bob --alice-speech --split-screen --bob-video --webrtc-log $LEVEL ${EXTRA:-}"
code=0
done_() { [ -s "lab/gate2/results/$1.jsonl" ] && grep -q '"clicks_sent"' "lab/gate2/results/$1.jsonl"; }
build=${BUILD:-1}  # BUILD=0: the app is already built from this tree
for n in $(seq 1 "$N"); do
  label="$PREFIX$n"
  if done_ "$label"; then echo "video_stall.sh $label: done before, skipped"; build=0; continue; fi
  skip="--skip-build"; [ "$build" = 1 ] && skip=""; build=0
  if [ -n "$TRIAL" ]; then
    python3 lab/gate2/calls.py --label "$label" $M $skip --webrtc-field-trial "$TRIAL" || code=$?
  else
    python3 lab/gate2/calls.py --label "$label" $M $skip || code=$?
  fi
  held=$(grep -c '"video-held"' "lab/gate2/results/$label/P2-blocked/bob.jsonl" 2>/dev/null)
  last=$(grep '"video-held"' "lab/gate2/results/$label/P2-blocked/bob.jsonl" 2>/dev/null | tail -n 1 | grep -o '"held":[a-z]*')
  echo "video_stall.sh $label: done (code so far $code) bob video-held events $held, last $last"
done
exit "$code"
