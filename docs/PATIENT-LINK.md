# Is a conversation tied to a patient?

Evidence for SPEC.md open item 6, gathered 2026-12-16, checked by a fresh
reviewer the same day. Already settled: a consult is an order (SPEC.md),
and photos go to the chart (PHOTOS-AND-DATA.md).

## Recommendation

A conversation is about one patient or about none. That is our rule, not
FHIR's (FHIR allows a Group as subject).

- A consult's conversation is always tied to its patient, the subject of
  the consult order.
- A plain chat started from a patient's chart is tied to that patient. A
  chat started anywhere else is tied to none, for coordination that is not
  about one patient. A patient can be attached later, as in Epic's Secure
  Chat ("Attach Patient"), and everyone sees it. A chat's patient is never
  changed: for the wrong patient, start a new chat. Grey, 2026-12-19:
  "You can't change a chat about a patient. If it's the wrong patient, then you have to create a new chat. Because otherwise you could multiple patients in a single chat, that's confusing and dangerous."
- A tied conversation shows the patient's name and a second identifier
  (date of birth or record number) at the top, and opens the chart in one
  tap. Nobody types identifiers into messages. Similar names are marked,
  as Epic does ("Similar patient names will now be bolded and
  italicized").
- The patient link travels inside the encrypted message, never in
  anything the server can read. The server sees who talked to whom and
  when (threat model A1), not which patient a message is about. It does
  hold the chart, including each consult order with its patient, its
  consultant and its status.
- A consultant outside the group, with no chart, sees the name and second
  identifier carried in the encrypted message. Whether they see more waits
  on open item 9.
- Notifications still carry no detail (decided 2026-12-16).

Known weak point: a team chat about several patients is untied, and that
is where people type identifiers in by hand (studies below). How group
chats work is open item 5.

## Standards

- FHIR R4B, read from hl7.fhir.r4b.core#4.3.0: Communication.subject is
  0..1, Patient or Group, "The patient or group that was the focus of this
  communication"; Communication.about is 0..*. ServiceRequest.subject is
  1..1 (Patient, Group, Location or Device).
- Joint Commission National Patient Safety Goal NPSG.01.01.01, quoted
  second-hand: J Med Biochem 2017 (PMC5471642), quoting the 2016 goals:
  "at least two patient identifiers should be used when collecting blood
  samples and other specimens for clinical testing, or when providing
  other treatments and procedures"; J Digit Imaging 2013 (PMID 23408010,
  PMC3782605), quoting the 2010 goals: "at least two patient identifiers
  be used when providing care, treatment, and services". Not read
  first-hand: the Joint Commission's page returned 403; the WHO 2007
  Patient Safety Solution 2 copies returned not-found, a timeout and 403;
  the Australian national standard returned 403 to the fetch tool.
- Houston Methodist IT, Epic Secure Chat update
  (https://it.houstonmethodist.org/secure-chat-communication-tool-epic-update-enhancements/,
  read 2026-12-16): "In the Attach Patient section, there are now buttons
  for your five most recently opened patient charts. Click a button to
  attach that patient chart to a Secure Chat conversation." "Similar
  patient names will now be bolded and italicized". Nothing on detaching
  or attaching several.

## Studies (PubMed abstracts, read 2026-12-16)

- Lou et al., JAMA Netw Open 2024, PMID 39630450: 3,239 inpatient
  clinicians at 14 hospitals. Higher daily secure messaging was associated
  with wrong-patient ordering errors (75th vs 25th percentile, OR 1.10,
  95% CI 1.01-1.20), for attendings (OR 1.20) and advanced practice
  practitioners (OR 1.18) only. The authors say this is not conclusive
  evidence that messaging causes the errors.
- Prochaska et al., JMIR Med Inform 2015, PMID 26611620, 131 internal
  medicine residents: 70.9% had received patient names, 81.7% initials and
  50.4% a medical record number by plain SMS.
- WhatsApp among 20 doctors at a South African district hospital, S Afr
  Med J 2021, PMID 33944729: 220 of 3,340 messages (6.6%) contained
  patient information, 109 (3.3%) of them not anonymised; identifiers were
  more likely in shared images (OR 5.1) and clinical-care messages (OR
  9.3).
- Biederman et al., J Healthc Qual 2024, PMID 37820056, 3,483 pages on a
  hospitalist service: "two patient identifiers" was one of five
  essential elements; pages with all five rose from 15.2% to 40% after
  the intervention.

None tests a chart-linked conversation against free text. PubMed only,
2026-12-16, no subject headings: secure messaging, texting, chat or
paging with patient identifiers or wrong-patient (24 papers), and secure
chat or messaging with patient context or linked to the patient (2, both
off topic). No known positive was found, so whether such a comparison
exists is unknown.
