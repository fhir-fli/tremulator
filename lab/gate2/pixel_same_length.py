#!/usr/bin/env python3
"""The Pixel's 3-minute calls (pxe1-3 P2 and P3, pxk1-6 P2) against
WhatsApp over the same length (2026-12-08, fourth independent review).

Frozen time is heaviest at a call's start, so a shorter window reads higher.
For each call: if WhatsApp's call is at least as long, WhatsApp's frozen
s/min over the call's length from its tap (lab/e5/table.py
wa_frozen_same_length); if ours is longer (pxe P3: 193-195 s against
WhatsApp's 187.85 s), ours cut to WhatsApp's length from the placed time,
against WhatsApp's whole call. Freezes from alice_screen_freezedetect.txt
(start, duration; a freeze still open at the end runs to the window's end),
as pixel_census_window.py; the uncut value is checked against the summary.

    python3 lab/gate2/pixel_same_length.py > lab/gate2/results/pixel_same_length.jsonl
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "e5"))
from table import _WA_ROWS, wa_frozen_same_length  # noqa: E402
from pixel_census_window import frozen, summary  # noqa: E402

CALLS = ([(f"pxe{n}", p) for n in (1, 2, 3) for p in ("P2-blocked", "P3-blocked")]
         + [(lab, "P2-blocked") for lab in ("pxk1-clicks", "pxk2-silent", "pxk3-silent",
                                             "pxk4-clicks", "pxk5-clicks", "pxk6-silent")])
for label, profile in CALLS:
    base = profile.split("-")[0]
    r = summary(label, profile)["frozen_alice_view_placed_to_hangup"]
    w0, w1 = r["window_s"]
    full = frozen(label, w0, w1, profile)
    assert abs(full - r["frozen_s_per_min"]) < 0.02, (label, profile, full, r["frozen_s_per_min"])
    wa_len = _WA_ROWS[base]["window_s"][1] - _WA_ROWS[base]["window_s"][0]
    length = min(w1 - w0, wa_len)
    ours = frozen(label, w0, w0 + length, profile)
    wa = wa_frozen_same_length(base, length)
    print(json.dumps({"call": label, "profile": profile, "window_s": round(w1 - w0, 2),
                      "frozen_s_per_min": r["frozen_s_per_min"], "compared_over_s": round(length, 2),
                      "ours_over_it": round(ours, 2), "whatsapp_over_it": wa,
                      "at_or_under": ours <= wa}), flush=True)
