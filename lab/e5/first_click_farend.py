#!/usr/bin/env python3
"""For every click of the first-click runs (fcS*, fcQ*, fcE*, fcL*): was it
heard, which click of the track it was, and how loud Alice's speech was
at Bob's speaker (bob_heard) around the moment it went into Bob's
microphone: the peak of bob_heard over [t - 0.2, t + 0.2] s, as a
fraction of full scale. One line per click, to first_click_farend.jsonl.

    python3 lab/e5/first_click_farend.py
"""
import glob, json, os, sys, wave
from array import array
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "gate2"))
import voice_delay as vd

R = os.path.join(HERE, "..", "gate2", "results")
out = open(os.path.join(HERE, "first_click_farend.jsonl"), "w")
for summ in sorted(glob.glob(os.path.join(R, "fc*.jsonl"))):
    label = os.path.basename(summ)[:-6]
    d = os.path.join(R, label, "none")
    rec = next(r for r in map(json.loads, open(summ)) if r.get("profile") == "none")
    clicks = [r for r in map(json.loads, open(os.path.join(d, "voice_delay.jsonl"))) if "sent" in r]
    heard = os.path.join(d, "bob_heard.mkv")
    t0 = vd.start_time(heard)
    with vd.scratch(heard) as tmp:
        wav = vd.to_wav(heard, tmp)
        with wave.open(wav) as w:
            rate = w.getframerate()
            a = array("h", w.readframes(w.getnframes()))
    for i, c in enumerate(clicks):
        k = int((c["sent"] - t0) * rate)
        win = a[max(0, k - rate // 5): k + rate // 5]
        row = {"label": label, "click": i, "lead_s": rec.get("click_lead_s", 0),
               "alice_speech": rec.get("alice_speech"), "bob_audio_off": rec.get("bob_audio_off"),
               "heard": c["delay_ms"] is not None, "delay_ms": c["delay_ms"],
               "farend_peak": round(max((abs(x) for x in win), default=0) / 32767, 4)}
        out.write(json.dumps(row) + "\n"); out.flush()
        print(json.dumps(row), flush=True)
