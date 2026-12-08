"""Frozen s/min of the census calls (pxs1-24) cut to pxe1-3's window length
(the median of their placed-to-hang-up windows), so a 265 s call is compared
with a 3-minute one over the same length. Freezes from each call's
alice_screen_freezedetect.txt (start, duration; a freeze still open at the
end runs to the window's end), clipped to [window start, start + length].
Rebuilds lab/e5/pixel_stuck_census_window.txt (written by hand before
2026-12-07; this script added after the independent review found no script).

    python3 lab/gate2/pixel_census_window.py > lab/e5/pixel_stuck_census_window.txt

2026-12-08: each cut is compared with WhatsApp's P2 frozen time over the same
length from its call tap (lab/e5/table.py wa_frozen_same_length), not its
whole call (was a fixed 6.13, from a window that ran 5 s past the hang-up).
A second cut, to WhatsApp's whole call length (262.95 s), is added: the
census calls (~276 s) are longer than WhatsApp's, so uncut they have no
same-length WhatsApp number.
"""
import json
import os
import re
import statistics
import sys

RES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "results")
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "e5"))
from table import _WA_ROWS, wa_frozen_same_length  # noqa: E402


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



def main():
    windows = []
    for n in (1, 2, 3):
        w = summary(f"pxe{n}")["frozen_alice_view_placed_to_hangup"]["window_s"]
        windows.append(w[1] - w[0])
        print(f"pxe {n} window {w[1] - w[0]:.1f} recomputed {frozen(f'pxe{n}', w[0], w[1]):.2f}", flush=True)
    length = statistics.median(windows)
    print(f"pxe window median {length:.2f}", flush=True)
    wa_len = _WA_ROWS["P2"]["window_s"][1] - _WA_ROWS["P2"]["window_s"][0]
    for cut_len in (length, wa_len):
        wa = wa_frozen_same_length("P2", cut_len)
        print(f"== cut to {cut_len:.2f} s; WhatsApp P2 over the same length {wa}", flush=True)
        cut = []
        for n in range(1, 25):
            r = summary(f"pxs{n}")["frozen_alice_view_placed_to_hangup"]
            w0 = r["window_s"][0]
            assert r["window_s"][1] - w0 >= cut_len, f"pxs{n} shorter than the cut"
            c = frozen(f"pxs{n}", w0, w0 + cut_len)
            cut.append(c)
            print(f"pxs {n} full {r['frozen_s_per_min']} first {cut_len:.0f} s {c:.2f}", flush=True)
        print(f"cut median {statistics.median(cut):.2f} min {min(cut):.2f} max {max(cut):.2f} "
              f"at or under WhatsApp {wa}: {sum(c <= wa for c in cut)} of {len(cut)}", flush=True)


if __name__ == "__main__":
    main()
