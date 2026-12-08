#!/usr/bin/env python3
"""Checks table.py's same-length WhatsApp comparison (2026-12-08).

    python3 lab/e5/test_same_length.py   # exit 0 and "ok" when all hold

Values from the fourth independent review's hand recomputation: WhatsApp P2
over 183 s is 7.55, over 192 s 7.20; P3 over 185.7 s is 7.01; a call longer
than WhatsApp's gets None, and a P2 call longer than WhatsApp's gets no
frozen verdict.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import table  # noqa: E402

assert table.wa_frozen_same_length("P2", 183) == 7.55, table.wa_frozen_same_length("P2", 183)
assert table.wa_frozen_same_length("P2", 192) == 7.20, table.wa_frozen_same_length("P2", 192)
assert table.wa_frozen_same_length("P3", 185.7) == 7.01, table.wa_frozen_same_length("P3", 185.7)
whole = table._WA_ROWS["P2"]["window_s"][1] - table._WA_ROWS["P2"]["window_s"][0]
assert table.wa_frozen_same_length("P2", whole) == table._WA_ROWS["P2"]["frozen_s_per_min"]
assert table.wa_frozen_same_length("P2", whole + 0.01) is None
assert table.wa_frozen_same_length("P2", 300) is None
call = {"bob_video": True, "shape_only": "alice",
        "recording_alice": {"area": "bob-picture", "window": "placed-to-hangup", "frozen_s_per_min": 4.0,
                            "call_window_s": [10, 310], "windows": {}}}
assert table.row("P2-blocked", [call])["verdict"]["frozen"].startswith("not comparable"), "longer call judged"
call["recording_alice"]["call_window_s"] = [10, 193]
assert table.row("P2-blocked", [call])["verdict"]["frozen"].startswith("pass"), "same-length pass missed"
print("ok", flush=True)
