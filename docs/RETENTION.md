# How long messages live

Evidence for SPEC.md open item 8, gathered 2026-12-16, checked by a fresh
reviewer the same day. Already settled: messages are not part of the record
and are thrown away on a schedule each deployment sets (D8); deleting
destroys their keys (D8 addendum).

## Recommendation

Default 14 days from sending, which each group can change (D8). The same
limit applies everywhere: on phones, read or unread, and on the server for
a message no phone has collected yet. A phone that stays off longer misses
those messages; the sender's own copy, and the chart, are unaffected.

No standard sets a number, and nothing found measures harm from a shorter
or longer one. Four published settings: 72 hours, 10 days, 14 days, 30
days. 14 days is the middle. Shorter means less on a phone that is seized
unlocked (threat model A4), where Tremulator protects nothing; a group
working where seizure is likely can shorten it.

What survives the limit: the chart. The consult order, the photos in it
(PHOTOS-AND-DATA.md) and the notes. An outside consultant's encrypted copy
of a photo is a chat message and goes with the chat.

Build note, not yet checked in code: commits are deleted by the purge sweep
(GATE2-PLAN.md) and phones keep no past key epochs (DECISIONS.md,
max_past_epochs 0). Commits must not be swept sooner than the messages that
depend on them, or a phone returning within 14 days cannot read what is
waiting for it.

## Guidance (no number in any of them)

- ICRC, Handbook on Data Protection in Humanitarian Action, 2nd edition
  (2020), section 11.6, as quoted in D8: delete chats "at regular
  intervals, once the necessary data have been extracted."
- NHS England tips, as reproduced in Sherwood Forest Hospitals' Instant
  Messaging Guidance v2, January 2026 (see LOCK-SCREEN.md); the original is
  not on disk. "transfer any clinical decisions communicated via mobile
  messaging as soon as possible and delete the original messaging notes",
  and conversations "may be subject to freedom of information (FOI)
  requests or subject access requests (SARs)." The trust dates the NHS
  England guidance 2022; D8 calls it 2018. Not resolved.

## Published settings, read verbatim

- Grady Health System, Atlanta (Chandra et al., J Med Syst
  2023;47(1):56, PMID 37129751, PMC10152424): "After much deliberation
  with legal and risk management, the decision was made to forgo this
  inclusion and purse [sic] the messages every 72 h from the system." The
  same paper lists when not to use secure chat: "critical information
  about a patient", "urgent or critical results", peer review.
- Chandawarkar et al., Plast Surg (Oakv) 2021, PMID 34024075,
  PMC8143941, listing requirements it attributes to UK NHS guidelines for
  clinical photography apps: "All messages are automatically deleted after
  10 days." The NHS source itself was not read.
- Nichols et al., J Gen Intern Med 2022, PMID 35902846, PMC9333068, a US
  hospital's EHR-integrated secure messaging: "Messages sent in the
  platform are deleted after 14 days and are not part of the legal medical
  record".
- Houston Methodist, Epic Secure Chat FAQs (2020,
  https://it.houstonmethodist.org/wp-content/uploads/2020/04/Secure-Chat-FAQs_final.pdf):
  "Messages are automatically deleted 30 days after they're sent." "Secure
  Chat messages are not considered part of the legal medical record."
  "These messages are subject to discovery in legal proceedings."
- From a search summary only, not read: Methodist Health System (Dallas)
  14 days; Northwestern Medicine 30 days.

## Searches

- PubMed abstracts, 2026-12-16 (secure messaging/text/chat or instant
  messaging, with retention/purge/deleted/medical or legal record, and
  clinician/physician/hospital): 25 papers, none giving a retention period.
  It did not return Chandra. Chandra's abstract has no retention period;
  the 72 h is in the full text. An abstract search is not evidence of
  absence here.
- PubMed Central full text, 2026-12-16: ("secure chat" OR "secure texting"
  OR "secure text messaging" OR "secure messaging app") AND (purse OR
  purged OR purge OR "deleted after" OR "automatically deleted" OR
  "retention period"): 7 papers, all 7 read. It returns Chandra (known
  positive). Periods found: Chandra 72 h, Chandawarkar 10 days, Nichols 14
  days; a fourth (PMC13728043) says only "deleted after a set amount of
  time". None measures harm from the period chosen.
