"""For each guard stop mid-call in the given LiveKit calls (server log at
debug), times after Alice's stop of:
  - the server receiving her hold (`"disabled": true` track setting),
  - the server muting its forwarder of Bob's video to her ("setting
    forwarder mute", muted true),
  - the last of Bob's VP8 video packets, and the last resend (RTX), entering
    her link before her shaper (g2c-alice_media.pcap, eth0),
  - the last VP8 packet reaching her phone after the shaper
    (g2c-alice_media_in.pcap, ifb0: as the phone got it),
  - the last stats sample whose decoded-frame count rose (stats are 1 s
    apart).
Payload types are read from the call's own SDP in livekit.log (rtpmap VP8,
fmtp apt= for its resends), not assumed. Written to tell a hold the server
ignored from video already queued on the shaped link (view_hold_check.py
counts decoding from 3 s after a stop). Review 2026-12-10: the first
version counted packets by size only and so took resends for video.

    python3 lab/livekit/stop_drain_check.py lkts7 lkts8 lktp7
"""
import collections
import datetime
import json
import os
import re
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
RES = os.path.join(HERE, "..", "gate2", "results")
PROF = os.environ.get("PROF", "P3-blocked")


def ts(s):
    return datetime.datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def read_pcap(path):
    """(time, src, dst, udp payload bytes) for every IPv4 UDP packet."""
    out = []
    with open(path, "rb") as f:
        gh = f.read(24)
        magic = struct.unpack("<I", gh[:4])[0]
        e = "<" if magic in (0xA1B2C3D4, 0xA1B23C4D) else ">"
        nano = magic in (0xA1B23C4D, 0x4D3CB2A1)
        link = struct.unpack(e + "I", gh[20:24])[0]
        off = {1: 14, 113: 16}.get(link, 0)
        while True:
            h = f.read(16)
            if len(h) < 16:
                break
            s, us, incl, _ = struct.unpack(e + "IIII", h)
            d = f.read(incl)
            ip = d[off:]
            if len(ip) < 28 or ip[0] >> 4 != 4 or ip[9] != 17:
                continue
            ihl = (ip[0] & 15) * 4
            out.append((s + us / (1e9 if nano else 1e6),
                        ".".join(map(str, ip[12:16])), ".".join(map(str, ip[16:20])),
                        ip[ihl + 8:]))
    return out


def to_alice(rows):
    c = collections.Counter()
    for _, s, d, _ in rows:
        c[s] += 1
        c[d] += 1
    alice = c.most_common(1)[0][0]  # in every packet on her own link
    return [(t, pl) for t, s, d, pl in rows if d == alice]


def rtp_pt(pl):
    if len(pl) < 12 or pl[0] >> 6 != 2:
        return None
    return pl[1] & 0x7F


def payload_types(log):
    text = open(log).read()
    vp8 = {int(m) for m in re.findall(r"a=rtpmap:(\d+) VP8/90000", text)}
    rtx = {int(a) for a, b in re.findall(r"a=fmtp:(\d+) apt=(\d+)", text) if int(b) in vp8}
    return vp8, rtx


for label in sys.argv[1:]:
    d = os.path.join(RES, label, PROF)
    log = os.path.join(d, "livekit.log")
    vp8, rtx = payload_types(log)
    ev = [json.loads(l) for l in open(os.path.join(d, "alice.jsonl"))]
    stops = [ts(e["t"]) for e in ev if e.get("event") == "remote-video-guard" and e.get("sending") is False]
    decoded = []
    for e in ev:
        if e.get("event") == "stats":
            n = sum(r.get("framesDecoded", 0) for r in e.get("reports", [])
                    if r.get("type") == "inbound-rtp" and r.get("kind") == "video")
            decoded.append((ts(e["t"]), n))
    holds, mutes = [], []
    for l in open(log):
        if '"participant": "alice"' not in l:
            continue
        if "service/rtcservice.go" in l and '"disabled": true' in l:
            holds.append(ts(l.split("\t")[0]))
        if "setting forwarder mute" in l and '"muted": true' in l:
            mutes.append(ts(l.split("\t")[0]))
    pre = to_alice(read_pcap(os.path.join(d, "g2c-alice_media.pcap")))
    post = to_alice(read_pcap(os.path.join(d, "g2c-alice_media_in.pcap")))
    for i, s in enumerate(stops):
        nxt = stops[i + 1] if i + 1 < len(stops) else s + 600
        f = lambda t: "none" if t is None else f"+{t - s:.2f} s"
        first = lambda xs: next((t for t in xs if s <= t < nxt), None)

        def last(rows, pts):
            ts_ = [t for t, pl in rows if s <= t < min(nxt, s + 30) and rtp_pt(pl) in pts]
            return max(ts_) if ts_ else None

        rises = [t for (t, n), (_, n0) in zip(decoded[1:], decoded) if n > n0 and s <= t < nxt]
        print(f"{label} stop {datetime.datetime.fromtimestamp(s, datetime.timezone.utc):%H:%M:%S.%f}"[:-3]
              + f": hold at server {f(first(holds))}; forwarder muted {f(first(mutes))}; "
              f"into her link: last video {f(last(pre, vp8))}, last resend {f(last(pre, rtx))}; "
              f"reaching her phone: last video {f(last(post, vp8))}; "
              f"frames decoded until {f(max(rises) if rises else None)} "
              f"(payload types video {sorted(vp8)}, resend {sorted(rtx)})", flush=True)
