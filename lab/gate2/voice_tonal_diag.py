"""Tone-rule evidence (voice_delay.ACOUSTIC_TONAL_X) for acoustic calls: every
onset in a tone band over the floor bar, its level against the loudest other
band at that instant (ratio), whether the quiet rule passes, and the nearest
expected click (sent time of the same tone plus the call's median delay).
Written by the 2026-12-07 independent review; kept so the ratios can be
rebuilt. Needs voice_delay_now.jsonl (pixel_voice_reanalyse.py) in each dir.

    python3 lab/gate2/voice_tonal_diag.py OUT.jsonl lab/gate2/results/pxvd1/P2-blocked ...
"""
import json, os, sys, glob
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import voice_delay as vd
out = open(sys.argv[1], "w")
for d in sys.argv[2:]:
    sent, heard = os.path.join(d, "bob_sent.mkv"), os.path.join(d, "alice_heard.mkv")
    t_sent, t_heard = vd.start_time(sent), vd.start_time(heard)
    ls, lh = vd.lag(sent), vd.lag(heard)
    sent_on, _ = vd.coded(sent, t_sent, lost=ls)
    now = [json.loads(l)["delay_ms"] for l in open(os.path.join(d, "voice_delay_now.jsonl"))]
    med = sorted(x for x in now if x is not None)[len([x for x in now if x is not None]) // 2] / 1000
    with vd.scratch(heard) as air:
        hw = vd.acoustic_wav(heard, air)
        with vd.scratch(hw) as tmp:
            bands = [vd.to_wav(hw, tmp, tone) for tone in vd.CODE_TONES]
            peaks = [vd.peak(w) for w in bands]
            for code, wav in enumerate(bands):
                bar = vd.ACOUSTIC_FLOOR_X * vd.noise_floor(wav)
                for t in vd.onsets(wav, min(1.0, bar / max(peaks[code], 1))):
                    level = vd.level_at(wav, t)
                    if level < bar: continue
                    other = max(vd.level_at(o, t) for i, o in enumerate(bands) if i != code)
                    beep = vd.level_at(wav, t)
                    around = max(vd.level_at(wav, t + a, b - a) for a, b in vd.QUIET_WINDOWS)
                    quiet = around <= vd.ACOUSTIC_QUIET_FRACTION * max(beep, 1)
                    wall = t_heard + t + lh(t)
                    exp = [(k, s + med) for k, (s, c) in enumerate(sent_on) if c == code]
                    k, e = min(exp, key=lambda ke: abs(ke[1] - wall)) if exp else (None, None)
                    row = {"d": d.split("results/")[1], "code": code, "t": round(t, 3), "ratio": round(level / max(other, 1), 2),
                           "quiet": quiet, "near_click": k, "off_expected_ms": None if e is None else round((wall - e) * 1000),
                           "click_now_ms": None if k is None else now[k]}
                    out.write(json.dumps(row) + "\n"); out.flush()
