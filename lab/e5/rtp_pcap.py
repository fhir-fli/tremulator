#!/usr/bin/env python3
"""RTP packets out of a phone's media capture (`<phone>_media.pcap`, first
96 bytes of each UDP packet, calls.py media_capture), with no packages
beyond the standard library.

The RTP header is sent in the clear under SRTP, so each packet's SSRC,
sequence number and size can be read; through the relay it sits behind a
4-byte TURN ChannelData header (RFC 8656 section 12.4) or inside a STUN
Send/Data indication (skipped here). Used to put a packet sent by one
phone against the same packet received by the other.

    python3 lab/e5/rtp_pcap.py PCAP OUT.jsonl   # one line per RTP packet
"""
import json
import struct
import sys


def packets(path):
    """(time, src, dst, udp payload) for each IPv4 UDP packet."""
    with open(path, "rb") as f:
        head = f.read(24)
        magic = struct.unpack("<I", head[:4])[0]
        if magic == 0xA1B2C3D4:
            endian, scale = "<", 1e-6
        elif magic == 0xA1B23C4D:
            endian, scale = "<", 1e-9
        else:
            raise ValueError(f"{path}: not a little-endian pcap ({magic:#x})")
        link = struct.unpack(endian + "I", head[20:24])[0]
        if link != 1:
            raise ValueError(f"{path}: link type {link}, expected Ethernet")
        while True:
            rec = f.read(16)
            if len(rec) < 16:
                return
            sec, frac, caplen, origlen = struct.unpack(endian + "IIII", rec)
            data = f.read(caplen)
            if len(data) < 14 + 20 + 8 or data[12:14] != b"\x08\x00":
                continue
            ip = data[14:]
            ihl = (ip[0] & 0x0F) * 4
            if ip[9] != 17:
                continue
            src = ".".join(str(b) for b in ip[12:16])
            dst = ".".join(str(b) for b in ip[16:20])
            udp = ip[ihl:]
            sport, dport, ulen = struct.unpack(">HHH", udp[:6])
            yield (sec + frac * scale, f"{src}:{sport}", f"{dst}:{dport}",
                   ulen - 8, udp[8:])


def rtp(payload):
    """(ssrc, seq, payload type, marker, offset) of an RTP packet in a UDP
    payload, direct or behind a ChannelData header; None for anything else
    (STUN, RTCP, DTLS)."""
    off = 0
    if len(payload) >= 4 and 0x40 <= payload[0] <= 0x7F:
        off = 4  # ChannelData: channel number 0x4000-0x7FFF, then length
    p = payload[off:]
    if len(p) < 12 or (p[0] >> 6) != 2:
        return None
    pt = p[1] & 0x7F
    if 64 <= pt <= 95:  # RTCP packet types 192-223 with the marker bit
        return None
    seq = struct.unpack(">H", p[2:4])[0]
    ssrc = struct.unpack(">I", p[8:12])[0]
    return ssrc, seq, pt, p[1] >> 7, off


def main():
    path, out = sys.argv[1], sys.argv[2]
    with open(out, "w") as f:
        for t, src, dst, size, payload in packets(path):
            r = rtp(payload)
            if r is None:
                continue
            ssrc, seq, pt, marker, off = r
            f.write(json.dumps({"t": round(t, 6), "src": src, "dst": dst,
                                "size": size, "ssrc": ssrc, "seq": seq,
                                "pt": pt, "m": marker, "turn": off == 4}) + "\n")
            f.flush()


if __name__ == "__main__":
    main()
