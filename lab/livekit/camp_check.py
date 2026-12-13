"""Camp-link calls (run_camp.sh: ours lkoc1-3, LiveKit lklc1-3, on U0-blocked
and U1-blocked): per call, where Alice's picture of Bob froze, what picture
she decoded, and what her app logged about video.

    python3 lab/livekit/camp_check.py > lab/livekit/camp_check.txt

Freezes: ffmpeg freezedetect's spans on alice_screen.mp4 (the file the
table's frozen number comes from), clipped to the call window
(recording_alice.call_window_s), in seconds from the window's start.
Picture: Alice's inbound-rtp video stats, counting only samples where
framesDecoded rose (frameWidth goes stale while nothing decodes).
Events: Alice's video and connection events, seconds from her `connected`.
Encoder: per phone, the stats samples in which any of its video encoders
reported qualityLimitationReason "cpu" (WebRTC's own flag that encoding
could not keep up), out of its samples with a video encoder.
"""
import json
import os
import re
import statistics
import sys
from collections import Counter
from datetime import datetime

RES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "gate2", "results")
LABELS = sys.argv[1:] or ([f"lkoc{n}" for n in (1, 2, 3)] + [f"lklc{n}" for n in (1, 2, 3)])
EVENTS = ("video-sending", "remote-video", "remote-video-sized", "remote-video-guard", "video-kept-off",
          "reconnecting", "reconnected", "stream-state", "room-disconnected", "ice-state")


def ts(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def freezes(path, lo, hi):
    txt = open(path, errors="replace").read()
    starts = [float(x) for x in re.findall(r"freeze_start: ([0-9.]+)", txt)]
    ends = [float(x) for x in re.findall(r"freeze_end: ([0-9.]+)", txt)]
    ends += [None] * (len(starts) - len(ends))
    out = []
    for s, e in zip(starts, ends):
        e = hi if e is None else e
        a, b = max(s, lo), min(e, hi)
        if b > a:
            out.append((round(a - lo, 1), round(b - a, 1)))
    return out


def picture(path):
    t0, prev, widths, fps, n = None, {}, Counter(), [], 0
    for line in open(path):
        j = json.loads(line)
        if j.get("event") == "connected" and t0 is None:
            t0 = ts(j["t"])
        if j.get("event") != "stats":
            continue
        for r in j.get("reports", []):
            if r.get("type") != "inbound-rtp" or r.get("kind") != "video":
                continue
            fd = r.get("framesDecoded") or 0
            if fd > prev.get(r["id"], 0):
                n += 1
                widths[r.get("frameWidth")] += 1
                if r.get("framesPerSecond") is not None:
                    fps.append(r["framesPerSecond"])
            prev[r["id"]] = fd
    return n, dict(sorted(widths.items(), key=lambda kv: (kv[0] is None, kv[0]))), \
        (round(statistics.median(fps), 1) if fps else None)


def cpu_limited(path):
    n = cpu = 0
    for line in open(path):
        j = json.loads(line)
        if j.get("event") != "stats":
            continue
        rs = [r for r in j.get("reports", []) if r.get("type") == "outbound-rtp" and r.get("kind") == "video"]
        if rs:
            n += 1
            cpu += any(r.get("qualityLimitationReason") == "cpu" for r in rs)
    return cpu, n


for label in LABELS:
    for line in open(os.path.join(RES, f"{label}.jsonl")):
        c = json.loads(line)
        if "profile" not in c:
            continue
        d = os.path.join(RES, label, c["profile"])
        ra = c["recording_alice"]
        lo, hi = ra["call_window_s"]
        fz = freezes(os.path.join(d, "alice_screen_freezedetect.txt"), lo, hi)
        n, widths, fps = picture(os.path.join(d, "alice.jsonl"))
        print(f"{label} {c['profile']}: Alice frozen {ra['frozen_s_per_min']} s/min over {round(hi - lo, 1)} s; "
              f"freezes >=1 s (start s, length s): {[f for f in fz if f[1] >= 1]}", flush=True)
        print(f"    decoding samples {n}; width while decoding {widths}; median fps {fps}", flush=True)
        print("    encoder cpu-limited samples: " + "; ".join(
            "%s %d of %d" % ((w,) + cpu_limited(os.path.join(d, f"{w}.jsonl"))) for w in ("bob", "alice")), flush=True)
        t0 = None
        for l2 in open(os.path.join(d, "alice.jsonl")):
            j = json.loads(l2)
            e = j.get("event")
            if e == "connected" and t0 is None:
                t0 = ts(j["t"])
            if e in EVENTS:
                rel = None if t0 is None else round(ts(j["t"]) - t0, 1)
                what = {k: v for k, v in j.items() if k not in ("t", "event", "call", "reports")}
                print(f"    {rel} s  {e} {json.dumps(what)[:160]}", flush=True)
sys.exit(0)
