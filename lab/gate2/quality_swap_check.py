#!/usr/bin/env python3
"""Proves quality_check.py fails a recorder that swapped sent for received
loss: copies LABEL/PROFILE's phone logs with audio_loss_in_pct and
audio_loss_out_pct exchanged in every call-quality event, under a scratch
label beside them, runs quality_check on it, deletes the copy, and exits 0
only if the check failed on the loss rules themselves: exit 1, a FAIL on
both phones, every FAIL naming sound loss, and no missing-counter or crash
(a broken copy also exits 1, and must not count as caught).

    python3 lab/gate2/quality_swap_check.py qc2 A1

On a symmetric link (P2) a swap is expected to pass: that is why A1 exists.
"""
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
RESULTS = HERE / "results"


def main():
    label, prof = sys.argv[1], sys.argv[2]
    # A name no real run uses (labels never start with "_"), with the pid,
    # so the cleanup can only ever delete this run's own copy.
    fake = f"_swapcheck-{label}-{os.getpid()}"
    src, dst = RESULTS / label / prof, RESULTS / fake / prof
    try:
        dst.mkdir(parents=True, exist_ok=False)
        for log in src.glob("g2c-alice_qdisc*.log"):
            shutil.copy(log, dst)
        for phone in ("alice", "bob"):
            with open(src / f"{phone}.jsonl") as f, open(dst / f"{phone}.jsonl", "w") as g:
                for line in f:
                    try:
                        e = json.loads(line)
                    except ValueError:
                        g.write(line)
                        continue
                    if e.get("event") == "call-quality":
                        e["audio_loss_in_pct"], e["audio_loss_out_pct"] = (
                            e.get("audio_loss_out_pct"), e.get("audio_loss_in_pct"))
                    g.write(json.dumps(e) + "\n")
        with open(RESULTS / f"{label}.jsonl") as f, open(RESULTS / f"{fake}.jsonl", "w") as g:
            for line in f:
                r = json.loads(line)
                if r.get("profile") == prof and "alice" in r:
                    g.write(line)
        run = subprocess.run([sys.executable, str(HERE / "quality_check.py"), fake, prof],
                             capture_output=True, text=True)
        print(run.stdout, end="", flush=True)
        print(run.stderr, end="", file=sys.stderr, flush=True)
    finally:
        shutil.rmtree(RESULTS / fake, ignore_errors=True)
        (RESULTS / f"{fake}.jsonl").unlink(missing_ok=True)
    rows = [ln for ln in run.stdout.splitlines() if ln.startswith(fake)]
    fails = [ln.split(": FAIL ", 1)[1] for ln in rows if ": FAIL " in ln]
    reasons = [x for f in fails for x in f.split("; ")]
    caught = (run.returncode == 1 and len(rows) == 2 and len(fails) == 2
              and not run.stderr.strip()
              and all("sound loss" in x and "no lab counter" not in x for x in reasons))
    print(f"swapped record: quality_check exit {run.returncode}, {len(fails)}/2 phones "
          f"failed on loss -> " + ("caught (PASS)" if caught else "NOT caught (FAIL)"), flush=True)
    sys.exit(0 if caught else 1)


if __name__ == "__main__":
    main()
