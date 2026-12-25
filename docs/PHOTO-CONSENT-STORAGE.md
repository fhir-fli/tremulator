# Where the photo consent answer is stored

The camera's review screen asks about consent when the organisation turns the question on
(messages-v7, accepted by Grey 2026-12-21, asks "Did the patient agree to the photo?" Yes or
Could not ask; "Who agreed" below proposes replacing that). This file records where the
answer goes in the record, and why. Status of the storage (one PCF Consent per save, none
when no one agreed): DECIDED, Grey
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

When someone agreed, save one Consent with the photos, in the same save, conforming to
IHE PCF 1.1.0 consentIntermediate (pattern: ex-consent-intermediate-data):

| Element | Value | Source |
|---|---|---|
| status | active | consent-state-codes (required) |
| scope | consentscope#patient-privacy | PCF fixed pattern |
| category | LOINC 59284-0 | as every PCF example |
| patient | the chat's patient | PCF 1..1 |
| dateTime | when saved | PCF 1..1 |
| performer | the Patient and/or a RelatedPerson with legal authority (see Who agreed) | PCF 1..* |
| organization | the organisation | PCF 1..* |
| source[x] | spoken: sourceAttachment titled "Spoken agreement, recorded in Scarab by" the clinician; signed form: sourceAttachment titled "Signed form, to be scanned" until the scan exists, then sourceReference to its DocumentReference | PCF source[x] 1..1 |
| policy.uri | the organisation's photography policy | PCF 1..1; also meets ppc-1 |
| provision.type | permit | PCF 1..1 (R4B base says "Not permitted in root rule"; PCF requires it; R5 moves it to Consent.decision) |
| provision.purpose | v3-ActReason TREAT | as the PCF examples; clinical use only |
| provision.data | meaning instance, reference to each Media saved | PCF intermediate |

No provision.action: PCF forbids it (0..0): "The purpose is sufficient."

The R4B search parameter `data` (Consent.provision.data.reference) finds the consent for a
given photo, so no link is needed on the Media itself (R4B Media has no element for one).

When no one could agree, no Consent is saved; the Media's note records the reason and who
approved (see Who agreed). Neither R4B Consent (no "not done" status; R5 adds not-done) nor
PCF has a way to record that consent was not asked.

Before building: diff the generated Consent against PCF's ex-consent-intermediate-data and
ex-consent-basic-treat-infant, and validate against the PCF profile. That example puts the
mother in as a Patient resource; we use RelatedPerson (base R4B allows either), so that one
element will differ on purpose.

## Who agreed (evidence, 2026-12-22; proposal for Grey)

IHE PCF requires Consent.performer (1..*). Its consentBasic description says the performer
"would indicate the Patient resource if the patient was presented, a RelatedPerson for parent
or guardian", but its own example ex-consent-basic-treat-infant puts the mother in as a
Patient resource ("Patient/ex-mother"), so PCF is not consistent on this. Base R4B allows
Patient or RelatedPerson. The camera's review screen asks only "Did the patient agree to the
photo?" Yes / Could not ask, so it cannot say who agreed, how, or why no one did.

Sources (fresh review 2026-12-22 checked each quote against the saved text):

- GMC, Making and using visual and audio recordings of patients, "Recordings made as part of
  a patient's care": adults who lack capacity: "you must get consent from someone who has
  legal authority to make the decision on the patient's behalf"; "Where no individual has
  legal authority ... or where treatment must be provided immediately, recordings may still
  be made where they form an integral part of an investigation or treatment". Children under
  16 with capacity may consent, encouraged "to involve their parents"; otherwise "consent from
  a person with parental responsibility". "You should record the key elements of the
  discussion in the patient's medical record."
- NHS Lothian Clinical Photography Procedures (2023), 6.1: verbal consent is acceptable; "how,
  when and by who consent was obtained should be documented" (who obtained it). 6.1.1: minors,
  "those with parental responsibility"; Welfare Guardian or Power of Attorney "must consent";
  anaesthetised, unconscious or confused patients: "informed of the recording and consent is
  obtained retrospectively. If a patient does not subsequently consent, then the recording
  must be quarantined"; no legal proxy: "the views of the client, the clinical team and next
  of kin must be taken into account". Exceptions need consultant authority (6.1.2).
- WA Country Health Service Clinical Image Photography and Videography Policy (last review
  December 2018, next due December 2020), 2.7: "patient (or guardian)"; verbal consent "noted
  in the patient health record"; a "Consultant or Senior Clinician may authorise" capture
  without consent for emergency care, a court order, or suspected non-accidental injury, the
  image used "for clinical assessment and treatment purposes only", "with reason(s) for
  unauthorised capture documented".
- USF Health policy (2024): the signed form is scanned in "or there must be documentation as
  to why the patient consent was not required"; for a minor, verify the parent or legal
  guardian signing.
- NYU Langone photography policy (2025): for clinical photos by staff "Patient Consent is
  generally not required"; where taken, consent is that of "the patient's or the patient's
  authorized representative", defined as "the written documentation".
- Castillo et al., Appl Clin Inform 2019, PMID 31747711 (Mayo PhotoExam app, pediatric ED):
  the app's consent step is an attestation; consent was documented in the EHR in 226 of 619
  encounters (37%). Documentation should include "the mechanism (i.e., written, verbal) of
  consent, the person providing consent (e.g., patient, parent, caregiver)"; "One option is
  to include prompts within the application which ask the user whether consent was obtained in
  written or verbal form and from whom it was obtained."
- Others who agree in the sources: caregivers (Castillo; PMID 35537986 "Consent was obtained
  from caregivers and permission from patients"); an adult child for an elderly mother (PCF
  example narrative).
- PubMed (2026-12-22): 31 abstracts from a query on clinical photograph consent documentation (read; some off topic, e.g. 41845874 laser for scarring), and 86 from the
  reviewer's query on photograph or image capture, consent, and apps (keyword-scanned, not each
  read); none describes an app recording who agreed. Both topic queries missed
  31747711 (found by its title words), so whether such an app exists is unknown.
- TigerConnect training PDFs (3): no mention of consent, agreement, permission or
  authorisation.

FHIR coding: Consent.performer may reference Patient or RelatedPerson.
RelatedPerson.relationship is bound (preferred) to relatedperson-relationshiptype (v2-0131
plus v3-RoleCode _PersonalRelationshipRoleType): MTH, FTH, PRN are in it; v3-RoleCode GUARD
and HPOWATT sit under RESPRSN, outside it, which a preferred binding allows.

Proposal: superseded by the OpenEvidence review below.

## OpenEvidence review (2026-12-22) and the revised plan

OpenEvidence reviewed the whole plan (answer kept verbatim, with its 29 references, in
OE-RULING-PHOTO-CONSENT-2026-12-22.md). Citations checked 2026-12-22:
- DeMartino et al., NEJM 2017, PMID 28402767 (full text, PMC5527273): "Of the 51
  jurisdictions, 41 have a provision allowing for appointment of a default surrogate";
  "Four states are silent". Matches.
- Wyatt et al., JMIR 2020, PMID 32396127 (abstract): "52% (33/63) of patients preferred to
  provide consent verbally, and 21% (13/63) of them did not think a specific consent process
  was necessary." Matches.
- Not checked (full text blocked to automated fetch): AAP clinical report (Christian 2015,
  PMID 25917988) "many states permit photographing suspected abusive injuries without
  parental consent"; American College of Surgeons 2019 abuse guidelines; Kim 2023 (PMID
  37530784) 78.4% prefer written consent; ACP/FSMB 2013 (PMID 23579867) "formal written
  consent". Their abstracts do not contain these claims.

Revised plan (OE's corrections applied). ACCEPTED by Grey 2026-12-22 ("yes"):

1. The organisation's consent question is on by default (OE ruling 1: not a federal legal
   requirement for care-only photos, but professionally recommended).
2. "Who agreed?"
   - The patient.
   - A legal decision-maker for the patient, chosen from a list set per jurisdiction: in most
     US states this includes default surrogates in the state's order (spouse, adult child,
     parent; DeMartino), not only document-holders. Family without legal authority: views
     only, not consent.
   - A minor: "minor alone" (minor-consent service, emancipated), "minor's assent plus parent
     consent", or "parent only", replacing a fixed 12-to-17 rule (AAP adolescent
     confidentiality 2024).
   - Asked and declined: the photo is not saved; care is unaffected.
   - No one could agree, with a reason:
     - The patient cannot agree now and no legal decision-maker is available: selectable
       only then. Later the patient or decision-maker is told and offered the chance to
       object (OE ruling 2: notify plus opportunity to object, not "ask for consent"). An
       objection restricts the photo: care and legal access stay, all secondary use is
       blocked. Restrict or delete is set per jurisdiction. The ask-later task has an owner,
       fires when capacity returns or before discharge, and closes as agreed, objected,
       died, discharged unasked, or capacity never regained.
       Where it shows: a separate to-do list in Scarab, not in Messages (Grey 2026-12-23:
       "ok, separate list"). Epic puts items awaiting signature in In Basket's Cosign
       folders, apart from Secure Chat (University of Massachusetts and TriHealth In Basket
       guides); Microsoft Teams and Slack put reminders in an Activity list apart from chats;
       GitHub puts review requests in a notifications inbox cleared as Done. The same list
       holds the attending's co-sign below.
     - Suspected abuse or neglect of a child, or of an adult who cannot decide where the
       surrogate is suspected: no consent prompt later; record whether and when the guardian
       was informed (timing by the treating and child protection teams); seek the child's
       assent when developmentally possible; a guardian's objection does not restrict the
       photo. Each organisation's counsel signs off on this reason.
     - Other, typed.
   - The responsible attending is named (themself if the photographer is the attending) and
     co-signs within a set time. No hard stop before the photo (OE ruling 5).
     The attending may decline, with a reason. A decline never deletes the photo and no
     deletion timer runs: the photo is kept for the record-retention period, restricted to
     care and legal use, and sent to review by a clinical or records lead who is neither
     the photographer nor the attending (OE ruling 2026-12-24,
     docs/OE-RULING-PHOTO-DECLINE-2026-12-24.md). A decline plus the patient's objection
     quarantines it. Retention is a per-country setting; blank means hold, never delete.
     If the attending never answers: silence is never a co-sign and never changes the
     photo's use; the photo stays visible, labelled "co-sign pending"; reminders before and
     at the due time; move to the covering attending; escalate to the chief at the
     delinquent threshold, within 30 days of discharge; the records lead may close it as
     "not co-signed, supervisor unavailable" but never co-signs (DECIDED, Grey 2026-12-24:
     docs/OE-RULING-PHOTO-COSIGN-UNANSWERED-2026-12-24.md).
     Every photo taken when no one could agree is "care and legal use only" from the moment
     it is taken, co-signed or not: a co-sign attests supervision, not consent. Care and
     legal use includes patient access, incident and safeguarding review, mandatory
     reporting, and billing or audit; the treating team keeps sight of it on referral and
     transfer. The photo keeps two fields: review status (co-sign pending; declined, under
     review; closed, appropriate; closed, concern upheld) and permitted use. A reviewer may
     close a decline as appropriate (with the privacy officer where a trigger applied;
     always with the privacy officer for a child; two people for a sensitive image, whose
     thumbnail is hidden), but never changes permitted use. Only the patient, once able to
     decide, opens teaching or research use, with consent for each use. Only the patient
     withdrawing the objection, a court or a formal legal decision ends a quarantine; a
     quarantined photo leaves a visible note that an image exists, the written findings, and
     audited emergency access. A decline from the wrong supervisor is rerouted by the
     reviewer, kept and marked "misrouted". A photo taken after a capable patient refused is
     an incident. Reviews are acknowledged within 1 working day and decided within 7 (a
     default, not law); a named outside reviewer where staff are too few. Photos are kept
     because they are part of the clinical record; patients may ask for erasure through
     records (DECIDED, Grey 2026-12-24: docs/OE-RULING-PHOTO-LIFT-RESTRICTION-2026-12-24.md).
3. "How?": spoken, or signed electronically on the device; a paper form is tracked as
   pending until scanned.
4. Also recorded or added (OE table of gaps): interpreter used and type (family should not
   interpret); a sensitive-image flag with explicit consent and a chaperone for breast,
   genital or rectal photos, no release to proxy portals by default; adolescents'
   confidential photos kept from proxy access; consent covers care only (teaching,
   publication and research need separate consent); a prompt to leave out faces,
   wristbands, tattoos and bystanders when not needed; a separate forensic pathway; proxy or
   partner access blocked for partner-violence and abuse photos; one consent may cover a
   series (serial wound photos); what happens when a child and parent disagree on
   withdrawal (open).

## Not decided

- Each organisation that turns the question on must give its photography policy's address
  (policy.uri is required).
- Who may see photos with no consent recorded (HIMSS-SIIM: vendors should be able to apply
  security "based on the permission granted by the patient for a specific medical
  photography imaging study").
