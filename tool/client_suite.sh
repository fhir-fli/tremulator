#!/bin/bash
# The whole tremulator_client suite, in parallel parts.
#
#   tool/client_suite.sh LOGDIR [PARTS]
#
# The tests' stores go in memory (/dev/shm): the suite spends its time
# waiting on the disk's syncs, not the processor (measured 2026-12-31: one
# test 22 s on disk, 3 s in memory; five parts on disk ran past 7 hours at
# 5% of a processor each). Each part runs in its own copy of packages/, also
# in memory: every `dart test` writes .dart_tool/native_assets.yaml anew,
# naming its own temporary folder, so parts sharing one wrote over each
# other's. (In one whole run two parts could not load a file, "not formatted
# as yaml"; 48 starts at once did not repeat it, so that this was the cause
# is unproven.) tremulator_calls is left out: the client does not use it, and
# its builds are 0.9 GB a copy; on 2027-01-01 the twelve parts beside another
# test run went over this user's quota there (errno 122), and 50 tests failed
# for it. The checkout can also be edited while the suite runs. LOGDIR
# gets part-N.out, each ending "exit CODE".
# Exits 0 only if every part did.
# One function, read whole before it runs: bash reads a script as it goes, and
# this one edited during a run lost its last step (2027-01-01).
main() {
set -u
logs=${1:?a folder for the logs}
parts=${2:-10}
mkdir -p "$logs"
logs=$(cd "$logs" && pwd)
cd "$(dirname "$0")/.." || exit 2
git rev-parse HEAD > "$logs/commit.txt"
mem=$(mktemp -d /dev/shm/claude-suite-XXXXXX) || exit 2
trap 'rm -rf "$mem"' EXIT
pids=()
for ((i = 0; i < parts; i++)); do
  mkdir -p "$mem/$i/tmp"
  rsync -a --exclude='/packages/tremulator_calls' \
    --exclude='/packages/*/build' \
    --exclude='/packages/*/.dart_tool/test' packages "$mem/$i/"
  # 24: a file went while it was copied, as another test run's do.
  code=$?
  [[ $code == 0 || $code == 24 ]] || exit 2
done
for ((i = 0; i < parts; i++)); do
  (
    cd "$mem/$i/packages/tremulator_client" || exit 2
    TMPDIR=$mem/$i/tmp dart test -j 1 -r expanded --timeout 3x \
      --total-shards "$parts" --shard-index "$i" > "$logs/part-$i.out" 2>&1
    code=$?
    echo "exit $code" >> "$logs/part-$i.out"
    echo "part $i exit $code"
    exit "$code"
  ) &
  pids+=($!)
done
bad=0
for p in "${pids[@]}"; do
  wait "$p" || bad=1
done
# The tests that move a clock (review55_test.dart to review57_test.dart) need it
# preloaded.
gcc -shared -fPIC -O1 -o "$mem/clock.so" \
  "$mem/0/packages/tremulator_client/tool/clock.c" -ldl || exit 2
(
  cd "$mem/0/packages/tremulator_client" || exit 2
  LD_PRELOAD=$mem/clock.so TMPDIR=$mem/0/tmp dart test -j 1 -r expanded \
    test/review55_test.dart test/review56_test.dart test/review57_test.dart \
    --name "a phone's clock is wrong|T1 Dana made the chat|T1 Bob registers" \
    > "$logs/clock.out" 2>&1
  code=$?
  echo "exit $code" >> "$logs/clock.out"
  echo "clock exit $code"
  exit "$code"
) || bad=1
exit "$bad"
}
main "$@"
