#!/usr/bin/env bash
# Probing only while video is paused (RESULTS-stuck-video.md). vap probed
# during the guard's sound-only hold too and pulled the estimate down; here
# a probe is skipped when the estimate is above a quarter of what is
# allocated (probe_controller.cc InitiateProbing,
# skip_if_est_larger_than_fraction_of_max, branch-heads/7871): sound only,
# 54.4 kbit/s allocated, estimate ~300k: skipped; video paused, 654.4 kbit/s
# allocated, estimate ~120k: probed; video running at 320x180, estimate
# over 163.6k: skipped. One trial string per key, so the shipped defaults
# are written out with the change instead of added to.
#   vas1-24: shipped defaults + the change (compare vr1-23, vr25).
#   vlbb1-8: loss-based v2 off (the bed where 3 of 4 stuck, vlb1-4).
#   vls1-8:  loss-based v2 off + the change.
#     bash lab/e5/vas_run.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
D1='WebRTC-Bwe-ProbingBehavior/min_packet_size:0/'
D2='WebRTC-Bwe-ProbingConfiguration/probe_max_allocation:false/'
C2='WebRTC-Bwe-ProbingConfiguration/probe_max_allocation:false,skip_if_est_larger_than_fraction_of_max:0.25/'
C3='WebRTC-VideoRateControl/alr_probing:true/'
L='WebRTC-Bwe-LossBasedBweV2/Enabled:false/'
t() { for x in "$@"; do printf -- '--webrtc-field-trial %s ' "$x"; done; }
EXTRA="--no-default-field-trials $(t "$D1" "$C2" "$C3")" BUILD=1 bash lab/e5/video_stall.sh 24 vas info; echo "vas exit $?"
EXTRA="--no-default-field-trials $(t "$D1" "$D2" "$L")" BUILD=0 bash lab/e5/video_stall.sh 8 vlbb info; echo "vlbb exit $?"
EXTRA="--no-default-field-trials $(t "$D1" "$C2" "$C3" "$L")" BUILD=0 bash lab/e5/video_stall.sh 8 vls info; echo "vls exit $?"
