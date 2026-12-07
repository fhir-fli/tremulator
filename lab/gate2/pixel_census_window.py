"""Frozen s/min of the census calls (pxs1-24) cut to pxe1-3's window length
(the median of their placed-to-hang-up windows), so a 265 s call is compared
with a 3-minute one over the same length. Freezes from each call's
alice_screen_freezedetect.txt (start, duration; a freeze still open at the
end runs to the window's end), clipped to [window start, start + length].
Rebuilds lab/e5/pixel_stuck_census_window.txt (written by hand before
2026-12-07; this script added after the independent review found no script).

    python3 lab/gate2/pixel_census_window.py > lab/e5/pixel_stuck_census_window.txt
"""
import json
import os
import re
import statistics

RES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "results")


def summary(label, profile="P2-blocked"):
    for line in open(os.path.join(RES, f"{label}.jsonl")):
        r = json.loads(line)
        if r.get("profile") == profile:
            return r
    raise KeyError(label)


def frozen(label, w0, w1, profile="P2-blocked"):
    txt = open(os.path.join(RES, label, profile, "alice_screen_freezedetect.txt")).read()
    starts = [float(x) for x in re.findall(r"freeze_start: ([\d.]+)", txt)]
    durs = [float(x) for x in re.findall(r"freeze_duration: ([\d.]+)", txt)]
    total = 0.0
    for i, s in enumerate(starts):
        e = s + durs[i] if i < len(durs) else w1
        total += max(0.0, min(e, w1) - max(s, w0))
    return total * 60 / (w1 - w0)


windows = []
for n in (1, 2, 3):
    w = summary(f"pxe{n}")["frozen_alice_view_placed_to_hangup"]["window_s"]
    windows.append(w[1] - w[0])
    print(f"pxe {n} window {w[1] - w[0]:.1f} recomputed {frozen(f'pxe{n}', w[0], w[1]):.2f}", flush=True)
length = statistics.median(windows)
print(f"pxe window median {length:.2f}", flush=True)
cut = []
for n in range(1, 25):
    r = summary(f"pxs{n}")["frozen_alice_view_placed_to_hangup"]
    w0 = r["window_s"][0]
    c = frozen(f"pxs{n}", w0, w0 + length)
    cut.append(c)
    print(f"pxs {n} full {r['frozen_s_per_min']} first {length:.0f} s {c:.2f}", flush=True)
print(f"cut median {statistics.median(cut):.2f} min {min(cut):.2f} max {max(cut):.2f} "
      f"over 6.13: {sum(c > 6.13 for c in cut)}", flush=True)
