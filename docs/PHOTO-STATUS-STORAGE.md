# Where a photo's review status and permitted use are stored

Status: PROPOSED 2026-12-26. Not built. Asked by the Miami screens session, so that Scarab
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
- The 23 published R4 Provenance and Task examples (fhir_generator/fhir_r4/examples-json).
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

## Proposal

1. **Co-sign request: a Task.** focus = the Media; for = the patient; owner = the attending;
   requester = the photographer; status requested, then accepted. Task.code is ours
   (text "Co-sign clinical photo"), since no published code fits.
2. **Co-signed: a Provenance**, as provenance-example-sig: target = the Media; activity
   v3-DocumentCompletion AU; agent type VERF, who = the attending; signature type
   1.2.840.10065.1.12.1.5. The Task becomes completed with output pointing at it.
3. **Declined:** the Task becomes rejected; statusReason holds the reason. No change to the
   Media.
4. **Under review:** a second Task, partOf the first; focus = the Media; owner = the
   reviewer. Its businessStatus carries the four review states (our codes: R4B leaves
   businessStatus unbound). Closing it completes it.
5. **Review status shown on screen** is read from these Tasks; nothing is stored on the
   Media for it.
6. **Care and legal only** is the default when no Consent permits more: nothing is added
   (OE ruling 2026-12-24: the block comes from the missing consent).
7. **Opened for teaching or research:** a PCF Consent, as the one in PHOTO-CONSENT-STORAGE,
   with provision.purpose v3-ActReason TRAIN or HRESCH and provision.data pointing at the
   Media. Only the patient, once able, gives it.
8. **Quarantined (patient's objection):** a PCF Consent with provision.type deny and
   provision.data pointing at the Media, and on the Media meta.security v3-ActCode PRS plus
   v3-Confidentiality R (DS4P: a patient's restriction request is labelled R), so any system
   that does not read Consents still restricts it. Where a court or legal decision holds
   it, or the photo documents suspected abuse by a guardian, V instead of R (DS4P's two
   examples for V).
   Lifting it (objection withdrawn, court, formal legal decision) inactivates that Consent
   and removes the two labels.
9. **Sensitive image** (thumbnail hidden, two reviewers): meta.security v3-Confidentiality R;
   which sensitivity code (SEX, SDV, VIO...) depends on the content, chosen by the clinician.

## Open before building

- Diff each resource against its published example: provenance-example-sig, PCF
  ex-consent-basic-reject (deny), ex-consent-intermediate-data.
- A note's link to a Media labelled R shows no inline image; the note shows that an image
  exists.
