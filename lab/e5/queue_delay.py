#!/usr/bin/env python3
"""How long each of Bob's packets took to get through Alice's incoming
shaper around the moment Bob's video starts (RESULTS-video-stall.md).

Bob's capture (`g2c-bob_media.pcap`, eth0) has each packet as he sent it;
Alice's ifb0 capture (`g2c-alice_media_in.pcap`, calls.py media_capture)
has it as it left her shaper. The two containers share the host's clock.
Packets are matched on SSRC and RTP sequence number.

Writes OUT.jsonl, one line per packet Bob sent (time from his first video
packet, stream, size, delay in ms or null if it never came out), flushed
per line; and prints one summary line per 100 ms from 2 s before to 6 s
after the first video packet: bytes Bob sent by stream, packets lost,
largest delay.

    python3 lab/e5/queue_delay.py LABEL OUT.jsonl
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from rtp_pcap import packets, rtp  # noqa: E402

RESULTS = Path(__file__).resolve().parent.parent / "gate2" / "results"
# Payload types in these calls' SDP (vs1 capture): 111 Opus, 119 VP8 as
# sent, 97 and 120 the retransmission/padding streams libwebrtc probes on.
KIND = {111: "audio", 119: "video", 97: "rtx", 120: "rtx"}


def read(path):
    out = []
    for t, src, dst, size, payload in packets(path):
        r = rtp(payload)
        if r:
            ssrc, seq, pt, _m, _off = r
            out.append((t, src, dst, size, ssrc, seq, pt))
    return out


def main():
    label, out = sys.argv[1], sys.argv[2]
    (d,) = list((RESULTS / label).glob("*/"))
    sent = read(d / "g2c-bob_media.pcap")
    got = read(d / "g2c-alice_media_in.pcap")
    bob_src = {s for _t, s, _d, _z, _x, _q, pt in sent if pt == 111}
    # Bob's own sending address is the one his Opus left from most often.
    bob = max(bob_src, key=lambda a: sum(1 for p in sent if p[1] == a and p[6] == 111))
    mine = [p for p in sent if p[1] == bob]
    arrival = {}
    for t, _s, _d, _z, ssrc, seq, _pt in got:
        arrival.setdefault((ssrc, seq), t)
    first_video = min(p[0] for p in mine if KIND.get(p[6]) == "video")
    rows = []
    with open(out, "w") as f:
        for t, _s, _d, size, ssrc, seq, pt in mine:
            a = arrival.get((ssrc, seq))
            row = {"t": round(t - first_video, 4), "kind": KIND.get(pt, str(pt)),
                   "size": size, "delay_ms": None if a is None else round((a - t) * 1000, 1)}
            rows.append(row)
            f.write(json.dumps(row) + "\n")
            f.flush()
    audio_before = [r["delay_ms"] for r in rows
                    if r["kind"] == "audio" and -10 < r["t"] < -0.5 and r["delay_ms"] is not None]
    lost_before = sum(1 for r in rows if r["kind"] == "audio" and -10 < r["t"] < -0.5
                      and r["delay_ms"] is None)
    audio_before.sort()
    print(json.dumps({"label": label, "bob_sent": len(mine), "matched": sum(
        1 for r in rows if r["delay_ms"] is not None),
        "audio_10s_before_video": len(audio_before) + lost_before,
        "audio_lost_before": lost_before,
        "audio_delay_ms_median_before": audio_before[len(audio_before) // 2] if audio_before else None,
        "audio_delay_ms_min_before": audio_before[0] if audio_before else None}), flush=True)
    for w in range(-20, 60):
        lo, hi = w / 10, (w + 1) / 10
        win = [r for r in rows if lo <= r["t"] < hi]
        if not win:
            continue
        by = {}
        for r in win:
            by[r["kind"]] = by.get(r["kind"], 0) + r["size"]
        delays = [r["delay_ms"] for r in win if r["delay_ms"] is not None]
        print(json.dumps({"from_s": lo, "bytes": by,
                          "lost": sum(1 for r in win if r["delay_ms"] is None),
                          "max_delay_ms": max(delays) if delays else None}), flush=True)


if __name__ == "__main__":
    main()
