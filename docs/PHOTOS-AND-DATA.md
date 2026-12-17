# Photos and patient data in a consult: chart or chat?

Evidence for SPEC.md open item 4, gathered 2026-12-16. Question: when a field
clinician sends a photo, video or other patient data to a consultant, where
does it live?

## Recommendation

Photos and videos are in the first version, because the first use case is
advice about a patient. They are taken inside the EHR and saved straight to
the patient's chart, attached to the consult order as supporting
information, and linked to the visit. They never go to the phone's photo
gallery. A consultant who can open the chart gets a link, not a copy, and
opens it from the chart, which syncs (D5). A consultant outside the group
who has no chart gets an encrypted copy with the consult, which is thrown
away with the chat (D8); the chart copy is the record. Whether outside
consultants see the chart at all is open item 9, so this part waits on it.
The same holds for any other patient data (vitals, results, notes): it is
already in the chart, so the message points to it.

Calls are not recorded (NHS Scotland section 10.1.4); the consultant
documents the call in a note, as D8 already says. "Video" here means a
short clip taken like a photo.

Files that are not about a patient (a protocol PDF, a roster): no guidance
found either way and no use case named yet, so not in the first version.

Dependencies: Scarab does not take photos yet (decided 2026-12-10, not
built), and the consultant's chart must have synced before the link opens.

## Standards (read from hl7.fhir.r4b.core#4.3.0, StructureDefinitions)

- Media: "A photo, video, or audio recording acquired or used in
  healthcare." It has `subject` and `encounter`. Its `basedOn` ("A
  procedure that is fulfilled in whole or in part by the creation of this
  media") does not fit: the photo supports the consult, it does not fulfil
  it.
- ServiceRequest.supportingInfo (Reference to any Resource): "Additional
  clinical information about the patient or specimen that may influence the
  services or their interpretations. This information includes diagnosis,
  clinical findings and other observations." So the consult order points to
  the Media here.
- R5 has no Media resource; DocumentReference took over photos and video.
  Scarab is on fhir_r4, which is R4B, so Media applies now.
- Communication.payload.content[x] is string, Attachment or Reference
  (to any Resource). A message can point to the Media rather than carry it.
- Communication.basedOn: "An order, proposal or plan fulfilled in whole or
  in part by this Communication", e.g. a ServiceRequest.

## Guidance

- Clinical (Patient) Photography & Video Procedures, approved March 2024
  (the Glasgow copy's cover says 13 May 2024), adopted by seven NHS
  Scotland health boards (Ayrshire and Arran, Fife,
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
  Not read verbatim. The transform.england.nhs.uk site was retired in
  2026 (DNS does not resolve, checked 2026-12-16); its content moved to
  digital.nhs.uk, which returns 403 to automated requests. Only a person
  with a browser can read it. The search summary quotes it as: "transfer any
  clinical decisions communicated via mobile messaging as soon as possible
  and delete the original messaging notes."
- American Telemedicine Association, Practice Guidelines for
  Teledermatology (2016 revision of the 2007 guidelines; chair Karen
  McKoy). Read verbatim from the PDF
  (https://www.americantelemed.org/wp-content/themes/ata-custom/download.php?id=1559):
  - "Images, transmitted text and teledermatologist response shall become
    part of a secure, retrievable medical record."
  - "In store-and-forward encounters, electronic, faxed, mailed or e-mailed
    notes shall become part of the patient's medical record, including any
    teledermatologist annotations."
  - Mobile Device Use: "Applications (apps) shall allow for images and
    medical information to be uploaded in a secure, HIPAA compliant and
    encrypted protocol ... and downloadable to an electronic patient
    record."
  - "Providers should have the capability to remotely disable or delete
    stored information on their mobile device if lost or stolen."
  - "Recording of live-interactive encounters is optional, unless it is
    required in particular settings." "A written record of the consult
    shall be kept at least at one site (referring provider or consultant)."

## Studies (PubMed abstracts, read 2026-12-16)

What happens without an in-chart tool:
- Janagond 2021, PMID 34430459, 119 Indian dermatologists: 72.9% (86 of 118)
  used a personal smartphone; 86.3% (101 of 117) shared images in professional WhatsApp groups;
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
- Wyatt 2020, PMID 32396127, patient survey: 16% (10 of 62) said the
  photos were used to get a specialist's advice.
- Castillo 2019, PMID 31747711, paediatric ED, 619 encounters: 54% for
  documentation, 6% teleconsultation; 9% re-photographed within 2 weeks to
  track change.
- Cambron 2019, PMID 31793894, 362 videos: consent documented in 31.8%;
  bystanders captured in 29.6%; store-and-forward telemedicine
  documented in 0.5% (2 of 362). Recording in the chart does not by itself
  fix consent.

Caveat: in-chart capture is used mostly to document; sending to a
specialist is the minority use (22%, 16%, 6%, 0.5% above). The evidence
says where clinical photos belong, not that chart storage speeds consults.

Personal phones: the Scotland policy (section 5) bans non-approved personal
phones, and its approved app "cannot be used on personal devices at this
point in time" (Appendix 2). Our app holds photos only in its own encrypted
store and the chart, never the gallery, and wipes on lost-phone removal;
whether a group lets staff use personal phones is that group's policy, like
the Joint Commission position in D8.

Caveat: all of this is hospital and clinic practice in high-income
settings. Nothing found on field-to-command-center work.
