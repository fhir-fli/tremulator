#!/usr/bin/env python3
"""One-sided permutation test (20,000 shuffles, seed 1) of each video-start
arm's mean against the baseline's, from video_start_arms.jsonl: is the
arm's frozen time / Bob's start pause lower? Prints one line per measure
and arm.

    python3 lab/e5/video_start_perm.py lab/e5/video_start_arms.jsonl
"""
import json
import random
import sys

rows = [json.loads(l) for l in open(sys.argv[1])]
arms = sorted({r["arm"] for r in rows} - {"baseline", "lossv2off"})


def g(arm, k):
    return [r[k] for r in rows if r["arm"] == arm and r[k] is not None]


random.seed(1)
for k in ("connected_frozen_s", "placed_frozen_s", "bob_start_pause_s"):
    for arm in arms:
        a, b = g("baseline", k), g(arm, k)
        d = sum(a) / len(a) - sum(b) / len(b)
        pool, n, total = a + b, 0, 20000
        for _ in range(total):
            random.shuffle(pool)
            x, y = pool[:len(a)], pool[len(a):]
            if sum(x) / len(x) - sum(y) / len(y) >= d:
                n += 1
        print(json.dumps({"measure": k, "arm": arm, "baseline_minus_arm_mean": round(d, 2),
                          "one_sided_p": round(n / total, 4)}), flush=True)
