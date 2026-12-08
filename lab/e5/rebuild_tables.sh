#!/usr/bin/env bash
# Rebuild every E5 table from the raw runs with the current table.py and
# WhatsApp numbers (lab/baseline/results/whatsapp_frozen_remote_only.txt).
# Run from the repo root after either changes. Writes each table to
# lab/e5/results/<name>.md/.jsonl and the whole log to
# lab/e5/results/rebuild_<date>.log. Exit is non-zero if any table failed.
#   bash lab/e5/rebuild_tables.sh
cd "$(dirname "$0")/../.." || exit 1
log=lab/e5/results/rebuild_$(date +%F).log
: > "$log"
code=0
while read -r args; do
    echo "== $args" >> "$log"
    # shellcheck disable=SC2086
    python3 lab/e5/table.py $args >> "$log" 2>&1
    rc=$?
    echo "exit $rc" >> "$log"
    [ $rc -eq 0 ] || code=$rc
done <<'LIST'
e5r1 e5r2 e5r3
--name=e5b_A e5bA1 e5bA2 e5bA3
--name=e5b_C --no-whatsapp e5bC1 e5bC2 e5bC3
--name=e5c_B e5cB1 e5cB2 e5cB3
--name=e5c_F e5cF1 e5cF2 e5cF3
--name=e5d e5d1 e5d2 e5d3
--name=e5e e5e1 e5e2 e5e3
--name=e5f e5f1 e5f2 e5f3
--name=e5g e5g1 e5g2 e5g3
--name=e5m e5mv1 e5mv2 e5mv3 e5mp1 e5mp2 e5mp3
--name=e5np e5np1 e5np2 e5np3
--name=e5def e5def1 e5def2 e5def3
--name=e5ml e5mlP2r1 e5mlP2r2 e5mlP2r3 e5mlP3r1 e5mlP3r2 e5mlP3r3
LIST
echo "rebuild exit $code" >> "$log"
exit $code
