"""For each guard stop mid-call in the given LiveKit calls (server log at
debug), when did the server get Alice's hold, when did video-size packets
(UDP payload over 400 bytes) toward Alice stop before her shaper
(g2c-alice_media.pcap, eth0) and after it (g2c-alice_media_in.pcap, ifb0:
as the phone got them), and when did her decoded-frame count stop rising.
Written to tell a hold the server ignored from video already in flight on
the shaped link (view_hold_check.py counts decoding from 3 s after a stop).

    python3 lab/livekit/stop_drain_check.py lkts7 lkts8 lktp7
"""
import collections
import datetime
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
RES = os.path.join(HERE, "..", "gate2", "results")
PROF = "P3-blocked"


def ts(s):
    return datetime.datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def hms(t):
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%H:%M:%S.%f")[:12]


def video_to_alice(pcap):
    out = subprocess.run(["tcpdump", "-nn", "-tt", "-r", pcap], capture_output=True, text=True).stdout
    rows = []
    for l in out.splitlines():
        m = re.match(r"(\d+\.\d+) IP (\S+)\.\d+ > (\S+)\.\d+: UDP, length (\d+)", l)
        if m:
            rows.append((float(m[1]), m[2], m[3], int(m[4])))
    c = collections.Counter()
    for r in rows:
        c[r[1]] += 1
        c[r[2]] += 1
    alice = c.most_common(1)[0][0]  # in every packet on her own link
    return [t for t, s, d, n in rows if d == alice and n > 400]


for label in sys.argv[1:]:
    d = os.path.join(RES, label, PROF)
    ev = [json.loads(l) for l in open(os.path.join(d, "alice.jsonl"))]
    stops = [ts(e["t"]) for e in ev if e.get("event") == "remote-video-guard" and e.get("sending") is False]
    decoded = []  # (time, framesDecoded of inbound video)
    for e in ev:
        if e.get("event") != "stats":
            continue
        n = sum(r.get("framesDecoded", 0) for r in e.get("reports", [])
                if r.get("type") == "inbound-rtp" and r.get("kind") == "video")
        decoded.append((ts(e["t"]), n))
    holds = []
    for l in open(os.path.join(d, "livekit.log")):
        if "service/rtcservice.go" in l and '"participant": "alice"' in l and '"disabled": true' in l:
            holds.append(ts(l.split("\t")[0]))
    pre = video_to_alice(os.path.join(d, "g2c-alice_media.pcap"))
    post = video_to_alice(os.path.join(d, "g2c-alice_media_in.pcap"))
    for s in stops:
        h = next((t for t in holds if t >= s), None)
        nxt = next((t for t in stops if t > s), s + 600)
        # last video-size packet within 10 s after the stop, before a gap of 2 s
        def last_after(ts_list, start):
            last = None
            for t in ts_list:
                if t < start:
                    continue
                if t > start + 10 or (last is not None and t - last > 2):
                    break
                last = t
            return last
        lp = last_after(pre, s)
        lq = last_after(post, s)
        rises = [t for (t, n), (_, n0) in zip(decoded[1:], decoded) if n > n0 and s <= t < min(nxt, s + 20)]
        last_rise = None
        for t in rises:
            if last_rise is not None and t - last_rise > 2.5:
                break
            last_rise = t
        f = lambda t: "none" if t is None else f"+{t - s:.2f} s"
        print(f"{label} stop {hms(s)}: server got hold {f(h)}; video toward Alice ended "
              f"before shaper {f(lp)}, after shaper {f(lq)}; frames decoded until {f(last_rise)}",
              flush=True)
