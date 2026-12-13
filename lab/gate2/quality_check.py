#!/usr/bin/env python3
"""Checks the call-quality record (tremulator_calls QualityMeter, D21)
against the link the lab imposed: the instrument under a known condition.

    python3 lab/gate2/quality_check.py LABEL PROFILE [PROFILE ...]

Reads results/LABEL/PROFILE/{alice,bob}.jsonl, the `call-quality` events
each phone reported. Runs made with `--shape-only alice`, so only Alice's
link is shaped, both ways, with labkit.PROFILES (rate, round trip, loss):
half the round trip and the full loss each way.

Rules v1, written before the first run (qc1, 2026-12-10):
- every phone reports at least one sample per 5 s for all but 15 s of the
  call (setup and the last interval);
- `none`: median round trip under 50 ms; mean sound loss in under 0.5% on
  both phones;
- a shaped profile: median round trip at least 90% of the profile's (the
  link's own delay, which nothing shortens) and under 1,000 ms; mean sound
  loss in on both phones between half the profile's loss and the profile's
  loss plus 3 points (queue overflow at the rate limit adds to netem's).
  Sound, because WebRTC repairs no sound loss by resending; video's is
  what resends left.
Rules v2, added after qc1's review showed v1 would pass a recorder off by
4x in round trip, with directions swapped, or that ignored the route
(judged on runs after qc1 only):
- `relayed` in every sample is true on a `-blocked` profile, false
  otherwise;
- shaped: median round trip at most 1.5 times the profile's;
- shaped: each phone's mean sound loss in is within 3 standard errors of
  the loss the lab's own counters show on that direction (Alice in: her
  ifb netem, g2c-alice_qdisc_in.log; Bob in: Alice's eth0 root netem,
  g2c-alice_qdisc.log; dropped over sent plus dropped, the last sample),
  the standard error from the phone's sound packets received (calls.py
  record `audio-packets`); and Alice's mean sound loss out (what Bob
  reported back, RTCP fractionLost) is within 1 point of her eth0 netem's.
An asymmetric link (labkit.ASYM_LINKS, from qc2) drops a different share
each way, so a recorder that swapped in for out fails: every rule above
that names "the profile's loss" takes the loss on that phone's own
incoming direction (Alice: the link's in loss; Bob: its out loss).
Exit 0 when every rule holds, 1 otherwise. Writes the table to stdout,
flushed per line.
"""
import json
import statistics
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from labkit import ASYM_LINKS, PROFILES  # noqa: E402

V2_AFTER = {"qc1"}  # labels judged by v1 only: v2 was written after them


def link(base):
    """(round trip ms, loss out %, loss in %) of the shaped phone's link."""
    if base in ASYM_LINKS:
        _, rtt, out, inn, _ = ASYM_LINKS[base]
        return rtt, out, inn
    _, rtt, pct, _ = PROFILES[base]
    return rtt, pct, pct


def netem_loss(path):
    """Dropped over sent plus dropped, from the last sample of the root
    qdisc in a calls.py *_qdisc.log; None if absent."""
    import re
    if not path.exists():
        return None
    last = None
    for block in re.split(r"(?m)^(?=qdisc )", path.read_text()):
        if block.startswith("qdisc netem") and " root " in block.splitlines()[0]:
            m = re.search(r"Sent \d+ bytes (\d+) pkt \(dropped (\d+)", block)
            if m:
                last = (int(m.group(1)), int(m.group(2)))
    if not last or sum(last) == 0:
        return None
    return last[1] / (last[0] + last[1]) * 100


def record(label, prof):
    p = RESULTS / f"{label}.jsonl"
    for line in open(p):
        r = json.loads(line)
        if r.get("profile") == prof and "alice" in r:
            return r
    return None

RESULTS = Path(__file__).resolve().parent / "results"
EVERY_S = 5
SLACK_S = 15


def samples(path):
    out = []
    with open(path) as f:
        for line in f:
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if e.get("event") == "call-quality":
                out.append(e)
    return out


def call_seconds(path):
    """Connected to ended, from the phone's own events."""
    t0 = t1 = None
    with open(path) as f:
        for line in f:
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if e.get("event") == "call-state" and e.get("state") == "RTCPeerConnectionStateConnected" and t0 is None:
                t0 = e.get("t")
            if e.get("event") == "call-ended":
                t1 = e.get("t")
    if not (t0 and t1):
        return None
    from datetime import datetime
    f = lambda s: datetime.fromisoformat(s.replace("Z", "+00:00"))
    return (f(t1) - f(t0)).total_seconds()


def main():
    label, profiles = sys.argv[1], sys.argv[2:]
    ok = True
    for prof in profiles:
        base = prof.removesuffix("-blocked")
        for phone in ("alice", "bob"):
            path = RESULTS / label / prof / f"{phone}.jsonl"
            if not path.exists():
                print(f"{label} {prof} {phone}: no log", flush=True)
                ok = False
                continue
            s = samples(path)
            secs = call_seconds(path)
            rtts = [x["round_trip_ms"] for x in s if x.get("round_trip_ms") is not None]
            loss = [x["audio_loss_in_pct"] for x in s if x.get("audio_loss_in_pct") is not None]
            med_rtt = statistics.median(rtts) if rtts else None
            mean_loss = statistics.mean(loss) if loss else None
            need = None if secs is None else int((secs - SLACK_S) // EVERY_S)
            fails = []
            if need is None or len(s) < max(need, 1):
                fails.append(f"samples {len(s)} < {need}")
            if med_rtt is None or mean_loss is None:
                fails.append("no round trip or sound loss")
            elif base == "none":
                if med_rtt >= 50:
                    fails.append(f"round trip {med_rtt} >= 50")
                if mean_loss >= 0.5:
                    fails.append(f"sound loss {mean_loss:.2f} >= 0.5")
            else:
                rtt, out, inn = link(base)
                pct = inn if phone == "alice" else out
                if not (0.9 * rtt <= med_rtt < 1000):
                    fails.append(f"round trip {med_rtt} outside [{0.9 * rtt:.0f}, 1000)")
                if not (pct / 2 <= mean_loss <= pct + 3):
                    fails.append(f"sound loss {mean_loss:.2f} outside [{pct / 2}, {pct + 3}]")
            if label not in V2_AFTER:
                blocked = prof.endswith("-blocked")
                if {x.get("relayed") for x in s} != {blocked}:
                    fails.append(f"relayed {sorted({x.get('relayed') for x in s})} on {prof}")
                if base != "none" and med_rtt is not None:
                    rtt = link(base)[0]
                    if med_rtt > 1.5 * rtt:
                        fails.append(f"round trip {med_rtt} > {1.5 * rtt}")
                if base != "none" and mean_loss is not None:
                    d = RESULTS / label / prof
                    truth = netem_loss(d / ("g2c-alice_qdisc_in.log" if phone == "alice" else "g2c-alice_qdisc.log"))
                    rec = record(label, prof) or {}
                    n = (rec.get(phone) or {}).get("audio-packets") or 0
                    if truth is None or n == 0:
                        fails.append("no lab counter or packet count to compare")
                    else:
                        se = (truth / 100 * (1 - truth / 100) / n) ** 0.5 * 100
                        if abs(mean_loss - truth) > 3 * se:
                            fails.append(f"sound loss {mean_loss:.2f} vs lab {truth:.2f} > 3 SE ({se:.2f})")
                        else:
                            print(f"  {phone} sound loss in {mean_loss:.2f} vs lab {truth:.2f}, SE {se:.2f}", flush=True)
                    if phone == "alice":
                        outs = [x["audio_loss_out_pct"] for x in s if x.get("audio_loss_out_pct") is not None]
                        up = netem_loss(d / "g2c-alice_qdisc.log")
                        if not outs or up is None or abs(statistics.mean(outs) - up) > 1:
                            fails.append(f"sound loss out {outs and round(statistics.mean(outs), 2)} vs lab {up}")
            ok &= not fails
            print(
                f"{label} {prof} {phone}: samples {len(s)} (call {secs and round(secs)} s), "
                f"median round trip {med_rtt} ms, mean sound loss in "
                f"{None if mean_loss is None else round(mean_loss, 2)}%, "
                f"relayed {sorted({x.get('relayed') for x in s})}: "
                + ("PASS" if not fails else "FAIL " + "; ".join(fails)),
                flush=True,
            )
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
