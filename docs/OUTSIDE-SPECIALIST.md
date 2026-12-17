# How an outside specialist gets the app and joins

Evidence for SPEC.md open item 9, gathered 2026-12-16, checked by a fresh
reviewer the same day. Already settled: one published app, installed, on
every platform (D10, D12); messaging lives inside the EHR app (SPEC.md);
enrollers sign new people into the roster, one or two signatures as the
group chooses, every addition visible to the whole group (D7).

## Recommendation

1. **Getting the app.** The specialist installs the EHR app (Scarab first)
   from the app store, or on a computer, where command center consultants
   usually work (SPEC.md). Same app as everyone else.
2. **Joining.** An enroller invites them. Before signing, the enroller
   checks who they are and records their licence: number, issuing body,
   specialty. The addition is visible to the whole group (D7). Whether a
   licence from another country lets them advise on a patient here is the
   group's legal question, not something the app decides.
3. **What they can open.** The chart of a patient when, and only when,
   they are in a conversation tied to that patient, or a consult for that
   patient is addressed to them or to a team they are on (so the on-duty
   consultant can decide before accepting). That covers a second
   consultant added to a group and a direct chat started from a chart.
   They keep those patients. Any other chart only through the same logged
   emergency access everyone has (a reason, up to 72 hours), not routine
   access to every patient (Grey, 2026-12-16: "I dont' think we have to
   give them full access to everyone"). Every opening is logged, as in
   Scarab's access design.
4. **What they can write.** A consult note on those patients, which is
   how the advice reaches the chart (D8). Not orders: the field team
   orders. A design rule, not sourced.
5. **Access does not end with the consult** (Grey, 2026-12-16: "What if
   they sign the note, and then need to go back and edit. what if they
   are keeping tabs on the patient or something. I don't think we have
   to take it away."). It lasts until an enroller removes them from the
   roster (D7). This replaces an earlier unsourced rule that ended access
   when the signed note completed the consult.
6. **Photos.** Because everyone in a patient's conversation can open that
   chart, the photo link works for them, and the encrypted photo copy in
   PHOTOS-AND-DATA.md is not needed.

Build questions, not yet checked: the consultant's app must sync only
those patients' charts (D5 describes sync, not partial sync), and Scarab's
roles need an "outside consultant" role with these limits.

## Sources

- HIPAA, 45 CFR 164.506(c)(2), eCFR requested as of 2026-12-01: "A
  covered entity may disclose protected health information for treatment
  activities of a health care provider." 164.502(b)(2): "Minimum necessary
  does not apply. This requirement does not apply to: (i) Disclosures to
  or requests by a health care provider for treatment". The HIPAA Privacy
  Rule change of 19 November 2026 (91 FR 74848, FR Doc 2026-23429,
  effective 19 January 2027), read from its amendment text, changes
  164.502(a) and adds 164.506(c)(6); it leaves both quoted passages as
  they are. US law; other countries differ.
- CMS Conditions of Participation, 42 CFR 482.22(a)(3), eCFR: a hospital
  may rely on "the credentialing and privileging decisions made by the
  distant-site hospital" for telemedicine physicians if, among other
  things, the physician "holds a license issued or recognized by the
  State in which the hospital whose patients are receiving the
  telemedicine services is located." US hospitals only; shows remote
  consultants are credentialed before they practise.
- American Telemedicine Association, Practice Guidelines for
  Teledermatology (2016), Administrative Guidelines, section III,
  "Licensing and Credentialing", read verbatim: "A provider shall ensure
  that he/she is duly licensed and credentialed in a jurisdiction in
  which the patient is physically located." "The practice of medicine
  shall be defined as occurring where the patient is located at the time
  of the physician-patient encounter."
- WHO, Classification and Minimum Standards for Emergency Medical Teams
  (2021), professional licensing standards 26 and 28, as cited in Scarab
  ACCESS-ROLES.md: every team member holds a current licence for the
  tasks assigned, and the team leader knows each person's scope of
  practice. Not read first-hand here; whether it covers remote
  specialists is unknown.
- Wootton and Bonnardot, "Experience of Supporting Telemedicine Networks
  With the Collegium System: First 6 Years", Front Public Health 2019,
  PMID 31497587, PMC6712066, read: "All networks which stated the fact in
  their prospectus were using volunteer specialists"; "network
  Coordinators whose job is to supervise the case flow, and when
  necessary to select suitable Specialists". No vetting of specialists
  described.
- Scarab ACCESS-ROLES.md (branch access-roles): roles limit what a person
  can open; every chart opening is logged; anyone signed in may open one
  chart outside their role in an emergency, with a reason, for up to 72
  hours. Outside specialists have it too (Grey, 2026-12-16).

Searched for a humanitarian or cross-border rule on verifying a volunteer
specialist's licence: the Collegium paper (none described), the ATA
guideline (US state licensure only), the WHO EMT citation (team members,
not read first-hand). Unknown whether one exists.
