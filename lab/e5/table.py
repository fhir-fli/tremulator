#!/usr/bin/env python3
"""E5: our calls against WhatsApp's Gate 1 numbers, by the rules fixed in
docs/GATE2-CALLS-PLAN.md (E5 plan) before any run.

    python3 lab/e5/table.py [--name=NAME] [--no-whatsapp] e5r1 e5r2 e5r3

Reads lab/gate2/results/<label>.jsonl (calls.py's summary lines) and each
call's voice_delay.jsonl and alice.jsonl; writes lab/e5/results/table.jsonl
(one line per profile, flushed) and lab/e5/results/TABLE.md.
"""
import json
import os
import statistics
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
GATE2 = os.path.join(HERE, "..", "gate2", "results")
sys.path.insert(0, os.path.join(HERE, "..", "gate2"))
from labkit import FIELD_LINKS  # noqa: E402
SETUP_DEADLINE_S = 90
# WhatsApp's numbers, as rechecked by lab/e5/REVIEW-2026-11-25.md. None: no
# WhatsApp number.
# - Voice: GATE1.md's P1 690-696 ms is unsupported: its only click pair falls
#   26 s before the call's first media (lab/baseline/p1_voice_check.py,
#   results/p1_voice_check.txt). P2 and P3 had none.
# - Frozen: GATE1.md's 14.2 / 3.4 / 6.0 come from no script. Used here:
#   WhatsApp's kept recordings read the way ours are read, call tap to
#   hang-up: frozen until the remote picture first shows, then only remote
#   picture (lab/baseline/whatsapp_frozen_remote_only.py,
#   results/whatsapp_frozen_remote_only.txt). The earlier crop
#   (whatsapp_frozen_check.py: 11.68 / 4.14 / 5.61; P2 3.64 since the
#   2026-12-08 window correction) counted WhatsApp's own
#   camera, self-view, timer and buttons as motion at the start, which ours
#   cannot (lab/e5/RESULTS-video-start.md, 2026-12-04). Each is ONE call.
# - Frozen, same length (2026-12-08, fourth independent review): frozen time
#   is heaviest at the start (no picture until it first comes), so a shorter
#   window reads higher. WhatsApp's calls ran 181-263 s, ours about 183-192 s.
#   Each of our calls is judged against WhatsApp's frozen time over the same
#   length from WhatsApp's call tap (frozen_spans_s), never against its whole
#   call; a call longer than WhatsApp's has no comparison and gets no verdict.
_WA_ROWS = {r["profile"]: r for r in map(json.loads, open(os.path.join(
    HERE, "..", "baseline", "results", "whatsapp_frozen_remote_only.txt")))}
WA = {p: {"voice_ms": None, "frozen": _WA_ROWS[p]["frozen_s_per_min"]} for p in ("P1", "P2", "P3")}


def wa_frozen_same_length(base, length_s):
    """WhatsApp's frozen s/min over its first length_s seconds from the call
    tap, or None when WhatsApp's call was shorter than length_s."""
    w = _WA_ROWS[base]
    if length_s > w["window_s"][1] - w["window_s"][0]:
        return None
    return round(sum(max(0.0, min(e, length_s) - s) for s, e in w["frozen_spans_s"]) * 60 / length_s, 2)
WA_VOICE_NOTE = ("no WhatsApp number: GATE1.md's P1 click pair precedes the call's media "
                 "(lab/baseline/results/p1_voice_check.txt)")
ORDER = ["P1", "P2", "P3", "P4", "P5", "P0", "P1-blocked", "P2-blocked", "P3-blocked", "P4-blocked",
         "U0", "U1", "U0-blocked", "U1-blocked"]


def med(xs):
    xs = [x for x in xs if x is not None]
    return statistics.median(xs) if xs else None


def utc(text):
    sys.path.insert(0, os.path.join(HERE, "..", "gate2"))
    from labkit import utc as u
    return u(text)


def clicks_after_reconnect(d):
    """Clicks Bob heard that were sent after Alice's first reconnection."""
    try:
        ev = [json.loads(l) for l in open(os.path.join(d, "alice.jsonl"))]
        clicks = [json.loads(l) for l in open(os.path.join(d, "voice_delay.jsonl"))]
    except FileNotFoundError:
        return None
    back = [utc(e["t"]) for e in ev if e.get("event") == "reconnected"]
    if not back:
        return 0
    return sum(1 for c in clicks if c["sent"] > back[0] and c.get("delay_ms") is not None)


def kind(c):
    """A sound-only call and a video call of one profile are separate rows
    (e5m runs both)."""
    return "sound-only" if not c.get("alice_video") and not c.get("bob_video") else "video"


def row(profile, calls, judge=True):
    base = profile.split("-")[0]
    r = {"profile": profile, "kind": kind(calls[0]), "calls": len(calls)}
    a = [c.get("alice") or {} for c in calls]
    r["connected"] = [x.get("connected") for x in a]
    r["route"] = [x.get("route") for x in a]
    r["ended"] = [x.get("ended") for x in a]
    r["connect_ms"] = [x.get("connect-ms") for x in a]
    r["frozen_s_per_min"] = [(c.get("recording_bob") or {}).get("frozen_s_per_min") for c in calls]
    r["voice_median_ms"] = [(c.get("voice") or {}).get("delay_median_ms") for c in calls]
    r["clicks_heard"] = [f"{(c.get('voice') or {}).get('clicks_heard')}/{(c.get('voice') or {}).get('clicks_sent')}"
                         for c in calls]
    r["fingerprint_hits"] = [c.get("fingerprint_hits") for c in calls]
    r["med_connect_ms"] = med(r["connect_ms"])
    r["med_frozen"] = med(r["frozen_s_per_min"])
    r["med_voice_ms"] = med(r["voice_median_ms"])
    verdict = {}
    # Connect time: WhatsApp's is unknown (lab/e5/results/whatsapp_connect.jsonl).
    verdict["connect"] = "no WhatsApp number"
    # WhatsApp relayed every call (GATE1.md), so only the relay-forced rows
    # are compared; direct rows are reported.
    relayed = profile.endswith("-blocked")
    wa = WA.get(base) if relayed else None
    if base in ("P1", "P2", "P3") and not relayed:
        verdict["voice"] = verdict["frozen"] = "reported only: WhatsApp relayed every call"
    if wa and base in ("P1", "P2", "P3"):
        # Like for like (lab/e5/REVIEW-2026-11-25.md): Gate 1's clap test put
        # the click at the consultant's iPhone and heard it from the field
        # Android's speaker (lab/baseline/README.md, "Clap test"), in a call
        # with no video. A run is judged only if its clicks went Bob to Alice
        # in a sound-only call; every run up to E5g sent them Alice to Bob in
        # a video call.
        # Also as Gate 1: only the field phone shaped, and speech into it
        # throughout (the operator talked; p1_udp_rate_30s.txt).
        voice_matched = all(c.get("voice_direction") == "bob-to-alice" and not c.get("alice_video")
                            and not c.get("bob_video") and c.get("shape_only") == "alice"
                            and c.get("alice_speech") is True for c in calls)
        if wa["voice_ms"] is None:
            verdict["voice"] = WA_VOICE_NOTE if base == "P1" else "no WhatsApp number"
        elif not voice_matched:
            verdict["voice"] = ("not comparable: WhatsApp's number is consultant to field phone "
                                "in a sound-only call; this run measured field phone to consultant")
        else:
            verdict["voice"] = (None if r["med_voice_ms"] is None
                                else ("pass" if r["med_voice_ms"] <= wa["voice_ms"] else "fail"))
        # Like for like (Grey 2026-11-22, 2026-11-25). GATE1.md: "Video
        # freeze is the Android side only": WhatsApp's frozen numbers are the
        # shaped field phone RECEIVING the unshaped phone's video. A run is
        # judged only if Bob sent video and the shaped phone's (Alice's)
        # screen was measured; every run up to E5g recorded Bob receiving
        # Alice's video instead, the opposite direction.
        # Alice's screen is also her own picture source, so her whole-screen
        # recording reads 0 frozen whatever arrives (all 24 E5g calls): the
        # run must say it measured only Bob's picture on Alice's screen, over
        # the window used for WhatsApp (call placed to hang-up).
        matched = [c.get("bob_video") is True and c.get("shape_only") == "alice"
                   and (c.get("recording_alice") or {}).get("area") == "bob-picture"
                   and (c.get("recording_alice") or {}).get("window") == "placed-to-hangup"
                   and (c.get("recording_alice") or {}).get("frozen_s_per_min") is not None
                   for c in calls]
        if all(matched):
            r["alice_frozen_s_per_min"] = [c["recording_alice"]["frozen_s_per_min"] for c in calls]
            r["med_alice_frozen"] = med(r["alice_frozen_s_per_min"])
            lengths = [c["recording_alice"]["call_window_s"][1] - c["recording_alice"]["call_window_s"][0]
                       for c in calls]
            r["window_s"] = [round(x, 2) for x in lengths]
            r["whatsapp_frozen_same_length"] = [wa_frozen_same_length(base, x) for x in lengths]
            r["whatsapp_window_s"] = round(_WA_ROWS[base]["window_s"][1] - _WA_ROWS[base]["window_s"][0], 2)
            same = r["whatsapp_frozen_same_length"]
            r["med_whatsapp_frozen_same_length"] = None if None in same else med(same)
            # Beside it, the same picture from connected to first end (the
            # placed window counts the setup, when nothing has arrived yet).
            r["alice_frozen_connected_s_per_min"] = [
                ((c["recording_alice"].get("windows") or {}).get("connected-to-first-end") or {})
                .get("frozen_s_per_min") for c in calls]
            # P1 is judged by Gate 5's policy, not WhatsApp's number
            # (REVIEW-2026-11-25.md section 5 step 5: the P1 target
            # contradicts SUCCESS.md Gate 5): sound continues and the screen
            # says video is off. The screen is checked on the stills.
            if base == "P1":
                verdict["frozen"] = "reported: P1 is judged by Gate 5's policy (stills)"
            elif None in same:
                verdict["frozen"] = (f"not comparable: a call ran longer than WhatsApp's "
                                     f"{r['whatsapp_window_s']} s, so WhatsApp has no same-length number")
            else:
                under = sum(1 for x, y in zip(r["alice_frozen_s_per_min"], same) if x <= y)
                verdict["frozen"] = (("pass" if r["med_alice_frozen"] <= r["med_whatsapp_frozen_same_length"]
                                      else "fail")
                                     + f" (median {r['med_alice_frozen']} vs WhatsApp same length "
                                       f"{r['med_whatsapp_frozen_same_length']}; {under} of {len(same)} "
                                       "calls at or under WhatsApp's same-length number)")
        else:
            verdict["frozen"] = ("not comparable: WhatsApp's number is the shaped phone "
                                 "receiving; this run measured Bob receiving")
    if base in FIELD_LINKS:
        # A field link (lab/gate2/labkit.py FIELD_LINKS) has no WhatsApp
        # number, so Alice's frozen time is reported, never judged.
        matched = [c.get("bob_video") is True and c.get("shape_only") == "alice"
                   and (c.get("recording_alice") or {}).get("area") == "bob-picture"
                   and (c.get("recording_alice") or {}).get("window") == "placed-to-hangup"
                   and (c.get("recording_alice") or {}).get("frozen_s_per_min") is not None
                   for c in calls]
        if all(matched):
            r["alice_frozen_s_per_min"] = [c["recording_alice"]["frozen_s_per_min"] for c in calls]
            r["med_alice_frozen"] = med(r["alice_frozen_s_per_min"])
            r["window_s"] = [round(c["recording_alice"]["call_window_s"][1]
                                   - c["recording_alice"]["call_window_s"][0], 2) for c in calls]
            r["whatsapp_frozen_same_length"] = None
            r["alice_frozen_connected_s_per_min"] = [
                ((c["recording_alice"].get("windows") or {}).get("connected-to-first-end") or {})
                .get("frozen_s_per_min") for c in calls]
        verdict["frozen"] = "no WhatsApp number"
    if base == "P4":
        after = [clicks_after_reconnect(c["_dir"]) for c in calls]
        r["clicks_after_first_reconnect"] = after
        ok = [x.get("ended") == "hangup" and (n or 0) >= 1 for x, n in zip(a, after)]
        verdict["survives_drop"] = f"{sum(ok)} of {len(ok)}"
    if base == "P5":
        verdict["connects"] = f"{sum(1 for x in a if x.get('connected'))} of {len(a)}"
    if base == "P0":
        ok = []
        for c in calls:
            x = c.get("alice") or {}
            ok.append(not x.get("connected") and c.get("alice_exit") not in (None, "")
                      and (c.get("alice_wall_s") or 1e9) <= SETUP_DEADLINE_S + 30)
        r["alice_wall_s"] = [c.get("alice_wall_s") for c in calls]
        r["alice_exit"] = [c.get("alice_exit") for c in calls]
        r["alice_ended"] = [(c.get("alice") or {}).get("ended") for c in calls]
        verdict["gives_up_cleanly"] = f"{sum(ok)} of {len(ok)}"
    r["verdict"] = verdict if judge else {"reported": "no WhatsApp counterpart"}
    # A call whose own encoders said they could not keep up (WebRTC's
    # qualityLimitationReason "cpu") measured the laptop, not the link
    # (lab/livekit/RESULTS-fair.md, camp round 1).
    r["encoder_cpu_limited_samples"] = [cpu_limited(c["_dir"]) for c in calls]
    bad = sum(1 for x in r["encoder_cpu_limited_samples"] if x)
    if bad:
        r["verdict"]["lab_fault"] = (f"encoders CPU-limited in {bad} of {len(calls)} calls "
                                     f"(samples per call {r['encoder_cpu_limited_samples']})")
    return r


def cpu_limited(d):
    """Stats samples, both phones together, in which any video encoder
    reported qualityLimitationReason "cpu"."""
    n = 0
    for who in ("alice", "bob"):
        p = os.path.join(d, f"{who}.jsonl")
        if not os.path.exists(p):
            continue
        for line in open(p):
            j = json.loads(line)
            if j.get("event") == "stats":
                n += any(r.get("type") == "outbound-rtp" and r.get("kind") == "video"
                         and r.get("qualityLimitationReason") == "cpu" for r in j.get("reports", []))
    return n


def main():
    labels = sys.argv[1:]
    name, judge = "table", True
    while labels and labels[0].startswith("--"):
        opt = labels.pop(0)
        if opt.startswith("--name="):
            name = opt[len("--name="):]
        elif opt == "--no-whatsapp":
            judge = False
    by = {}
    for lab in labels:
        for l in open(os.path.join(GATE2, f"{lab}.jsonl")):
            c = json.loads(l)
            if "profile" in c:
                c["_dir"] = os.path.join(GATE2, lab, c["profile"])
                by.setdefault((c["profile"], kind(c)), []).append(c)
    out = open(os.path.join(HERE, "results", f"{name}.jsonl"), "w")
    md = ["| Profile | Kind | Calls | Route | Connect ms (median) | Bob frozen s/min (median) "
          "| Alice frozen s/min, Bob's picture (median; connected window; window lengths; WhatsApp over the same lengths) | Voice ms (median) | Clicks heard | Verdict |",
          "|---|---|---|---|---|---|---|---|---|---|"]
    for p, k in sorted(by, key=lambda pk: (ORDER.index(pk[0]), pk[1])):
        r = row(p, by[(p, k)], judge)
        out.write(json.dumps(r) + "\n")
        out.flush()
        print(json.dumps(r), flush=True)
        alice = (f"{r['alice_frozen_s_per_min']} ({r['med_alice_frozen']}; "
                 f"{r['alice_frozen_connected_s_per_min']}); windows {r['window_s']} s; WhatsApp same length "
                 f"{r['whatsapp_frozen_same_length'] if r['whatsapp_frozen_same_length'] is not None else 'none: no WhatsApp number'}"
                 if "alice_frozen_s_per_min" in r else "")
        md.append(f"| {p} | {k} | {r['calls']} | {', '.join(str(x) for x in r['route'])} | "
                  f"{r['connect_ms']} ({r['med_connect_ms']}) | {r['frozen_s_per_min']} ({r['med_frozen']}) | {alice} | "
                  f"{r['voice_median_ms']} ({r['med_voice_ms']}) | {', '.join(r['clicks_heard'])} | "
                  f"{'; '.join(f'{k}: {v}' for k, v in r['verdict'].items())} |")
    with open(os.path.join(HERE, "results", "TABLE.md" if name == "table" else f"{name}.md"), "w") as f:
        f.write("\n".join(md) + "\n")


if __name__ == "__main__":
    main()
