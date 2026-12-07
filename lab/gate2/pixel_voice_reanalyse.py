"""Re-reads every --voice call's two recordings with voice_delay.py as it
stands (acoustic mode) and appends one line per call to
results/pixel_voice_reanalysed.jsonl, with each click's delay beside it
(results/<label>/<profile>/voice_delay_now.jsonl). The run's own summary
keeps what the instrument read at the time.

    python3 lab/gate2/pixel_voice_reanalyse.py pxvo2 pxvd1 pxvd2 pxvd3
"""
import glob
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import voice_delay  # noqa: E402

out = os.path.join(HERE, "results", "pixel_voice_reanalysed.jsonl")
with open(out, "w") as f:  # derived: rebuilt whole on every run
    for label in sys.argv[1:]:
        for d in sorted(glob.glob(os.path.join(HERE, "results", label, "*"))):
            sent, heard = os.path.join(d, "bob_sent.mkv"), os.path.join(d, "alice_heard.mkv")
            if not (os.path.exists(sent) and os.path.exists(heard)):
                continue
            pairs = os.path.join(d, "voice_delay_now.jsonl")
            r = voice_delay.measure(sent, heard, pairs, acoustic=True)
            lost = voice_delay.lag(heard)
            row = {"run": label, "profile": os.path.basename(d), **r,
                   "heard_lost_s_at_end": round(lost(1e9), 3),
                   "delays_ms": [json.loads(l)["delay_ms"] for l in open(pairs)]}
            f.write(json.dumps(row) + "\n")
            f.flush()
            print(json.dumps(row), flush=True)
