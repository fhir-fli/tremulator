#!/usr/bin/env python3
"""Test one reading of the video pause at start (RESULTS-video-stall.md):
that libwebrtc's delay-based estimator backed off to 0.85 x the measured
send rate minus 5 kbit/s (aimd_rate_control.cc, branch-heads/7871, lines
285-293; our log: "back off factor 0.85"), floored at the configured
minimum, while only sound was flowing.

For each call and phone: the estimate libwebrtc gave when it paused the
video ("Pausing observer ... current estimate of N"), against the send rate
in the app's own once-a-second stats (transport bytesSent) over the last
full second before that line, and against 0.85 x rate - 5,000. The send
rate here is what left the phone, not what libwebrtc counted as
acknowledged, so this is an approximate check. One JSON line per phone,
flushed as written.

    python3 lab/e5/video_stall_backoff.py OUT.jsonl LABEL...
"""
import json
import re
import sys
from datetime import datetime
from pathlib import Path

RESULTS = Path(__file__).resolve().parent.parent / "gate2" / "results"
PAUSING = re.compile(r"Pausing observer \S+ with configured min bitrate \d+ "
                     r"and current estimate of (\d+)")
FLOOR = re.compile(r"total_requested_min_bitrate: (\d+) bps")


def when(t):
    return datetime.fromisoformat(t.replace("Z", "+00:00")).timestamp()


def one(label, phone):
    dirs = list((RESULTS / label).glob("*/"))
    if len(dirs) != 1:
        return None
    d = dirs[0]
    pause_t = est = floor = None
    for line in open(d / f"{phone}.jsonl.webrtc.jsonl"):
        r = json.loads(line)
        text = r.get("webrtc", "")
        m = FLOOR.search(text)
        if m and pause_t is None:
            floor = int(m.group(1))
        m = PAUSING.search(text)
        if m:
            pause_t, est = when(r["t"]), int(m.group(1))
            break
    if pause_t is None:
        return {"call": label, "phone": phone, "paused": False}
    samples = []
    for line in open(d / f"{phone}.jsonl"):
        r = json.loads(line)
        if r.get("event") != "stats":
            continue
        t = when(r["t"])
        if t > pause_t:
            break
        sent = [x.get("bytesSent") for x in r["reports"] if x.get("type") == "transport"]
        if sent and sent[0] is not None:
            samples.append((t, sent[0]))
    if len(samples) < 2:
        return {"call": label, "phone": phone, "paused": True, "est": est,
                "rate": None}
    (t1, b1), (t2, b2) = samples[-2], samples[-1]
    rate = (b2 - b1) * 8 / (t2 - t1)
    predicted = max(0.85 * rate - 5000, floor or 0)
    return {"call": label, "phone": phone, "paused": True, "est": est,
            "floor": floor, "send_rate": round(rate),
            "window_s": round(t2 - t1, 2),
            "before_pause_s": round(pause_t - t2, 2),
            "predicted": round(predicted),
            "est_over_predicted": round(est / predicted, 2)}


def main():
    out, labels = sys.argv[1], sys.argv[2:]
    with open(out, "w") as f:
        for label in labels:
            for phone in ("bob", "alice"):
                r = one(label, phone)
                if r is None:
                    print(f"{label} {phone}: no single result folder", flush=True)
                    continue
                f.write(json.dumps(r) + "\n")
                f.flush()


if __name__ == "__main__":
    main()
