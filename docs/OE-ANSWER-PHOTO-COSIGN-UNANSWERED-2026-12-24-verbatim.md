# OpenEvidence answer, verbatim (pasted by Grey 2026-12-24)

Question: a clinical photo whose supervising attending never answers the co-sign request.
Our checks of this answer are in OE-RULING-PHOTO-COSIGN-UNANSWERED-2026-12-24.md.

---

**The proposal is sound, with four corrections.** An unanswered co-sign should stay **an ordinary delinquent item**, and the photo should stay **visible to the care team, labelled "co-sign pending"**. The step should be configurable, and no published time threshold exists for co-signing clinical photographs.

**Corrections to make**

1. **Separate authorship from co-signature.** The photographer authenticates the photo at capture, which is what 42 CFR 482.24(c)(1) requires. The co-sign is a second, policy-driven layer, so a missing one makes the supervision step incomplete, not the photo invalid.
2. **Do not use the co-sign as the clinical alert.** A worrying wound or injury needs direct contact with a responsible clinician at once, on a separate urgent pathway with no 24-hour wait.
3. **Cap the delinquency threshold.** 42 CFR 482.24(c)(4)(vii) requires completed records within 30 days after discharge. A policy-required co-sign should be resolved by then.
4. **Do not let the records lead co-sign.** For a departed attending, that person can close the item as "not co-signed, supervisor unavailable". They cannot attest clinically.

**a. Status of each step**

| Step | Verdict | Status | References |
| --- | --- | --- | --- |
| 1. Silence is never a co-sign; photo kept, use unchanged | Right. Allow correction of wrong-patient photos | **Required** for authentication (CMS guidance) and retention (at least 5 years). Applying it to co-signs is a strong inference | 42 CFR 482.24(b)(1), (c)(1); S&C-09-10 |
| 2. Reminder at the due time | Too late and too passive alone. Add one before the due time | **Recommended**, by analogy with test-result alerts | [1], [2] |
| 3. Move to covering or current attending | Right. The new signer must view the photo, be responsible for the patient, and sign in their own name | **Inference**. "Evaluating the service" in (c)(1) is a closer basis than (c)(2) | 42 CFR 482.24(c)(1) |
| 4. Escalate to chief, then bylaws designee | Right | Having a countersignature process is **required** where countersignature is required. The escalation ladder is **recommended** | S&C-09-10; [3] |
| 5. No responsible person found | Try the current attending, then the chief, then the records lead. Do not apply decline restrictions | **Inference** | None specific |
| 6. Discharge does not close the item | Right. Discharge starts the 30-day limit | 30-day completion is **required**; keeping the item open follows from it | 42 CFR 482.24(c)(4)(vii) |

- **Why reminders alone fail:** In a national VA survey, 69.6% of primary care clinicians received more messages than they could manage, and 29.8% reported missed results that delayed care. A VA interview study supported automatic escalation of unacknowledged results, but only one facility was doing it.[1][3]
- **Joint Commission:** Its standards have required the medical staff to define which trainee entries need countersignature, and hospitals to track record delinquency. The manual was restructured for 2026, so current wording and numbering need checking.
- **State law:** Requirements vary, mostly by author type (student, resident, physician assistant, nurse practitioner). A state-by-state check is needed.
- **CMS text:** The countersignature passage sits under Tag A-0450 of Appendix A. Confirm it in the current version before relying on it.

**b. Visibility while pending: visible as usual**

No CMS rule calls for restricting an authenticated entry while it awaits countersignature. This is a recommendation based on safety reasoning, not a tested design.

- **Reason:** Clinical photographs support diagnosis and collaboration. Hiding them turns a supervisor's delay into a care delay. Countersignature is also a weak quality check, since many signers do not independently confirm the content.[4][5]
- **Display:** Show the photographer, role, time, and "co-sign pending: [name]".
- **Restrict by content, not co-sign status:** Sensitive, graphic or forensic images need additional protection, with role-based, auditable access. Apply this from capture. A patient objection or suspected wrong-patient photo should also trigger action immediately.[4]
- **US patient access:** Federal rules prohibit practices likely to interfere with access to electronic health information. A pending co-sign is not in itself an exception, particularly once the photo has informed care. Withholding to prevent harm, such as in domestic abuse, may be permitted.[6][7]

**c. Past the threshold: ordinary delinquent item**

A decline is a judgment about the photo; silence says nothing about it. Restricting the photo would give silence an effect, contradicting step 1, and would penalise the patient for a clinician's lapse. This is inference, consistent with how delinquent records are handled.

- **Move to decline-type review only if** someone raises a specific concern: wrong patient, consent or objection, inappropriate content, or disputed accuracy.
- **Track patterns:** Report repeat non-response by clinician and department.
- **Refine the decline path:** "Not my patient" or "wrong supervisor" should reroute the request, not restrict the photo.

**d. Turning the step off, and country differences**

**Yes, allow it**, preferably by author role and care setting instead of one organisation-wide switch. Photographer authentication, audit trail and retention should never be switchable. Turning it off should need documented governance approval and must not silently close pending items.

- **US hospitals:** Keep it on wherever state law, bylaws or payer rules require it. A photo co-sign does not replace teaching-physician billing documentation; Medicare separately requires teaching physicians to verify student documentation.[8]
- **US critical access hospitals:** These fall under 42 CFR Part 485. Section 485.631(b) requires physicians to periodically review and sign inpatient records of patients managed by nurse practitioners or physician assistants. This is a federal signature duty at record level, not per photo.
- **UK:** No general statutory duty to countersign clinical photographs is known; local policy governs. UK professional guidance is consistent on consent, privacy and storage but gives little operational detail. NHS policies on surgical video commonly cite UK GDPR Articles 6 and 9 and General Medical Council guidance. In England, clinical safety standards DCB0129 and DCB0160 also apply to health software, so unanswered requests belong in the hazard log.[9][10]
- **Uganda:** The Data Protection and Privacy Act 2019, its 2021 Regulations and the electronic signature law are relevant. In a survey of 265 public facilities, only 9.1% had a data protection officer and 2 were registered with the data protection office as required. The records-lead role therefore needs a named fallback, such as the facility in-charge.[11][12]
- **Honduras:** Countersignature, retention and privacy requirements need confirmation from local counsel or the Secretaría de Salud. None should be assumed.
- **Low-resource sites generally:** Many have no attending. Use a configurable "responsible clinician" role, and support offline queues so lost connectivity is not counted as non-response.

**e. Published thresholds**

None is established for clinical photographs. The nearest benchmarks are:

- **Verbal orders:** One US academic system required co-signature within 48 hours. Across 40 acute care settings, permitted times differed substantially, sometimes within the same hospital. CMS proposed removing its own 48-hour rule in 2011, and the current regulation sets no federal hour limit.[13][14][15]
- **Attending documentation:** In one resident clinic, on-time completion by attendings was 38.2% at baseline and 83.5% after structured forms. Late responses should be expected as routine.[16]
- **Trainee test results:** One VA interviewee suggested escalation at 2 weeks. That is opinion, not a standard.[3]

**Suggested defaults (inference, adjustable):**

- **Before 24 hours:** early reminder
- **24 hours:** due; reassign if the attending is unavailable
- **7 to 14 days:** delinquent; escalate to the chief
- **30 days after discharge:** outer limit

The 24-hour target is a reasonable policy choice, not an evidence-based standard. CFR sections, Joint Commission requirements and UK standards given here without a linked source should be checked against current text before the ruling is recorded.

Would you like to explore which clinical photo findings should trigger immediate escalation to a responsible clinician instead of waiting for routine co-sign?

### References

1. Primary Care Providers’ Opening of Time-Sensitive Alerts Sent to Commercial Electronic Health Record InBaskets. Cutrona SL, Fouayzi H, Burns L, et al. Journal of General Internal Medicine. 2017;32(11):1210-1219. doi:10.1007/s11606-017-4146-3.
2. The Impact of Automated Notification on Follow-up of Actionable Tests Pending at Discharge: a Cluster-Randomized Controlled Trial. Dalal AK, Schaffer A, Gershanik EF, et al. Journal of General Internal Medicine. 2018;33(7):1043-1051. doi:10.1007/s11606-018-4393-y.
3. Why Test Results Are Still Getting “Lost” to Follow-up: a Qualitative Study of Implementation Gaps. Zimolzak AJ, Shahid U, Giardina TD, et al. Journal of General Internal Medicine. 2022;37(1):137-144. doi:10.1007/s11606-021-06772-y.
4. Visible Light Imaging: Clinical Aspects With an Emphasis on Medical Photography-a HIMSS-SIIM Enterprise Imaging Community Whitepaper. Petersilge CA, McDonald J, Bishop M, et al. Journal of Digital Imaging. 2022;35(3):385-395. doi:10.1007/s10278-022-00584-0.
5. Ethical and Quality Pitfalls in Electronic Health Records. Bernat JL. Neurology. 2013;80(11):1057-61. doi:10.1212/WNL.0b013e318287288c.
6. 21st Century Cures Act ONC Rule: Implications for Adolescent Care and Confidentiality Protections. Pasternak RH, Alderman EM, English A. Pediatrics. 2023;151(Suppl 1):e2022057267K. doi:10.1542/peds.2022-057267K.
7. How Sharing Clinical Notes Affects the Patient-Physician Relationship. Rubin R. JAMA. 2021;325(16):1596-1598. doi:10.1001/jama.2021.4755.
8. CMS Billing Guidelines and Student Documentation: a New Era or New Burden?. Kumar A, Chi J. Journal of General Internal Medicine. 2019;34(4):634-635. doi:10.1007/s11606-019-04853-7.
9. Video Recording Patients for Direct Care Purposes: Systematic Review and Narrative Synthesis of International Empirical Studies and UK Professional Guidance. Lear R, Ellis S, Ollivierre-Harris T, Long S, Mayer EK. Journal of Medical Internet Research. 2023;25:e46478. doi:10.2196/46478.
10. A National Review of NHS Policies and Patient Perspectives on Surgical Video: A Prospective, Mixed Methods Qualitative Analysis. Yiu A, Lam K, Simister C, et al. EClinicalMedicine. 2025;88:103490. doi:10.1016/j.eclinm.2025.103490.
11. Regulation of artificial intelligence in Uganda’s healthcare: exploring an appropriate regulatory approach and framework to deliver universal health coverage. Mugalula KG. International Journal for Equity in Health. 2025;24(1):158. doi:10.1186/s12939-025-02513-3.
12. Factors influencing the availability and use of electronic medical records systems in public health facilities in Uganda: a cross-sectional assessment. Ddamba A, Nsubuga B, Kamabare M, et al. BMC Medical Informatics and Decision Making. 2025;25(1):372. doi:10.1186/s12911-025-03190-6.
13. A Framework for Analyzing Data From the Electronic Health Record: Verbal Orders as a Case in Point. Wakefield DS, Clements K, Wakefield BJ, Burns J, Hahn-Cover K. Joint Commission Journal on Quality and Patient Safety. 2012;38(10):444-51. doi:10.1016/s1553-7250(12)38059-8.
14. A Review of Verbal Order Policies in Acute Care Hospitals. Wakefield DS, Wakefield BJ, Despins L, et al. Joint Commission Journal on Quality and Patient Safety. 2012;38(1):24-33. doi:10.1016/s1553-7250(12)38004-5.
15. Improving the Rules for Hospital Participation in Medicare and Medicaid. Conway PH, Berwick DM. JAMA. 2011;306(20):2256-7. doi:10.1001/jama.2011.1611.
16. Improving Documentation Timeliness: A "Brighter Future" for the Electronic Medical Record in Resident Clinics. Carlson KL, McFadden SE, Barkin S. Academic Medicine : Journal of the Association of American Medical Colleges. 2015;90(12):1641-5. doi:10.1097/ACM.0000000000000792.
