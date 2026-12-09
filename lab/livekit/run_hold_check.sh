#!/usr/bin/env bash
# Proof of the view-hold fix (lab/livekit/app/lib/main.dart `_reassertHold`,
# 2026-12-09, Grey's go). livekit-server 1.13.11 clears a subscriber's
# `disabled` setting when it binds a track with adaptive stream on, so
# Alice's hold on Bob's video was lost in 20 of 45 guarded LiveKit calls
# (view_hold_check.txt), including all three Q-arm calls (lktq1-3). This
# repeats the Q arm on P3 relayed, three 60 s calls (lkh1-3), with the
# server at debug level. The first call builds the fixed app into the image.
# Passes if: each call's server log shows "enabling subscriber track
# settings on bind" (the cause, seen), Alice's app re-sends the hold
# (view-hold-reasserted), and no frames decode while the hold stands
# (view_hold_check.py: held decoding under 3 s, first frame after release).
#
# lkh1-3 (first fix, re-send on stream-active / frames decoded): server
# bound 0.46 s after connect, 12 frames still decoded, start freeze 5.4-5.6
# s: not held. lkh4-6 (re-send every stats tick): first tick 3.2 s after
# connect, video at 2.2 s, 4-7 frames, start freeze 5.4-6.5 s: not held.
# lkh7-9: re-send every 200 ms from subscription: held in 3 of 3 (no frames
# under the hold, first frame 0.9-1.9 s after release, start freeze
# 17.2-19.1 s, as the calls that held before).
#
#     bash lab/livekit/run_hold_check.sh [n n n]   (default 1 2 3; log: run_hold_check.log)
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
M="--call-s 60 --shape-only alice --clicks-from bob --alice-speech --split-screen --bob-video --media livekit"
M="$M --lk-subscribe-quality low --lk-log-level debug"
PROF=P3-blocked
code=0
build=""
for n in ${*:-1 2 3}; do
  label=lkh$n
  r=lab/gate2/results/$label/$PROF
  [ -e "$r" ] && mv "$r" "$r-incomplete-$(date +%Y%m%d%H%M%S)"
  python3 lab/gate2/calls.py --label "$label" --profiles "$PROF" $M $build || code=$?
  build="--skip-build"
  echo "run_hold_check.sh $label: done (code so far $code)"
  echo "  server bind-enable lines: $(grep -c 'enabling subscriber track settings on bind' "$r/livekit.log")"
done
python3 lab/livekit/view_hold_check.py > lab/livekit/view_hold_check.txt || code=$?
for n in ${*:-1 2 3}; do grep "^lkh$n " lab/livekit/view_hold_check.txt; done
echo "run_hold_check.sh: done (code $code)"
exit "$code"
