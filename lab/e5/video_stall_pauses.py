#!/usr/bin/env python3
"""Read libwebrtc's video pauses out of each call's own log
(`--webrtc-log info`, RESULTS-video-stall.md).

For each call label and phone: every "Video suspend state changed to"
line as ("pause" | "resume", seconds after the first resume, which is the
encoder's start), and the estimate libwebrtc gave when it first paused the
video ("Pausing observer ... current estimate of N"). One JSON line per
phone, written and flushed as read; and a summary line per label set.

    python3 lab/e5/video_stall_pauses.py OUT.jsonl LABEL...
"""
import json
import re
import statistics
import sys
from datetime import datetime
from pathlib import Path

RESULTS = Path(__file__).resolve().parent.parent / "gate2" / "results"
SUSPEND = re.compile(r"Video suspend state changed to: (not suspended|suspended)")
PAUSING = re.compile(r"Pausing observer \S+ with configured min bitrate \d+ "
                     r"and current estimate of (\d+)")


def when(t):
    return datetime.fromisoformat(t.replace("Z", "+00:00")).timestamp()


def read(label, phone):
    logs = list((RESULTS / label).glob(f"*/{phone}.jsonl.webrtc.jsonl"))
    if len(logs) != 1:
        return None
    events, t0, est = [], None, None
    for line in open(logs[0]):
        r = json.loads(line)
        text = r.get("webrtc", "")
        m = SUSPEND.search(text)
        if m:
            t = when(r["t"])
            if t0 is None:
                t0 = t
            events.append(["resume" if m.group(1) == "not suspended" else "pause",
                           round(t - t0, 1)])
        m = PAUSING.search(text)
        if m and est is None:
            est = m.group(1)
            events.append(["est", est])
    return events


def first_pause(events):
    """Length of the pause that starts within 1 s of the encoder's start,
    or None when there is none; open-ended pauses count to the last event."""
    ev = [e for e in events if e[0] != "est"]
    for i, (kind, t) in enumerate(ev):
        if kind == "pause" and t <= 1.0:
            for kind2, t2 in ev[i + 1:]:
                if kind2 == "resume":
                    return round(t2 - t, 1)
            return None  # never resumed: reported separately
    return 0.0


def main():
    out, labels = sys.argv[1], sys.argv[2:]
    lengths = {"bob": [], "alice": []}
    never = {"bob": 0, "alice": 0}
    with open(out, "w") as f:
        for label in labels:
            for phone in ("bob", "alice"):
                events = read(label, phone)
                if events is None:
                    print(f"{label} {phone}: no single webrtc log", flush=True)
                    continue
                f.write(json.dumps({"call": label, "phone": phone,
                                    "events": events}) + "\n")
                f.flush()
                p = first_pause(events)
                if p is None:
                    never[phone] += 1
                else:
                    lengths[phone].append(p)
    for phone in ("bob", "alice"):
        ls = lengths[phone]
        paused = [x for x in ls if x > 0]
        print(json.dumps({
            "phone": phone, "calls": len(ls) + never[phone],
            "paused_at_start": len(paused) + never[phone],
            "never_resumed": never[phone],
            "min": min(paused, default=None), "max": max(paused, default=None),
            "median": statistics.median(paused) if paused else None,
        }), flush=True)


if __name__ == "__main__":
    main()
