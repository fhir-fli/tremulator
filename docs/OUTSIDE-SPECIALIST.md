# How an outside specialist gets the app and joins

Evidence for SPEC.md open item 9, gathered 2026-12-16. Already settled:
one published app, installed, on every platform (D10, D12); messaging
lives inside the EHR app (SPEC.md); enrollers sign new people into the
roster, one or two signatures as the group chooses, every addition
visible to the whole group (D7).

## Recommendation

1. **Getting the app.** The specialist installs the EHR app (Scarab first)
   from the app store, or on a computer, which is where command center
   consultants usually work (SPEC.md). Same app as everyone else.
2. **Joining.** An enroller invites them. Before signing, the enroller
   checks who they are and records their licence: number, issuing body,
   specialty. The addition is visible to the whole group (D7). Whether a
   licence from another country lets them advise on a patient here is the
   group's legal question, not something the app decides.
3. **What they see.** The chart of each patient whose consult they
   accepted, and nothing else. Every chart opening is logged, as in
   Scarab's access design. Outside that, the same emergency access rules
   as everyone (Scarab ACCESS-ROLES).
4. **Photos.** Because the outside specialist sees the consult patient's
   chart, the photo link works for them too. This replaces the encrypted
   photo copy in PHOTOS-AND-DATA.md, which was only for a consultant with
   no chart.

How long the chart stays open to them after the consult is done is not
settled by any source found; the recommendation is: while the consult is
open, and a new consult reopens it. A design rule, not sourced.

Build questions, not yet checked: the consultant's app must sync only
their consult patients' charts (D5 describes sync, not partial sync), and
Scarab's roles need an "outside consultant" role limited to those
patients.

## Sources

- HIPAA, 45 CFR 164.506(c)(2), read from eCFR 2026-12-01: "A covered
  entity may disclose protected health information for treatment
  activities of a health care provider." 164.502(b)(2): "Minimum necessary
  does not apply. This requirement does not apply to: (i) Disclosures to
  or requests by a health care provider for treatment". So sharing a
  consult patient's chart with the consultant is permitted treatment
  disclosure (US law; other countries differ).
- CMS Conditions of Participation, 42 CFR 482.22(a)(3), read from eCFR:
  a hospital may rely on "the credentialing and privileging decisions made
  by the distant-site hospital" for telemedicine physicians if, among
  other things, the physician "holds a license issued or recognized by the
  State in which the hospital whose patients are receiving the
  telemedicine services is located." US hospitals only; shows that remote
  consultants are credentialed before they practise.
- American Telemedicine Association, Practice Guidelines for
  Teledermatology (2016), section III, read verbatim: "A provider shall
  ensure that he/she is duly licensed and credentialed in a jurisdiction
  in which the patient is physically located." "The practice of medicine
  shall be defined as occurring where the patient is located".
- Collegium Telemedicus networks (J Glob Health 2018, PMID 30574293,
  PMC6712066, read): "All networks which stated the fact in their
  prospectus were using volunteer specialists"; "network Coordinators
  whose job is to supervise the case flow, and when necessary to select
  suitable Specialists".
- Scarab ACCESS-ROLES.md (branch access-roles): roles limit what a person
  can open; every chart opening is logged; emergency access outside the
  role is possible and logged.

Not found: a humanitarian or cross-border standard for verifying a
volunteer specialist's licence. Searched: the Collegium paper (no vetting
described) and the ATA guideline (US state licensure only). Unknown
whether one exists.
