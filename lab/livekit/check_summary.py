"""The encryption check's numbers (docs/LIVEKIT-PLAN.md step 2), one line
per run: exits, connection, the clicks Alice heard from Bob and their
delays, the clicks the eavesdropper heard and their delays, and the frames
each decoded.

Rule, written 2026-12-08 after the first no-key run and before the key and
no-encryption runs: the eavesdropper hears a click only if voice_delay.py
pairs it at under 2 s. On these unshaped calls Alice's delays are ~0.15 s;
voice_delay pairs within 50 s, built for the worst links, and the first
no-key run paired one burst of noise at 4.5 s.

    python3 lab/livekit/check_summary.py LABEL [LABEL...]
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
RES = os.path.join(HERE, "..", "gate2", "results")
HEARD_UNDER_MS = 2000


def delays(path):
    if not os.path.exists(path):
        return None
    return [json.loads(l).get("delay_ms") for l in open(path) if l.strip()]


def last_frames(path):
    """Frames decoded per kind in the last stats line of a phone's log."""
    if not os.path.exists(path):
        return None
    last = None
    for l in open(path):
        e = json.loads(l)
        if e.get("event") == "stats":
            last = e
    if last is None:
        return {}
    return {f"{r.get('kind')}-{r.get('id')}": r.get("framesDecoded", r.get("packetsReceived"))
            for r in last.get("reports", [])}


for label in sys.argv[1:]:
    for l in open(os.path.join(RES, f"{label}.jsonl")):
        r = json.loads(l)
        if "profile" not in r:
            continue
        d = os.path.join(RES, label, r["profile"])
        a, e = delays(os.path.join(d, "voice_delay.jsonl")), delays(os.path.join(d, "eve_voice_delay.jsonl"))
        print(json.dumps({
            "label": label, "profile": r["profile"], "media": r.get("media"),
            "e2ee": r.get("livekit_e2ee"), "eavesdrop": r.get("eavesdrop"),
            "exits": [r.get("alice_exit"), r.get("bob_exit"), r.get("eve_exit")],
            "connected": [(r.get(w) or {}).get("connected") for w in ("alice", "bob")],
            "connect_ms": (r.get("alice") or {}).get("connect-ms"),
            "alice_delays_ms": a,
            "eve_delays_ms": e,
            "eve_heard_under_2s": None if e is None else sum(1 for x in e if x is not None and x < HEARD_UNDER_MS),
            "clicks_sent": len(a) if a is not None else None,
            "frames_decoded": [(r.get(w) or {}).get("video-frames-decoded") for w in ("alice", "bob")],
            "eve_last_stats": last_frames(os.path.join(d, "eve.jsonl")),
        }), flush=True)
