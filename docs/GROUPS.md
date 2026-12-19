# Group conversations in the first version?

Evidence for SPEC.md open item 5, gathered 2026-12-16, checked by a fresh
reviewer the same day. Already settled: calls are a handful of people or
fewer (D20); a conversation is about one patient or none
(PATIENT-LINK.md).

## Recommendation

Yes, groups are in the first version. A conversation can have two or more
people.

- A consult conversation starts with the clinician who asked and the
  consultant who accepted. Any member can add others from the roster: a
  second consultant, or the rest of the field team. Adding someone from
  outside the group means enrolling them first (D7).
- Nobody can add themselves. Joining uninvited would let any roster
  member read any conversation, which threat model A6 forbids. (Grady
  let clinicians add themselves, inside Epic's own access rules; we have
  no such layer.)
- Anyone can leave, a consult's asker and consultant too. Any member can
  remove someone, except a consult's asker or consultant. Each
  organisation can keep a consult's asker and consultant in its chat until
  sign-off, and limit who may remove (WhatsApp and Signal: admins only;
  Teams: only if the organisation allows). Grey, 2026-12-19: "I think for right now we can let anyone do it, and allow the organization to change if they want"
- In MLS a member cannot remove itself (RFC 9420
  section 12.4); another member's phone makes the removal, automatically.
- Someone added later sees only what is sent after they join; MLS gives
  them no history. A covering clinician gets the history from the chart
  (consult order, photos, notes), not from the chat.
  Correction, 2026-12-17: MLS gives no history by itself, but a member
  can re-send recent messages to the newcomer inside the encrypted group.
  WhatsApp does this ("Group Message History", blog.whatsapp.com, read
  2026-12-17): when adding someone, "an option to send recent messages to
  them - from 25 up to 100 maximum"; "Sending message history is an
  action you have to take and admins have the option to disable the
  setting for their groups"; "when message history is sent, everyone in
  the group is notified", and it "remains end-to-end encrypted". So "no
  history" is a choice, not a limit of the encryption. Decided by Grey,
  2026-12-17 ("yes"): the person adding someone may send up to 100 recent
  messages; everyone is told; each group can turn it off; only messages
  not yet deleted, keeping their original deletion time (our rule).
- A group follows the patient rule: about one patient or none. A team
  chat about several patients is untied, the weak point named in
  PATIENT-LINK.md.
- No size limit is set. Calls stay a handful (D20). In practice most
  threads are between two people (Patel 2016, below).

## What exists today (checked in code 2026-12-16)

- tremulator_keys can add and remove members and tests a third phone
  added (it reads only what follows) and a phone removed (it reads
  nothing sent after).
- The client cannot make a three-person conversation: Client.open adds
  exactly one peer, and it has no add, remove or leave. Removing a lost
  phone (D22) is likewise policy, not built in the client. Sending
  already goes to every member.
- So client add, remove and leave must be built, then tested with three
  or more (DECISIONS.md, end of D9: "Not tested yet: a group of three or
  more"), before groups ship.

## Practice

- Houston Methodist, Epic Secure Chat FAQs (updated 4/27/20, read
  verbatim; see RETENTION.md): "You can chat 1:1 or in groups to exchange
  general messages or discuss detailed patient information, including
  photos."
- Grady Health System (Chandra et al., J Med Syst 2023, PMC10152424,
  read verbatim): "clinicians were allowed the flexibility to add or
  remove themselves from any secure group chat and given the freedom to
  assign someone to provide coverage for them if they were away
  (vacation) or not available (operating room)", and "there were no
  restrictions to who could receive messages".
- MLS, RFC 9420 (cited in D20): built for groups "ranging from two to
  thousands". Section 12.4: a commit is invalid if "It contains a Remove
  proposal that removes the committer".

## Studies (PubMed abstracts, read 2026-12-16)

- Elbuluk et al., HSS J 2018, PMID 30258335: a secure group of five joint
  surgeons, 283 complex cases; mean 2.4 reviewers commented, at least one
  reply in 97%; peers recommended a different plan, which was carried
  out, in 67%.
- Koparal et al., Int J Med Inform 2019, PMID 31634821: a WhatsApp group
  of senior and junior oral and maxillofacial surgeons, 756
  consultations, 1,747 messages (43% text, 43% photos, 12% video).
  Consultants were out of the hospital in 411 (54.3%). "Most
  consultations were resolved using WhatsApp (n = 306, 64.4%)": the
  abstract's own numbers disagree, as 306 of 756 is 40.5%.
- Patel et al., Appl Clin Inform 2016, PMID 27530155: 1,021 providers,
  708,456 messages; "About 85.5% of total threads were between two
  providers and the remaining were group messages."
- Mohiuddin et al., Cureus 2025, PMID 40718210: moving a residency from
  one large WhatsApp group to sub-groups cut messages sent to everyone
  but meant for a few from 204 to 6; sharing of patient information in
  the chat needed a separate intervention.
- Kahramanmaras earthquake, Jt Dis Relat Surg 2023, PMID 37462656: 439
  patients' findings, clinical photos and imaging were "shared and
  archived in the WhatsApp ... group called 'Earthquake'", and the
  consultant orthopaedic surgeon assigned patients to teams through it.
  No comparison group.
- Martinez-Gutierrez et al., JAMA Neurol 2023, PMID 37721738, cluster
  randomized: automated large-vessel-occlusion detection plus secure
  group messaging cut door-to-groin time by 11.2 minutes (95% CI 4.2 to
  18.2). The effect is of the detection and the messaging together.
- Clawson et al., J Hosp Med 2026, PMID 42990061, 28 clinicians, about
  secure messaging in general: it "increases accessibility and care
  coordination while also generating high message volumes and
  interruptions".

None compares one-to-one with group conversations for consults. PubMed,
2026-12-16: WhatsApp or instant messaging with group, team, clinical
setting and communication (23 papers); secure chat/messaging/texting with
group chat, group messaging, care team or treatment team (49 papers); all
72 abstracts read.
