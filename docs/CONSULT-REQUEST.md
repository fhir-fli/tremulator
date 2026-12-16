# Is asking for a consult an order? Evidence, 2026-12-16

Grey asked (2026-12-16) whether a request for advice about a patient, from
the field to the command center, should be an order, and that the answer
come from standards, guidelines, expert opinion and published experience,
not from him. Every source below was read on 2026-12-16; where only an
abstract was read, it says so.

## Standards

- **FHIR R4B ServiceRequest** (hl7.org/fhir/R4B/servicerequest.html, v4.3.0,
  Trial Use; also hl7.fhir.r4b.core 4.3.0 on disk). Scope lists
  "specialist consultation and assessments"; "The service request may
  represent an order that is entered by a practitioner in a CPOE system";
  the resource "may be used to share relevant information required to
  support a referral". `performerType`: "Desired type of performer"
  (e.g. "psychiatrist"); `performer` may be a Practitioner, PractitionerRole,
  CareTeam, Organization or HealthcareService, and several are "alternative
  performers".
- **FHIR R4B Task** (hl7.org/fhir/R4B/task.html): "a Task could request
  fulfillment of a ServiceRequest"; "the task resource tracks the state of a
  task, enabling systems to ensure that tasks are completed."
- **HL7 BSeR, Bidirectional Services eReferral, STU1**
  (hl7.org/fhir/us/bser): the referral is a ServiceRequest; "The referral
  task ... contains the state of the referral transaction (e.g., created,
  accepted, in progress, or completed), references to the referral
  initiator (task requester) and referral recipient (task owner)".
- **HL7 SDOH Clinical Care IG STU2** (exchange_workflow.html): the same
  pattern, ServiceRequest plus Task, the performer updating Task.status.

## Guidelines and expert consensus

- **IHI / NPSF, Closing the Loop: A Guide to Safer Ambulatory Referrals in
  the EHR Era, 2017** (expert panel convened with CRICO; full PDF read).
  Nine steps, the first "PCP orders a referral". Recommendations include
  "Develop processes to ensure clear accountability of patient follow-up
  (i.e., ownership and coordination at each step)" and "Develop a
  user-friendly, reliable method to track referral status at the patient
  level until it is closed and to ensure routing to correct specialist",
  with EHR vendors to provide "smart tracking," escalation and flagging of
  open referrals. A named barrier: "Lack of an effective catalogue to
  identify appropriate specialist (individual/service/mixed)". Scope is
  ambulatory referrals, not urgent advice.

## Published experience (PubMed, abstracts read)

- Burden et al., J Hosp Med 2013 (PMID 23065716), prospective: in 47
  curbside consultations later done formally, the information given was
  inaccurate or incomplete in 24 (51%) and the advice changed in 28 (60%).
- Igawa et al., Healthc (Amst) 2026 (PMID 42035696), UCLA: a consult
  order that pages the consultant from inside the EHR cut time from page to
  chart opened from 2.12 to 0.96 hours (p = 0.007); time to note signed
  fell 14.1 to 11.3 hours, not significant.
- Kim et al., J Telemed Telecare 2020 (PMID 30301409), Stanford: e-consults
  built inside the Epic record, because separate systems "can lead to
  fragmented care, poor provider communication, privacy concerns and
  billing challenges"; 215 e-consults, 73% resolved without a visit.
- Bradley et al., Proc Bayl Univ Med Cent 2023 (PMID 37829223): "2243
  total E-consults were ordered among 505 ordering providers" in a year.
- MSF, J Glob Health 2018 (PMID 30574293): 5,646 field cases submitted to
  specialists 2010-2017; allocation to a specialist fell from 0.9 to 0.2
  hours, median answer from 20 to 5 hours; more than 90% of referrers who
  reported said the case reached an appropriate specialist.
- Vimalananda et al., JAMIA 2020 (PMID 31621847), systematic review of
  e-consults: "only modest empirical evidence"; mostly observational,
  single-system studies.

## Payment rule, US

CPT 99451/99452 (interprofessional consultation) are reported by the
consultant and by the requesting clinician; secondary sources (AMA coding
handbook summary, APA guide) say the request, its reason and the patient's
verbal consent are documented. Not read in CPT itself (licensed).

## What this says

Every standard and the one expert-panel guide treat asking a specialist
for help with a patient as a request made in the record, with a named or
typed performer, a status tracked until closed, and someone accountable at
each step. The one prospective comparison found informal patient advice
wrong or incomplete about half the time. Not found: any standard or study
of a field-to-command-center disaster setting that does it differently;
the MSF service, the closest, routes submitted cases to specialists.
