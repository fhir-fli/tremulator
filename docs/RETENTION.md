# How long messages live

Evidence for SPEC.md open item 8, gathered 2026-12-16. Already settled:
messages are not part of the record and are thrown away on a schedule each
deployment sets (D8); deleting destroys their keys (D8 addendum).

## Recommendation

Default 30 days, which each group can change (D8). Design rules, not
measured effects:
- The clock starts when the message reaches that phone, not when it was
  sent. A phone that was off for a week still shows its messages.
- A message is never deleted before its reader has opened it.
- Photos attached to a consult are in the chart and are not affected
  (PHOTOS-AND-DATA.md).

No standard sets a number. The published hospital settings run from 72
hours to 30 days. 30 days is the longer end; field consults can run over
days, and the field team writes notes daily (D8). Shorter means less on a
phone that is seized unlocked (threat model A4), where Tremulator protects
nothing. A group working where seizure is likely should shorten it.

## Guidance (no number in any of them)

- ICRC, Handbook on Data Protection in Humanitarian Action, 2nd edition
  (2020), section 11.6, quoted in D8: delete chats "at regular intervals,
  once the necessary data have been extracted."
- NHS England tips, reproduced verbatim in Sherwood Forest Hospitals'
  Instant Messaging Guidance v2, January 2026 (see LOCK-SCREEN.md):
  "transfer any clinical decisions communicated via mobile messaging as
  soon as possible and delete the original messaging notes", and
  conversations "may be subject to freedom of information (FOI) requests
  or subject access requests (SARs)."

## What hospitals running Epic Secure Chat chose

- Grady Health System, Atlanta (Chandra et al., J Med Syst
  2023;47(1):56, PMID 37129751, full text PMC10152424, read verbatim):
  "After much deliberation with legal and risk management, the decision
  was made to forgo this inclusion and purse [sic] the messages every 72 h
  from the system." Not for "critical information about a patient",
  "urgent or critical results", or peer review.
- Houston Methodist, Epic Secure Chat FAQs (2020,
  https://it.houstonmethodist.org/wp-content/uploads/2020/04/Secure-Chat-FAQs_final.pdf,
  read verbatim): "Messages are automatically deleted 30 days after
  they're sent." "Secure Chat messages are not considered part of the
  legal medical record." "These messages are subject to discovery in legal
  proceedings."
- Methodist Health System (Dallas), 14 days, and Northwestern Medicine, 30
  days: from a search summary only; the documents were not read.

## Searched, nothing found

PubMed, 2026-12-16: secure messaging, secure text, secure chat or instant
messaging with retention, purge, deleted, medical record or legal record,
and clinician, physician or hospital: 25 papers. Only Chandra 2023 gives a
retention period. None measures harm from a shorter or longer one.

## Not settled here

How long the server holds a message no phone has collected yet. D8 says
the server keeps nothing once a message is collected; the limit for an
uncollected one is not written in DECISIONS.md.
