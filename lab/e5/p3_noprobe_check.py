"""Why P3's frozen time rose with no probe at video start (results/e5np.md).

Compares E5 matched's P3-blocked calls (e5mp1-3) with no-probe's (e5np1-3),
call by call, from files the runs already wrote:
  - Alice's recording of Bob's picture: the call windows (calls.py) and
    every freeze ffmpeg found (alice_screen_freezedetect.txt, d=0.5 s);
  - Bob's app log: connect, the guard's video start, the round trip of the
    selected pair each second before it (candidate-pair currentRoundTripTime);
  - Alice's app log: her receiver's own freeze count and loss at the end
    (inbound-rtp video, W3C webrtc-stats).

    python3 lab/e5/p3_noprobe_check.py > lab/e5/p3_noprobe_check.txt
"""
import datetime as dt
import json

RUNS = ["e5mp1", "e5mp2", "e5mp3", "e5np1", "e5np2", "e5np3"]
BASE = "lab/gate2/results"


def ts(s):
    return dt.datetime.fromisoformat(s.replace("Z", "+00:00"))


def events(path):
    for line in open(path):
        try:
            yield json.loads(line)
        except json.JSONDecodeError:
            continue


def call(run):
    rec = next(r for r in events(f"{BASE}/{run}.jsonl") if r.get("profile") == "P3-blocked")
    w = rec["recording_alice"]["windows"]
    placed, end = w["placed-to-hangup"]["call_window_s"]
    connected = w["connected-to-first-end"]["call_window_s"][0]
    freezes, start = [], None
    for line in open(f"{BASE}/{run}/P3-blocked/alice_screen_freezedetect.txt"):
        if "freeze_start" in line:
            start = float(line.split()[-1])
        if "freeze_end" in line:
            freezes.append((start, float(line.split()[-1])))
    inside = [(round(max(a, placed), 2), round(min(b, end), 2)) for a, b in freezes if b > placed and a < end]

    t0, ticks, video_at = None, [], None
    for r in events(f"{BASE}/{run}/P3-blocked/bob.jsonl"):
        if r.get("event") == "connected":
            t0 = ts(r["t"])
        elif t0 and r.get("event") == "video-sending":
            video_at = (ts(r["t"]) - t0).total_seconds()
            break
        elif t0 and r.get("event") == "stats":
            rtt = [x["currentRoundTripTime"] for x in r["reports"]
                   if x.get("type") == "candidate-pair" and x.get("currentRoundTripTime")]
            ticks.append(((ts(r["t"]) - t0).total_seconds(), rtt))

    last = None
    for r in events(f"{BASE}/{run}/P3-blocked/alice.jsonl"):
        if r.get("event") == "stats":
            v = [x for x in r["reports"] if x.get("type") == "inbound-rtp" and x.get("kind") == "video"]
            if v:
                last = v[0]
    return {
        "run": run,
        "placed_to_connected_s": round(connected - placed, 2),
        "connected_to_bob_video_on_s": round(video_at, 3),
        "bob_stats_tick_before_video_s": round(ticks[-1][0], 2),
        "bob_rtt_before_video_s": [min(t[1]) if t[1] else None for t in ticks],
        "connected_to_picture_on_alice_s": round(inside[0][1] - connected, 2),
        "recording_freezes": inside,
        "frozen_placed_s": w["placed-to-hangup"]["frozen_s"],
        "frozen_placed_s_per_min": w["placed-to-hangup"]["frozen_s_per_min"],
        "frozen_connected_s": w["connected-to-first-end"]["frozen_s"],
        "receiver_freezeCount": last.get("freezeCount"),
        "receiver_totalFreezesDuration_s": last.get("totalFreezesDuration"),
        "receiver_packetsLost": last.get("packetsLost"),
        "receiver_frameWidth_last": last.get("frameWidth"),
    }


for run in RUNS:
    print(json.dumps(call(run)), flush=True)
