# Where a photo's review status and permitted use are stored

Status: PROPOSED 2026-12-26, revision 2 after fresh review. Not built. Asked by the Miami screens session, so that Scarab
notes and Tremulator's camera use one photo record (R4B Media; PHOTO-CONSENT-STORAGE.md).

The rulings (PHOTO-CONSENT-STORAGE.md item 2; OE rulings of 2026-12-24) give each photo two
things to record: review status (co-sign pending; declined, under review; closed,
appropriate; closed, concern upheld) and permitted use (care and legal only; quarantined;
opened by the patient for teaching or research).

## Searched

- FHIR R4B Task page (hl7.org/fhir/R4B/task.html, read 2026-12-26): "A Task is a workflow
  step such as cancelling an order, fulfilling an order, signing an order".
- FHIR R4B Provenance page: it "tracks information about the activity that created,
  revised, deleted, or signed a version of a resource".
- The 17 published standalone R4 Provenance and Task examples (5 Provenance, 12 Task) (fhir_generator/fhir_r4/examples-json).
  provenance-example-sig signs a DocumentReference: activity v3-DocumentCompletion AU
  "authenticated", agent type contractsignertypecodes VERF, signature type
  1.2.840.10065.1.12.1.5 "Verification Signature". No Task example is a co-sign.
- R4B task-code: "approve" is to move "the focus resource from 'draft' to 'active'". A care
  photo is valid when taken (OE ruling: the co-sign is a second layer, not authorship), so
  "approve" does not fit.
- Every FHIR package on disk (~/.fhir/packages) for "cosign"/"co-sign": only v2 table 0912
  (participation codes). No guide models a co-sign request.
- FHIR R4B security labels page: data "may be tagged with confidentiality, sensitivity, and
  integrity"; "Data would not typically be tagged with Refrain, or Obligations."
- HL7 terminology 7.5.0, v3-ActCode: PRS "patient requested information sensitivity"
  (the patient "requests that collection, access, use, or disclosure be restricted");
  v3-Confidentiality R "restricted".
- IHE PCF 1.1.0 volume 1: patient-specific parameters "may be used to permit or deny";
  data tagging with sensitivity and confidentiality codes "is not defined in PCF".
- HL7 Data Segmentation for Privacy (DS4P) 1.0.0, hl7.org/fhir/uv/security-label-ds4p, read
  2026-12-26 (conceptual structure, detailed specification, inline labels, use cases):
  "a patient may request that the Covered Entity custodian restrict access/use/disclosure
  of their PHI, and the Covered Entity may agree to this request by labeling with a
  Confidentiality Code R (restricted)". V applies "in ad hoc situations such as when
  patient information is under legal hold or when there are patient safety concerns (e.g.,
  a patient is currently being stalked or at risk of abuse by a guardian)". Its
  sec-label-basis extension names the policy behind a label with a policy code, not a
  reference to a Consent.

- R4B bindings (hl7.fhir.r4b.core): Provenance.activity is extensible to
  provenance-activity-type (v3-DocumentCompletion LA, some v3-ActCode and v3-DataOperation
  codes, all of v3-ParticipationType); Provenance.agent.type to provenance-participant-type;
  Signature.type to ASTM E1762. The validator (4.3.0) warns that provenance-example-sig's
  AU and VERF are outside these. ASTM E1762 1.2.840.10065.1.12.1.6 "Validation Signature":
  "a signature validating a health information document for inclusion in the patient
  record", its example a resident's entry signed by the attending; .5 "Verification" has
  a countersigned verbal order. A co-sign of a trainee's photo is the .6 case.
- v3-ActReason: TRAIN sits under HOPERAT with HLEGAL and RECORDMGT, so permitting HOPERAT
  permits teaching. No code exists for publication.
- IHE PCF volume 1 implicit policies: Policy-basic-normal permits "Treatment use, but does
  not authorize other access", which blocks legal, billing and audit; Policy-all-normal
  permits teaching. Neither is "care and legal only".

## Proposal (revision 2)

The rulings set three levels of use (PHOTO-CONSENT-STORAGE item 2; OE rulings): care and
legal only; restricted by the patient's objection (care and legal kept, all secondary use
blocked: the same set, recorded as the patient's wish); quarantined (decline plus
objection: records, privacy and legal access, and audited emergency access only).

Use, on the Media:
1. **Every photo taken without the patient's consent:** meta.security v3-PurposeOfUse TREAT
   (R4B: data may be tagged with "collection context using compartment or purposeOfUse")
   and v3-ActCode NOREUSE ("no reuse beyond purpose of use"). R4B says data "would not
   typically" carry refrain codes; we do, because no PCF default policy is "care and legal
   only" and teaching sits under operations. Legal, billing, audit and patient access are
   not reuse beyond care; the server's access rules allow them by purpose.
2. **Patient objects (restricted):** a PCF Consent, provision.type deny, provision.data the
   Media, with nested permit provisions for TREAT, HLEGAL, RECORDMGT, HPAYMT and PATRQT. On
   the Media: meta.security PRS and v3-Confidentiality R (DS4P), each with
   sec-label-related-artifact pointing at that Consent.
3. **Quarantined:** the deny Consent's nested permits narrow to HLEGAL and RECORDMGT, plus
   ETREAT for audited emergency access (BTG on the request, per R4B security labels).
   Labels as 2.
4. **Legal hold, or photo of suspected abuse by a guardian:** v3-Confidentiality V (DS4P's
   two examples), no PRS, with sec-label-basis naming the policy. Proxy access to abuse
   photos is blocked whether or not anyone objects; a guardian's objection does not
   restrict the photo (rulings).
5. **Sensitive image:** v3-Confidentiality R and the content's sensitivity code (SEX, SDV,
   VIO), sec-label-classifier the clinician. Each label carries its own basis, so lifting a
   quarantine removes only the labels whose related artifact is that Consent.
6. **Lifting:** the Consent becomes inactive; a Provenance on it records who, when and the
   reason (R4B Consent has no status reason).
7. **Opened for teaching or research:** a PCF permit Consent with provision.purpose TRAIN or
   HRESCH (publication has no code: ours, text) and provision.data the Media. Given by the
   patient once able; for a minor, parental permission plus the child's agreement, asked
   again at adulthood (lift ruling 8). NOREUSE stays; the Consent is the exception.

Review, around the Media:
8. **Co-sign request:** a Task. focus the Media; for the patient; owner the attending;
   requester the photographer; restriction.period the due time; code ours ("Co-sign
   clinical photo"). Status requested, then in-progress when opened.
9. **Co-signed:** a Provenance: target the Media; activity v3-ParticipationType VRF; agent
   type provenance-participant-type verifier, who the attending; signature type
   1.2.840.10065.1.12.1.6. The Task completes with businessStatus "co-signed" and output
   pointing at it.
10. **Declined on substance:** the Task completes with businessStatus "declined" and the
    reason in Task.output. Not rejected: R4B rejected means "decided not to execute it prior
    to performing any action".
11. **Misrouted ("not my patient"):** the Task is rejected with statusReason "misrouted"; the
    reviewer's new Task to the right attending is basedOn it. The right attending's co-sign
    ends a decline the same way.
12. **Covering attending, escalation to the chief:** Task.owner changes; history keeps each
    owner. **Supervisor unavailable:** the records lead cancels the Task with businessStatus
    "not co-signed, supervisor unavailable"; never a co-sign.
13. **Attending reverses a decline:** a new Provenance (as 9) with signature type
    1.2.840.10065.1.12.1.15 "Addendum"; the decline stays in the record.
14. **Review of a decline:** a Task partOf the co-sign Task; owner the reviewer; businessStatus
    "under review", then "closed, appropriate" or "closed, concern upheld". A second approver
    or the privacy officer each sign it with their own Provenance (Task.owner holds one).
    Its findings (lift ruling 10's fields) are Task.output entries; their exact shape is the
    next piece of work.
15. **Shown on screen:** review status is read from these Tasks; nothing about it is stored on
    the Media.

## Open before building

- Validate every resource with the HL7 validator at 4.3.0, against provenance-example-sig
  and PCF's ex-consent-basic-reject and ex-consent-intermediate-data (PCF 1.1.0 declares
  FHIR 4.0.1; check it validates on R4B).
- The shape of the review's findings (lift ruling 10), and deletion after review.
- A note's link to a Media labelled R or V shows no inline image; the note says an image
  exists.
