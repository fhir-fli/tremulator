"""What Alice sends, by RTP payload type, after a given second of the
capture (g2c-alice_media.pcap): kbit/s of IP+UDP bytes per type, and the
packet-size spread. RTP header byte 1 low 7 bits = payload type (header is
clear under SRTP; RTCP 72-79 = 200-207, feedback included, shown as rtcp).
    python3 lab/livekit/out_breakdown.py <call dir> <from s> <to s> [in]
With "in", what arrives at Alice instead (per SSRC too)."""
import collections, subprocess, sys
d, a, b = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
inbound = sys.argv[4:5] == ['in']
out = subprocess.run(['tcpdump', '-nn', '-tt', '-x', '-r', f'{d}/g2c-alice_media.pcap'],
                     capture_output=True, text=True).stdout
pkts, cur = [], None
for l in out.splitlines():
    if not l.startswith('\t'):
        if cur: pkts.append(cur)
        p = l.split()
        cur = [float(p[0]), p[2].rsplit('.', 1)[0], p[4].rsplit('.', 1)[0], int(p[-1]) if p[-1].isdigit() else 0, '']
    else:
        cur[4] += ''.join(l.split(':', 1)[1].split())
if cur: pkts.append(cur)
alice = collections.Counter(x for p in pkts for x in (p[1], p[2])).most_common(1)[0][0]
t0 = pkts[0][0]
by = collections.Counter(); n = collections.Counter(); sizes = collections.defaultdict(list)
for t, s, dst, ln, hx in pkts:
    if (dst != alice if inbound else s != alice) or not (a <= t - t0 < b) or len(hx) < 60: continue
    udp = hx[40:]  # 20-byte IP header assumed
    pl = udp[16:]
    if not pl: continue
    b0 = int(pl[0:2], 16)
    if b0 >> 6 != 2: k = f'non-rtp(first byte {b0})'
    else:
        b1 = int(pl[2:4], 16)
        k = 'rtcp' if 72 <= (b1 & 0x7f) <= 79 else f'pt{b1 & 0x7f}' + ('+pad' if b0 & 0x20 else '')
        if inbound and k != 'rtcp': k += ' ssrc ' + pl[16:24]
    by[k] += ln + 28; n[k] += 1; sizes[k].append(ln)
for k in sorted(by, key=lambda k: -by[k]):
    z = sorted(sizes[k])
    print(f'{d} {"IN" if inbound else "OUT"} {a:.0f}-{b:.0f}s {k}: {by[k]*8/(b-a)/1000:.0f} kbit/s, {n[k]} pkts, size median {z[len(z)//2]} max {z[-1]}', flush=True)
