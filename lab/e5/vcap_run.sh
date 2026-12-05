#!/usr/bin/env bash
# The video's top rate capped at 600 kbit/s from the start
# (Calls.videoMaxBitrate, calls.py --video-max-kbps 600), alone and with
# probing only while paused (RESULTS-stuck-video.md). vas showed the probe
# skip rule could not tell video start from a pause: at start libwebrtc
# counts the most the call could use as 2,554,400 bit/s (1280x720), during a
# pause 654,400 (320x180: 600,000 video + 54,400 sound). With the cap both
# should read 654,400, so a quarter of it (163,600) sits between the start
# estimate (~266-300k: skipped) and a paused one (~118-125k: probed).
# Checked in the logs (UpdateAllocationLimits) before the result is read.
#   vcap1-24: shipped defaults + cap, P2-blocked 60 s (compare vr1-23, vr25).
#   vcp1-24:  cap + probing only while paused (compare vas1-24 and vr).
#   e5cap1-3: P3-blocked as e5def_run.sh (180 s) + cap: what the cap costs
#             a good link (compare e5def1-3 P3).
#   e5cp1-3:  the same + probing only while paused.
#     bash lab/e5/vcap_run.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
D1='WebRTC-Bwe-ProbingBehavior/min_packet_size:0/'
C2='WebRTC-Bwe-ProbingConfiguration/probe_max_allocation:false,skip_if_est_larger_than_fraction_of_max:0.25/'
C3='WebRTC-VideoRateControl/alr_probing:true/'
t() { for x in "$@"; do printf -- '--webrtc-field-trial %s ' "$x"; done; }
CAP="--video-max-kbps 600"
P="$(t "$D1" "$C2" "$C3")"
EXTRA="$CAP" BUILD=1 bash lab/e5/video_stall.sh 24 vcap info; echo "vcap exit $?"
EXTRA="$CAP --no-default-field-trials $P" BUILD=0 bash lab/e5/video_stall.sh 24 vcp info; echo "vcp exit $?"
M="--profiles P3-blocked --call-s 180 --shape-only alice --clicks-from bob --alice-speech --split-screen --bob-video --skip-build"
for n in 1 2 3; do
  python3 lab/gate2/calls.py --label "e5cap$n" $M $CAP; echo "e5cap$n exit $?"
  python3 lab/gate2/calls.py --label "e5cp$n" $M $CAP --no-default-field-trials $P; echo "e5cp$n exit $?"
done
echo "vcap_run.sh: all done"
