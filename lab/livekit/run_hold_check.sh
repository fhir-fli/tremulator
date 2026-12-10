#!/usr/bin/env bash
# Proof of the view-hold fix (lab/livekit/app/lib/main.dart `_reassertHold`,
# 2026-12-09, Grey's go). livekit-server 1.13.11 clears a subscriber's
# `disabled` setting when it binds a track with adaptive stream on, so
# Alice's hold on Bob's video was lost in 25 of 45 guarded LiveKit calls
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
# 17.2-19.1 s, as the calls that held before). Review of lkh7-9: the timer
# then ran all call and its messages queue during reconnects; it now runs
# 10 s, only while connected. lkh10: P1, P2 and P3, 180 s each, to cover
# reconnects and later guard stops, as the fair runs (no LOW cap).
# lkh10 result: P1 (guard never released, reconnects) held, 0 s decoded;
# P3 held (start freeze 18.1 s); P2 held to the release, then after the
# guard's stop at 162.7 s Bob's video went on to the end (14 s decoded).
# The server log shows why: Alice's signalling ran 4.9-7.2 s late (a ping sent
# 20:01:55.458 arrived 20:02:00.397), nothing from her arrived from
# 20:02:00.4 until her session resumed at 20:02:13.3, and her disable never
# reached the server. The hold travels over the weak link in LiveKit's
# design; our app's sender stops its own video and needs no message.
# Caveat (cpu_limited_sweep.txt, 2026-12-10): 11 of the 12 lkh calls had
# CPU-limited encoders, lkh10 P2 226 samples. lkh11-13 (quiet laptop, no
# CPU limit): the hold held (0 s decoded while held) but no guard stop came
# mid-call; pings still arrived up to 9.02 s late and Alice's app
# reconnected 21-24 times per call (signal_delay_check.txt).
#
#     QUALITY=none PROFS=P1-blocked,P2-blocked,P3-blocked CALL_S=180 bash lab/livekit/run_hold_check.sh 10
#
# lkh11-13: P2 only, QUIET=1 (wait_quiet.sh before every call), to see
# whether Alice's signalling still runs seconds late on a quiet laptop.
#
#     QUIET=1 QUALITY=none PROFS=P2-blocked CALL_S=180 bash lab/livekit/run_hold_check.sh 11 12 13
#
#     bash lab/livekit/run_hold_check.sh [n n n]   (default 1 2 3; log: run_hold_check.log)
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
M="--call-s ${CALL_S:-60} --shape-only alice --clicks-from bob --alice-speech --split-screen --bob-video --media livekit"
M="$M --lk-log-level debug"
Q=${QUALITY:-low}  # none: as the fair runs
[ "$Q" != none ] && M="$M --lk-subscribe-quality $Q"
PROF=${PROFS:-P3-blocked}
code=0
build=""
for n in ${*:-1 2 3}; do
  label=lkh$n
  for p in ${PROF//,/ }; do
    r=lab/gate2/results/$label/$p
    [ -e "$r" ] && mv "$r" "$r-incomplete-$(date +%Y%m%d%H%M%S)"
  done
  [ "${QUIET:-0}" = 1 ] && { bash lab/livekit/wait_quiet.sh || exit 1; }
  python3 lab/gate2/calls.py --label "$label" --profiles "$PROF" $M $build || code=$?
  build="--skip-build"
  echo "run_hold_check.sh $label: done (code so far $code)"
  for p in ${PROF//,/ }; do
    echo "  $p server bind-enable lines: $(grep -c 'enabling subscriber track settings on bind' "lab/gate2/results/$label/$p/livekit.log")"
  done
done
python3 lab/livekit/view_hold_check.py > lab/livekit/view_hold_check.txt || code=$?
for n in ${*:-1 2 3}; do grep "^lkh$n " lab/livekit/view_hold_check.txt; done
echo "run_hold_check.sh: done (code $code)"
exit "$code"
