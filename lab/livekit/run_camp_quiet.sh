#!/usr/bin/env bash
# run_camp_quiet.sh N: rerun one round of run_camp.sh (labels lkocN /
# lklcN) once the laptop is quiet. Round 1 of the camp run (lkoc1 / lklc1) ran
# while something outside the run wrote 33-314 MB/s to disk (sar -b,
# 11:37-11:57 local) with 1.4-32% iowait; Bob's encoder in all four calls
# flagged itself CPU-limited, and none in rounds 2-3 did
# (camp_check.txt). Quiet here: three one-minute sar samples in a row with
# disk writes under 20000 blocks/s (rounds 2-3 ran at 4000-28000) and
# iowait under 2%, and CPU idle at least 10% (rounds 2-3 had 11-18%).
# Round 4 waited on the disk alone and ran at 90-94% CPU use, with every
# encoder CPU-limited, so CPU is gated too. lab/e5/table.py marks any call
# with CPU-limited encoders as a lab fault. Gives up after 6 hours.
#
#     bash lab/livekit/run_camp_quiet.sh N   (log: lab/livekit/run_camp_quietN.log)
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE/../.."
N=${1:?round number}
ok=0
for i in $(seq 1 360); do
  w=$(LC_ALL=C sar -b 60 1 | awk '/^Average/{print int($7)}')
  read -r io idle < <(LC_ALL=C sar -u 5 1 | awk '/^Average/{print $6, $8}')
  if [ "$w" -lt 20000 ] && awk "BEGIN{exit !($io < 2 && $idle >= 10)}"; then ok=$((ok + 1)); else ok=0; fi
  echo "$(date -u +%H:%M:%S) bwrtn/s $w iowait $io idle $idle quiet-in-a-row $ok"
  [ "$ok" -ge 3 ] && break
done
if [ "$ok" -lt 3 ]; then echo "never quiet for 3 min in 6 h; not run"; exit 1; fi
bash lab/livekit/run_camp.sh "$N"
code=$?
python3 lab/livekit/camp_check.py "lkoc$N" "lklc$N" > "lab/livekit/camp_check_round$N.txt" || code=$?
echo "run_camp_quiet.sh: done (code $code)"
exit $code
