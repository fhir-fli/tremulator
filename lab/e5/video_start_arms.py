#!/usr/bin/env python3
"""Compare the video-start arms (RESULTS-video-start.md): for each arm, the
frozen seconds of Bob's picture on Alice's screen (the judged recording,
table.py: recording_alice) in both windows, per call, with median and mean;
and Bob's start pause from video_stall_pauses.py's reading of libwebrtc's
log. One JSON line per call to OUT.jsonl, flushed as written; one summary
line per arm printed.

    python3 lab/e5/video_start_arms.py OUT.jsonl ARM=PREFIX:N ...
    e.g. baseline=vs:24 noprobe=vnp:12
"""
import json
import statistics
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from video_stall_pauses import first_pause, read  # noqa: E402

RESULTS = Path(__file__).resolve().parent.parent / "gate2" / "results"


def call(label):
    p = RESULTS / f"{label}.jsonl"
    if not p.exists():
        return None
    rows = [json.loads(l) for l in open(p) if l.strip()]
    done = [r for r in rows if r.get("profile") and "recording_alice" in r]
    if len(done) != 1:
        return None
    rec = done[0]["recording_alice"] or {}
    w = rec.get("windows") or {}
    return {
        "placed_frozen_s": (w.get("placed-to-hangup") or {}).get("frozen_s"),
        "connected_frozen_s": (w.get("connected-to-first-end") or {}).get("frozen_s"),
        "area": rec.get("area"),
    }


def stats(xs):
    xs = [x for x in xs if x is not None]
    if not xs:
        return None
    return {"n": len(xs), "median": round(statistics.median(xs), 2),
            "mean": round(statistics.mean(xs), 2), "min": min(xs), "max": max(xs)}


def main():
    out, arms = sys.argv[1], sys.argv[2:]
    with open(out, "w") as f:
        for arm in arms:
            name, spec = arm.split("=")
            prefix, n = spec.split(":")
            rows = []
            for i in range(1, int(n) + 1):
                label = f"{prefix}{i}"
                c = call(label)
                if c is None:
                    print(f"{label}: no measured call", flush=True)
                    continue
                ev = read(label, "bob")
                c["bob_start_pause_s"] = None if ev is None else first_pause(ev)
                c.update({"arm": name, "call": label})
                rows.append(c)
                f.write(json.dumps(c) + "\n")
                f.flush()
            print(json.dumps({
                "arm": name, "calls": len(rows),
                "areas": sorted({r["area"] for r in rows if r["area"]}),
                "connected_frozen_s": stats([r["connected_frozen_s"] for r in rows]),
                "placed_frozen_s": stats([r["placed_frozen_s"] for r in rows]),
                "bob_start_pause_s": stats([r["bob_start_pause_s"] for r in rows]),
            }), flush=True)


if __name__ == "__main__":
    main()
