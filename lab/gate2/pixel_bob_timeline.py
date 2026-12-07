"""Bob's side of Pixel P2-blocked calls: guard events and libwebrtc video
suspend / drop-probe lines (s from connected), and the estimate every 10 s.

    python3 lab/gate2/pixel_bob_timeline.py RUN... (run from lab/gate2/results)
"""
import json, sys
from datetime import datetime
def ts(s): return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()
for run in sys.argv[1:]:
    d = f"{run}/P2-blocked"
    ev = [json.loads(l) for l in open(f"{d}/bob.jsonl")]
    conn = next(ts(e["t"]) for e in ev if e.get("event") == "connected")
    out = []
    for e in ev:
        if e.get("event") in ("video-sending", "video-stopped", "video-held", "guard", "call-ended") or "guard" in str(e.get("event")):
            out.append(f"{ts(e['t'])-conn:.1f}:{e['event']}")
    for l in open(f"{d}/bob.jsonl.webrtc.jsonl"):
        w = json.loads(l)
        m = w.get("webrtc", "")
        if "suspend state changed" in m or "big bandwidth drop" in m:
            out.append(f"{ts(w['t'])-conn:.1f}:{'NOT-SUSP' if 'not suspended' in m else ('SUSP' if 'suspend' in m else 'DROP-PROBE')}")
    # estimate every 10 s
    est = []
    for e in ev:
        if e.get("event") == "stats" or "availableOutgoingBitrate" in json.dumps(e):
            v = json.dumps(e)
            import re
            m = re.search(r'"availableOutgoingBitrate":\s*([\d.]+)', v)
            if m: est.append((ts(e["t"]) - conn, float(m.group(1))))
    marks = [f"{t:.0f}s:{v/1000:.0f}k" for t, v in est if int(t) % 10 == 0][:24]
    print(run, " ".join(sorted(out, key=lambda x: float(x.split(':')[0]))), flush=True)
    print("   est", " ".join(marks), flush=True)
