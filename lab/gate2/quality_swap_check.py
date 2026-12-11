#!/usr/bin/env python3
"""Proves quality_check.py fails a recorder that swapped sent for received
loss: copies LABEL/PROFILE's phone logs with audio_loss_in_pct and
audio_loss_out_pct exchanged in every call-quality event, under a scratch
label beside them, runs quality_check on it, deletes the copy, and exits 0
only if the check FAILED (exit 1).

    python3 lab/gate2/quality_swap_check.py qc2 A1

On a symmetric link (P2) a swap is expected to pass: that is why A1 exists.
"""
import json
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
RESULTS = HERE / "results"


def main():
    label, prof = sys.argv[1], sys.argv[2]
    fake = f"{label}swap"
    src, dst = RESULTS / label / prof, RESULTS / fake / prof
    dst.mkdir(parents=True, exist_ok=False)
    try:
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
        code = subprocess.run([sys.executable, str(HERE / "quality_check.py"), fake, prof]).returncode
    finally:
        shutil.rmtree(RESULTS / fake, ignore_errors=True)
        (RESULTS / f"{fake}.jsonl").unlink(missing_ok=True)
    print(f"swapped record: quality_check exit {code} -> "
          + ("caught (PASS)" if code == 1 else "NOT caught (FAIL)"), flush=True)
    sys.exit(0 if code == 1 else 1)


if __name__ == "__main__":
    main()
