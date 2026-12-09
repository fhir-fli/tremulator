#!/usr/bin/env bash
# Known positive for lab/livekit/PARITY.md row 1: our field trials reach
# libwebrtc in both apps on the patched flutter_webrtc 1.7.0. A trial whose
# effect shows in the statistics (as packages/tremulator_calls/example/
# integration_test/field_trials_test.dart uses): WebRTC-PcFactoryDefaultBitrates
# with the lowest at 4,000 kbit/s keeps the sender's estimate
# (availableOutgoingBitrate) at or above 4,000,000. Each app is run with and
# without it, unshaped, 40 s, Bob's video on; then check_trials.py reads the
# estimates.
#
#     bash lab/livekit/check_trials.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
T='WebRTC-PcFactoryDefaultBitrates/min:4000kbps,start:4000kbps,max:8000kbps/'
M="--profiles none --call-s 40 --shape-only alice --clicks-from bob --bob-video --split-screen"
code=0
python3 lab/gate2/calls.py --label ftchk-o-with $M --webrtc-field-trial "$T" || code=$?
python3 lab/gate2/calls.py --label ftchk-o-without $M --skip-build || code=$?
python3 lab/gate2/calls.py --label ftchk-l-with $M --media livekit --webrtc-field-trial "$T" || code=$?
python3 lab/gate2/calls.py --label ftchk-l-without $M --media livekit --skip-build || code=$?
python3 "$HERE/check_trials.py" ftchk-o-with ftchk-o-without ftchk-l-with ftchk-l-without > "$HERE/check_trials.txt" || code=$?
echo "check_trials.sh: done (code $code)"
exit $code
