"""The summary of one text profile, from the two lab clients' JSON-lines
logs (run.py). Its own module so a test can run it without starting a run
(test_text_summary.py)."""
import json
import os


def summarize(profile, d):
    """Delivery and timing from the two JSON-lines logs."""
    def lines(fn):
        p = os.path.join(d, fn)
        if not os.path.exists(p):
            return []
        with open(p) as f:
            return [json.loads(l) for l in f]
    a, b = lines("alice.jsonl"), lines("bob.jsonl")
    sent = [e for e in a if e["event"] == "sent"]
    received = [e for e in b if e["event"] == "received"]
    # One line per message: the first time each seq arrived. Until the
    # client resent one blob (2026-12-13), a resend after a lost answer
    # arrived twice and "delivered" counted both (text24a seq 1).
    first = {}
    for e in received:
        first.setdefault(e.get("seq"), e)
    got = list(first.values())
    lat = sorted(e["one-way-ms"] for e in got if e.get("one-way-ms") is not None)
    med = lat[len(lat) // 2] if lat else None
    def tick_seqs(status):
        return {e.get("seq") for e in a if e["event"] == "tick" and e.get("status") == status}
    def tick_med(status):
        firsts = {}
        for e in a:
            if e["event"] == "tick" and e.get("status") == status and e.get("since-sent-ms") is not None:
                firsts.setdefault(e.get("seq"), e["since-sent-ms"])
        v = sorted(firsts.values())
        return v[len(v) // 2] if v else None
    return {"profile": profile, "sent": len(sent), "delivered": len(got),
            "received_lines": len(received),
            "duplicates_handed_on": len(received) - len(got),
            "duplicates_dropped": sum(1 for e in b if e["event"] == "duplicate"),
            "ticked_delivered": len(tick_seqs(1) - {None}),
            "ticked_seen": len(tick_seqs(2) - {None}),
            "tick_delivered_median_ms": tick_med(1),
            "tick_seen_median_ms": tick_med(2),
            "ticks_send_failed": sum(1 for e in a + b if e["event"] == "ticks-send-failed"),
            # Ticks given up on (the phone could no longer write to the
            # conversation): each one is a tick the sender never gets.
            "ticks_dropped": sum(e.get("count", 0) for e in a + b if e["event"] == "ticks-dropped"),
            # Seen ticks that waited for the link at the moment of reading.
            "seen_queued": sum(1 for e in b if e["event"] == "seen-queued"),
            # Ticks still waiting when a client closed: lost with it.
            "ticks_lost_at_close": sum(e.get("count", 0) for e in a + b if e["event"] == "ticks-lost-at-close"),
            # Messages and reports encrypted again because the epoch moved
            # between writing and sending (docs/DECISIONS.md D9).
            "resealed": sum(1 for e in a + b if e["event"] == "resealed"),
            # A phone's own key change offered again after its first offer
            # failed, and one found missing on the server (after a restart):
            # each a fork that would have lost messages (D9).
            "commit_reoffered": sum(1 for e in a + b if e["event"] == "commit-reoffered"),
            "commit_missing": sum(1 for e in a + b if e["event"] == "commit-missing"),
            "collect_interrupted": sum(1 for e in a + b if e["event"] == "collect-interrupted"),
            "catch_up_failed": sum(1 for e in a + b if e["event"] == "catch-up-failed"),
            "bad_content": sum(1 for e in a + b if e["event"] == "bad-content"),
            "one_way_median_ms": med, "one_way_max_ms": lat[-1] if lat else None,
            "send_failed": sum(1 for e in a if e["event"] == "send-failed"),
            "open_failed": sum(1 for e in a if e["event"] == "open-failed"),
            "joined": sum(1 for e in b if e["event"] == "joined"),
            "out_of_step": sum(1 for e in a + b if e["event"] == "out-of-step"),
            # Includes the expected refusals: a resend stored after the
            # receiver had collected the first copy arrives as a replay, and
            # a report written again after the epoch moved leaves an old
            # copy a member past that epoch cannot read (docs/DECISIONS.md
            # D9). Not told apart here; read the errors.
            "undecryptable": sum(1 for e in a + b if e["event"] == "undecryptable"),
            "collect_failed": sum(1 for e in a + b if e["event"] == "collect-failed"),
            "bob_listen_mode": "poll" if any(e["event"] == "listen-failed" for e in b) else "wake-up"}
