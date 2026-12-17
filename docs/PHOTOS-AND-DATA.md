# Photos and patient data in a consult: chart or chat?

Evidence for SPEC.md open item 4, gathered 2026-12-16. Question: when a field
clinician sends a photo, video or other patient data to a consultant, where
does it live?

## Recommendation

Photos and videos are in the first version, because the first use case is
advice about a patient. They are taken inside the EHR and saved straight to
the patient's chart, linked to the consult order and the visit. They never
go to the phone's photo gallery. The chat message carries a link to the
chart item, not a copy, and the consultant opens it from the chart, which
syncs (D5). The same holds for any other patient data (vitals, results,
notes): it is already in the chart, so the message points to it. When the
chat is thrown away (D8) the photo stays in the record.

Files that are not about a patient (a protocol PDF, a roster): no guidance
found either way and no use case named yet, so not in the first version.

Dependencies: Scarab does not take photos yet (decided 2026-12-10, not
built), and the consultant's chart must have synced before the link opens.

## Standards (read from hl7.fhir.r4b.core#4.3.0, StructureDefinitions)

- Media: "A photo, video, or audio recording acquired or used in
  healthcare." It has `basedOn` ("A procedure that is fulfilled in whole or
  in part by the creation of this media"), `subject` and `encounter`. So a
  consult photo is a Media with basedOn = the consult ServiceRequest.
- Communication.payload.content[x] is string, Attachment or Reference
  (to any Resource). A message can point to the Media rather than carry it.
- Communication.basedOn: "An order, proposal or plan fulfilled in whole or
  in part by this Communication", e.g. a ServiceRequest.

## Guidance

- NHS Scotland, Clinical (Patient) Photography & Video Procedures, approved
  March 2024, adopted by seven health boards (Ayrshire and Arran, Fife,
  Greater Glasgow and Clyde, Highland, Lanarkshire, Lothian, Tayside).
  Read verbatim from the PDF
  (https://rightdecisions.scot.nhs.uk/media/0xhgeywn/patient-photography-video-procedures-1156-v1.pdf):
  - Section 4: "All clinical recordings of patients form part of the
    healthcare record and must be documented and stored according to policy."
  - Section 5: "The use of non-approved personal cameras, media cards,
    mobile phones, or other similar devices to make recordings is not
    permitted."
  - Section 5.2: "Apps should require users to be registered, patient
    details to be recorded, consent to be obtained and recordings to be
    captured and stored off the device in a secure network storage area.
    All other methods present a high risk to breaches of patient
    confidentiality and data protection."
  - Section 10.1.1: "Once safely uploaded, images should be deleted from the
    camera memory card".
- Manchester University NHS Foundation Trust, The Management of Digital
  Clinical Photography & Video Recordings, IMG_01 v1.0, ratified 23/08/2022.
  Read verbatim from the PDF
  (https://mft.nhs.uk/app/uploads/2023/01/MFT-Policy_The-Management-of-Digital-Clinical-Photography-Video-Recordings-V1-23_08_2022.pdf):
  - Section 9.1: "All recordings which illustrate a patient's condition or
    an aspect of their treatment, form a part of that patient's medical
    record".
  - BYOD section: "It is vital that patient data is never stored in a
    standard photo gallery or any other app that does not have secure
    secondary authentication processes."
  - Risks listed: "Images of any kind taken directly on a phone are usually
    available within the phone's gallery and very often mixed with
    non-clinical images"; "Images in a phone's memory or app, may be set up
    to automatically 'back up' to cloud storage."
- NHS England, Using mobile messaging
  (https://transform.england.nhs.uk/information-governance/guidance/use-mobile-messaging-software-health-and-care-settings).
  Not read verbatim: the host did not resolve on 2026-12-16, as it returned
  nothing on 2026-09-21. The search summary quotes it as: "transfer any
  clinical decisions communicated via mobile messaging as soon as possible
  and delete the original messaging notes."
- American Telemedicine Association, Practice Guidelines for
  Teledermatology (2016). Not read: the University of Michigan copy returned
  403. Unknown what it says on storage.

## Studies (PubMed abstracts, read 2026-12-16)

What happens without an in-chart tool:
- Janagond 2021, PMID 34430459, 118 Indian dermatologists: 72.9% used a
  personal smartphone; 86.3% shared images in professional WhatsApp groups;
  consent recorded by 14.4%.
- Veith 2023, PMID 35749215, 71 US plastic surgery trainees: 99% use their
  personal phone; 65% use HIPAA-compliant storage; 49% aware of guidelines.
- Kameda-Smith 2018, PMID 29277596, 76 Canadian neurosurgery residents: 89%
  photograph patients' imaging and 75% exchange it by text message.

With a capture app tied to the EHR (Mayo Clinic, PhotoExam):
- Wyatt 2017, PMID 28497467: 22,784 photos of 6,417 patients by 606 users
  in 8 months.
- Wyatt 2020, PMID 32052389, 712 providers: 65% used it often for
  documentation, 22% often to send photos to a specialist for advice.
- Castillo 2019, PMID 31747711, paediatric ED, 619 encounters: 54% for
  documentation, 6% teleconsultation; 9% re-photographed within 2 weeks to
  track change.
- Cambron 2019, PMID 31793894, 362 videos: consent documented in 31.8%;
  bystanders captured in 29.6%. Recording in the chart does not by itself
  fix consent.

Caveat: all of this is hospital and clinic practice in high-income
settings. Nothing found on field-to-command-center work.
