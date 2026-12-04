"""Do the field trials calls ship with (tremulator_calls defaultFieldTrials)
reach libwebrtc in a lab call made with no trial flags?

For each label (a video_stall.sh call, libwebrtc log at info), each phone:
the trials the app says it applied (opus-asked webrtc-field-trials), and
every probe cluster libwebrtc created, in seconds from connect, with its
state. Signature of the trials, from vq1 (none) and vnp1 (both, given by
flag), RESULTS-video-start.md: without them the first two clusters (900 and
1,800 kbit/s) are created "Inactive" and a third, larger than the later
ones (606,812 bit/s in vq1), comes with the video; with them the first two
are "Active" at connect and there is no such third.

    python3 lab/e5/default_trials_check.py vdef1 vnodef1 vq1 vnp1 \
        > lab/e5/default_trials_check.txt
"""
import datetime as dt
import json
import re
import sys

CLUSTER = re.compile(r"Probe cluster \(bitrate_bps:min bytes:min packets\): \((\S+ \S+?):\S+, (\w+)\)")


def ts(s):
    return dt.datetime.fromisoformat(s.replace("Z", "+00:00"))


def lines(path):
    for line in open(path):
        try:
            yield json.loads(line)
        except json.JSONDecodeError:
            continue


for label in sys.argv[1:]:
    for phone in ("alice", "bob"):
        base = f"lab/gate2/results/{label}/P2-blocked/{phone}.jsonl"
        trials, connected, video = None, None, None
        for r in lines(base):
            e = r.get("event")
            if e == "opus-asked":
                trials = r.get("webrtc-field-trials")
            elif e == "connected" and connected is None:
                connected = ts(r["t"])
            elif e == "video-sending" and video is None:
                video = ts(r["t"])
        clusters = []
        for r in lines(base + ".webrtc.jsonl"):
            m = CLUSTER.search(r.get("webrtc", ""))
            if m:
                clusters.append([round((ts(r["t"]) - connected).total_seconds(), 2), m.group(1), m.group(2)])
        print(json.dumps({
            "label": label,
            "phone": phone,
            "trials_applied": trials,
            "video_on_s": round((video - connected).total_seconds(), 2) if video else None,
            "probe_clusters_s_from_connect": clusters,
        }), flush=True)
