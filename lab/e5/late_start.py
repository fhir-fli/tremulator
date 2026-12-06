"""Late video starts and the probe in the guard's hold
(RESULTS-stuck-video.md, "Late starts on the shipped settings go with a
small probe in the hold"), per P2-blocked call, from Bob's phone:

- hold_probes_bps: probe clusters libwebrtc created after "connected" and
  before the app's first video-sending (the guard letting the picture in);
  the two at connect come before "connected". drop_probe_in_hold: one of
  them followed "Detected big bandwidth drop, start probing."
  (probe_controller.cc 394).
- estimate_at_send: availableOutgoingBitrate of the connected pair in the
  app's last stats line at or before video-sending (W3C webrtc-stats; the
  app logs it every second). low: under 200,000 bit/s.
- first_run_s: seconds from "connected" to the picture first encoding after
  video-sending: the first "Video suspend state changed to: not suspended"
  after it, or video-sending itself if the last suspend-state line before it
  already said "not suspended" (with --hold-counts-video the black frames
  run in the hold). late: over 13 s.
- counted_s: seconds from "connected" to libwebrtc's allocation first
  counting video (total_requested_max_bitrate over sound's 54,400 by
  300,000).
- frozen per minute of Alice's view of Bob (calls.py windows), and stuck
  (vr_stalls.py's rule).

One JSON line per call, then one per arm.

    python3 lab/e5/late_start.py ARM=LABEL,LABEL... [ARM=...] > OUT.jsonl
    python3 lab/e5/late_start.py shipped=vr1-23,vr25,scs1-24 hold=vhc1-48
(a range NAMEa-b expands to NAMEa ... NAMEb.)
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
CLUSTER = re.compile(r"Probe cluster \(bitrate_bps:min bytes:min packets\): \((\d+) (bps|kbps)")
LIMITS = re.compile(r"total_requested_max_bitrate: (\d+) bps")
VIDEO_COUNTED = 54400 + 300000
LOW = 200000
LATE = 13.0


def when(t):
    return datetime.fromisoformat(t.replace("Z", "+00:00")).timestamp()


def lines(p):
    for line in open(p):
        try:
            yield json.loads(line)
        except json.JSONDecodeError:
            continue


def labels(spec):
    out = []
    for part in spec.split(","):
        m = re.fullmatch(r"([a-zA-Z]+)(\d+)-(\d+)", part)
        if m:
            out += [f"{m.group(1)}{i}" for i in range(int(m.group(2)), int(m.group(3)) + 1)]
        else:
            out.append(part)
    return out


def available(rec):
    reports = rec.get("reports", [])
    pair = next((r.get("selectedCandidatePairId") for r in reports if r.get("type") == "transport"), None)
    for r in reports:
        if r.get("id") == pair and "availableOutgoingBitrate" in r:
            return r["availableOutgoingBitrate"]
    return None


def one(label):
    d = RES / label / "P2-blocked"
    t_conn = t_send = est = None
    for r in lines(d / "bob.jsonl"):
        e = r.get("event")
        if e == "connected" and t_conn is None:
            t_conn = when(r["t"])
        if e == "stats" and t_send is None:
            a = available(r)
            if a is not None:
                est = a
        if e == "video-sending" and r.get("sending") and t_send is None:
            t_send = when(r["t"])
    hold, drop_in_hold, counted, run, last_state, after_drop = [], False, None, None, None, False
    for r in lines(d / "bob.jsonl.webrtc.jsonl"):
        txt = r.get("webrtc", "")
        t = when(r["t"])
        m = LIMITS.search(txt)
        if m and counted is None and int(m.group(1)) > VIDEO_COUNTED:
            counted = t
        if "Detected big bandwidth drop" in txt:
            after_drop = True
        m = CLUSTER.search(txt)
        if m:
            bps = int(m.group(1)) * (1000 if m.group(2) == "kbps" else 1)
            if t_conn and t_send and t_conn < t < t_send:
                hold.append(bps)
                drop_in_hold = drop_in_hold or after_drop
            after_drop = False
        if "suspend state changed to:" in txt:
            state = "not suspended" if "not suspended" in txt else "suspended"
            if t_send and t < t_send:
                last_state = state
            elif t_send and run is None and state == "not suspended":
                run = t
    if t_send and last_state == "not suspended":
        run = t_send
    rec = next(r for r in lines(RES / f"{label}.jsonl") if r.get("profile") == "P2-blocked")
    w = rec["recording_alice"]["windows"]
    first_run = round(run - t_conn, 2) if run and t_conn else None
    return {"label": label,
            "hold_probes_bps": hold,
            "drop_probe_in_hold": drop_in_hold,
            "estimate_at_send": est,
            "low": est is not None and est < LOW,
            "send_s": round(t_send - t_conn, 2) if t_send and t_conn else None,
            "first_run_s": first_run,
            "late": first_run is None or first_run > LATE,
            "counted_s": round(counted - t_conn, 2) if counted and t_conn else None,
            "frozen_placed_s_per_min": w["placed-to-hangup"]["frozen_s_per_min"],
            "frozen_connected_s_per_min": w["connected-to-first-end"]["frozen_s_per_min"]}


for arg in sys.argv[1:]:
    arm, spec = arg.split("=", 1)
    names = labels(spec)
    st = {json.loads(x)["label"]: json.loads(x) for x in subprocess.run(
        [sys.executable, str(HERE / "vr_stalls.py"), *names], capture_output=True, text=True,
        check=True).stdout.splitlines()}
    rows = []
    for label in names:
        row = {"arm": arm, **one(label), "stuck": st[label]["stuck"]}
        rows.append(row)
        print(json.dumps(row), flush=True)
    drop = [r for r in rows if r["drop_probe_in_hold"]]
    rest = [r for r in rows if not r["drop_probe_in_hold"]]
    print(json.dumps({
        "arm": arm, "calls": len(rows), "stuck": sum(r["stuck"] for r in rows),
        "drop_probe_in_hold": len(drop),
        "low_of_drop": sum(r["low"] for r in drop), "late_of_drop": sum(r["late"] for r in drop),
        "low_of_rest": sum(r["low"] for r in rest), "late_of_rest": sum(r["late"] for r in rest),
        "low": sum(r["low"] for r in rows), "late": sum(r["late"] for r in rows),
        "hold_probe_bps_after_drop": sorted(p for r in drop for p in r["hold_probes_bps"]),
        "first_run_s": sorted(r["first_run_s"] for r in rows if r["first_run_s"] is not None),
        "median_first_run_s": statistics.median(r["first_run_s"] for r in rows if r["first_run_s"] is not None),
        "median_frozen_placed": statistics.median(r["frozen_placed_s_per_min"] for r in rows),
        "median_frozen_connected": statistics.median(r["frozen_connected_s_per_min"] for r in rows),
    }), flush=True)
