#!/usr/bin/env python3
"""WhatsApp's frozen-video seconds per minute, read the way ours are read.

whatsapp_frozen_check.py crops each recording to x 0-360, y 60-1040 and
counts every freeze from call tap to hang-up. That crop holds more than the
remote picture at the start of a call: while it rings, the caller's own
camera fills the screen; for the first seconds after connect the large
self-view, the call timer and the buttons sit inside it (stills, P2 at 12,
17, 19 s). Their motion reads as "not frozen", so the reference counts no
freeze before the remote picture first shows (P2: 0.04 s). Ours count that
time as frozen: Alice's recording holds only Bob's picture, blank until it
comes.

Here, like ours:
  - frozen from the tap until the remote picture first shows (FIRST_REMOTE,
    read from stills every 0.25 s; the avatar before, the remote camera
    after; P1's frame at 232.25 s is black, the picture at 232.5 s);
  - after that, ffmpeg freezedetect (n=-60dB:d=0.5, as ours) on BOX, a crop
    that holds only remote picture throughout: below the title, timer and
    "Unstable connection" banner, left of the self-view at its largest,
    above the buttons (checked on stills, P1 at 233, 236, 240, 260, 300,
    350, 400 s; P2 at 17, 19, 30, 60, 150, 240 s; P3 at 1471, 1474, 1480,
    1520, 1580, 1620, 1650 s).
The window and the recording's start are whatsapp_frozen_check.py's
(window(): P2 ends at the hang-up seen on the recording, 271.89 s, not the
hand-written log's 277.09 s; corrected 2026-12-08).

Each line also carries frozen_spans_s: the frozen intervals in the window,
seconds from the call tap (the tap-to-picture span first). lab/e5/table.py
reads them to measure WhatsApp over the same length as each of our calls.

    cd lab/baseline && python3 whatsapp_frozen_remote_only.py \
        > results/whatsapp_frozen_remote_only.txt
"""
import json
import os
import subprocess

from whatsapp_frozen_check import CASES, R, overlap, spans, window

BOX = "crop=250:320:0:280,freezedetect=n=-60dB:d=0.5"
FIRST_REMOTE = {"P1": 232.5, "P2": 16.25, "P3": 1470.5}

for prof, mkv, txt, call, hang in CASES:
    p = os.path.join(R, mkv)
    dur = float(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", p],
                               capture_output=True, text=True).stdout)
    start = os.path.getmtime(p) - dur
    a, b = window(prof, call, hang, start)
    out = txt.replace(".freeze.txt", ".remote-only.freeze.txt")
    if not os.path.exists(os.path.join(R, out)):
        with open(os.path.join(R, out), "w") as f:
            subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-i", p, "-vf", BOX, "-map", "0:v", "-f", "null", "-"],
                           stderr=f, check=True)
    sp, open_s = spans(out)
    if open_s is not None:
        sp.append((open_s, dur))
    first = FIRST_REMOTE[prof]
    after = [(max(s, first), e) for s, e in sp if e > first]
    frozen = (first - a) + overlap(after, first, b)
    print(json.dumps({
        "profile": prof,
        "window_s": [round(a, 2), round(b, 2)],
        "tap_to_remote_picture_s": round(first - a, 2),
        "frozen_after_picture_s": round(overlap(after, first, b), 2),
        "frozen_s": round(frozen, 2),
        "frozen_s_per_min": round(frozen / (b - a) * 60, 2),
        "frozen_after_picture_s_per_min_of_window": round(overlap(after, first, b) / (b - a) * 60, 2),
        "frozen_spans_s": [[0.0, round(first - a, 3)]] + [[round(max(s, first) - a, 3), round(min(e, b) - a, 3)]
                                                         for s, e in after if s < b],
    }), flush=True)
