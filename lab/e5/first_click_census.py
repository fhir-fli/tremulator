#!/usr/bin/env python3
"""Every call before the first-click A/B (fcS1, 2026-11-29) that has a
voice_delay.jsonl: who clicked, whether the far side spoke, and whether the
first click was lost (independent review, 2026-12-08). Written because
RESULTS-first-click.md's "26 of 315" and "30 of 33" had no script.

One line per call, then summary lines.

    python3 lab/e5/first_click_census.py > lab/e5/results/first_click_census.jsonl
"""
import datetime
import glob
import json
import os

HERE = os.path.dirname(os.path.abspath(__file__))
R = os.path.join(HERE, "..", "gate2", "results")
CUTOFF = "2026-11-29T00:00:00"  # fcS1 started 2026-11-29; every row kept starts before it

rows = []
for path in sorted(glob.glob(os.path.join(R, "*", "*", "voice_delay.jsonl"))):
    profile = os.path.basename(os.path.dirname(path))
    label = os.path.basename(os.path.dirname(os.path.dirname(path)))
    if label.startswith("fc"):
        continue
    start, rec = None, None
    summary = os.path.join(R, f"{label}.jsonl")
    if os.path.exists(summary):
        for line in open(summary):
            try:
                r = json.loads(line)
            except json.JSONDecodeError:
                continue
            if r.get("event") == "start":
                start = r.get("t")
            if r.get("profile") == profile:
                rec = r
    clicks = []
    for line in open(path):
        try:
            c = json.loads(line)
        except json.JSONDecodeError:
            continue
        if "sent" in c:
            clicks.append(c)
    if start is None:  # no summary start line (Pixel runs): the file's own time
        start = datetime.datetime.fromtimestamp(os.path.getmtime(path)).isoformat(timespec="seconds")
        dated = "file time"
    else:
        dated = "summary start"
    if not clicks or start >= CUTOFF:
        continue
    row = {"label": label, "profile": profile, "start": start, "dated_by": dated,
           "clicks_from": "bob" if (rec or {}).get("clicks_from") == "bob" else "alice",
           "alice_speech": bool((rec or {}).get("alice_speech")), "clicks": len(clicks),
           "first_lost": clicks[0]["delay_ms"] is None,
           "all_lost": all(c["delay_ms"] is None for c in clicks)}
    rows.append(row)
    print(json.dumps(row), flush=True)

for frm in ("alice", "bob"):
    sel = [r for r in rows if r["clicks_from"] == frm]
    print(json.dumps({"summary": f"clicks from {frm}", "calls": len(sel),
                      "first_click_lost": sum(r["first_lost"] for r in sel),
                      "of_which_every_click_lost": sum(r["all_lost"] for r in sel),
                      "with_alice_speech": sum(r["alice_speech"] for r in sel),
                      "first_lost_with_alice_speech": sum(r["first_lost"] and r["alice_speech"] for r in sel),
                      "dated_by_file_time": sorted({r["label"] for r in sel if r["dated_by"] == "file time"})}),
          flush=True)
