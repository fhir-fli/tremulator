# Where the photo consent answer is stored

The camera's review screen asks "Did the patient agree to the photo?" with Yes or Could not
ask, when the organisation turns the question on (messages-v7, accepted by Grey 2026-12-21).
This file records where that answer goes in the record, and why. Status: proposal, for Grey.

## What was searched (2026-12-21)

- Every FHIR package on this machine (140, under ~/.fhir/packages; VSAC and PHIN VADS value
  sets left out), for consent near photo or image: no profile, extension or code ties
  consent to a photo. The same search found Patient.photo (known positive), so it works.
- FHIR R4B and R5 Consent pages (hl7.org/fhir/R4B/consent.html, R5/consent.html, read
  2026-12-21), the R4B Consent StructureDefinition and value sets, and the published R4
  Consent examples (hl7.fhir.r4.examples 4.0.1).
- FHIR chat archive threads "Where to best place clinical photos?", "Teledermatology", and
  "photo, image, & Media": no mention of consent.
- DICOM PS3.3 C.7.2.3 (Clinical Trial Study module): the only consent attributes, (0012,0083)
  Consent for Clinical Trial Use Sequence and (0012,0085) Consent for Distribution Flag, are
  about research or release, not taking a clinical photo.
- IHE Encounter-Based Imaging Workflow: no consent provision found in search results (the
  supplement itself was not read).
- Epic Haiku/Canto guides and NYU Langone's photography policy: consent is noted in the
  clinical note (Haiku/Canto guide) or a signed form is scanned to Epic's Media tab (NYU).
  No structured consent field found.
- HIMSS-SIIM whitepaper (PMC9156602): lists "Consent to share (yes/no)" as object-level
  metadata for a clinical photo. It says the Joint Commission expects informed consent when
  images are "used for purposes other than the indemnification, diagnosis or treatment of
  the patient", and that HIPAA's Final Rule does not require consent for clinical release,
  though some states require authorization.

No standard, guide or system found stores a per-photo consent answer as structured data.
The nearest standard is the FHIR Consent resource.

## Why Consent fits

FHIR R4B Consent, Scope and Usage: the four uses are "all of which are written or verbal
agreements by a healthcare consumer ... made to an authorized entity". The first is "Privacy
Consent Directive: Agreement to collect, access, use or disclose (share) information." A
photo taken for the chart is information collected. R4B says "at this time, only the privacy
use case is modeled", so the privacy scope is also the best-defined one.

## Proposal

When the answer is Yes, save one Consent with the photos, in the same save:

| Element | Value | Source |
|---|---|---|
| status | active | consent-state-codes (required) |
| scope | consentscope#patient-privacy | consent-scope (extensible) |
| category | LOINC 59284-0 Patient Consent | consent-category (extensible); as consent-example-basic |
| patient | the chat's patient | ppc-2: privacy scope needs a patient |
| dateTime | when saved | |
| performer | the Patient | "Who is agreeing" |
| organization | the organisation | custodian |
| policy.uri | the organisation's photography policy | ppc-1: policy or policyRule |
| provision.type | permit | consent-provision-type (required) |
| provision.action | consentaction#collect, consentaction#use | consent-action (example) |
| provision.data | meaning instance, reference to each Media saved | consent-data-meaning (required) |

The R4B search parameter `data` (Consent.provision.data.reference) finds the consent for a
given photo, so no link is needed on the Media itself (R4B Media has no element for one).

When the answer is Could not ask, no Consent is saved; the Media's note says "Patient could
not be asked about the photo." R4B Consent has no status for "not done" (R5 adds not-done).

Before building: diff the generated Consent against consent-example-basic and
consent-example-notThis (provision.data) in hl7.fhir.r4.examples.

## Not decided

- Who may see photos with no consent recorded (HIMSS-SIIM: "vendors should be prepared to
  enact granular security measures based on the permission granted by the patient").
- The policy URI each organisation gives.
