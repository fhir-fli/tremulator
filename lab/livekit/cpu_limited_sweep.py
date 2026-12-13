"""Every call directory under lab/gate2/results: stats samples (both phones)
in which any video encoder reported qualityLimitationReason "cpu".
One line per call with any; a count of calls checked at the end.

    python3 lab/livekit/cpu_limited_sweep.py > lab/livekit/cpu_limited_sweep.txt
"""
import glob
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "e5"))
from table import cpu_limited  # noqa: E402

RES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "gate2", "results")
checked = with_stats = flagged = 0
for d in sorted(glob.glob(os.path.join(RES, "*", "*"))):
    if not os.path.exists(os.path.join(d, "alice.jsonl")):
        continue
    checked += 1
    n = cpu_limited(d)
    if n:
        flagged += 1
        print(f"{os.path.relpath(d, RES)} {n}", flush=True)
print(f"checked {checked} calls; {flagged} with CPU-limited encoder samples", flush=True)
