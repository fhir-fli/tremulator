#!/usr/bin/env bash
# Waits until the laptop is quiet enough for calls, as run_camp_quiet.sh:
# three one-minute samples in a row with disk writes under 20000 blocks/s,
# iowait under 2% and CPU idle at least 10% (camp rounds 2-3, the clean
# ones, ran at 4000-28000 blocks/s and 11-18% idle; round 1 ran under heavy
# disk writes and round 4 at 90-94% CPU, every encoder CPU-limited). One
# line per sample on stdout. Exit 1 after 6 hours without.
set -uo pipefail
ok=0
for i in $(seq 1 360); do
  w=$(LC_ALL=C sar -b 60 1 | awk '/^Average/{print int($7)}')
  read -r io idle < <(LC_ALL=C sar -u 5 1 | awk '/^Average/{print $6, $8}')
  if [ "$w" -lt 20000 ] && awk "BEGIN{exit !($io < 2 && $idle >= 10)}"; then ok=$((ok + 1)); else ok=0; fi
  echo "$(date -u +%H:%M:%S) wait_quiet bwrtn/s $w iowait $io idle $idle quiet-in-a-row $ok"
  [ "$ok" -ge 3 ] && exit 0
done
echo "wait_quiet: never quiet for 3 min in 6 h"
exit 1
