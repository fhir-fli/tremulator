"""Per tuning call (run_tuning.sh) and its baseline (lkl15-17), P3-blocked:
whether the arm's setting acted, and what happened on Alice's side.

    python3 lab/livekit/tuning_check.py > lab/livekit/tuning_check.txt

Setting evidence:
  S  livekit.yaml has use_send_side_bwe: true, and the server logged
     "using send side BWE" (rtc/transport.go, livekit 1.13.11).
  P  livekit.yaml has allow_pause: true (livekit-server parses its config
     strictly: a wrong key stops it), and Alice's app logs every
     stream-state the server sends (paused / active).
  Q  Alice's app logged subscribe-quality-set LOW.
Alice's side: her guards' video events, reconnects, and stream-state
events, each with seconds from her `connected`.
"""
import json
import os
import sys
from datetime import datetime

ROOT = os.path.join(os.path.dirname(__file__), "..", "gate2", "results")
LABELS = ["lkl15", "lkl16", "lkl17"] + [f"lkt{a}{n}" for a in "spq" for n in (1, 2, 3)]


def ts(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


for label in LABELS:
    d = os.path.join(ROOT, label, "P3-blocked")
    if not os.path.isdir(d):
        print(label, "missing", flush=True)
        continue
    yaml = open(os.path.join(d, "livekit.yaml")).read()
    cc = [l.strip() for l in yaml.splitlines() if l.startswith("    ")]
    lk = open(os.path.join(d, "livekit.log"), errors="replace").read()
    ssb = lk.count("using send side BWE")
    t0 = None
    ev = []
    quality = None
    for line in open(os.path.join(d, "alice.jsonl")):
        j = json.loads(line)
        e = j.get("event")
        if e == "connected" and t0 is None:
            t0 = ts(j["t"])
        if e == "subscribe-quality-set":
            quality = j.get("quality")
        if e in ("video-sending", "remote-video-guard", "reconnecting", "reconnected",
                 "stream-state", "room-disconnected"):
            rel = None if t0 is None else round(ts(j["t"]) - t0, 1)
            what = {k: v for k, v in j.items() if k in ("sending", "state", "why", "reason", "kind")}
            ev.append((rel, e, what))
    print(f"{label}: congestion_control {cc or 'none'}; 'using send side BWE' x{ssb}; "
          f"subscribe-quality {quality}", flush=True)
    for rel, e, what in ev:
        print(f"    {rel} s  {e} {json.dumps(what)}", flush=True)
sys.exit(0)
