# Does a consult's stage belong in its chat?

SPEC.md Open item 1. Grey, 2026-12-19: "I just dont' know if keeping track
of it in the chat is helpful, again, its not standard, but it doesn't make
it wrong." Settled already: the consult is an order, and its stage
(Ordered, Following, Signed off) lives on the order.

Gathered 2026-12-20. Pages were read in full; quotes are verbatim.

## What systems that carry consult conversations do

| System | Where the talk lives | Where the stage shows | Who changes it, and where |
|---|---|---|---|
| VA CPRS Consult/Request Tracking (user manual v3.0, Aug 2024) | "Add Comment" on the consult itself: "append a comment to a consult order when important information about the consult needs to be added ... before the consult is ready to be closed out." "Any user." | On the consult (Pending, Active, Scheduled, Complete; "Performing the Receive action on a consult changes its status from Pending to Active.") | The consulting service, on the consult record, the same screen as the comments |
| Alberta Netcare eReferral eConsult (quick reference, Mar 2026) | The eConsult's Activity panel ("Request Information (from Referrer)", "Respond to Receiver") | On the eConsult and in worklists (Waiting for Response, Action Required, Completed) | The specialist, from the eConsult's "Workflow Bar: Used to change the referral status and to provide a response" |
| MSF Telemedicine case management (MSF Canada RFP, Jan 2024) | "Case commenting": comments and replies inside the case | Case list shows "status"; specialists "accept or refuse a case" | Specialist accepts; the referrer closes: "Users should be prompted to close a case if no further follow-up is needed. Closure of a case must include a final questionnaire" |
| Pulsara (knowledge base, consult requests in mobile) | The patient channel | Inside the channel: the Requests section; "If the request was acknowledged, you will see a green checkmark"; "tap on the chevron to expand the records" for the consult history | Acknowledgement only. "The consult feature should be used alongside your facility's current consult process." |
| Epic at BIDMC ED (new provider manual) | "each consult will generate a Secure Chat conversation with the ordering provider and the consultant ... This is where a lot of the back-and-forth communication about the consult occurs." | "the appropriate icon in the Consults column" of the ED board | Unknown: whether the chat itself shows the stage was not found in any public Epic page |
| GitHub issues (non-health; docs.github.com "Closing an issue") | The issue's comment thread | The issue's status (Open, or Done / Not planned / Duplicate), shown with the thread | "Anyone can close an issue they opened", plus people with triage rights |

Each system in this table that has a consult record and a conversation
together (VA, Alberta, MSF, Pulsara, GitHub) shows the state beside the
conversation. Epic's chat is unknown. None of them keeps a second copy of
the state in the conversation: the conversation sits on the record.

Pulsara is the closest to Tremulator's first use (field to command
centre). It shows only that the request was received and acknowledged, not
whether the team is still following.

## What the papers say (PubMed, 2026-12-20)

- Takamatsu and Honda 2023 (PMID 36960090): after infectious diseases
  signed off, 59 of 367 patients (16.1%) had a treatment-related event in
  the same stay, and 55 of 351 (15.7%) had a recommendation not followed.
  "patients may require continued attention after signing off."
  Whether a team has signed off matters to the primary team.
- Mortin 2025, CONNECT (PMID 39544275): a consult pathway with "immediate
  communication between services" and "closed loop communication" went
  with more loop-recorder placements before discharge (3 to 51). Before
  and after, one centre; not a test of showing the stage.
- Wong 2020 (PMID 32073388) and Kristiansen 2024 (PMID
  39717666): patients asked for "timely updates of their referral
  statuses" and "information and predictability about the status". These
  are patients, not clinicians.
- No study was found that tests showing a consult's stage in a chat. The
  searches: consult* in title with sign-off (3 results), eConsult with
  status or workflow and messaging (8), secure messaging with consults in
  hospitals (6), closed-loop consult communication (3). All abstracts read.

## Recommendation

Show the stage in the consult chat as one line under the consult label,
read from the order. The consulting team changes it there (Following,
Signed off), and that writes the order; the order stays the only record.
No other consult features go into the chat.

Why: every consult system above that holds the conversation lets the
person who is talking see the state, and the two that let it change
(VA, Alberta) put the button on the same screen as the talk. Sign-off has
measured consequences (16.1% events after it), so the asker needs to see
it where they are talking. One line keeps the chat a chat.

How to judge it in use: ask the asking clinicians whether they ever had
to leave the chat to learn if the consultant was still following, and
whether the line was ever wrong against the order. If nobody looks at it,
remove it.

Sources:
- https://www.va.gov/vdl/documents/Clinical/CPRS-Consult_Request_Tracking/consum.pdf
- https://albertanetcare.ca/learningcentre/documents/eReferral/eReferral-QR-ManageTriageeConsults.pdf
- https://www.doctorswithoutborders.ca/wp-content/uploads/2024/01/1-MSF-Canada-Telemedicine-RFP.pdf
- https://knowledge.pulsara.com/en/consult-requests-in-mobile
- https://www.pulsara.com/knowledge-base/how-do-i-request-an-ems-consult
- https://sites.google.com/a/bidmcem.com/newprovider/dashboard/consults
- https://docs.github.com/en/issues/tracking-your-work-with-issues/administering-issues/closing-an-issue
