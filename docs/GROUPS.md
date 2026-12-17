# Group conversations in the first version?

Evidence for SPEC.md open item 5, gathered 2026-12-16. Already settled:
calls are a handful of people or fewer (D20); a conversation is about one
patient or none (PATIENT-LINK.md).

## Recommendation

Yes, groups are in the first version. A conversation can have two or more
people.

- A consult conversation starts with the clinician who asked and the
  consultant who accepted. Either can add others: a second consultant, or
  the rest of the field team.
- People can add and remove themselves, as at Grady (below). Someone who
  leaves stops receiving new messages: MLS removes a member with a key
  change, and D22 already removes a lost phone that way.
- A group follows the patient rule: about one patient or none. A team
  chat about several patients is untied (the weak point named in
  PATIENT-LINK.md).
- No size limit is set. Calls stay a handful (D20). Large groups are
  untested.

Not yet tested: a conversation of three or more (DECISIONS.md, end of D9:
"Not tested yet: a group of three or more"). That test comes before
groups ship.

## Practice

- Houston Methodist, Epic Secure Chat FAQs (2020, read verbatim; see
  RETENTION.md): "You can chat 1:1 or in groups to exchange general
  messages or discuss detailed patient information, including photos."
- Grady Health System (Chandra et al., J Med Syst 2023, PMC10152424,
  read verbatim): "clinicians were allowed the flexibility to add or
  remove themselves from any secure group chat and given the freedom to
  assign someone to provide coverage for them if they were away
  (vacation) or not available (operating room)".
- MLS, RFC 9420 (cited in D20): built for groups "ranging from two to
  thousands".

## Studies (PubMed abstracts, read 2026-12-16)

- Koparal et al., Int J Med Inform 2019, PMID 31634821: a WhatsApp group
  of senior and junior oral and maxillofacial surgeons, 756 consultations,
  1,747 messages (43% text, 43% photos, 12% video). 64.4% of consultations
  were resolved in the group; consultants were out of the hospital in
  54.3%.
- Kahramanmaras earthquake, 2023, Jt Dis Relat Surg 2023, PMID 37462656:
  439 patients' findings, clinical photos and imaging were "shared and
  archived in the WhatsApp ... group called 'Earthquake'", and the
  consultant orthopaedic surgeon assigned patients to teams through it.
  No comparison group.
- Martinez-Gutierrez et al., JAMA Neurol 2023, PMID 37721738, cluster
  randomized: automated large-vessel-occlusion detection plus secure
  group messaging cut door-to-groin time by 11.2 minutes (95% CI 4.2 to
  18.2). The effect is of the detection and the messaging together.
- Hospital secure messaging focus groups, J Hosp Med 2026, PMID 42990061
  (28 clinicians): it "increases accessibility and care coordination
  while also generating high message volumes and interruptions".

None compares one-to-one with group conversations for consults. PubMed,
2026-12-16: WhatsApp or instant messaging with group, team, clinical
setting and communication (23 papers); secure chat/messaging/texting with
group chat, group messaging, care team or treatment team (49 papers).
