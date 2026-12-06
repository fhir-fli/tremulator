#!/usr/bin/env bash
# Late starts with the guard's start hold sending black frames
# (Calls.holdCountsVideo, lab --hold-counts-video): libwebrtc then counts
# the video in the most the call may use from the start, so the probe it
# sends after a drop in its estimate during the hold is capped at twice
# 654,400 or more, not twice sound's 54,400 (RESULTS-stuck-video.md, "Late
# starts on the shipped settings go with a small probe in the hold").
# Hypothesis: of the calls whose hold sees that probe, fewer start video on
# an estimate under 200 kbit/s or after 13 s than the shipped 8/8 and 4/8.
# vhc1-48: 60 s P2-blocked, shipped settings plus the option (video_stall.sh,
# server image kept; the app is rebuilt from this tree for the first call).
# Read with:
#   python3 lab/e5/late_start.py shipped=vr1-23,vr25,scs1-24 hold=vhc1-48
#
#     bash lab/e5/hcv_run.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
EXTRA="--hold-counts-video" BUILD=1 bash lab/e5/video_stall.sh 48 vhc info
echo "hcv_run.sh exit $?"
