# FOR OPENEVIDENCE: 1 open

Paste the question below into OpenEvidence as it stands. Delete it once answered and keep
the ruling in a separate record.
Questions must stand alone: they name no file, section, commit or earlier conversation.

---

## 1. A clinical photo whose supervising attending never answers the co-sign request

**Context.** We are building secure clinician messaging inside an electronic health record,
used in US hospitals and in low-resource settings (Uganda, Honduras) and possibly the UK.
A clinician can photograph a patient (wounds, rashes, injuries) straight into the chart; the
photo never goes to the phone's gallery. When the photographer is not the attending, the
responsible attending is named and asked to co-sign the photo within a time the organisation
sets (our example: 24 hours). The attending can co-sign or decline with a reason.

Already settled for a decline: the photo is never deleted and no deletion timer runs. It is
kept for the record-retention period, restricted to care and legal use, and sent to review by
a clinical or records lead who is neither the photographer nor the attending. A decline plus
the patient's objection quarantines it (records, privacy and legal access only).

**What we found.**
- CMS (S&C-09-10, 2009, interpretive guidance for 42 CFR 482.24(c)(1)): when State law or
  hospital policy requires countersignature of entries by residents or non-physicians, "the
  medical staff rules and regulations must address counter-signature requirements and
  processes", and "failure to disapprove an entry within a specific time period is not
  acceptable as authentication."
- 42 CFR 482.24(c)(2) (2024 text): orders must be authenticated promptly "by the ordering
  practitioner or by another practitioner who is responsible for the care of the patient",
  if State law, hospital policy and medical staff bylaws allow.
- Hospital delinquent-record policies escalate rather than close: Seattle Children's
  (2015) marks most notes delinquent at 7 days and suspension-eligible at 10 to 22 days,
  with notices to the provider, then division chief and Chief Medical Officer. Vanderbilt
  GME: documentation not complete in 14 days is delinquent and escalated through clinical
  leadership. Residency policies we read escalate unsigned items at 21 days.
- PubMed: no paper on unanswered co-signature of clinical photos. Two papers touch
  countersignature timeliness (Metheny 2014, PMID 24949137; Mekhjian 2002, PMID 12223505);
  neither addresses escalation design.

**Our proposal (please correct).**
1. Silence never counts as a co-sign, and never deletes the photo or changes its use.
2. At the due time the attending gets a reminder in their to-do list.
3. If the attending is off duty or unavailable, the item can be moved to the covering or
   current attending of record; the move and who made it are logged.
4. At the organisation's delinquent-record threshold (set per organisation, as bylaws set
   it), the item escalates to the department or division chief, then to whoever the bylaws
   name for delinquent records.
5. If the attending has left the organisation and no one responsible can be found, the item
   goes to the same records-lead review a decline gets.
6. Discharge does not close the item.

**Questions.**
a. Is the proposal right? Which steps are required, recommended, or only our inference?
b. While the co-sign is pending, should the photo be visible to the care team as usual, or
   restricted until co-signed?
c. Should an unanswered co-sign past the delinquent threshold be treated like a decline
   (restricted to care and legal use, sent for review), or stay an ordinary delinquent item?
d. Does the answer differ in the UK, Uganda or Honduras, where countersignature may not be
   required by law? If no rule requires a co-sign, should the organisation be able to turn
   the step off?
e. Any published thresholds for how fast a supervising clinician should countersign
   clinical photographs or similar entries?
