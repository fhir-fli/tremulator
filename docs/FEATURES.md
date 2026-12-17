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
