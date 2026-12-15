# text24b: 24 hours of text on P4, 2026-12-14 07:21 to 2026-12-15 07:27 (UTC)

Same link as text24a: P4 (300 kbit/s, 250 ms round trip, 2 % loss, the link
up 30 s then down 60 s, over and over). Alice sends Bob one message every
5 minutes (288 planned), each at a fixed time from the first plus a random
0-30 s (`--spread-ms 30000`); Bob listens with wake-ups. Client and lab from
main 7713fe7b (the reflog has HEAD there from 02:21:04 EST; client image built 02:21:32, run started 02:21:33; whether the tree was clean is not recorded): ticks (PR #5), the resend fixes (#6),
own-change fixes (#7), held changes (#8) and the fixed-time sends (#9).

Two things changed from text24a: the client and the send timing. A
difference between the runs is not shown to come from either one alone.

Numbers from the raw logs:
`python3 -I lab/gate2/text_run_check.py lab/gate2/results/text24b-run.log lab/gate2/results/text24b/P4`

| | text24b | text24a |
|---|---|---|
| Sent (distinct) | 288 of 288 | 243 of 288 |
| Reached Bob (distinct) | 288 of 288; none lost | 243 of 243 |
| Shown to Bob twice | 0 | 195 |
| First attempt timed out (60 s) | 71; all 71 went on the second | 232 of 243 |
| Delay to Bob, first copy | median 21.3 s, 90th centile 61.7 s, max 67.5 s | 61.4 / 62.4 / 72.0 s |
| First copy over 60 s | 74 | 232 |
| Collect / catch-up failures (Alice + Bob) | 8 / 6; every message still arrived | 7 / 13 |
| Out of step, unreadable | 0, 0 | 0, 0 |
| Read ticks back at Alice | 288 delivered, 288 seen (5 tick sends retried) | no ticks in that client |
| Left on the server at the end | 9 unused key packages, 1 commit; no message | same |
| Plaintext found (288 canaries) | 0 | 0 |

What it shows:

- Nothing was lost, nothing was shown twice, nothing was unreadable, in 24
  hours on a link that is down two thirds of the time.
- All 288 were sent: the fixed-time schedule removed text24a's drift.
- Send timeouts fell from 232 to 71 and the median delay from 61 s to 21 s.
  Which of the two changes did this is not measured. text24a's write-up
  expected spread sends to go straight through about a third of the time;
  217 of 288 (75 %) did, so the direction held and the size did not.
- Duplicates: the server answered two writes 200 (already stored, fhirant's
  If-None-Exist match) instead of 201. Source address, the client logs and
  the capture tie both down (fresh review, 2026-12-15):
  - 09:53:11 UTC, Bob's tick batch for seq 30: first request stored 201 at
    09:52:09, its answer lost; Bob logged `ticks-send-failed` at 09:53:09 and
    the retry got the 200.
  - 05:08:19 UTC, Alice's seq 261 (the 67.5 s maximum): first request stored
    201 at 05:07:18, its answer lost; `send-failed` at 05:08:17, the retry
    got the 200, `sent` attempt 2 at 05:08:19.
  In both the original arrived first. 588 records were created: 288
  messages + 288 tick batches + 10 key packages + 1 welcome + 1 commit, so
  no second record exists. text24a's order, the original landing after its
  retry (192 times there), happened 0 times here, so whether the fix catches
  that order is still not shown on the link.
- **Held key changes were not exercised.** The logs hold one
  `commit-accepted` in all (Alice, making the group at the start; Bob 0),
  and the lab client's send loop (`bin/tremulator_client.dart`) never calls
  `refreshKeys` (0 `refreshed-keys` or `rejoined` events). The one commit
  went through PR #8's hold-then-apply path and was accepted at once, so the
  path ran but never during an outage. `resealed`, `commit-reoffered` and
  `commit-missing` read 0 with no later key change to act on. The
  held-change fix is covered by the client tests and the removal script,
  not by this run.

Checker gaps (counts agree here, checked by hand): it counts repeats by
seq, not message id; it leaves out `collect-failed-at-close` (1 each); the
tick row (288 delivered, 288 seen) is counted from alice.jsonl outside the
checker.

Next: a run in which keys change during outages (a lab key-change step),
to exercise PR #8 on the link.
