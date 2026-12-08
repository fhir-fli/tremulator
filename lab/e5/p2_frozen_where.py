"""Where the frozen time falls in P2-blocked calls, ours against WhatsApp's.

WhatsApp's one P2 video call, call tap to hang-up (263 s; 268 s before the
2026-12-08 correction), reads 3.64 s/min with its reference crop (4.14
before the correction; lab/baseline/whatsapp_frozen_check.py) and 5.55
read like ours (whatsapp_frozen_remote_only.py). Ours (e5def1-3, the
2026-12-03 defaults) are P2 6.53, 4.93, 4.80 on the placed-to-hang-up
window of a 3-minute call (written "5.42-6.53" before 2026-12-08; 5.42 is
a P3 value).

For each call, every freeze ffmpeg found on the watching phone's recording
(freezedetect n=-60dB:d=0.5), clipped to the window, split into
  - start: from the window's start until the remote picture first moves
    (the end of the first freeze; for ours, setup plus the guard's hold);
  - middle: freezes after that, each listed;
  - end: a freeze still running at hang-up.
For ours also Bob's sending side at each middle freeze: the encoder's
frames per second, the reason libwebrtc gives for limiting quality, and
the target bitrate, from Bob's stats tick nearest the freeze start (W3C
webrtc-stats outbound-rtp), and Alice's receiver freeze count at the end.

WhatsApp is read twice: with the reference crop, and as ours are read
(lab/baseline/whatsapp_frozen_remote_only.py: frozen until the remote
picture first shows, then only remote picture; run that first).

    python3 lab/e5/p2_frozen_where.py > lab/e5/p2_frozen_where.txt
"""
import datetime as dt
import json
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "baseline"))
from whatsapp_frozen_check import HANGUP_SEEN  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
G2 = os.path.join(HERE, "..", "gate2", "results")
BASE = os.path.join(HERE, "..", "baseline", "results")
RUNS = ["e5mp1", "e5mp2", "e5mp3", "e5np1", "e5np2", "e5np3", "e5def1", "e5def2", "e5def3"]


def ts(s):
    return dt.datetime.fromisoformat(s.replace("Z", "+00:00"))


def events(path):
    for line in open(path):
        try:
            yield json.loads(line)
        except json.JSONDecodeError:
            continue


def spans(path):
    out, s = [], None
    for line in open(path):
        m = re.search(r"freeze_start: ([\d.]+)", line)
        if m:
            s = float(m.group(1))
        m = re.search(r"freeze_end: ([\d.]+)", line)
        if m and s is not None:
            out.append((s, float(m.group(1))))
            s = None
    return out, s


def split(freezes, a, b):
    inside = [(max(s, a), min(e, b)) for s, e in freezes if e > a and s < b]
    start = end = 0.0
    middle = []
    for i, (s, e) in enumerate(inside):
        if i == 0 and s - a < 0.5:
            start = e - s
        elif e >= b - 0.05:
            end = e - s
        else:
            middle.append((round(s - a, 2), round(e - s, 2)))
    mins = (b - a) / 60
    return {
        "window_s": round(b - a, 1),
        "frozen_s": round(sum(e - s for s, e in inside), 2),
        "frozen_s_per_min": round(sum(e - s for s, e in inside) / mins, 2),
        "start_freeze_s": round(start, 2),
        "middle_frozen_s": round(sum(d for _, d in middle), 2),
        "middle_s_per_min": round(sum(d for _, d in middle) / mins, 2),
        "end_freeze_s": round(end, 2),
        "middle_freezes_s_from_window_start_and_length": middle,
    }


def whatsapp():
    p = os.path.join(BASE, "p2-video.mkv")
    dur = float(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of",
                                "csv=p=0", p], capture_output=True, text=True).stdout)
    start = os.path.getmtime(p) - dur
    first = lambda f: ts(json.loads(open(os.path.join(BASE, f)).readline())["t"]).timestamp() - start
    a = first("android_p2video_call.jsonl")
    # The hang-up as seen on the recording (2026-12-08): the hand-written
    # hang-up line is 5 s late (lab/baseline/whatsapp_frozen_check.py).
    b = HANGUP_SEEN["P2"]
    sp, open_s = spans(os.path.join(BASE, "p2-video.cropped.freeze.txt"))
    if open_s is not None:
        sp.append((open_s, dur))
    ref = {"call": "whatsapp, reference crop", **split(sp, a, b)}
    like = next(r for r in events(os.path.join(BASE, "whatsapp_frozen_remote_only.txt"))
                if r["profile"] == "P2")
    return [ref, {"call": "whatsapp, as ours are read", **like}]


def ours(run):
    rec = next(r for r in events(os.path.join(G2, f"{run}.jsonl")) if r.get("profile") == "P2-blocked")
    w = rec["recording_alice"]["windows"]
    a, b = w["placed-to-hangup"]["call_window_s"]
    connected = w["connected-to-first-end"]["call_window_s"][0]
    d = os.path.join(G2, run, "P2-blocked")
    sp, open_s = spans(os.path.join(d, "alice_screen_freezedetect.txt"))
    if open_s is not None:
        sp.append((open_s, b))
    out = {"call": run, "placed_to_connected_s": round(connected - a, 2), **split(sp, a, b)}
    if abs(out["frozen_s_per_min"] - w["placed-to-hangup"]["frozen_s_per_min"]) > 0.02:
        out["MISMATCH_with_calls_py"] = w["placed-to-hangup"]["frozen_s_per_min"]

    # Bob's outbound video at each tick, seconds from his connect; the
    # recording's clock is placed at a (calls.py), Bob's connect at
    # `connected` on it.
    t0, ticks, video_on = None, [], None
    for r in events(os.path.join(d, "bob.jsonl")):
        e = r.get("event")
        if e == "connected" and t0 is None:
            t0 = ts(r["t"])
        elif t0 and e == "video-sending" and video_on is None:
            video_on = (ts(r["t"]) - t0).total_seconds()
        elif t0 and e == "stats":
            v = [x for x in r["reports"] if x.get("type") == "outbound-rtp" and x.get("kind") == "video"]
            if v:
                ticks.append(((ts(r["t"]) - t0).total_seconds(), v[0]))
    out["bob_video_on_s_from_connect"] = round(video_on, 2) if video_on is not None else None
    near = []
    for s, length in out["middle_freezes_s_from_window_start_and_length"]:
        at = s - (connected - a)  # seconds from connect
        tick = min(ticks, key=lambda t: abs(t[0] - at)) if ticks else None
        if tick:
            x = tick[1]
            near.append({"freeze_s_from_connect": round(at, 1), "length_s": length,
                         "tick_s": round(tick[0], 1),
                         "framesPerSecond": x.get("framesPerSecond"),
                         "qualityLimitationReason": x.get("qualityLimitationReason"),
                         "targetBitrate": x.get("targetBitrate"),
                         "frameHeight": x.get("frameHeight")})
    out["bob_at_middle_freezes"] = near
    last = None
    for r in events(os.path.join(d, "alice.jsonl")):
        if r.get("event") == "stats":
            v = [x for x in r["reports"] if x.get("type") == "inbound-rtp" and x.get("kind") == "video"]
            if v:
                last = v[0]
    if last:
        out["alice_receiver"] = {k: last.get(k) for k in
                                 ("freezeCount", "totalFreezesDuration", "packetsLost", "nackCount",
                                  "pliCount", "framesDropped")}
    return out


for r in whatsapp():
    print(json.dumps(r), flush=True)
for run in RUNS:
    print(json.dumps(ours(run)), flush=True)
