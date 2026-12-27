# Where a photo's review status and permitted use are stored

Status: PROPOSED 2026-12-26, revision 4 (items 16 to 19 added; seven fresh-review rounds, last clean). Waiting for Grey. Not built. Asked by the Miami screens session, so that Scarab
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
  record", its example a resident's entry signed by the attending; .5 "Verification
  Signature": "a signature verifying the information contained in a document", its example
  a countersigned verbal order. The photo is valid when taken (rulings), so the co-sign
  does not admit it to the record: .5, not .6. .15 "Addendum" needs "a new amended
  document"; a reversal changes nothing, so it does not fit either.
- v3-ActReason: TRAIN sits under HOPERAT with HLEGAL and RECORDMGT, so permitting HOPERAT
  permits teaching. No code exists for publication.
- IHE PCF volume 1 implicit policies: Policy-basic-normal permits "Treatment use, but does
  not authorize other access", which blocks legal, billing and audit; Policy-all-normal
  permits teaching. Neither is "care and legal only".

## Proposal (revision 3)

The rulings set three levels of use (PHOTO-CONSENT-STORAGE item 2; OE rulings): care and
legal only; restricted by the patient's objection (care and legal kept, all secondary use
blocked: the same set, recorded as the patient's wish); quarantined (decline plus
objection: records, privacy and legal access, and audited emergency access only).

Use, on the Media:
Every label below carries DS4P sec-label-basis (required once more than one policy is in
meta) and, where a Consent is behind it, sec-label-related-artifact: a RelatedArtifact of
type justification whose url is the Consent's full URL, as DS4P's example
Observation-example-extension-sec-label-related-artifact-consent (a Reference fails
validation: the extension takes RelatedArtifact only). Which policy code goes in
sec-label-basis is per country: the sketch's HIPAAConsentCD is US only.
1. **Every photo (with or without the patient's consent; consent covers care only):**
   meta.security v3-PurposeOfUse for each permitted purpose (R4B: data may be tagged with
   "collection context using compartment or purposeOfUse"): TREAT, HLEGAL, HPAYMT, PATRQT,
   PATSFTY (incident and safeguarding review), PUBHLTH (mandatory reporting), HCOMPL
   (audit) and RECORDMGT; plus v3-ActCode NOREUSE ("no reuse beyond purpose of use
   initially authorized"), so those purposes and no others. TRAIN, HRESCH and the rest of
   HOPERAT are left out. R4B says data "would not typically" carry refrain codes; we do,
   because no PCF default policy is "care and legal only" and teaching sits under
   operations. The list of purposes is ours, read from the rulings.
2. **Patient objects (restricted):** a PCF Consent, provision.type deny, provision.data the
   Media, with nested permit provisions for the same purposes as 1. On the Media:
   meta.security PRS and v3-Confidentiality R (DS4P).
3. **Quarantined:** a new version of the same deny Consent (one Consent, so the Media's
   related-artifact link stays right), its nested permits narrowed to HLEGAL, RECORDMGT,
   HCOMPL (privacy officer; ours, nearest code) and BTG (audited emergency access; not
   ETREAT, which also covers ERTREAT, emergency room treatment). The BTG permit names who
   may break the glass (actor role IRCP, a Group of ours), as PCF's
   ex-dissent-intermediate-break-glass does: a root deny with one nested BTG permit, under
   PCF's Policy-break-glass-only. The Media's purpose labels narrow to the same four plus
   NOREUSE, so a reader of the labels alone cannot allow treatment use; PRS and R stay.
4. **Legal hold, or photo of suspected abuse by a guardian:** v3-Confidentiality V (DS4P's
   two examples), no PRS. Proxy access to abuse photos is blocked whether or not anyone
   objects; a guardian's objection does not restrict the photo (rulings).
5. **Sensitive image:** v3-Confidentiality R and the content's sensitivity code (SEX, SDV,
   VIO), sec-label-classifier the clinician. Because each label has its own basis, lifting a
   quarantine removes only what that Consent justified. Two R codings are refused by the
   validator ("Duplicate Security Label"), so a photo that is both sensitive and restricted
   carries one R; lifting the objection removes the Consent link and keeps the R.
6. **Lifting:** a new version of the Consent, inactive; a Provenance records who, when and
   the reason (R4B Consent has no status reason), shaped as PCF's
   ex-provenance2-consent-basic-treat: agent type performer, entity role revision pointing
   at the previous version, occurredDateTime.
7. **Opened for teaching or research:** a PCF permit Consent with provision.purpose TRAIN or
   HRESCH, or our own system's code for publication (none exists; provision.purpose is a
   Coding, so it cannot be text), and provision.data the Media. Given by the
   patient once able; for a minor, parental permission plus the child's agreement, asked
   again at adulthood (lift ruling 8). NOREUSE stays; the Consent is the exception.

Review, around the Media:
8. **Co-sign request:** a Task. focus the Media; for the patient; owner the attending;
   requester the photographer; restriction.period the due time; code ours ("Co-sign
   clinical photo"). Status requested; received when the attending opens it; in-progress
   only once they act on it.
9. **Co-signed:** a Provenance: target the Media; activity v3-ParticipationType VRF; agent
   type provenance-participant-type verifier, who the attending; signature type
   1.2.840.10065.1.12.1.5. The Task completes with businessStatus "co-signed" and output
   pointing at it.
10. **Declined on substance:** the Task completes with businessStatus "declined" and the
    reason in Task.output. Not rejected: R4B rejected means "decided not to execute it prior
    to performing any action".
11. **Misrouted ("not my patient"):** the Task, still received, is rejected with statusReason
    "misrouted" (R4B: "prior to performing any action"). The reviewer sends a new Task to
    the right attending, with Task.input (our type "rerouted from") pointing at the old one
    (basedOn is for requests such as ServiceRequest). If the wrong supervisor raised a
    substantive concern, it is recorded in the rejected Task's output and a review Task
    (14) is opened as well (lift ruling 7). The right attending's co-sign ends a decline.
12. **Covering attending, escalation to the chief:** Task.owner changes; history keeps each
    owner. **Supervisor unavailable:** the records lead cancels the Task with businessStatus
    "not co-signed, supervisor unavailable"; never a co-sign.
13. **Attending reverses a decline:** a new co-sign Provenance (as 9) whose reason says it
    reverses the decline; the declined Task stays in the record.
14. **Review of a decline:** a Task, focus the Media, with Task.input (our type "declined
    co-sign under review") pointing at the declined Task, as in 11. Not partOf: R4B defines
    it as the "Task that this particular task is part of", and the review starts after the
    co-sign Task has completed and is not a step of it; owner the reviewer; businessStatus
    "under review", then "closed, appropriate" or "closed, concern upheld". A second approver
    or the privacy officer each sign it with their own Provenance (Task.owner holds one).
    Its findings are linked by Task.output (16).
15. **Shown on screen:** review status is read from these Tasks; nothing about it is stored on
    the Media.

Findings, corrections and deletion (added 2026-12-26):

16. **The review's findings:** a Questionnaire of ours ("Review of a declined photo
    co-sign") whose nine groups are lift ruling 10's fields, and the reviewer's
    QuestionnaireResponse, linked from the review Task (14) by Task.output. A form with
    answers is FHIR's QuestionnaireResponse; Katydid fills it.
    - Items are marked required where ruling 10 asks for them every time (image, why, every
      co-sign request, reviewer, the five checks, grounds, policy, country, appeal); R4B
      assumes items "not to be required" and "not to repeat" otherwise. The patient's
      position, the second approver and the follow-up are filled when they apply.
    - Every co-sign request repeats (misrouted ones included), each answer a Task, which
      already holds recipient, response, reason and time. Photographer and reviewer are
      PractitionerRole references, so the role comes with the person.
    - The outcome is entered once, as the form's decision.outcome (closed, appropriate; or
      closed, concern upheld). Both signers sign it. The system then closes the review Task
      with that status, after the last signature, so the Task (read by screens, 15) shows
      what was signed and nobody types it twice. The status before is the Task's "under
      review" version, which the signatures also cover.
    - decision.erase records a review deciding erasure (decline ruling 2: deletion "only as a
      documented outcome of review").
    - The image hash is a SHA-256 answer, because R4B Attachment.hash is SHA-1.
    - The review Task does not claim SDC's sdc-task profile (SDC 4.0.0, "how Task is used to
      ask for a Questionnaire to be completed"): its Task.code is bound required to
      complete-questionnaire or fulfill, and our Task's code says what is being reviewed.
17. **Signing and corrections (ruling 10: signed, time-stamped, append-only, corrections as
    addenda):**
    - Each signer gets a Provenance whose targets are the completed findings version and the
      review Task's version under review (the status before). The reviewer signs as author (ASTM E1762
      1.2.840.10065.1.12.1.1, "the primary or sole author"; agent type author). The privacy
      officer or second approver signs as coauthor (.2, "There can be multiple coauthors";
      agent type attester). They fill the second-approver answers while the form is still in
      progress; both sign the completed version that holds them. Where a trigger applies the
      review closes only after both have signed (lift ruling 3: reviewer plus privacy
      officer).
    - A correction is a new version with status amended (R4B: "changes or additions have
      been made to it afterwards"), signed as addendum (.15, "the signature on a new amended
      document"), whose Provenance points at the earlier version with entity role revision
      (.15: the original "shall be referenced via an attribute in the new document"), as
      item 6 does. QuestionnaireResponse has no element for this, so the Provenance carries
      it.
    - Past versions stay: R4B says "there is no way to update or delete past versions", and
      fhirant keeps them.
    - Why Provenance and not a signature inside the form: R4B's questionnaireresponse-signature
      extension and SDC's signatureRequired would sign the form alone. A Provenance can
      sign the form and the Task version together, and the co-sign (9), lifting (6) and
      wrong chart (18) use Provenance too.
    - Views and exports are logged as AuditEvents (ruling 10), through fhirant's audit log.
18. **Wrong patient (decline ruling 2: "moves to the right chart with an audit trail"; lift
    ruling 3: "An objection logged against the wrong patient can be corrected"):** every
    resource on the wrong chart is corrected, each making a new version: the Media's
    subject, the Tasks' for, the findings' subject, the Consents' patient. One Provenance
    marks all the past versions: activity UPDATE, agent the records lead as performer,
    signed .17 ("placed in the wrong chart") with .15, because .17 "shall have an addendum
    signature sub-type". R4B: "In the case that a past version of a resource needs to be
    explicitly documented as 'entered-in-error', use a Provenance resource pointing to the
    past version".
19. **Deletion (decline ruling 2: only as a documented outcome of review, an upheld legal
    request or court order, with a permanent entry of who deleted what, when and why):**
    - The permanent entry is an erasure Task of ours ("Erase clinical photo"), completed,
      signed by the records lead as its author (.1): who (owner), what (focus, and the
      image's SHA-256 as an input), when (executionPeriod), why (reasonCode, and the legal
      request or court order as an input), and, for a declined photo, the review's signed
      findings with decision.erase as an input (sketched: Task-erasure-a, on its own photo and
      patient, with its review Task, findings and both signatures). A photo with no review
      (consented or co-signed; lift ruling 12: patients may ask for erasure of any kept
      photo) has the patient's request and the written decision upholding it as inputs,
      reason PATRQT (sketched: Task-erasure-b). A request is never acted on bare: decline
      ruling 2 allows deletion only for "an upheld legal request or court order", and decline
      ruling 5 sends it to formal legal review in Uganda. Each photo's hash is its own. It is a clinical record, so the AuditEvent
      retention sweep does not touch it. Its outputs point at the AuditEvents.
    - The deletes themselves: an AuditEvent for each deleted resource, the Media and its
      image (Binary), on each store, shaped as IHE Basic Audit Log Patterns (BALP) 1.1.4
      IHE.BasicAudit.PatientDelete, with the records lead's purposeOfUse HLEGAL. These follow
      the deployment's audit retention (fhirant --audit-retention-days); the Task is what
      stays.
    - Not a Provenance on the photo: R4B defines Provenance.target as resources "generated or
      updated by the activity" and its signature as "A digital signature on the target", so
      a signed Provenance on the deleted photo would make the deleter its author. The
      Provenance signs the erasure Task instead.
    - An ordinary FHIR delete does not remove the image: R4B says "the delete interaction
      does not remove a resource's version history", but also "servers are free to
      completely delete the resource and it's history if policy or business rules make this
      the appropriate action to take". R4B has no operation for that. R6 ballot 3 has a
      draft Patient $purge ("removal of all current and historical versions"), for a whole
      patient's records, not one photo.
    - fhirant has a purge by type and age (purgeResourcesLastUpdatedBefore, used only for
      the AuditEvent retention sweep) but none for one resource, and restoring a backup
      puts back every resource it holds. **Work item for fhirant:** remove one Media, all
      its versions and its image file, on the main server, the cloud server and every
      phone's encrypted store, keeping the erasure Task and the findings; and keep an erased
      photo from coming back when an older backup is restored. Copies sent in a chat are
      already deleted with the chat's messages (10 days, or the group's setting).
    - At the end of record retention the photo goes with the rest of the record (decline
      ruling 6); retention is a per-country setting.

## Validated (2026-12-26)

HL7 validator 7.0.2, FHIR 4.3.0, no terminology server. Sketches in
docs/photo-status-examples, made by tool/make_photo_status_examples.py. Hand-written inputs:
Media-restricted.json, Provenance-cosign.json, and Consent-objection.json's data reference
and eight nested permits (the tool adds the PCF fields and version ids).

- With DS4P 1.0.0, the first 15 sketches give 0 errors: restricted Media (2) and quarantined
  Media (3); co-sign Provenance (9); Tasks for request (8), co-signed (9), declined (10),
  misrouted and rerouted (11), cancelled (12) and review (14); the objection Consent at
  version 1 (2), 2 quarantined (3) and 3 lifted (6); the teaching Consent (7); the lifting
  Provenance (6). Added with items 16 to 19, also 0 errors: the review Questionnaire and its
  findings, first and amended (16, 17); Provenances for author, coauthor and addendum
  signatures (17), the wrong chart (18, all 16 resource versions on the chart, recorded after the last of them), the closed
  review Task (17), and for each erasure path the Task and its signature, plus path A's
  review Task, findings and two signatures (19); 31 in all with DS4P. The findings were validated
  against the Questionnaire, which was first shown to flag an answer to an item it lacks
  ("LinkId 'bogus' not found in questionnaire") and a completed response missing a required
  group ("No response answer found for required item 'checks'").
- The four erasure AuditEvents (19, two per path) give 0 errors against BALP 1.1.4
  IHE.BasicAudit.PatientDelete; a copy without the patient entity gives 2 errors, so the
  profile is applied. Warnings are dom-6 and R4 4.0.1 value sets the R4B package lacks, and
  the custodian agent type, which BALP fixes and R4B's ParticipationRoleType does not hold. Every security label warns "not found in the value set SecurityLabels",
  including v3-Confidentiality R, which is in it; the validator says it could not find the
  definition of v3-ConfidentialityClassification. PCF's own HTEST label warns the same.
  Every sketch warns dom-6 (no narrative). Our own codes warn that their code system is
  unknown.
- Every HL7 code used (30) was checked against hl7.terminology.r4 7.5.0 on disk: all found;
  the ASTM signature codes (.1, .2, .5, .15, .17) against R4B's CodeSystem-signature-type;
  DICOM 110150 and restful-interaction delete are BALP's fixed values. The
  check was first shown to flag a made-up code.
- **PCF 1.1.0 on R4B:** the profiles make performer, organization and source[x] required
  (1..1), and policy.uri required inside any policy entry; policyRule is not forbidden. The
  first sketches missed performer, organization and source: 3 errors against
  IHE.PCF.consentIntermediate. We moved from policyRule to policy.uri because every PCF
  example uses policy.uri. The four Consents now give 0 errors against that profile;
  warnings are dom-6 and R4 4.0.1 value sets the R4B package lacks. PCF's own
  ex-consent-basic-reject and ex-consent-intermediate-data give one error each on R4B,
  their example.org policy URL, so PCF does load on R4B.
- The PCF fields follow PCF's examples (ex-consent-basic-reject, ex-consent-intermediate-data):
  performer the patient (or the person who agreed or objected for them), source a
  DocumentReference (for us, the note where the clinician recorded it). policy.uri is our
  own photo policy page: PCF's examples use an example.org page, Policy-basic-normal or
  Policy-break-glass-only, and none is "care and legal only". Intermediate allows one level
  of nested provision (provision.provision.provision max 0), which items 2 and 3 use.
- **Nested permits stay within the Media.** PCF's consentIntermediate profile page
  (profiles.ihe.net/ITI/PCF/1.1.0, read 2026-12-26): "restriction at the root .provision
  apply to the whole Consent; restrictions at the .provision.provision are exceptions to the
  base consent". So the root data (the Media) bounds every nested permit. The same page, on
  purpose: "If more than one label is specified, operations must have all the specified
  labels". So each permitted purpose gets its own nested permit, as the sketches do; one
  permit listing all eight would allow only a request carrying all eight.
- **Spec conflict:** R4B Consent.provision.type says "Not permitted in root rule, required
  in all nested rules" (hl7.fhir.r4b.core StructureDefinition-Consent.json); 13 of the 14
  base Consent examples on disk leave root type out. PCF makes root type 1..1 and every PCF
  example sets it. No invariant enforces the base sentence, so the validator is silent. We
  follow PCF, the profile we claim; items 2, 3 and 7 depend on a root deny or permit.
- Owner history (12): fhirant keeps every version. Its test "getResourceHistory contains
  both original and updated data" (fhirant_db test/unit/history_test.dart) passes on main
  4129c6e, 9 of 9.

## Open before building


- A note's link to a Media labelled R or V shows no inline image; the note says an image
  exists.
