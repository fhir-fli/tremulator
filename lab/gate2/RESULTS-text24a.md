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
| Plaintext found (288 canaries; wire capture, logs, the server's end-of-run dump) | 0 |

What it shows (numbers checked by a fresh reviewer against the raw files,
the server log and the capture, 2026-12-13):

- Nothing was lost in 24 hours: every message sent reached Bob.
- The timeouts and the 61 s delays describe this run's timing, not the link.
  The old lab client waited 300 s after each send finished; a send into an
  outage took 60.7 s more, so sends came 361 s apart, almost exactly four
  P4 cycles (4 × 90 s). After one send hit an outage, every later one did:
  apart from seq 0, none of 242 sends was written while the link was up.
  Sends at random points of the cycle would have gone straight through
  about a third of the time. The next run spreads each send at random
  within 30 s of its slot (`--spread-ms`).
- Each first copy Bob got was the retry: in the capture, the retry's
  connection opens 60.2–60.3 s after the write and is answered at once.
  When the link came back within that minute is not in the capture (no
  packets between the write and the retry).
- 195 messages were shown twice. The first request was not answered in 60 s
  and the client gave up on it and sent again; but the first request's
  connection kept trying and its POST reached the server about 69 s after
  the write, some 8 s after the retry, as a second record (server log: two
  POSTs for 192 of the 195; the capture shows it for seqs 1, 2 and 7). This
  client predates the fix that keeps one server record per message (the
  same blob and upload key on every attempt, a conditional create) and the
  receiver dropping a second copy by its message id (PR #5, D9); whether
  that fix catches a request landing after its retry is for the next run
  to show, as no test covers that order yet.
- Only 243 of 288 were sent: the same drift. The harness stops the
  `docker exec` running Alice at the planned 86,490 s plus 600 s (87,090 s,
  `run.py`); Alice inside the container finished seq 242 just after, and
  the next send was not due before teardown. The lab client now sends each
  message at a fixed time from the first.
- The store file is encrypted, so scanning its raw bytes for canaries says
  nothing; the 440 messages deleted after collection were checked on the
  wire only (unencrypted HTTP, which the scanner parses; its pcap path is
  shown to find planted plaintext by `lab/adversary/mutation_test.py`).

Next: the same run with the current client and spread sends, counting
`resealed`, `commit-reoffered`, `commit-missing`, `undecryptable` and
repeated messages.
