"""How late Alice's signalling reaches the LiveKit server: for each of her
pings in the server log (debug level; "pingReq" carries the time her app
sent it, ms), the server's log time minus that. The phones and the server
run on one laptop, so they share a clock. Also the call's CPU-limited
encoder samples (lab/e5/table.py), since lkh10 P2's late signalling came on
a busy laptop.

    python3 lab/livekit/signal_delay_check.py lkh10/P2-blocked lkh11/P2-blocked
"""
import datetime
import os
import re
import statistics
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
RES = os.path.join(HERE, "..", "gate2", "results")
sys.path.insert(0, os.path.join(HERE, "..", "e5"))
from table import cpu_limited  # noqa: E402

for call in sys.argv[1:]:
    d = os.path.join(RES, call)
    if not os.path.exists(os.path.join(d, "livekit.log")):
        continue  # not a LiveKit call
    lags = []
    seen = set()
    for l in open(os.path.join(d, "livekit.log")):
        if '"participant": "alice"' not in l or "pingReq" not in l:
            continue
        m = re.search(r'"pingReq": \{"timestamp": (\d+)', l)
        if not m or m[1] in seen:  # the request is logged more than once
            continue
        seen.add(m[1])
        t = datetime.datetime.fromisoformat(l.split("\t")[0].replace("Z", "+00:00")).timestamp()
        lags.append(t - int(m[1]) / 1000)
    if not lags:
        print(f"{call}: no pings from alice in the log", flush=True)
        continue
    print(f"{call}: {len(lags)} pings; late by median {statistics.median(lags):.2f} s, "
          f"max {max(lags):.2f} s; over 1 s: {sum(x > 1 for x in lags)}; "
          f"CPU-limited encoder samples {cpu_limited(d)}", flush=True)
