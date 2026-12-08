#!/usr/bin/env python3
"""The call-length-matched runs (e5mlP2r1-3, e5mlP3r1-3) against WhatsApp
over the same length.

They were made to WhatsApp's call lengths as then read (P2 268 s, P3 188 s),
but WhatsApp's P2 window ran 5 s past its hang-up (corrected 2026-12-08 to
262.93 s, lab/baseline/whatsapp_frozen_check.py HANGUP_SEEN) and our P3
calls ran 191 s from placing, so each is longer than WhatsApp's and table.py
gives them no verdict. Here each call is cut to WhatsApp's whole call length
(from our placed time, as WhatsApp's from its call tap) and compared with
WhatsApp's whole-call number. Freezes from each call's
alice_screen_freezedetect.txt (start, duration; a freeze still open at the
end runs to the window's end), clipped to the cut window.

    python3 lab/e5/e5ml_same_length.py > lab/e5/results/e5ml_same_length.txt
"""
import json
import os
import re
import statistics
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
RES = os.path.join(HERE, "..", "gate2", "results")
sys.path.insert(0, HERE)
from table import _WA_ROWS, wa_frozen_same_length  # noqa: E402


def frozen(path, w0, w1, rec_end):
    txt = open(path).read()
    starts = [float(x) for x in re.findall(r"freeze_start: ([\d.]+)", txt)]
    durs = [float(x) for x in re.findall(r"freeze_duration: ([\d.]+)", txt)]
    total = 0.0
    for i, s in enumerate(starts):
        e = s + durs[i] if i < len(durs) else rec_end
        total += max(0.0, min(e, w1) - max(s, w0))
    return total * 60 / (w1 - w0)


for base in ("P2", "P3"):
    wa_len = _WA_ROWS[base]["window_s"][1] - _WA_ROWS[base]["window_s"][0]
    wa = wa_frozen_same_length(base, wa_len)
    vals = []
    for n in (1, 2, 3):
        label = f"e5ml{base}r{n}"
        r = next(json.loads(l) for l in open(os.path.join(RES, f"{label}.jsonl"))
                 if json.loads(l).get("profile") == f"{base}-blocked")
        rec = r["recording_alice"]
        a, b = rec["call_window_s"]
        assert b - a >= wa_len, f"{label} shorter than WhatsApp's call"
        path = os.path.join(RES, label, f"{base}-blocked", "alice_screen_freezedetect.txt")
        full = frozen(path, a, b, b)
        assert abs(full - rec["frozen_s_per_min"]) < 0.02, (label, full, rec["frozen_s_per_min"])
        v = frozen(path, a, a + wa_len, b)
        vals.append(v)
        print(json.dumps({"call": label, "window_s": round(b - a, 2), "frozen_s_per_min_full": rec["frozen_s_per_min"],
                          "cut_s": round(wa_len, 2), "frozen_s_per_min_cut": round(v, 2)}), flush=True)
    print(json.dumps({"profile": base, "whatsapp_s": round(wa_len, 2), "whatsapp_frozen_s_per_min": wa,
                      "median_cut": round(statistics.median(vals), 2),
                      "at_or_under": f"{sum(v <= wa for v in vals)} of {len(vals)}"}), flush=True)
