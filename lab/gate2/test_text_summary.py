#!/usr/bin/env python3
"""Checks text_summary.summarize on logs shaped as the lab client writes
them (packages/tremulator_client/bin/tremulator_client.dart).

    python3 lab/gate2/test_text_summary.py
"""
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from text_summary import summarize  # noqa: E402


def write(d, name, events):
    with open(os.path.join(d, name), "w") as f:
        for e in events:
            f.write(json.dumps(e) + "\n")


class Summary(unittest.TestCase):
    def test_distinct_messages_and_ticks(self):
        # Beside this file, not in /tmp; removed at the end.
        with tempfile.TemporaryDirectory(dir=os.path.dirname(os.path.abspath(__file__))) as d:
            write(d, "alice.jsonl", [
                {"event": "sent", "seq": 0, "message-id": "a0"},
                {"event": "send-failed", "seq": 1, "attempt": 1, "error": "timeout"},
                {"event": "sent", "seq": 1, "message-id": "a1"},
                {"event": "tick", "seq": 0, "status": 1, "since-sent-ms": 900},
                {"event": "tick", "seq": 0, "status": 2, "since-sent-ms": 1200},
                {"event": "tick", "seq": 1, "status": 1, "since-sent-ms": 70000},
                # The same tick twice (two reports naming it) counts once.
                {"event": "tick", "seq": 1, "status": 1, "since-sent-ms": 71000},
                {"event": "ticks-send-failed", "error": "down"},
            ])
            write(d, "bob.jsonl", [
                {"event": "joined"},
                {"event": "received", "seq": 0, "one-way-ms": 800},
                {"event": "received", "seq": 1, "one-way-ms": 61000},
                {"event": "received", "seq": 1, "one-way-ms": 69000},
                {"event": "duplicate"},
                {"event": "undecryptable"},
                {"event": "seen-queued", "seq": 1},
                {"event": "ticks-dropped", "count": 2},
                {"event": "ticks-lost-at-close", "count": 3},
                {"event": "resealed"},
                {"event": "commit-reoffered"},
                {"event": "commit-missing"},
                {"event": "commit-missing"},
                {"event": "collect-interrupted"},
                {"event": "catch-up-failed"},
                {"event": "catch-up-failed"},
            ])
            r = summarize("P4", d)
        self.assertEqual(r["sent"], 2)
        self.assertEqual(r["delivered"], 2)
        self.assertEqual(r["received_lines"], 3)
        self.assertEqual(r["duplicates_handed_on"], 1)
        self.assertEqual(r["duplicates_dropped"], 1)
        self.assertEqual(r["undecryptable"], 1)
        self.assertEqual(r["ticked_delivered"], 2)
        self.assertEqual(r["ticked_seen"], 1)
        # Upper median of the first tick per message: 900 and 70000.
        self.assertEqual(r["tick_delivered_median_ms"], 70000)
        self.assertEqual(r["tick_seen_median_ms"], 1200)
        self.assertEqual(r["ticks_send_failed"], 1)
        self.assertEqual(r["ticks_dropped"], 2)
        self.assertEqual(r["seen_queued"], 1)
        self.assertEqual(r["ticks_lost_at_close"], 3)
        self.assertEqual(r["resealed"], 1)
        self.assertEqual(r["commit_reoffered"], 1)
        self.assertEqual(r["commit_missing"], 2)
        self.assertEqual(r["collect_interrupted"], 1)
        self.assertEqual(r["catch_up_failed"], 2)
        self.assertEqual(r["one_way_median_ms"], 61000)


if __name__ == "__main__":
    unittest.main()
