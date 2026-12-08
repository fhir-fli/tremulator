#!/usr/bin/env python3
"""How loud each of Bob's clicks arrived at Alice, as a fraction of what Bob
sent (independent review, 2026-12-08). The heard/lost tally in
RESULTS-first-click.md comes from voice_delay.py's detector, which needs a
click at 0.25 of sent or more; this reads the level itself.

For each click of each call: the peak in the click's own tone band
(voice_delay.CODE_TONES, BAND) in bob_sent within -0.05..+0.1 s of the send
time, and in alice_heard within +0.02..+0.3 s; ratio = heard / sent. Times
are placed on each recording by voice_delay.start_time.

    python3 lab/e5/first_click_levels.py fcS1 ... > lab/e5/results/first_click_levels.jsonl
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import wave
from array import array

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "gate2"))
import voice_delay as vd  # noqa: E402

R = os.path.join(HERE, "..", "gate2", "results")
RATE = 48000


def wav(tmp, src, band=None):
    p = os.path.join(tmp, f"x{band or 'full'}.wav")
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", src, "-ac", "1", "-ar", str(RATE),
                    *(["-af", vd.BAND.format(band)] if band else []), "-c:a", "pcm_s16le", p], check=True)
    with wave.open(p) as w:
        return array("h", w.readframes(w.getnframes()))


def peak(a, t0, t1):
    s = a[max(0, int(t0 * RATE)):max(0, int(t1 * RATE))]
    return max((abs(x) for x in s), default=0)


tmp = tempfile.mkdtemp(prefix="fclevels-", dir=os.environ.get("TMPDIR"))
try:
    for label in sys.argv[1:]:
        d = os.path.join(R, label, "none")
        clicks = [json.loads(l) for l in open(os.path.join(d, "voice_delay.jsonl")) if l.strip()]
        hs = vd.start_time(os.path.join(d, "alice_heard.mkv"))
        ss = vd.start_time(os.path.join(d, "bob_sent.mkv"))
        for i, c in enumerate(clicks):
            tone = vd.CODE_TONES[i % len(vd.CODE_TONES)]
            hb = wav(tmp, os.path.join(d, "alice_heard.mkv"), tone)
            sb = wav(tmp, os.path.join(d, "bob_sent.mkv"), tone)
            sent = peak(sb, c["sent"] - ss - 0.05, c["sent"] - ss + 0.1)
            heard = peak(hb, c["sent"] - hs + 0.02, c["sent"] - hs + 0.3)
            print(json.dumps({"label": label, "click": i, "tone_hz": tone, "delay_ms": c["delay_ms"],
                              "sent_peak": sent, "heard_peak": heard,
                              "heard_over_sent": round(heard / max(sent, 1), 3)}), flush=True)
finally:
    shutil.rmtree(tmp)
