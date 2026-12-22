# Where the photo consent answer is stored

The camera's review screen asks "Did the patient agree to the photo?" with Yes or Could not
ask, when the organisation turns the question on (messages-v7, accepted by Grey 2026-12-21).
This file records where that answer goes in the record, and why. Status: DECIDED, Grey
2026-12-21, on this recommendation: "I think so? I don't have all of the background evience
you have". He agreed on the evidence summarised here, not his own review of it; reopen if
new evidence turns up.

## What was searched (2026-12-21)

- Every FHIR package on this machine (140 directories under ~/.fhir/packages; 129 once the
  VSAC and PHIN VADS value-set packages are left out), for consent near photo or image. The
  search found Patient.photo (known positive). It missed our own Bumblebee Consent profile
  (fhir.fhir-fli.bumblebee, StructureDefinition-bumblebee-consent), whose description says
  "permission is required separately for ... a photograph" and whose category is "Which act
  this covers"; it says "permission", not "consent". It defines no code for the act and, as
  our own work, carries no authority, but it is a precedent in the same family.
- IHE Privacy Consent on FHIR (PCF) 1.1.0 (profiles.ihe.net/ITI/PCF; read 2026-12-21): the
  published profiles of Consent for this privacy pattern (consentBasic, consentIntermediate,
  consentAdvanced), and their examples ex-consent-intermediate-data,
  ex-consent-basic-treat-infant and ex-consent-basic-reject. Missed in the first draft;
  found by the fresh review.
- FHIR R4B and R5 Consent pages (hl7.org/fhir/R4B/consent.html, R5/consent.html), the R4B
  Consent StructureDefinition and value sets, and the 12 published R4 Consent examples
  (hl7.fhir.r4.examples 4.0.1).
- FHIR chat archive threads "Where to best place clinical photos?", "Teledermatology", and
  "photo, image, & Media": no mention of consent, permission, privacy or agreement.
- DICOM PS3.3 C.7.2.3 (Clinical Trial Study module): the only consent attributes, (0012,0083)
  Consent for Clinical Trial Use Sequence and (0012,0085) Consent for Distribution Flag, are
  about research or release, not taking a clinical photo.
- IHE Encounter-Based Imaging Workflow: no consent provision found in search results (the
  supplement itself was not read).
- NYU Langone photography policy (reissued 2025-03-01; read): for clinical photography
  "Patient Consent is generally not required, but may be obtained"; "Upload, if required, the
  signed Consent form to the electronic medical record (i.e., Epic)". It defines consent as
  "the written documentation" of agreement. An Epic Haiku/Canto guide says to note consent in
  the clinical note; that guide could not be opened to check (blocked).
- HIMSS-SIIM whitepaper (PMC9156602): lists "Consent to share (yes/no)" as object-level
  metadata (consent to disclose, not to take). It says the Joint Commission expects informed
  consent when images are "used for purposes other than the indemnification, diagnosis or
  treatment of the patient", "Non-clinical photographs require patient consent for
  acquisition and use", and HIPAA's Final Rule does not require consent for clinical release,
  though some states require authorization.

No standard, guide or system found stores a per-photo consent answer as structured data.
The nearest published pattern is IHE PCF's intermediate Consent, which permits under a
policy and lists the exact records it covers (provision.data, meaning instance).

## Why Consent fits

FHIR R4B Consent, Scope and Usage: the four uses are "all of which are written or verbal
agreements by a healthcare consumer [grantor] or a personal representative, made to an
authorized entity". The first is "Privacy Consent Directive: Agreement to collect, access,
use or disclose (share) information." R4B says "at this time, only the privacy use case is
modeled".

## Proposal: IHE PCF consentIntermediate, one Consent per save

When the answer is Yes, save one Consent with the photos, in the same save, conforming to
IHE PCF 1.1.0 consentIntermediate (pattern: ex-consent-intermediate-data):

| Element | Value | Source |
|---|---|---|
| status | active | consent-state-codes (required) |
| scope | consentscope#patient-privacy | PCF fixed pattern |
| category | LOINC 59284-0 | as every PCF example |
| patient | the chat's patient | PCF 1..1 |
| dateTime | when saved | PCF 1..1 |
| performer | the Patient, or a RelatedPerson when a parent or guardian agreed | PCF 1..* |
| organization | the organisation | PCF 1..* |
| sourceAttachment | title "Verbal agreement, recorded in Scarab by" the clinician | PCF source[x] 1..1; there is no signed form |
| policy.uri | the organisation's photography policy | PCF 1..1; also meets ppc-1 |
| provision.type | permit | PCF 1..1 (R4B base says "Not permitted in root rule"; PCF requires it; R5 moves it to Consent.decision) |
| provision.purpose | v3-ActReason TREAT | as the PCF examples; clinical use only |
| provision.data | meaning instance, reference to each Media saved | PCF intermediate |

No provision.action: PCF forbids it (0..0): "The purpose is sufficient."

The R4B search parameter `data` (Consent.provision.data.reference) finds the consent for a
given photo, so no link is needed on the Media itself (R4B Media has no element for one).

When the answer is Could not ask, no Consent is saved; the Media's note says "Patient could
not be asked about the photo." Neither R4B Consent (no "not done" status; R5 adds not-done)
nor PCF has a way to record that consent was not asked.

Before building: diff the generated Consent against PCF's ex-consent-intermediate-data and
ex-consent-basic-treat-infant (guardian), and validate against the PCF profile.

## Not decided

- The camera asks only Yes or Could not ask, so it cannot say who agreed. PCF needs a
  performer; a parent or guardian is a RelatedPerson. Whether the screen asks "Who agreed?"
  is a screen question for Grey.
- Each organisation that turns the question on must give its photography policy's address
  (policy.uri is required).
- Who may see photos with no consent recorded (HIMSS-SIIM: vendors should be able to apply
  security "based on the permission granted by the patient for a specific medical
  photography imaging study").
