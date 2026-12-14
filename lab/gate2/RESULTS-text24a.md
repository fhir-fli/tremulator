# text24a: 24 hours of text on P4, 2026-12-12 21:43 to 2026-12-13 21:57 (EST)

P4: 300 kbit/s, 250 ms round trip, 2 % loss, and the link up 30 s then down
60 s, over and over (`labkit.py` PROFILES, `run.py` duty loop). Alice sends
Bob one message every 5 minutes (288 planned); Bob listens with wake-ups.
Client built from main 90733923 (2026-12-12 20:43), before ticks (PR #5),
the resend fixes (#6), the own-change fixes (#7) and held changes (#8).
Server image: the lab image as it stood at the start.

Numbers from the raw logs, not the run's own summary line (which counts every
received copy as a delivery: 438):
`python3 -I lab/gate2/text_run_check.py lab/gate2/results/text24a-run.log lab/gate2/results/text24a/P4`

| | |
|---|---|
| Sent (distinct) | 243 of 288 planned |
| Reached Bob (distinct) | 243 of 243; none lost, none unknown |
| Shown to Bob twice | 195 of 243 (no message more than twice) |
| First attempt timed out (60 s) | 232 of 243; all 232 went on the second |
| Delay to Bob, first copy | median 61.4 s, 90th centile 62.4 s, max 72.0 s |
| First copy over 60 s | 232 |
| Bob's collect / catch-up failures | 7 / 13 (request timeouts); every message still arrived |
| Out of step, unreadable | 0, 0 |
| Left on the server at the end | 9 unused key packages, 1 commit; no message |
| Plaintext found (288 canaries, wire capture, store, logs) | 0 |

What it shows:

- Nothing was lost in 24 hours of a link that is down two thirds of the time.
- A message whose first attempt timed out reached Bob 61–72 s after it was
  written; why the first copy took that long, rather than arriving when the
  link came back, is not measured here.
- 195 messages were shown twice. The first attempt reached the server, its
  answer was lost in the outage, and the client sent it again as a new
  record. This client predates the fix (one server record per message, and
  the receiver dropping a second copy by its message id; PR #5 and D9), so
  this count is the "before" for that fix, not a defect still present.
- Only 243 of 288 were sent. Not a client loss: the lab client waited a full
  5 minutes after each send finished, every send into an outage took 60 s
  more, and the harness stopped Alice at its planned time plus 10 minutes
  (`run.py`, timeout 87090 s, exit 124). The lab client now sends each
  message at a fixed time from the first (`bin/tremulator_client.dart`).

Next: the same run with the current client, counting `resealed`,
`commit-reoffered`, `commit-missing`, `undecryptable` and repeated messages.
