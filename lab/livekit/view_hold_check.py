"""LiveKit calls: did Bob's video reach Alice while her view guard still held
it? Alice's app disables Bob's video at subscription while her `viewGuard`
is not sending (lab/livekit/app/lib/main.dart, TrackSubscribedEvent) and
enables it when the guard first logs remote-video-guard sending:true.

Per call with a guard release: seconds from that release to Alice's first
decoded video frame (inbound-rtp framesDecoded > 0) and to the server's
first stream-state active; a negative number means before the release.
"Early" is a first decoded frame more than 0.5 s before the release (stats
come once a second). Then the start freeze on Alice's recording (the
freezedetect span covering the start of the call window).

    python3 lab/livekit/view_hold_check.py > lab/livekit/view_hold_check.txt
"""
import glob
import json
import os
import re
from datetime import datetime

RES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "gate2", "results")


def ts(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def start_freeze(d, profile, label):
    rows = [json.loads(x) for x in open(os.path.join(RES, f"{label}.jsonl"))]
    rows = [r for r in rows if r.get("profile") == profile and r.get("recording_alice")]
    if not rows:
        return None
    lo, hi = rows[0]["recording_alice"]["call_window_s"]
    txt = open(os.path.join(d, "alice_screen_freezedetect.txt"), errors="replace").read()
    st = [float(x) for x in re.findall(r"freeze_start: ([0-9.]+)", txt)]
    en = [float(x) for x in re.findall(r"freeze_end: ([0-9.]+)", txt)]
    for s, e in zip(st, en):
        if s <= lo + 0.5 and e > lo:
            return round(min(e, hi) - lo, 1)
    return 0.0


checked = early = 0
for d in sorted(glob.glob(os.path.join(RES, "lk[lt]*", "*"))):
    p = os.path.join(d, "alice.jsonl")
    if not os.path.exists(p):
        continue
    active = release = first = None
    for line in open(p):
        j = json.loads(line)
        e = j.get("event")
        if e == "stream-state" and j.get("kind") == "VIDEO" and j.get("state") == "active" and active is None:
            active = ts(j["t"])
        if e == "remote-video-guard" and j.get("sending") and release is None:
            release = ts(j["t"])
        if e == "stats" and first is None:
            for r in j.get("reports", []):
                if r.get("type") == "inbound-rtp" and r.get("kind") == "video" and (r.get("framesDecoded") or 0) > 0:
                    first = ts(j["t"])
    if release is None:
        continue
    checked += 1
    is_early = first is not None and first < release - 0.5
    early += is_early
    label, profile = d.split(os.sep)[-2:]
    print(f"{label} {profile}: first decoded {None if first is None else round(first - release, 1)} s, "
          f"stream active {None if active is None else round(active - release, 1)} s from guard release; "
          f"start freeze {start_freeze(d, profile, label)} s{'  EARLY' if is_early else ''}", flush=True)
print(f"checked {checked} LiveKit calls with a guard release; {early} early", flush=True)
