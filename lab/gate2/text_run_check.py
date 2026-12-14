#!/usr/bin/env python3
"""Counts what a text run's raw logs show, without the run's own summary:
messages planned, sent, received (distinct and repeated), first-copy delay,
send and collect failures, what the server still held at the end, and the
plaintext hunt. Written for text24a (2026-12-13), whose own summary line
counts every received copy as a delivery.

    python3 -I lab/gate2/text_run_check.py RUN_LOG PROFILE_DIR

RUN_LOG is results/<run>-run.log; PROFILE_DIR is results/<run>/<profile>.
Prints one JSON object per line.
"""
import collections
import json
import statistics
import sys


def rows(path):
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line.startswith("{"):
                yield json.loads(line)


def main():
    run_log, d = sys.argv[1], sys.argv[2]
    start = next(r for r in rows(run_log) if r.get("event") == "start")
    timeouts = [r for r in rows(run_log) if r.get("event") == "command-timed-out"]
    alice = list(rows(f"{d}/alice.jsonl"))
    bob = list(rows(f"{d}/bob.jsonl"))
    sent = [r for r in alice if r["event"] == "sent"]
    failed = [r for r in alice if r["event"] == "send-failed"]
    received = [r for r in bob if r["event"] == "received"]
    sent_seqs = {r["seq"] for r in sent}
    copies = collections.Counter(r["seq"] for r in received)
    first = {}
    for r in received:
        first.setdefault(r["seq"], r["one-way-ms"])
    delays = sorted(first.values())

    def out(**kw):
        print(json.dumps(kw), flush=True)

    out(planned=start["messages"], interval_ms=start["interval_ms"],
        harness_timeouts=[t["timeout_s"] for t in timeouts])
    out(sent_distinct=len(sent_seqs),
        sent_on_attempt=dict(collections.Counter(r.get("attempt") for r in sent)),
        send_failed=len(failed),
        send_failed_errors=dict(collections.Counter(
            (r.get("error") or "")[:80] for r in failed)))
    out(received_distinct=len(copies),
        received_twice_or_more=sum(1 for v in copies.values() if v > 1),
        most_copies=max(copies.values()) if copies else 0,
        sent_not_received=sorted(sent_seqs - set(copies)),
        received_not_sent=sorted(set(copies) - sent_seqs))
    if delays:
        out(first_copy_ms_median=statistics.median(delays),
            first_copy_ms_p90=delays[int(0.9 * (len(delays) - 1))],
            first_copy_ms_max=delays[-1],
            first_copy_over_60s=sum(1 for x in delays if x > 60000))
    out(bob_events=dict(collections.Counter(r["event"] for r in bob)),
        alice_events=dict(collections.Counter(r["event"] for r in alice)))
    dump = json.load(open(f"{d}/server_dump.json"))
    left = collections.Counter()
    for e in dump.get("entry", []):
        res = e["resource"]
        cats = tuple(c.get("code") for x in res.get("category", [])
                     for c in x.get("coding", []))
        left[f"{res.get('status')}:{'/'.join(cats)}"] += 1
    out(server_held_at_end=dict(left))
    with open(f"{d}/canary_hits.jsonl") as f:
        hits = sum(1 for line in f if line.strip())
    with open(f"{d}/canaries.tsv") as f:
        canaries = sum(1 for line in f if line.strip())
    out(canaries=canaries, canary_hits=hits)


if __name__ == "__main__":
    main()
