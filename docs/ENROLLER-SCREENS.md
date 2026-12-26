# Who may message: the enroller's screens (proposal)

Status: PROPOSED 2026-12-25, not yet reviewed. Built from decision D7 (DECISIONS.md)
and the survey of 18 products (ROSTER-SURVEY.md). Nothing here is built.

## The problem in plain words

Before a phone sends a message to "Dr Okello, surgery", it has to know that the key
it is encrypting to really belongs to Dr Okello. If the main server told the phone,
anyone who broke into the main server could add a fake Dr Okello and read
consults. D7 (Grey, 2026-09-21) settles this: people called enrollers sign each new
person into a list, and phones trust the signatures, not the server. The deployment
chooses whether one or two signatures are needed. Every addition is visible to
everyone.

These screens are how that happens day to day.

## What exists today, and how this fits

- On a Scarab phone, anyone with "Can add people and set PINs" adds a person
  (people-v2). The main server's People screen (people-server-v1) lists each new
  person and change for an administrator to Confirm. fhirant keeps the person
  "waiting" until the main server approves them (person_grant.dart).
- That approval is made on the main server, so it is exactly the trust D7 says
  phones must not rely on for messaging.

**Recommendation: one approval, not two.** A new clinician should not need the
administrator's Confirm and then a separate enroller's signature: Grey 2026-12-20, about the consult stage,
"We don't want to duplicate work." The enroller's signature becomes the approval.
The main server accepts a person once enough enrollers have signed them, and shows
that on its People screen instead of its own Confirm button. This needs fhirant to
check enroller signatures: a work item for fhirant, offered to its session first.

## Who the enrollers are

- **The first enroller is the person who sets up the main server**, signing from
  their own phone. Survey: the person who creates the account or team becomes its
  first owner or admin in Bitwarden, Keybase teams and 1Password.
- Enroller is one ability on the signed list, held by named people, at any number
  of places (D7: "at a different university or in the capital").
- It is separate from "Can add people and set PINs", which is about one phone.
  Usually the same people will hold both; the screens say which is which.
- Adding or removing an enroller, or changing one signature to two, needs the
  higher of the two settings (D7). Survey: AWS puts changes to its approval team
  under the team's own approval; Citi puts changes to who may approve under
  maker-checker.

## Screen 1. The newcomer's waiting screen (their own phone)

Shown after someone is added on a Scarab phone and opens Messages.

- "Waiting to be added to messaging." Then who can do it: the enrollers by name,
  nearest first if known.
- A short code, 6 digits, and a QR, for the enroller to check. Survey: the waiting
  side shows a code or QR and which trusted device to go to (Signal, WhatsApp,
  Element, Keybase, 1Password, Apple, Bitwarden).
- Everything else in Scarab works while waiting. Only Messages waits.
- When signed: "You can now send messages." When refused: "Not added to messaging.
  Ask {enroller}." No reason shown on the phone (ours; the reason is kept in the
  record).

## Screen 2. The enroller's list (enroller's phone or computer)

In Messages, a row at the top only enrollers see: "3 people waiting to be added".
Opens a list: name, occupation and specialty, photo if one was taken, who added
them in Scarab, on which phone, when, and "needs 1 more signature" where two are
set.

## Screen 3. Checking one person

- Name, occupation, specialty, photo, who added them, phone, when.
- The check: scan the newcomer's QR, or ask them to read their 6 digits and type
  them, or compare the code on both screens. Advice line: "Check in person, or by a
  call to a number you already know." Survey: in person or another trusted channel
  (Signal, Element, Apple, Bitwarden, 1Password).
- Two buttons: "Add to messaging" and "Refuse". Survey: almost every product gives
  a named confirm and a named refuse.
- Refuse asks one line of why, kept in the record.
- **The photo is ours.** No surveyed product shows a photo to the approver (where it
  could be checked; see the survey's caveat). Grey 2026-12-18 wanted providers'
  photos; it helps the enroller see who they are adding.
- Can't approve yourself, and the person who added them in Scarab can't be the only
  signature when two are set. Survey: no self-approval in GitHub, AWS, Intune,
  Citi, Lloyds.

## Screen 4. The second signature (when two are set)

- Same screen, plus "Signed by {first enroller}, {time}".
- The second enroller does their own check: the code again, not the first
  enroller's word. Survey: the checker uses their own login and device (Citi, AWS).
- **Unsigned requests lapse after 7 days**; the newcomer is told and can ask again.
  Survey: Bitwarden admin approval 1 week, Intune 3 days, AWS 24 hours, GitHub none.
  7 days follows Bitwarden, the nearest product (people and devices, not payments);
  a 24-hour limit would lapse over one enroller's weekend off.

## Screen 5. What everyone else sees

- A list, "Added to messaging", in Messages settings: who, signed by whom, when;
  removals too. Every phone can see it (D7: visible, not an approval step).
- No chat message per addition. Survey: other members are mostly not told (Signal,
  Element, Apple); Wire is the exception. D7 asks for visibility, which the list
  gives without a message in every chat.
- In a chat, a person's details show "Added by {enroller}, {date}".

## A person's new phone (same person, not a new person)

- **The person approves it from their phone already in use**: scan a QR shown on
  the new phone, then confirm. No enroller. Survey: the same person approves their
  own new device in Signal, WhatsApp, Element, Keybase, 1Password, Apple, Google.
- Each chat they are in shows "{name} is using a new phone." Survey: key changes
  are announced to contacts (Signal, WhatsApp, Element, Keybase).
- Sending is not blocked. Survey: blocked only if the viewer had verified that
  person (Signal, Element); we have no per-person verify step, the enroller's
  signature stands in for it.
- **No phone left** (lost, broken): an enroller signs them in again, as for a new
  person, and chats show "{name} was signed in again by {enroller}". Survey: a
  reset is re-approved by a team admin in Keybase.

## Removing someone

- An enroller removes them from the list (the higher setting if they are an
  enroller themselves, D7). Every chat removes them at the next message; the
  chat shows "{name} was removed from messaging". Survey: revocation stops others
  encrypting to them (Keybase, Wire).
- A lost phone: the person or an enroller removes that phone only.

## Not decided here

- The 6-digit code length: unmeasured; Apple uses six digits for its own-device
  code. To be checked against how long a code must be to stop a guess in the
  time a request stays open.
- Where an enroller's key lives on a computer (the command centre): the installed
  app (D10), on the same rule as a phone.
- Wording, to be settled by using it, as with the People screen.

## How it will be proved

The prototype in the-tinkering, a fresh reviewer, the Miami screens session, then
Grey. After that, the build carries tests that a phone refuses a person signed by
too few enrollers, by a removed enroller, or by the server alone.
