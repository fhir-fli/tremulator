#!/usr/bin/env python3
"""Checks the call-quality record (tremulator_calls QualityMeter, D21)
against the link the lab imposed: the instrument under a known condition.

    python3 lab/gate2/quality_check.py LABEL PROFILE [PROFILE ...]

Reads results/LABEL/PROFILE/{alice,bob}.jsonl, the `call-quality` events
each phone reported. Runs made with `--shape-only alice`, so only Alice's
link is shaped, both ways, with labkit.PROFILES (rate, round trip, loss):
half the round trip and the full loss each way.

Rules, written before the first run (2026-12-10):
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
Exit 0 when every rule holds, 1 otherwise. Writes the table to stdout,
flushed per line.
"""
import json
import statistics
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from labkit import PROFILES  # noqa: E402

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
                _, rtt, pct, _ = PROFILES[base]
                if not (0.9 * rtt <= med_rtt < 1000):
                    fails.append(f"round trip {med_rtt} outside [{0.9 * rtt:.0f}, 1000)")
                if not (pct / 2 <= mean_loss <= pct + 3):
                    fails.append(f"sound loss {mean_loss:.2f} outside [{pct / 2}, {pct + 3}]")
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
