#!/usr/bin/env bash
# Stops the vr stall sweep after vr24 (24 calls on the 2026-12-03 defaults
# are the baseline), waits for the call it had already started, then runs 24
# calls with one change: libwebrtc's periodic probing while the sender is
# application-limited (WebRTC-VideoRateControl/alr_probing:true/,
# rate_control_settings.cc + video_send_stream_impl.cc, branch-heads/7871).
# Hypothesis (lab/e5/RESULTS-stuck-video.md): a paused video cannot resume
# on the delay-based estimate alone, because padding holds the send rate
# near the resume threshold and the estimate is capped at 1.5x the
# measured throughput plus 10 kbit/s; a probe lifts that cap.
#     bash lab/e5/vr_then_alr.sh LOOP_PID
set -uo pipefail
cd "$(dirname "$0")/../.."
LOOP=$1
until grep -q "video_stall.sh vr24: done" lab/e5/vr_run.log; do sleep 5; done
kill "$LOOP" && echo "$(date +%T) stopped vr loop $LOOP after vr24"
while pgrep -f "[c]alls.py --label vr25" > /dev/null; do sleep 5; done
echo "$(date +%T) vr25 call (if started) finished"
BUILD=0 bash lab/e5/video_stall.sh 24 vap info "WebRTC-VideoRateControl/alr_probing:true/"
echo "vap exit $?"
