"""Each phone's sender estimates (availableOutgoingBitrate on the selected
candidate pair; for the LiveKit app its publisher connection) per run label, for check_trials.sh: min, median, max, and
how many were under 4,000,000 bit/s."""
import json
import os
import statistics
import sys

RESULTS = os.path.join(os.path.dirname(__file__), "..", "gate2", "results")
for label in sys.argv[1:]:
    for who in ("alice", "bob"):
        p = os.path.join(RESULTS, label, "none", f"{who}.jsonl")
        est = []
        if os.path.exists(p):
            for line in open(p):
                r = json.loads(line)
                if r.get("event") != "stats":
                    continue
                for x in r.get("reports", []):
                    v = x.get("availableOutgoingBitrate")
                    # LiveKit's app logs both its connections; the sender's
                    # estimate is the publisher's.
                    if x.get("pc") not in (None, "publisher"):
                        continue
                    if x.get("type") == "candidate-pair" and v not in (None, "null"):
                        est.append(float(v))
        out = {"label": label, "who": who, "n": len(est)}
        if est:
            out.update(min=min(est), median=statistics.median(est), max=max(est),
                       under_4M=sum(1 for e in est if e < 4_000_000))
        print(json.dumps(out), flush=True)
