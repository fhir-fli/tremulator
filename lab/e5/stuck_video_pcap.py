"""What crossed the wire, second by second, in a call whose video stopped
(e5mlP2r2, RESULTS-E5m-length.md): Bob's encoder made 5 frames and his
estimate stayed at 121,281 bit/s for 4 minutes.

Reads one phone's media capture (pcap, Ethernet, 96-byte snap), finds the
RTP and RTCP inside UDP, unwrapping TURN ChannelData and Send/Data
indications. SRTP leaves the RTP header clear, and SRTCP the first RTCP
header (version, count/fmt, packet type) and the sender's SSRC. Per second
from the first media packet, per direction (out: from PHONE_IP):
  - RTP packets and bytes (UDP payload length) per SSRC, payload type;
  - RTCP packets by type/fmt: 200 SR, 201 RR, 205/1 NACK, 205/15 transport
    feedback (TWCC), 206/1 PLI, 206/4 FIR, 206/15 REMB.
One JSON line per second, flushed.

    python3 lab/e5/stuck_video_pcap.py PCAP PHONE_IP > OUT
"""
import collections
import json
import struct
import sys

path, me = sys.argv[1], sys.argv[2]


def ip(b):
    return ".".join(str(x) for x in b)


def packets(p):
    with open(p, "rb") as f:
        g = f.read(24)
        endian = "<" if g[:4] == b"\xd4\xc3\xb2\xa1" else ">"
        while True:
            h = f.read(16)
            if len(h) < 16:
                return
            sec, usec, incl, orig = struct.unpack(endian + "IIII", h)
            yield sec + usec / 1e6, f.read(incl), orig


def inner(udp_payload):
    """The RTP/RTCP bytes inside a UDP payload, or None."""
    b = udp_payload
    if len(b) < 2:
        return None
    if 0x40 <= b[0] <= 0x7F:  # TURN ChannelData
        return b[4:]
    if b[0] < 2:  # STUN: Send (0x0016) or Data (0x0017) indication
        mtype = struct.unpack(">H", b[:2])[0]
        if mtype in (0x0016, 0x0017):
            i = 20
            while i + 4 <= len(b):
                at, ln = struct.unpack(">HH", b[i:i + 4])
                if at == 0x0013:  # DATA
                    return b[i + 4:]
                i += 4 + ln + (-ln % 4)
        return None
    if 0x80 <= b[0] <= 0xBF:
        return b
    return None


t0 = None
cur = None
bucket = None


def flush():
    if bucket is not None:
        print(json.dumps({"s": cur, **{k: dict(v) for k, v in bucket.items()}}), flush=True)


for t, frame, orig in packets(path):
    if len(frame) < 14 + 20 or frame[12:14] != b"\x08\x00":
        continue
    ihl = (frame[14] & 0x0F) * 4
    if frame[23] != 17:
        continue
    src, dst = ip(frame[26:30]), ip(frame[30:34])
    u = 14 + ihl
    udp_len = struct.unpack(">H", frame[u + 4:u + 6])[0] - 8
    payload = frame[u + 8:]
    m = inner(payload)
    if m is None or len(m) < 12:
        continue
    d = "out" if src == me else "in" if dst == me else None
    if d is None:
        continue
    pt = m[1]
    if t0 is None:
        t0 = t
    s = int(t - t0)
    if s != cur:
        flush()
        cur, bucket = s, collections.defaultdict(collections.Counter)
    if 200 <= pt <= 207:
        fmt = m[0] & 0x1F
        bucket[d + "_rtcp"][f"{pt}/{fmt}"] += 1
    else:
        ssrc = struct.unpack(">I", m[8:12])[0]
        key = f"{ssrc:08x}/pt{pt & 0x7F}"
        bucket[d + "_rtp_pkts"][key] += 1
        bucket[d + "_rtp_bytes"][key] += udp_len
flush()
