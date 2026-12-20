# Does a consult's stage belong in its chat?

SPEC.md Open item 1. Grey, 2026-12-19: "I just dont' know if keeping track
of it in the chat is helpful, again, its not standard, but it doesn't make
it wrong." Settled already: the consult is an order, and its stage
(Ordered, Following, Signed off: Grey's words, 2026-12-17) lives on the
order. No source below uses the words Following or Signed off; those
stages are ours.

Gathered 2026-12-20; checked against the saved sources by a fresh
reviewer the same day, and corrected. Quotes are verbatim.

## What systems that carry consult conversations do

| System | Where the talk lives | Where the stage shows | Who changes it |
|---|---|---|---|
| VA CPRS Consult/Request Tracking (user manual v3.0, Aug 2024) | "Add Comment" on the consult: "append a comment to a consult order when important information about the consult needs to be added ... before the consult is ready to be closed out." "The Add Comment action can be performed by any user." | The consult's Detailed Display shows "Status:" at the top, and its activity log has RECEIVED and COMPLETED rows, and the manual's examples of the same log show ADDED COMMENT rows: stage changes and comments are entries in one log. Statuses: PENDING, ACTIVE, SCHEDULED, PARTIAL RESULTS, COMPLETE, DISCONTINUE, CANCELLED. | The consulting service: "Performing the Receive action on a consult changes its status from Pending to Active." |
| Alberta Netcare eReferral eConsult (quick reference, Mar 2026) | The eConsult's "Activity section in the Right Panel" | Worklists named by state: Waiting for Response, Action Required, Completed/Cancelled/Declined | The specialist, from the eConsult's "Workflow Bar: Used to change the referral status and to provide a response". The eConsult completes when the advice is sent. |
| MSF Telemedicine (MSF Canada request for proposals, Jan 2024; a specification, not a running system) | "Case commenting" inside the case | Only the case list is specified to show "status" | "Specialists must have the ability to accept or refuse a case"; the referrer closes it: "Users should be prompted to close a case if no further follow-up is needed." |
| Pulsara (knowledge base) | The patient channel | The channel's Requests section lists the consult and its history; whether it was acknowledged shows on a separate Team Alerts screen: "If the request was acknowledged, you will see a green checkmark" | Acknowledgement only. "The consult feature should be used alongside your facility's current consult process." |
| Epic at BIDMC ED (new provider manual) | "each consult will generate a Secure Chat conversation with the ordering provider and the consultant" | The ED board shows that a consult was placed: "You can ensure the consult has been placed if you see the appropriate icon in the Consults column." Whether the chat or the board shows its stage: unknown, no public Epic page found | Unknown |
| GitHub issues (non-health; docs.github.com "Closing an issue") | The issue's comment thread | The issue's status: "Closing an issue also sets its status to Done, Not planned, or Duplicate" | "Anyone can close an issue they opened", plus people with triage rights |

What they agree on: in VA, Alberta and GitHub the conversation sits on the
consult record, so whoever is reading the talk can see the state, and the
person responsible changes it on that same record. VA also writes each
change into the comment stream. MSF specifies status only in the case list.
Pulsara shows only whether the request was received and acknowledged.

Epic is the closest in shape to Tremulator: the order and the chat are
separate things, joined by the order creating the chat. What Epic's chat
shows of the consult's stage is unknown.

## What the papers say (PubMed, 2026-12-20)

- Popovici 2015 (PMID 25855753), observation at three Toronto hospitals
  of ED-to-medicine transfers: among the key issues, "lack of awareness of
  consultation status". It names a trade-off: "notification of patient
  status vs. reducing interruptions".
- Layng 2026 (PMID 42569272), Epic "ASAP Consult Tracker" in one academic
  ED, 34,663 consults: clinicians recorded consult milestones by hand;
  "The mean monthly utilization rate was 53.3%". A stage that depends on a
  person tapping it was recorded about half the time.
- Takamatsu and Honda 2023 (PMID 36960090), infectious diseases consults:
  59 of 367 patients (16.1%) had an event after sign-off in the same stay
  (26 antimicrobial adverse events, 13 hospital-acquired infections), and
  55 of 351 (15.7%) had a recommendation not followed. Conclusion:
  "patients may require continued attention after signing off". It does
  not test whether the primary team knew of the sign-off.
- Bonnardot 2015 (PMID 26636057), survey of MSF tele-expertise users: "the
  main concerns of the specialists were the lack of feedback about patient
  follow-up".
- Mortin 2025, CONNECT (PMID 39544275), one centre, before and after: a
  stroke-to-electrophysiology consult pathway with "closed loop
  communication" went with more loop recorders placed before discharge
  (3 to 51). Not a test of showing the stage.
- Patients, not clinicians: Wong 2020 (PMID 32073388) "timely updates of
  their referral statuses"; Kristiansen 2024 (PMID 39717666) "information
  and predictability about the status of the e-consultation".
- No study was found that tests showing a consult's stage inside a chat.
  Searches and counts: consult* in title with sign-off (3); eConsult with
  status or workflow and messaging (8); secure messaging with consults in
  hospitals (6); closed-loop consult communication (3); MSF tele-expertise
  or store-and-forward (9); "consult tracking", "consult status",
  "consultation status" or "consult tracker" (39); plus Zarrabi 2022
  (PMID 35793699, inpatient consult messaging workflow, no abstract in
  PubMed, full text not read). All abstracts read.

## Recommendation

Show the stage in the consult chat, read from the order, in two ways the
sources use: one line under the consult label with the current stage, and
a short event in the conversation when it changes ("Cardiology is
following", "Cardiology signed off"), as VA writes status changes into the
consult's comment log. The consulting team changes it from the chat, which
writes the order; the order stays the only record. No other consult
features go into the chat.

Grounds: not knowing a consult's status is an observed problem (Popovici
2015). Every source that holds the conversation on the consult lets the
reader see the state and lets the responsible person change it in the
same place (VA, Alberta, GitHub). Problems after sign-off are common
(Takamatsu 2023, 16.1%). That seeing the sign-off in the chat reduces
them is a hypothesis; no study tests it.

The risk: a stage set by hand goes unset about half the time (Layng 2026,
53.3%). A consult left at "Ordered" while the team is plainly following
would mislead. This is unmeasured for us.

How to judge it in use: ask askers whether they had to leave the chat to
find out if the consultant was still following; compare the chat's stage
with what actually happened on a sample of consults; if the stage is often
stale or nobody reads it, remove it.

Sources:
- https://www.va.gov/vdl/documents/Clinical/CPRS-Consult_Request_Tracking/consum.pdf
- https://albertanetcare.ca/learningcentre/documents/eReferral/eReferral-QR-ManageTriageeConsults.pdf
- https://www.doctorswithoutborders.ca/wp-content/uploads/2024/01/1-MSF-Canada-Telemedicine-RFP.pdf
- https://knowledge.pulsara.com/en/consult-requests-in-mobile
- https://www.pulsara.com/knowledge-base/how-do-i-request-an-ems-consult
- https://sites.google.com/a/bidmcem.com/newprovider/dashboard/consults
- https://docs.github.com/en/issues/tracking-your-work-with-issues/administering-issues/closing-an-issue
