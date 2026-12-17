# Is a conversation tied to a patient?

Evidence for SPEC.md open item 6, gathered 2026-12-16. Already settled: a
consult is an order (SPEC.md), and photos go to the chart
(PHOTOS-AND-DATA.md).

## Recommendation

A conversation is about one patient or about none, never several.

- A consult's conversation is always tied to its patient: the consult
  order has exactly one (FHIR ServiceRequest.subject, 1..1).
- A plain chat started from a patient's chart is tied to that patient. A
  chat started anywhere else is tied to none, for coordination that is not
  about one patient. A patient can be attached to an untied chat later,
  as in Epic's Secure Chat (SPEC.md); once tied it stays tied.
- A tied conversation shows the patient's name and a second identifier
  (date of birth or record number) taken from the chart, at the top of the
  conversation, and opens the chart in one tap. Nobody types identifiers
  into messages.
- Notifications still carry no detail (decided 2026-12-16).

"One patient or none, never several" is a design rule, not a measured
effect: FHIR allows one patient per message (Communication.subject, 0..1),
and keeping a whole conversation to one patient means every message in it
is about the patient shown at the top.

## Standards

- FHIR R4B, read from hl7.fhir.r4b.core#4.3.0: Communication.subject 0..1,
  "The patient or group that was the focus of this communication";
  ServiceRequest.subject 1..1.
- Joint Commission National Patient Safety Goal NPSG.01.01.01, as quoted
  in Biochem Med (Zagreb) 2017 (PMC5471642): "at least two patient
  identifiers should be used when collecting blood samples and other
  specimens for clinical testing, or when providing other treatments and
  procedures", and in J Am Coll Radiol 2013 (PMC3782605): "at least two
  patient identifiers be used when providing care, treatment, and
  services". The Joint Commission's own page returned 403; WHO's 2007
  Patient Safety Solution 2 and the Australian national standard could not
  be fetched (timeout, 403). Not read first-hand.

## Studies (PubMed abstracts, read 2026-12-16)

- Lou et al., JAMA Netw Open 2024, PMID 39630450: 3,239 inpatient
  clinicians at 14 hospitals. Higher daily secure messaging was associated
  with wrong-patient ordering errors (75th vs 25th percentile, OR 1.10,
  95% CI 1.01-1.20); the authors say this is not conclusive evidence that
  messaging causes the errors.
- Prochaska et al., JMIR Med Inform 2015, PMID 26611620, 131 internal
  medicine residents: 70.9% had received patient names, 81.7% initials and
  50.4% a medical record number by plain SMS.
- WhatsApp among 20 doctors at a South African district hospital, S Afr
  Med J 2021, PMID 33944729: 220 of 3,340 messages (6.6%) contained
  patient-identifying information; identifiers were far more likely in
  shared images (OR 5.1) and in clinical-care messages (OR 9.3).

These show identifiers typed or photographed into chats by hand. None
tests a chart-linked conversation against free text. Searched PubMed,
2026-12-16, for secure messaging, texting, chat or paging with patient
identifiers or wrong-patient (24 papers) and with patient context or
linked to the patient (2 papers): none made that comparison.
