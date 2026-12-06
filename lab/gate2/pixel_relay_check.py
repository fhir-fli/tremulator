#!/usr/bin/env python3
"""Did a Pixel call's media go through the relay? Read from the relay's own
log (turn.log, coturn), not from the route the app reports.

Why: pxs11 (P2-blocked) reported route prflx→host / host→prflx, yet coturn
carried its media all call. Bob shares the relay's Docker network, so he can
reach the Pixel's relay address (172.18.0.3:<relay port>) from his host
candidate; libwebrtc then names that address peer-reflexive (prflx), not
relay. The app's label reads candidate types, so it calls a relayed call
direct.

Per label: the bytes coturn relayed for allocations made by the Pixel
(session remote = the Pixel's address) and by Bob, from coturn's periodic
"peer usage" lines (rb = bytes received from peers, sb = sent to peers).
relayed = the Pixel's or Bob's allocation carried 100 kB or more.
One JSON line per label, flushed.

    python3 lab/gate2/pixel_relay_check.py LABEL... > OUT.jsonl
"""
import json
import re
import sys
from pathlib import Path

RES = Path(__file__).resolve().parent / "results"
CLOSED = re.compile(r"session (\d+): closed .*remote ([\d.]+):\d+")
PEER = re.compile(r"session (\d+): peer usage: .*rb=(\d+), sp=\d+, sb=(\d+)")
ENOUGH = 100_000

def calls(label):
    for line in open(RES / f"{label}.jsonl"):
        rec = json.loads(line)
        if "phone" in rec and "alice" in rec:
            yield label, rec


for label, rec in (x for name in sys.argv[1:] for x in calls(name)):
    phone = rec["phone"]
    d = RES / label / rec["profile"]
    owner, peer = {}, {}
    for line in open(d / "turn.log", errors="replace"):
        m = CLOSED.search(line)
        if m:
            owner[m.group(1)] = m.group(2)
        m = PEER.search(line)
        if m:
            s = peer.setdefault(m.group(1), [0, 0])
            s[0] += int(m.group(2)); s[1] += int(m.group(3))
    by = {"pixel": [0, 0], "bob": [0, 0], "unknown": [0, 0]}
    for s, (rb, sb) in peer.items():
        who = "pixel" if owner.get(s) == phone else ("bob" if s in owner else "unknown")
        by[who][0] += rb; by[who][1] += sb
    relayed = max(sum(by["pixel"]), sum(by["bob"])) >= ENOUGH
    print(json.dumps({"label": label, "profile": rec["profile"], "route_reported": (rec["alice"] or {}).get("route"),
                      "pixel_alloc_peer_bytes_in_out": by["pixel"], "bob_alloc_peer_bytes_in_out": by["bob"],
                      "unowned_peer_bytes_in_out": by["unknown"], "relayed": relayed}), flush=True)
