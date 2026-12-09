#!/usr/bin/env bash
# run_camp_quiet.sh: rerun one round of run_camp.sh (labels lkoc4 / lklc4)
# once the laptop is quiet. Round 1 of the camp run (lkoc1 / lklc1) ran
# while something outside the run wrote 33-314 MB/s to disk (sar -b,
# 11:37-11:57 local) with 1.4-32% iowait; Bob's encoder in all four calls
# flagged itself CPU-limited, and none in rounds 2-3 did
# (camp_check.txt). Quiet here: three one-minute sar samples in a row with
# disk writes under 20000 blocks/s (rounds 2-3 ran at 4000-28000) and
# iowait under 2%. Gives up after 6 hours.
#
#     bash lab/livekit/run_camp_quiet.sh   (log: lab/livekit/run_camp_quiet.log)
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
ok=0
for i in $(seq 1 360); do
  w=$(LC_ALL=C sar -b 60 1 | awk '/^Average/{print int($7)}')
  io=$(LC_ALL=C sar -u 1 1 | awk '/^Average/{print $6}')
  if [ "$w" -lt 20000 ] && awk "BEGIN{exit !($io < 2)}"; then ok=$((ok + 1)); else ok=0; fi
  echo "$(date -u +%H:%M:%S) bwrtn/s $w iowait $io quiet-in-a-row $ok"
  [ "$ok" -ge 3 ] && break
done
if [ "$ok" -lt 3 ]; then echo "never quiet for 3 min in 6 h; not run"; exit 1; fi
bash lab/livekit/run_camp.sh 4
code=$?
python3 lab/livekit/camp_check.py lkoc4 lklc4 > lab/livekit/camp_check_round4.txt || code=$?
echo "run_camp_quiet.sh: done (code $code)"
exit $code
