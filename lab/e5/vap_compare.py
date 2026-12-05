"""Periodic probing while application-limited (vap1-24,
WebRTC-VideoRateControl/alr_probing:true/) against the defaults (vr1-23,
vr25; vr24 never connected: pattern window never mapped),
RESULTS-stuck-video.md. 60 s P2-blocked calls (video_stall.sh).

Per call: stuck (vr_stalls.py's rule), seconds Bob's video was paused by
libwebrtc after it first ran (pauses ended by hang-up not counted),
seconds it was held before it first ran (from the moment libwebrtc's
allocation first counts video, "total_requested_max_bitrate" 300,000
over sound's 54,400, to the first "not suspended"; review 2026-12-05: the pause sum
alone missed vr13, vr22, vas2, vas9, vas14, vas21), probe clusters
libwebrtc created on Bob's phone from that same moment (the app's
video-sending event comes 0.2-0.57 s later and missed the start probe), the
rate of the first of them, and
Alice's frozen time of Bob's picture (calls.py, placed and connected
windows), with the part after the picture first moved (start freeze
split off as in p2_frozen_where.py). One JSON line per call, then one
summary line per arm.

    python3 lab/e5/vap_compare.py [ARM...] > OUT.jsonl
"""
import json
import re
import statistics
import subprocess
import sys
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
RES = HERE.parent / "gate2" / "results"
ARMS = {"defaults": [f"vr{i}" for i in list(range(1, 24)) + [25]],
        "alr_probing": [f"vap{i}" for i in range(1, 25)],
        # vas_run.sh: probing only while paused (alr_probing + skip a probe
        # when the estimate is over a quarter of what is allocated).
        "probe_when_paused": [f"vas{i}" for i in range(1, 25)],
        "lossv2_off": [f"vlbb{i}" for i in range(1, 9)],
        "lossv2_off_probe_when_paused": [f"vls{i}" for i in range(1, 9)]}
if len(sys.argv) > 1:
    ARMS = {k: v for k, v in ARMS.items() if k in sys.argv[1:]}
CLUSTER = re.compile(r"Probe cluster \(bitrate_bps:min bytes:min packets\): \((\d+) bps")
LIMITS = re.compile(r"total_requested_max_bitrate: (\d+) bps")
# Sound alone counts 54,400 (60,800 for a moment at connect); video adds its
# top rate, 2,500,000 at 1280x720 and 600,000 at 320x180 in these logs, so
# anything 300,000 over sound's is video counted.
VIDEO_COUNTED = 54400 + 300000


def when(t):
    return datetime.fromisoformat(t.replace("Z", "+00:00")).timestamp()


def lines(p):
    for line in open(p):
        try:
            yield json.loads(line)
        except json.JSONDecodeError:
            continue


def freezes(path, a, b):
    out, s = [], None
    for line in open(path):
        m = re.search(r"freeze_start: ([\d.]+)", line)
        if m:
            s = float(m.group(1))
        m = re.search(r"freeze_end: ([\d.]+)", line)
        if m and s is not None:
            out.append((s, float(m.group(1))))
            s = None
    if s is not None:
        out.append((s, b))
    inside = [(max(x, a), min(y, b)) for x, y in freezes_clip(out, a, b)]
    start = inside[0][1] - inside[0][0] if inside and inside[0][0] - a < 0.5 else 0.0
    total = sum(y - x for x, y in inside)
    return total, total - start


def freezes_clip(sp, a, b):
    return [(x, y) for x, y in sp if y > a and x < b]


rows = {}
for arm, labels in ARMS.items():
    st = {json.loads(l)["label"]: json.loads(l) for l in subprocess.run(
        [sys.executable, str(HERE / "vr_stalls.py"), *labels], capture_output=True, text=True,
        check=True).stdout.splitlines()}
    rows[arm] = []
    for label in labels:
        s = st[label]
        rec = next(r for r in lines(RES / f"{label}.jsonl") if r.get("profile") == "P2-blocked")
        w = rec["recording_alice"]["windows"]
        a, b = w["placed-to-hangup"]["call_window_s"]
        tot, after = freezes(RES / label / "P2-blocked" / "alice_screen_freezedetect.txt", a, b)
        pr = s["libwebrtc_pause_resume_s"]
        paused = sum(pr[i + 1][0] - pr[i][0] for i in range(len(pr) - 1) if pr[i][1] == "paused")
        t0 = None
        for r in lines(RES / label / "P2-blocked" / "bob.jsonl"):
            if r.get("event") == "connected" and t0 is None:
                t0 = when(r["t"])
        probes, counted, first_run = [], None, None
        for r in lines(RES / label / "P2-blocked" / "bob.jsonl.webrtc.jsonl"):
            txt = r.get("webrtc", "")
            m = LIMITS.search(txt)
            if m and counted is None and int(m.group(1)) > VIDEO_COUNTED:
                counted = when(r["t"])
            if "suspend state changed to: not suspended" in txt and first_run is None:
                first_run = when(r["t"])
            m = CLUSTER.search(txt)
            if m and counted is not None:
                probes.append(int(m.group(1)))
        held = round(first_run - counted, 2) if counted and first_run else None
        row = {"arm": arm, "label": label, "stuck": s["stuck"],
               "first_run_s": pr[0][0] if pr else None,
               "paused_after_start_s": round(paused, 2),
               "held_at_start_s": held,
               "held_or_paused_over_3s": paused > 3 or (held or 0) > 3,
               "probe_clusters_after_video": len(probes),
               "first_probe_after_video_bps": probes[0] if probes else None,
               "frozen_placed_s_per_min": w["placed-to-hangup"]["frozen_s_per_min"],
               "frozen_connected_s_per_min": w["connected-to-first-end"]["frozen_s_per_min"],
               "frozen_after_picture_s": round(after, 2),
               "window_s": round(b - a, 1),
               "frozen_check_s": round(tot, 2), "frozen_calls_py_s": w["placed-to-hangup"]["frozen_s"]}
        rows[arm].append(row)
        print(json.dumps(row), flush=True)

for arm, rs in rows.items():
    med = lambda k: statistics.median(r[k] for r in rs if r[k] is not None)
    print(json.dumps({"arm": arm, "calls": len(rs), "stuck": sum(r["stuck"] for r in rs),
                      "paused_calls_over_3s": sum(r["paused_after_start_s"] > 3 for r in rs),
                      "held_or_paused_calls_over_3s": sum(r["held_or_paused_over_3s"] for r in rs),
                      "held_at_start_s": sorted(r["held_at_start_s"] for r in rs if r["held_at_start_s"] is not None),
                      "paused_after_start_s": sorted(r["paused_after_start_s"] for r in rs),
                      "median_paused_s": med("paused_after_start_s"),
                      "median_first_run_s": med("first_run_s"),
                      "median_probe_clusters": med("probe_clusters_after_video"),
                      "median_frozen_placed": med("frozen_placed_s_per_min"),
                      "median_frozen_connected": med("frozen_connected_s_per_min"),
                      "frozen_after_picture_s": sorted(r["frozen_after_picture_s"] for r in rs),
                      "median_frozen_after_picture_s": med("frozen_after_picture_s")}), flush=True)
