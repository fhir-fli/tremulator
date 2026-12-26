# Feature list

Made from SPEC.md after Grey approved it (2026-12-17), following
https://www.anthropic.com/engineering/effective-harnesses-for-long-running-agents
(a list of features, each failing until tested end to end, kept as JSON so it
is edited only by flipping `passes`).

The list is in `features.json`. Every feature starts failing. A feature passes
only when a test that drives the real app (Scarab, on the OnePlus plus a second
device or a computer) has been seen failing and then passing. F00 is that test
harness: Scarab has no device tests yet.

29 features, F00 to F28, revised after a fresh review the same day. Build
order: F00, then the rest in order. F01 to F04 make the smallest thing two
clinicians can use; F11 to F14 make the first case (a consult and a video call
from the field). F09 needs its 'similar names' rule researched and cited before
it is built.

## Runs

- F00 passed 2026-12-25 on the OnePlus (A) and the emulator Tremulator_B_API_36
  (B), Scarab main a33ad2b, `PHONE_A=3C15B1003EJ00000 PHONE_B=emulator-5554
  tool/device_tests/run_pair.sh`: both phones set up an account, opened Messages
  with no second sign-in and read an empty conversation list (OK, 1 test, each).
  Seen failing first on 2026-12-17 (both phones at `open-messaging`, before the
  Messages tab existed). The readers ran: server rows and gallery, each with a
  known positive that was found and removed, on both devices; Scarab's
  notifications read with a known positive on the emulator. On the OnePlus the
  notification reader's known positive is not run (it is a person's phone), so
  that reader stays unproven there until F04 makes Scarab post a notification.
