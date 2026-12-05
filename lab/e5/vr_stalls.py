"""Did Bob's video stop for good in any call of a stall sweep (vr*,
video_stall.sh, 60 s P2-blocked calls on the 2026-12-03 defaults)?

The defect (e5mlP2r2, RESULTS-E5m-length.md): after the guard started
video, Bob's encoder made 5 frames and no more for 4 minutes. For each
label, from Bob's app log: when the guard started video, Bob's framesSent
(outbound-rtp video) at the end, the longest run of seconds with
framesSent not growing while video was meant to be on, whether that run
reached the end of the call; and from his libwebrtc log, every pause and
resume of the video (as video_stall_pauses.py reads them) and the state
at the end. A call is flagged "stuck" when the no-frames run reaches the
call's end and lasts 20 s or more.

    python3 lab/e5/vr_stalls.py LABEL... > OUT.jsonl
"""
import json
import re
import sys
from datetime import datetime
from pathlib import Path

RESULTS = Path(__file__).resolve().parent.parent / "gate2" / "results"
SUSPEND = re.compile(r"Video suspend state changed to: (not suspended|suspended)")


def when(t):
    return datetime.fromisoformat(t.replace("Z", "+00:00")).timestamp()


def lines(p):
    for line in open(p):
        try:
            yield json.loads(line)
        except json.JSONDecodeError:
            continue


for label in sys.argv[1:]:
    base = RESULTS / label / "P2-blocked" / "bob.jsonl"
    if not base.exists():
        print(json.dumps({"label": label, "missing": str(base)}), flush=True)
        continue
    t0 = on = None
    sending = False
    ticks = []
    for r in lines(base):
        e = r.get("event")
        if e == "connected" and t0 is None:
            t0 = when(r["t"])
        elif t0 is not None and e == "video-sending":
            sending = bool(r.get("sending"))
            if sending and on is None:
                on = when(r["t"]) - t0
        elif t0 is not None and e == "stats":
            v = [x for x in r["reports"] if x.get("type") == "outbound-rtp" and x.get("kind") == "video"]
            if v:
                ticks.append((when(r["t"]) - t0, sending, v[0].get("framesSent") or 0))
    run = best = 0.0
    run_start = None
    best_to_end = False
    prev = None
    for s, snd, frames in ticks:
        if prev is not None and snd and on is not None and s > on + 2 and frames == prev[2]:
            run_start = prev[0] if run_start is None else run_start
            run = s - run_start
            if run >= best:
                best, best_to_end = run, True
        else:
            if run_start is not None:
                best_to_end = best_to_end and run < best
            run_start, run = None, 0.0
        prev = (s, snd, frames)
    best_to_end = run_start is not None and run >= best
    pauses, end_state = [], None
    log = base.with_name("bob.jsonl.webrtc.jsonl")
    if log.exists():
        for r in lines(log):
            m = SUSPEND.search(r.get("webrtc", ""))
            if m and t0 is not None:
                end_state = "paused" if m.group(1) == "suspended" else "running"
                pauses.append([round(when(r["t"]) - t0, 2), end_state])
    print(json.dumps({
        "label": label,
        "video_on_s": round(on, 2) if on is not None else None,
        "frames_sent_end": ticks[-1][2] if ticks else None,
        "call_s": round(ticks[-1][0], 1) if ticks else None,
        "longest_no_frames_s": round(best, 1),
        "no_frames_to_end": best_to_end,
        "stuck": best_to_end and best >= 20,
        "libwebrtc_pause_resume_s": pauses,
        "libwebrtc_end_state": end_state,
    }), flush=True)
