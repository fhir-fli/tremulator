# OpenEvidence answer to Tremulator's photo-consent question (pasted by Grey into the Cicada session, 2026-12-22)

Verbatim body as pasted (figure omitted; references kept):

**The plan is largely supported and is stricter than US law requires for care-only photos.** Inference 1 is **supportable if reframed as "inform and offer the chance to object"**. Inference 2 is **supported in substance**. Three parts need correcting: the definition of "legal authority" in the US, the fixed "12 to 17, both" rule, and senior approval as a hard gate. Most of the evidence here is policy and consensus, and state law varies, so each organisation's counsel should confirm the local configuration.

**1. Is consent required in the US, and what must be recorded?**

- **HIPAA:** Use of health information for treatment does not need patient authorization. Internal teaching counts as health care operations, but external use of identifiable photos needs authorization.[1][2]
- **Joint Commission:** The consent expectation attaches to recordings made for purposes other than the patient's care (RI.01.03.03 in the pre-2026 numbering). This matches the HIMSS-SIIM reading; the citation should be checked against the current manual.
- **AMA:** The Code's recording opinions address education and public media, not care-only photos. The filming guidance is more restrictive than the Joint Commission's and proscribes filming without prior consent.[3]
- **Institutional practice:** General consent-to-treatment forms usually include photography language, and consent rules are largely set by institutions.[4][5][6]
- **Professional guidance goes further, and conflicts:** Dermatology guidance recommends informed consent, written or verbal, before care photos. An ACP/FSMB statement says cell phone photography requires formal written consent.[7][5][8]
- **Patient preference also conflicts:** One dermatology review reports 78.4% prefer written consent. In the Mayo EHR-app survey, 52% preferred verbal consent and 21% thought no specific process was needed.[7][9]

**Ruling:** Generally not a federal legal requirement, but professionally recommended. The organisation-level toggle is defensible, with "on" as the default. No US guideline prescribes a field set for care-only photos; the literature asks only that consent be documented in the record, and verbal consent with a documented discussion is acceptable.[10][5] The who and how fields are consistent with this.

**2. Inference 1: asking after an urgent photo**

- **US doctrine is silent on retrospective consent.** The emergency exception requires that delay would jeopardise health, the patient cannot consent, and no legal representative is available. It requires documentation of why consent was impossible, and it never overrides a capacitated patient's refusal.[11]
- **Telling the patient afterwards is supported.** The AMA Code says patients should be informed of a significant privacy infringement they would otherwise not know about. A GDPR-based forensic photography proposal allows consent after capture when time is critical.[12][13]
- **Refusal handling differs by jurisdiction.** That proposal says images must be deleted if consent is not given. Where a photo is part of the medical record, retention law applies. HIPAA gives a right to request restriction of uses.[13][14][2]

**Ruling:** Keep the prompt, worded as notification plus an opportunity to object. "Restrict, not delete" is right for the US when the photo was relied on for care. Deletion versus restriction should be configurable by jurisdiction. "Restricted" should still allow access for ongoing care and legal purposes, and block all secondary use. This reason must not be selectable when the patient can be asked or a legal decision-maker is available.[11]

**3. Inference 2: suspected child abuse or neglect**

- **Consent is often not legally needed.** The American Academy of Pediatrics notes that many states permit photographing suspected abusive injuries without parental consent. In practice parents are informed, and refusal is uncommon.[15]
- **Trauma centre guidance agrees.** The American College of Surgeons states parental consent is not required to use images documenting exam findings in the record.[4]

**Ruling:** Correct. A later consent prompt would imply a veto the guardian does not have, and a guardian's objection should not trigger restriction. Three additions:

- **Inform, not consent:** Record whether and when parents were informed, with timing decided by the treating team and child protection team under state law.[15]
- **Child's assent:** Seek it when developmentally possible, since photography can trigger traumatic memories.[16]
- **Incapacitated adults:** Offer the same reason for suspected elder or dependent-adult abuse where the surrogate is the suspect.

"Many states" is not all states, so this reason needs per-organisation legal sign-off. Asking capacitated adults with partner violence for consent is supported.[17][18]

**4. Family or carers without legal authority**

Not acceptable as consent. However, the US definition of "legal authority" is wider than the plan assumes. Of 51 jurisdictions, 41 have default-surrogate provisions, usually ranking spouse, adult child and parent, and 4 are silent.[19] The order varies by state.[20] A spouse in most US states therefore belongs under option b without any document. The stricter, document-based reading fits England and Wales. Option b should be driven by a jurisdiction-specific list.

(Figure: DeMartino et al., state laws regarding surrogate decision makers, NEJM.)

**5. Named senior clinician for every non-consented photo**

Supported by the UK and Australian policies cited in the plan, but no US guideline requires it. The US emergency exception asks the treating physician to document the need and the impossibility of consent.[11] Senior input is described as helpful, not mandatory, in abuse evaluations.[15]

**Ruling:** Too strict as a pre-capture hard stop for routine urgent care. A hard stop risks delay and pushes staff back to native camera apps, the insecure practice that EHR-integrated apps exist to prevent.[9][21] A workable alternative is to name the responsible attending (self-attestation allowed if the photographer is the attending), with co-signature after capture within a set period.

**6. What is missing**

| Gap | What to add | References |
| --- | --- | --- |
| Interpreters | Record interpreter use and type; family should not interpret; language services are federally required; document whether professional interpretation was offered, provided or declined | [22], [23], [24] |
| Sensitive areas | "Sensitive image" flag with explicit consent, chaperone recorded for breast, genital or rectal imaging, role-based auditable access, no proxy-portal release by default | [6], [16], [25] |
| Adolescents | Replace the fixed 12 to 17 rule with "minor alone" (minor-consent service, emancipated), "minor assent plus parent consent", or "parent only"; segment confidential photos from proxy access | [1], [26], [27], [28] |
| Purpose scope | State that consent covers care only; teaching, publication and research need separate, specific consent | [2], [5], [9] |
| Refusal | Add "asked and declined" as an outcome; refusal must not affect care | [7] |
| Image content | Prompt to exclude faces, wristbands, tattoos and bystanders where not clinically needed | [5], [29] |
| Forensic use | Separate pathway: medical photos need no chain of custody, forensic examination photos do | [4] |
| Abuser access | Block proxy or partner access to partner-violence and abuse photos | [17] |

**Other design points (judgment; no guideline addresses them)**

- **Time limit on asking later:** No guideline sets one. Assign an owner, trigger the task when capacity returns or before discharge, and record closed outcomes (agreed, objected, died, discharged unasked, capacity never regained).
- **Withdrawal with two consenters:** Define what happens when child and parent disagree.
- **Signed form "scanned later":** This creates an untracked gap; capture an electronic signature or track the pending form.
- **Consent per episode:** Allow one consent to cover a series, such as serial wound photos, to improve documentation rates.

Follow-up OpenEvidence offered: who may access child-abuse evaluation photos in the chart, and whether a suspected parent can be blocked from them?

### References

1. Chung RJ, et al. Confidentiality in the Care of Adolescents: Technical Report. Pediatrics. 2024;153(5):e2024066327. doi:10.1542/peds.2024-066327.
2. Bennett KG, Bonawitz SC, Vercler CJ. Guidelines for the Ethical Publication of Facial Photographs and Review of the Literature. Cleft Palate Craniofac J. 2019;56(1):7-14. doi:10.1177/1055665618774026.
3. Geiderman JM, Larkin GL. Commercial Filming of Patient Care Activities in Hospitals. JAMA. 2002;288(3):373-9. doi:10.1001/jama.288.3.373.
4. American College of Surgeons Trauma Quality Programs. Best Practices Guidelines for Trauma Center Recognition of Child Abuse, Elder Abuse, and Intimate Partner Violence. 2019.
5. Grinnell M, et al. Digital Photography Guide for Dermatologists With Special Considerations for Diverse Populations. JAMA Dermatol. 2025;161(6):635-641. doi:10.1001/jamadermatol.2025.0699.
6. Petersilge CA, et al. Visible Light Imaging: Clinical Aspects With an Emphasis on Medical Photography (HIMSS-SIIM). J Digit Imaging. 2022;35(3):385-395. doi:10.1007/s10278-022-00584-0.
7. Kim K, et al. A practical guide to clinical photography prior to skin biopsy. Arch Dermatol Res. 2023;315(9):2661-2667. doi:10.1007/s00403-023-02672-9.
8. Farnan JM, et al. Online Medical Professionalism (ACP/FSMB). Ann Intern Med. 2013;158(8):620-7. doi:10.7326/0003-4819-158-8-201304160-00100.
9. Wyatt KD, et al. Patients' Experiences and Attitudes of Using a Secure Mobile Phone App for Medical Photography. J Med Internet Res. 2020;22(5):e14412. doi:10.2196/14412.
10. Perera CM, Chakrabarti R. A Review of m-Health in Medical Imaging. Telemed J E Health. 2015;21(2):132-7. doi:10.1089/tmj.2013.0330.
11. ACR–SIR–SPR Practice Parameter on Informed Consent for Image-Guided Procedures. Society of Interventional Radiology.
12. Brotherton S, Kao A, Crigger BJ. Professing the Values of Medicine: The Modernized AMA Code of Medical Ethics. JAMA. 2016;316(10):1041-2. doi:10.1001/jama.2016.9752.
13. Cura M, et al. General data protection regulation: an algorithmic proposal for forensic photography. Int J Legal Med. 2026;140(3):1689-1697. doi:10.1007/s00414-025-03640-w.
14. Mahar PD, et al. Legal Considerations of Consent and Privacy in Clinical Photography in Australian Medical Practice. Med J Aust. 2013;198(1):48-9. doi:10.5694/mja12.11086.
15. Christian CW, AAP Committee on Child Abuse and Neglect. The Evaluation of Suspected Child Physical Abuse. Pediatrics. 2015;135(5):e1337-54. doi:10.1542/peds.2015-0356.
16. Greenbaum J, et al. Exploitation, Labor and Sex Trafficking of Children and Adolescents: Health Care Needs of Patients. Pediatrics. 2023;151(1):e2022060416. doi:10.1542/peds.2022-060416.
17. Eisenstat SA, Bancroft L. Domestic Violence. N Engl J Med. 1999;341(12):886-92. doi:10.1056/NEJM199909163411206.
18. Stewart DE, Vigod S, Riazantseva E. New Developments in Intimate Partner Violence and Management of Its Mental Health Sequelae. Curr Psychiatry Rep. 2016;18(1):4. doi:10.1007/s11920-015-0644-3.
19. DeMartino ES, et al. Who Decides When a Patient Can't? Statutes on Alternate Decision Makers. N Engl J Med. 2017;376(15):1478-1482. doi:10.1056/NEJMms1611497.
20. Walter K. Durable Power of Attorney for Health Care. JAMA. 2021;326(16):1642. doi:10.1001/jama.2021.15882.
21. Stevenson P, Finnane AR, Soyer HP. Teledermatology and Clinical Photography. Med J Aust. 2016;204(5):198-200e1. doi:10.5694/mja15.00996.
22. ASGE Standards of Practice Committee. Guideline on Informed Consent for GI Endoscopic Procedures. Gastrointest Endosc. 2022;95(2):207-215.e2. doi:10.1016/j.gie.2021.10.022.
23. Blagojevic C, Nayyar D, Rawal S. Practical Considerations for Improving Quality of Care for Hospitalized Patients With a Nondominant Language Preference. JAMA Intern Med. 2026;186(5):631-632. doi:10.1001/jamainternmed.2026.0099.
24. Lee JS, et al. Increased Access to Professional Interpreters in the Hospital Improves Informed Consent for Patients with Limited English Proficiency. J Gen Intern Med. 2017;32(8):863-870. doi:10.1007/s11606-017-3983-4.
25. ACOG Committee on Ethics. Sexual Misconduct. Obstet Gynecol. 2020;135(1):e43-e50. doi:10.1097/AOG.0000000000003608.
26. Dufendach KR, et al. Special Requirements of Electronic Health Record Systems in Pediatrics. Pediatrics. 2024;154(4):e2024068509. doi:10.1542/peds.2024-068509.
27. Lourie EM, et al. Principles for Health Information Technology to Support and Protect Adolescent Confidentiality. Pediatrics. 2026;157(3):e2025075747. doi:10.1542/peds.2025-075747.
28. Chung RJ, et al. Confidentiality in the Care of Adolescents: Policy Statement. Pediatrics. 2024;153(5):e2024066326. doi:10.1542/peds.2024-066326.
29. Ferguson BD, Angelos P. Ethical and Legal Considerations of Patients Audio Recording, Videotaping, and Broadcasting Physician Encounters. JAMA Surg. 2021;156(2):119-120. doi:10.1001/jamasurg.2020.2968.
