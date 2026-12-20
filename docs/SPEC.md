# Tremulator product spec

What a clinician does and sees. Not how the code works; that is
DECISIONS.md. Written by interview with Grey, started 2026-12-16, following
the spec-first method in https://github.com/github/spec-kit/blob/main/spec-driven.md
and https://code.claude.com/docs/en/best-practices.md. Anything not yet
answered is marked [NEEDS CLARIFICATION]. When this is approved it becomes a
feature list, each feature failing until it passes a test run through the
app itself.

## Already settled (each line points to its decision)

- Who: clinicians in one group's deployment, plus specialists outside it
  whom the group adds. Patients do not use it (QUESTIONS.md Q4).
- Why: reaching specialists elsewhere, so it needs the internet (D11).
- One published app; each group points it at its own server (D12).
- Installed app on every platform Flutter builds for; not a web page (D10).
- People are known by the group's roster with roles, not phone numbers.
  Enrollers add people; the group sets one or two signatures (D7).
- Text messages show delivered and seen (D9).
- Messages are thrown away on a schedule; anything that matters goes into
  the chart as a note (D8).
- Calls: voice and video, a handful of people at most (D20).
- It can be opened from the chart in Scarab and Bumblebee (REQUIREMENTS.md
  row 11).

## Who uses it and for what (Grey, 2026-12-16)

- First case: a video call from the field to a command center, to get
  advice about a patient.
- Then, also field to command center: asking questions, sending data.
- The aim: secure texting, voice and video inside our EHR.

Checked against what is settled: fits D11 (reaching people elsewhere over
the internet), D20 (small clinical calls) and REQUIREMENTS.md row 11 (opens
from the chart). Measured caveat: video on the two weakest test links (2G
and congested 3G) still freezes more than WhatsApp's; on the satellite link
it passes (GATE2-CALLS-PLAN.md, E5 rerun 2026-12-03).

- The command center is consultant physicians, for now. Usually on a
  computer; a phone or tablet is possible.
- Also secure messaging between any clinicians, like Epic's Secure Chat.
- Inside the EHR: "We don't want to go outside the ehr to do things we want
  it all integrated." So messaging and calls are part of the EHR app, with
  its sign-in, not a separate app. Scarab first; Scarab's project already
  has Android, iOS, Windows, macOS, Linux and web folders. This narrows
  D12's "one app" to: the EHR app.

How Epic's Secure Chat does it, from hospital IT guides (secondary; Epic's
own documentation is not public): a conversation can have a patient's chart
attached and opened from it; orders are not placed from chat; it runs on
Epic's desktop and its phone apps. Sources:
https://it.houstonmethodist.org/secure-chat-communication-tool-epic-update-enhancements/
https://it.houstonmethodist.org/wp-content/uploads/2020/04/Secure-Chat-FAQs.pdf

- Reaching people: "any, both, and more." A clinician can text a doctor
  directly, ask for a named consultant, or ask for a kind of consultant.
  "The app should work like whatsapp built into our ehr, but also have some
  features that healthcare needs, like requesting from a specialty."

- Asking for a consult is an order (Grey, 2026-12-16: "That's generally the
  workflow for a consult"; evidence in CONSULT-REQUEST.md). A FHIR
  ServiceRequest with the specialist kind in performerType and a named
  consultant or the on-duty team in performer, tracked by a Task
  (requested, accepted, in progress, done), placed from the chart.
  Accepting it opens the chat or call; the consultant's advice goes into
  the chart as a note (D8). Plain texting between clinicians stays plain
  chat, with a patient's chart attachable as in Epic's Secure Chat.

- Photos are in the first version (Grey, 2026-12-16: "If your'e taking
  images/videos of a patient, it shouldn't randombly be stored on a phone,
  it should be stored securely. Mostly photos, we're not going to be taking
  many videos of patients"). Evidence in PHOTOS-AND-DATA.md. Taken inside
  the EHR and saved straight to the chart (FHIR Media, in the consult
  order's supportingInfo), never to the phone's gallery. Everyone in the
  patient's conversation can open that chart (outside specialists
  included, item 9), so they get a link; no encrypted copy is sent. Other patient data works the same way. Short
  video is possible but rare. Calls are not recorded. Files not about a
  patient are not in the first version.

- Notifications carry no detail, only an alert (Grey, 2026-12-16: "yes, no
  detail, just an alert"). Evidence in LOCK-SCREEN.md. Every notification,
  locked phone or not, says only "New message", "New consult request" or
  "Incoming call"; no sender, no patient, no text. Calls still ring.

- Chat messages are deleted 10 days after sending by default, and each
  group sets its own number (Grey, 2026-12-16: "yes, 10 days, but make this
  a setting that groups can set for themselves as well"). Evidence in
  RETENTION.md. The same limit applies on phones, read or unread, and on
  the server for uncollected messages. Key-change records and welcomes are
  kept until every phone that needs them has collected them or been
  removed. The chart keeps what matters.

- A conversation is about one patient or none (Grey, 2026-12-16: "seems
  reasonable"). Evidence in PATIENT-LINK.md. A consult is always tied to
  its patient; a chat started from a chart is tied to that patient; other
  chats are tied to none; a patient can be attached later to a chat about
  none, visibly to everyone. A chat's patient is never changed: for the
  wrong patient, start a new chat (Grey, 2026-12-19: "You can't change a chat about a patient. If it's the wrong patient, then you have to create a new chat. Because otherwise you could multiple patients in a single chat, that's confusing and dangerous."). A tied conversation shows the name and a
  second identifier from the chart, marks similar names, and opens the
  chart in one tap. The link is inside the encrypted message; the server
  does not learn which patient a message is about.

- Group conversations are in the first version (Grey, 2026-12-16:
  "yes"). Evidence in GROUPS.md. A consult starts with the asker and the
  consultant; any member can add others from the roster (outsiders are
  enrolled first, D7); nobody adds themselves (threat model A6); anyone
  can leave, a consult's asker and consultant too; any member can remove
  someone, except a consult's asker or consultant. Each organisation can
  change both: keep a consult's asker and consultant in its chat until
  sign-off, and limit who may remove (Grey, 2026-12-19: "I think for right now we can let anyone do it, and allow the organization to change if they want"). Someone added can be sent up to 100 recent messages by the
  person adding them, as WhatsApp does; everyone in the group is told;
  each group can turn this off (Grey, 2026-12-17: "yes"). Only messages
  not yet deleted can be sent, and they keep their original deletion
  time (our rule). The chart still holds the record. One patient or none still applies. Client add,
  remove and leave must be built and tested with three or more before
  groups ship.

- Outside specialists (Grey, 2026-12-16). Evidence in
  OUTSIDE-SPECIALIST.md. They install the same EHR app; an enroller
  invites them, checks identity and records their licence (D7). They can
  open the chart of every patient they have been consulted on or chatted
  about, and keep it until an enroller removes them; any other chart only
  through the same logged emergency access everyone has, not routine
  access to every patient. They write consult notes, not orders. Every
  opening is logged.

- Messaging should look and work like the popular chat apps people know,
  not copy Epic (Grey, 2026-12-16: "Id' honestly rather them mirror more
  popular chat apps that more people are familiar with and put more time
  and thought into ui and user experience").

- Messaging opens to a list of conversations (Grey, 2026-12-16). Evidence
  in FIRST-SCREEN.md. Rows show who, the patient's name and a second
  identifier, the last message, its time and an unread count; "Start
  chat" picks people from the staff list (a specialty is a consult order
  from the chart); pin and archive; an incoming message brings a chat
  back from the archive; consult requests not yet accepted sit at the
  top. Order within the list, the return from archive and the consults on
  top are our own rules, unsourced.

- Filled in while writing the feature list (2026-12-17), each from a
  settled decision or marked as our rule:
  - Calls are two people in the first version; larger calls are not built
    now (D20). Grey confirmed, 2026-12-19: "for the first version they can
    stay 2 people".
  - A consult shows three states, each set on purpose by the consulting
    team, never by signing a note (Grey, 2026-12-17: "there should be
    some way to say that a consult is ordered, that the team is
    following, and that they have signed off. But signing a note
    shouldn't do it."): Ordered (Task requested; accepted when someone
    takes it), Following (Task in-progress), Signed off (Task completed).
    The team updates the Task ("the performer updating Task.status", HL7
    SDOH Clinical Care IG, in CONSULT-REQUEST.md), on the order in the
    chart only; the chat's header shows it (Grey, 2026-12-20).
  - A request to a kind of specialist goes to that specialty's on-duty
    team, which the deployment sets up (IHI/NPSF: "ensure routing to
    correct specialist"; the team list is our rule).
  - A phone is marked lost by its owner from another device or by an
    enroller (our rule; enrollers manage the roster, D7).
  - "Each group" in the retention and history-sharing settings means the
    whole organisation, set by its enrollers for everyone (Grey,
    2026-12-17: "yes").
  - A phone whose key has not changed in 30 days gets a fresh key from its
    stock on the server, or is removed if none is valid (Grey, 2026-12-16;
    RCC.16 section 9.5.4).

## Open

None.

Decided 2026-12-20 (was Open item 1, evidence in CONSULT-STAGE.md): the
consult's stage shows in the conversation's header (Grey: "I think the
label at the top makes more sense. Like as part of the header for that
converstaion. following versus signed off"). It is changed in one place
only, the order in the chart; the chat only shows it (Grey: "We don't want
to duplicate work. So probably changed in one location, even if its
displayed elsewhere"). No strip of steps, no buttons in the chat, no note
in the conversation when it changes. Known risk, unmeasured for us: a stage
set by hand was recorded 53.3% of the time in one Epic tracker (Layng
2026, PMID 42569272).

The rest was approved by Grey, 2026-12-17: "I think it looks ok."

## Checked against WhatsApp and Signal (2026-12-17)

- Disappearing messages: WhatsApp offers 24 hours, 7 days or 90 days, and
  a default timer for new chats (blog.whatsapp.com, December 2021, read).
  Signal offers a default timer for conversations you start and custom
  times "for 18 minutes or 4 weeks" (signal.org/blog/disappearing-by-default,
  2021, read). Ours, 10 days set by the group, sits inside both ranges; in
  theirs the user picks, in ours the group does.
- Photos: WhatsApp saves received photos to the phone's gallery by
  default on Android ("Media visibility") and iPhone ("Save to Camera
  Roll"), from WhatsApp's FAQ and press guides via search summary, not
  read first-hand. Ours never saves to the gallery.
- History for someone added to a group: WhatsApp lets the person adding
  send 25 to 100 recent messages, notified to everyone, which admins can
  turn off (blog.whatsapp.com, February 2026, read). Ours now does the
  same (Grey, 2026-12-17).
- Notification previews: both show the sender and text by default and let
  the user hide them. Signal's options are "Name, Content, and Actions",
  "Name only" and "No Name or Content" (support.signal.org article
  360043273491, via search summary; Signal's help pages refuse automated
  download). WhatsApp has a "Show Preview" switch (whatsapp.com FAQ
  iphone/20950116, via search summary). Ours is fixed at no detail, not a
  user choice.
- Who may add people to a group: Signal lets admins set who can add
  members (support.signal.org article 360007319311, via search summary).
  Ours: any member, every addition visible.
- Telegram: ordinary chats and all group chats are not end-to-end
  encrypted; only one-to-one "secret chats" are, on one device (Telegram
  FAQ and tsf.telegram.org e2ee FAQ, via search summary; Kaspersky for the
  group point). Not a model for us: everything of ours is encrypted end to
  end.

## Checked against other clinical messaging (2026-12-17)

Epic Secure Chat, from two hospitals' staff guides: Houston Methodist FAQs
(2020, https://it.houstonmethodist.org/wp-content/uploads/2020/04/Secure-Chat-FAQs.pdf)
and Northwell's lab one-pager
(https://labs.northwell.edu/epic/tips/uploads/documents/8191091_One_Pager_Lab_Secure_Chat.pdf).

- Same as ours: chat lives inside the EHR; one-to-one and groups built by
  adding individuals; photos "stored directly in Epic, not on the device"
  (Northwell); orders are not entered through chat (both); the chart opens
  from the conversation's patient banner (Houston Methodist).
- Stricter in ours: Northwell's logged-out phone shows "you have a new
  message, but will not display the message without logging in"; ours
  never shows detail, signed in or not.
- Different: Houston Methodist deletes after 30 days; Northwell: "Secure
  Chats are never purged." Ours is 10 days, set per group. Houston
  Methodist's Secure Chat is "for internal use only"; ours enrols outside
  specialists, which the field-to-command-center case needs.
- TigerConnect: a search summary of its FAQ says admins set how long
  messages live; the page refused download (403). Not read first-hand.
  Microsoft Teams, Vocera and Doximity were not compared.
