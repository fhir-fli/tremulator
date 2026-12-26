# F01 build plan: two clinicians text one to one inside Scarab

Status: APPROVED (Grey 2026-12-25: "yes"). Building.

F01 (features.json): A signs into Scarab once, opens Messages, taps Start
chat, picks B from the staff list and sends "hello". B's list shows the chat
with 1 unread; B opens it and reads "hello". No second sign-in. The Bumblebee
step waits until Bumblebee carries messaging.

What exists: the Tremulator client (MLS keys, conversations, the mailbox on
fhirant), tested on laptops; Scarab's Messages tab with an empty list
(`conversationsProvider` returns nothing); F00 passing on the OnePlus.

## The gaps, found in the code (2026-12-25)

1. **Sign-in.** The mailbox sends one fixed bearer token from
   `POST /auth/login` with a user name and password
   (tremulator_mailbox `session.dart`, `Mailbox(token:)`). Scarab never has a
   password: the phone signs a JWT for the person who unlocked it and gets a
   five-minute token for them (fhirant `person_grant.dart`, RFC 7523; used by
   `MainServerSync.startAsPeople` through Scarab's `DeviceStore`). The mailbox
   must use that token, fetched again when it runs out, over the same pinned
   certificate.
2. **Who a message goes to.** The client opens a conversation with a device
   name (`Client.open(peerName)`, `mailbox.findDevice`). Scarab picks a
   person (their `urn:uuid` person id, Practitioner.identifier). A person may
   have more than one phone; RFC 9420 makes each phone its own member, so a
   chat with B adds every phone of B's.
3. **Where things are kept on the phone.** The client keeps messages in
   memory only (client.dart: "the app's own store is Gate 3's"). On the phone,
   the MLS keys and the messages go in the signed-in person's encrypted
   store, which locking closes, and never sync to the main server. Messages
   are deleted after the retention period (F18 builds the deletion; F01 only
   stores them where F18 can find them).
4. **The screens.** Start chat, the staff picker and the conversation are
   drawn and accepted (the-tinkering messages-v2, v3); Scarab has only the
   list.
5. **The test.** F00 sets up each phone but never joins a main server.
   F01's phones must join the test server and have their people approved, as
   a real phone does.

## The work, in order (one PR each, each tested before the next)

| # | Repo | Change | Proof |
|---|---|---|---|
| 1 | fhirant | The phone store gives a signed-in person's main-server token (and the pinned HTTP client) to another part of the app, as `startAsPeople` already gets it. No new grant, no new secret. | fhirant tests: a token for an approved person; refused while waiting; a fresh one after five minutes |
| 2 | tremulator | Mailbox takes a token source instead of a fixed token, asking again on 401 or expiry; `open` takes a person id and adds each of their phones; a Device names its person. | Laptop tests against the test server, seen failing first; all current tests still pass |
| 3 | tremulator | Keys and messages kept in a store the app hands in (encrypted by Scarab), not memory. | Restart test: a client reopened from its store reads old messages and keeps the conversation |
| 4 | scarab | Start the client when a person signs in, stop it at lock; Start chat, staff picker (Practitioners in the store with a clinical occupation, as messages-v2), conversation screen with text only (messages-v3 layout); list rows and unread count from the client. | Widget tests per screen; timing on the device (every screen instant) |
| 5 | scarab | `integration_test/f01_text_test.dart` and run_pair.sh joining both phones to the test server and approving both people. | Seen failing on the OnePlus and the emulator before #4 lands, then passing; F01 flipped |

Ticks (F02), offline (F03), notifications (F04), the patient line (F05, F07)
and groups (F19 on) are left out of F01, as the feature list orders them.

## Revision 2026-12-25: identity first

Step 2's "a Device names its person" was worked out in F01-WHOSE-PHONE.md and
withdrawn after a fresh review: trusting the server's list of a person's
phones breaks D7 ("Phones trust the signature, not the server"), and today's
client already adds any key package it is handed. So F01 needs the signed
roster (D7; feature F26) under it: an enroller signs the binding of a person
to each of their phones' signing keys; a phone adds another phone to a chat
only when a valid roster entry vouches for it, and checks the key package's
credential against that key. Enrolling needs an enroller's screen, so it goes
through the screen process (survey, prototype, fresh review, Miami screens,
Grey) before it is built. Step 1 (the token) stands.

## Who else this touches

- fhirant (step 1) is another session's repo: the change is ours, made in a
  worktree, offered to that session first (WORK-BOARD.md).
- Scarab sign-in and sync belong to Scarab security: step 4 only starts and
  stops the client at their sign-in and lock, and is sent to them before
  merging.
- Screens follow the accepted prototypes; Miami screens sees step 4 before it
  merges.

## Not settled here

- The record shape a message is kept in on the phone (a FHIR Communication
  in the local store, or the client's own table). To be read against
  DECISIONS.md and the FHIR Communication definition before step 3, not
  chosen now.
