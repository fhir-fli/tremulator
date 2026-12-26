# Who may message: the enroller's screens (proposal)

Status: PROPOSED 2026-12-25, revision 3 after two fresh reviews the same day.
**Not ready for a prototype:** the rules of the signed list itself are open (see
"Open: the list's own rules" at the end), and so is Grey's 2 a.m. question.
Built from decision D7 (DECISIONS.md), the F01 plan's "identity first" revision
(F01-PLAN.md) and the survey of 18 products (ROSTER-SURVEY.md). Nothing here is
built. Where the proposal goes beyond the survey or the decisions, it says "ours".

## The problem in plain words

Before a phone sends a message to "Dr Okello, surgery", it has to know that the key
it encrypts to really belongs to Dr Okello's phone. If the main server told the
phone, anyone who broke into the main server could add a fake Dr Okello and read
consults. D7 (Grey, 2026-09-21) settles this: enrollers sign each person and each
of their phones into a list, and phones trust the signatures, not the server. The
deployment chooses one or two signatures. Every addition is visible to everyone.

## What stays as it is

The main server's own approval stays. Today an administrator approves each person
on each phone, and that approval sets the person's role and lets the phone sync
clinical records (fhirant `person_grant.dart`, `device_console.dart`). Messaging
does not replace it. A person can chart while waiting for messaging, and the
other way round. (Revision 1 proposed merging the two; the review showed that
would drop the role step and make enrollers the gate for charting. Withdrawn.)

Often the same person will do both. Whether the two can be done in one sitting is
left for the prototype.

## Where trust starts

- **The list starts with its first enroller.** When the deployment is set up, the
  first enroller's phone writes the list's opening entry: their own phone's key,
  marked enroller, and the setting (one or two signatures), signed by that key.
  This is the only entry that signs itself. (Ours; the survey's products do not
  publish how their first admin is made.)
- **A phone learns that opening entry from an enroller's phone, never from the
  server.** During the check (Screen 3) the newcomer's phone scans the enroller's
  QR, which carries a fingerprint of the opening entry. From then on the phone
  accepts only list entries that chain back to it. A server that sends a different
  list is refused. (Ours, on the pattern the survey shows: trust passes by a QR
  scan between two phones, in WhatsApp, Signal, Element, Keybase.)
- **Every change to the list is signed**, and phones check the signatures and the
  setting themselves.

## Who the enrollers are

- Enroller is an ability on the signed list, held by named people at any number of
  places (D7: "at a different university or in the capital").
- It is separate from Scarab's "Can add people and set PINs", which is about one
  phone, and from the main server's administrator.
- **Adding an enroller** needs the current setting.
- **Changing one signature to two, or two to one**, needs two signatures (D7: "the
  higher threshold"). So a deployment moves to two only once it has two enrollers.
- **Removing an enroller** needs two signatures from enrollers other than the one
  removed (D7). If fewer than two others exist, add one first. (The "two others"
  rule is ours; without it the person removed could block their own removal.)
- Removing an enroller does not undo the people they signed. Their signatures were
  valid when made. Anyone they signed who should go is removed one by one.
- Survey support for putting changes to the approvers under the stricter rule: AWS
  ("changes to the team require team approval to take effect") and Citi (user and entitlement changes under
  maker-checker).

## Screen 1. The newcomer's waiting screen (their own phone)

Shown when a person on a phone opens Messages and that phone is not yet on the
list.

- "Waiting to be added to messaging." Then the enrollers by name.
- A QR to show the enroller, and a button "Scan the enroller's code".
- Everything else in Scarab works while waiting.
- When signed: "You can now send messages." When refused: "Not added to
  messaging. Ask {enroller}." The reason is kept in the record, not shown on the
  phone (ours).

## Screen 2. The enroller's list

In Messages, a row only enrollers see: "3 waiting to be added". Each entry: name,
occupation, specialty, new person or new phone, who added them in Scarab and when,
and "needs 1 more signature" where two are set.

**What is not proof.** The name, photo and "who added them" come from the main
server and are not signed. Anyone with a clinician sign-in can write them today
(F01-WHOSE-PHONE.md, item 1). So the screen labels them as what the person
entered, and the check below is what counts.

## Screen 3. The check (enroller and newcomer together)

- **In person (the normal case):** each phone scans the other's QR. The enroller's
  phone reads the newcomer's key; the newcomer's phone reads the list's opening
  fingerprint. Survey: QR scan between two phones (WhatsApp, Signal, Element,
  Keybase).
- **At a distance (enroller in the capital):** the enroller's screen and the
  newcomer's screen each show the same long number, 60 digits in groups of five,
  read aloud on a call to a number the enroller already knows. Survey: WhatsApp's
  60-digit security code and Bitwarden's fingerprint phrase, read in person or over another trusted channel (Signal, Element, Apple,
  Bitwarden, 1Password). Not a short code: a short fingerprint of a key can be
  matched by making many keys: a fresh review measured 31,563 new keys a second on
  one core (Python cryptography library), so a 6-digit match takes about 30
  seconds. DESIGN.md section 5 still asks for a short code per conversation; that
  is settled in the list's rules below.
  **Open:** this path proves the newcomer to the enroller, not the enroller to the
  newcomer, so a newcomer far away can be given a fake list. See the open rules.
- The enroller sees the person's details, then the buttons "Add to messaging" and
  "Refuse". Refuse asks one line of why. Survey: a named confirm and a named refuse
  in almost every product.
- **Photo (ours):** the enroller takes the person's photo during the check, and it
  goes into the signed entry. That photo, unlike the one from the main server, is
  proof that this enroller saw this face. Grey 2026-12-18 wanted providers'
  photos; no surveyed product whose screens could be checked shows one (the
  survey's caveat: untested for apps read only from string files).
- The enroller cannot sign their own new person or phone. Where two signatures are
  set, the two must be different enrollers. Survey: GitHub (no self-approval),
  Intune (an admin cannot approve their own request), Citi (maker cannot be
  checker).

## Screen 4. The second signature (when two are set)

- Same check, done again by the second enroller: their own scan or their own
  number read-out, not the first enroller's word. Survey: Citi's checker uses their
  own login and their own device.
- Shows "Signed by {first enroller}, {time}".
- **Requests with too few signatures drop off the list after 7 days**; the
  newcomer is told and can ask again. A request has no power until signed, so the
  limit only keeps the list tidy, and the server may clear it. Survey: Bitwarden
  admin device approvals 1 week, Intune 3 days, AWS 24 hours, GitHub none stated.
  7 days is ours: a 24-hour limit would lapse over one enroller's day off.

## Screen 5. What everyone sees

- A list, "Added to messaging", in Messages settings: every person and every phone
  added or removed, who signed, when. Every phone can see it, and it is read from
  the signed list, so the server cannot hide an entry from a phone that has the
  later ones, provided the list's rules stop the server holding back new entries
  (open, below). (D7: visible, not an approval step.)
- No message in every chat for a new person. A chat's details show "Added by
  {enroller}, {date}".

## A person's new phone

- **An enroller signs each new phone, as for a new person** (F01 plan: "an
  enroller signs the binding of a person to each of their phones' signing keys"),
  with the same check. The screens say "New phone for Dr Okello".
- The survey's majority differs: the person approves their own new phone from a
  phone they already use (Signal, WhatsApp, Element, Keybase, 1Password, Apple,
  Google), after a phone-lock check (WhatsApp, Signal). We keep the enroller
  because D7 and the F01 plan ask for it.
- The key is per person per phone: most phones have one user (Grey 2026-12-13),
  and where two share one, each keeps their own key in their own encrypted store
  (F01 plan). The list binds each key to one person on one phone, so two people on
  one phone cannot message as each other.
- Other members are not told in their chats. Survey: a new phone the owner added is
  not announced to contacts (Signal, Element, Apple). It is on the "Added to
  messaging" list.
- The routine key changes of D22 (every 50 messages or 7 days) are not a new phone
  and show nothing. Only a new phone's own signing key goes on the list.
- **Signed in again** (no phone left, or app reinstalled): a new entry, signed by
  an enroller after the check, and each chat the person is in shows "{name} was
  signed in again". Survey: a reinstall or reset is announced in the chat (Signal,
  Element, Keybase "reset their account").

## Outside specialists

An enroller invites them (SPEC.md, OUTSIDE-SPECIALIST.md, feature F24). The check
is the same, usually at a distance, and the enroller records their licence number
and where it was checked in the signed entry. They then see only their own
patients, as settled.

## Removing someone

- An enroller removes a person or one phone (two signatures if the person is an
  enroller). Every chat removes them at its next change, and shows "{name} was
  removed from messaging". Removal is at once (D22: "a lost phone is removed at
  once"), not at the routine key change. Survey: revocation stops others
  encrypting to them (Keybase, Wire).
- A lost phone: its owner from another of their phones, or an enroller, marks it
  lost (SPEC.md), and it is removed at once.

## Not decided here

- How the 60-digit number is computed from the two keys and the opening entry;
  the build plan names the algorithm and its source.
- Where an enroller's key lives on a computer (the command centre): the installed
  app (D10), same rule as a phone.
- The words, settled by using it.

## How it will be proved

Prototype in the-tinkering, a fresh reviewer, the Miami screens session, then Grey.
The build then carries tests that a phone refuses: a list not chaining to the
opening entry it scanned; a person or phone signed by too few enrollers, by
themselves, or by a removed enroller; a setting change with one signature.

## Open: the list's own rules

Two fresh reviews found holes that screens cannot fix. They are rules of the list
itself, and they will be designed from published designs, not by hand: Keybase's
signed chains and Merkle tree, the IETF key transparency work, WhatsApp's and
Signal's published key transparency, and the MLS architecture's authentication
service (RFC 9750). Read 2026-12-25; the recommended rule for each hole is in LIST-RULES-RESEARCH.md, awaiting a fresh review and Grey.

1. **Losing the only enroller's phone.** One enroller cannot sign their own second
   phone, so if their phone is lost nobody can sign again, and the thief holds a
   working enroller key. A deployment needs a way to start over, and a stolen
   enroller phone must be cut off without waiting for two more enrollers.
2. **The check at a distance** proves only the newcomer, so a server under someone
   else's control plus a phone call from a fake enroller gives a newcomer a fake
   list. Outside specialists are the most exposed.
3. **Held-back entries and forks.** The server can keep a removal, or a change from
   one signature to two, from some phones. Two enrollers signing at once both build
   on the same last entry. A stolen key can sign onto the list as it was before
   its removal.
4. **Which server holds the list: the group's internet-facing Tremulator server.**
   D2 gives the list to fhirant; D11 (amended 2026-12-08) says Tremulator needs the
   internet, each group runs its own internet-facing server, and D4 has that server
   order messages. So enroller sign-ins and the list go there, which an enroller in
   the capital can reach. Where this proposal says "main server" about the
   person's role and charting approval, it means the ground fhirant; for the list,
   it means the internet-facing one.

## Grey's question: who is blocked at 2 a.m.

Every new or reinstalled phone needs an enroller, two where two are set. D7 names
the risk: "One enroller asleep or out of signal blocks a consult." Consumer
messengers do not block: anyone can message at once, and each person may check a
contact's code later (Signal, WhatsApp). Whether an unchecked newcomer may message,
marked "not yet checked", or must wait, is a change to D7 and is Grey's to make.

Grey 2026-12-25: "I feel like they should wait for an enroller", and the answer
must come from research, not a guess. Research done (LIST-RULES-RESEARCH.md): every work tool surveyed makes a newcomer wait for an admin, and Matrix hides messages from unsigned devices. Recommendation: wait, as D7 says.
