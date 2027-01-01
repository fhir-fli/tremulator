# Current design

**This is where the design stands today, not a settled record.** Everything here
was decided in one conversation on 2026-09-20 and 2026-09-21 and is expected to
change. Each entry says what we chose and the reasoning, so that when it changes
we know what we are giving up. Nothing in it is frozen.

D5 is the exception: Grey has settled it more than once and it is not to be
raised again.

## D1. MLS, not Matrix. 2026-09-21

Key agreement is MLS, RFC 9420, through the `openmls` Dart package, which wraps
the Rust OpenMLS implementation and is **MIT**. The Rust crypto is compiled in
through flutter_rust_bridge and all six Flutter platforms are listed, web
included.

Why not Matrix: its Dart client is AGPL-3.0 and would make bumblebee and every
app that links it AGPL. Its group key management, the thing it does best, is
dead weight for one-to-one consults. Its calling code is described as
experimental by FluffyChat, the most-shipped client on it.

**This closes Q1.** Nothing in the stack is AGPL and the repo stays MIT.

Risk carried: the `openmls` Dart wrapper is one maintainer, 9 stars, created
2026-02-09, last pushed 2026-09-20. The Rust library under it is the mature
part. If the wrapper is abandoned we maintain our own, which is the same
generator run either way.

## D2. fhirant is the delivery service. 2026-09-21

Grey, 2026-09-21: *"I think fhirant is fine."* It gains four jobs, none of
which handle plaintext:

1. the roster, which is a Practitioner list it already understands, binding a
   clinician to their signing key;
2. each device's stock of key packages, so someone can be added while offline;
3. a mailbox holding messages for a phone that is off;
4. passing call setup messages.

Only public keys reach it. Every private key stays on the device. Read from
RFC 9420 section 10: a key package is a version and cipher suite, a public init
key, and a leaf node carrying an encryption key and a signature key, all signed
by the device.

Not chosen: atsign's atServers, which would mean running their server for a job
our own server can do. Not chosen: a purpose-built relay, which is one more
thing to run and patch.

## D3. A cloud fhirant is a peer, not a backup. 2026-09-21

Grey's call, and correct: if the ground server is offline or dead, the cloud
copy is the only one a remote consultant can reach.

## D4. The cloud server orders messages. The ground server owns clinical data.

MLS state is ordered. Each change to a conversation is a numbered epoch, and
two servers delivering the same changes in different orders leaves devices
unable to read each other. FHIR resources have no such constraint.

So the ordering authority is the cloud server, on the reasoning that the ground
link is the unreliable one and a consultant should not be blocked by it. **This
is reasoning from the design, not a measurement.** It is a Gate 2 experiment:
run both arrangements against the intermittent network profile and count
messages that fail to send.

Consequence, accepted: a deployment with no internet has no messaging to the
outside, which was already true. Two phones in the same tent with no internet
is a separate requirement, still open. *(2026-12-08: not a requirement; see
D11's amendment. This decision stands as first written.)*

## D5. Syncing clinical data is not hard here. 2026-09-21

Grey, 2026-09-21, after I had raised it repeatedly: last write wins, patch the
few fields that actually change, keep versions and timestamps, and conflicts
are rare and visible. That is the model. **Settled. Do not relitigate it.**
The exception is D4, which is about key state, not clinical data.

## D6. NoPorts does not help here. 2026-09-21

Read their documentation and repository on 2026-09-21. BSD-3, 283 stars, active.
Neither endpoint opens a listening port; both dial out to a relay that bridges
two TCP sockets, with the setup carried over the atProtocol and the traffic
carrying another AES-256 key.

It removes attack surface. It does not hide an IP address: the relay sees both
ends, with times, durations and volumes. Their "invisible to prying eyes" line
is about ports, not anonymity. The relay is self-hostable, which puts that
metadata in the deployment's hands.

No use for text, which already goes through a server, and none for calls, since
it bridges TCP and real-time media wants UDP. Keep it in mind for reaching a
machine rather than a person: a clinic laptop, a field server, an ultrasound
workstation behind a hospital firewall.

## D7. Multiple enrollers, and the deployment picks one or two signatures. 2026-09-21

Grey, 2026-09-21: *"I think multiple enrollers. Maybe we want to add folks at a
different university or in the capital or something. And I think we should allow
the group to choose. So we should make it possible with one or two people to
approve."*

- Several people hold the enroller role, and they need not be in the same place.
  One enroller asleep or out of signal blocks a consult.
- The enroller signs the new person's key into the roster. Phones trust the
  signature, not the server, so a compromised server cannot invent a consultant.
- Every addition is visible to the whole deployment: who was added, by whom,
  when. Visibility, not an approval step.
- The threshold is the deployment's setting: one signature or two.

Falls out of making the threshold configurable, and has to be built in from the
start: **changing the threshold requires the higher threshold, and so does
removing an enroller.** Otherwise one enroller sets it to one and adds
themselves.

Settled 2026-09-21, same conversation. Thresholds are per category and every one
of them can be set to a single signature, **including access to the protection
cases**. Grey: *"Some groups may not want that much trouble to access records.
So as I said, we should have the ability to only have one signature to reach
protection cases."* A rule that blocks care at 2 a.m. is worse than the risk it
removes, and that is his call to make.

What carries the accountability instead, at no cost to the clinician: whatever
the threshold, both the enrollment and the access to a restricted record are
recorded and visible to the deployment. Nobody is slowed down, and the question
can still be answered afterwards.

## D8. Messages are throwaway. 2026-09-21

Grey, 2026-09-21: *"I think we can throw it away."* The channel is not part of
the patient's record. Messages are deleted on a schedule the deployment sets.

What the guidance says, and it all says the same thing: the message is
transient, the clinical decision goes into the record, then the message is
deleted.

- **ICRC, Handbook on Data Protection in Humanitarian Action, 2nd edition
  (2020), chapter on mobile messaging apps.** Read verbatim 2026-09-21 from the
  PDF. Section 11.4: *"Humanitarian Organizations should also consider having a
  retention policy concerning the exchanges of information or "chats"
  themselves and delete the chat history at regular intervals to ensure data
  minimization."* Section 11.6: *"it is recommended that Humanitarian
  Organizations also consider having clear policies on deleting chats at
  regular intervals, once the necessary data have been extracted."* Section
  11.2.4.2: privacy *"is better served when the contents of messages are
  delivered to a user's device and deleted from the app company's servers after
  they are read."* Caveat: the chapter is about organisations messaging the
  people they serve, not clinicians messaging each other.
- **NHS England, guidance on mobile and instant messaging in health and care
  settings (2018).** Not read verbatim: the site returned no content to an
  automated request on 2026-09-21. Two news reports from 2018 and the search
  summary agree that it says messaging does not replace the record, clinical
  decisions are transferred to the record as soon as possible, and the original
  messages are deleted. It also asks for the ability to wipe a lost device
  remotely.
- **Grady Health System** (Chandra et al, J Med Syst 2023;47(1):56), via the
  OpenEvidence summary Grey pasted, not read directly: not part of the legal
  record, purged every 72 hours, and not to be used for critical information,
  urgent results or peer-review content.
- **Mars, Morris and Scott**, J Telemed Telecare 2019;25(9):524-529, via the same
  summary: no mandatory national guideline for clinical instant messaging
  exists, only advisories.

What it means for the build: nothing extra. "Transfer the decision to the
record" means document the way clinicians already do. Grey, 2026-09-21: the chat
is the discussion; the consultant writes the official recommendation as a note
anyway, and the field team writes notes at least daily. There is no extraction
feature to build. An earlier draft of this entry said there was; that was wrong.

The purge itself stays simple, since each device holds its own history and the
server keeps nothing once a message is collected.

This also resolves the HIPAA emergency-access conflict in THREAT-MODEL.md: the
record, not the channel, is the source of clinical information.

## D9. The sender sees that a message was delivered and seen. 2026-09-21

Grey, 2026-09-21: *"yes, I want a confirmation something was seen."*

From the OpenEvidence summary Grey pasted, not read directly: the American
Academy of Pediatrics (Webber et al, Pediatrics 2019;144(1):e20191359) cautions
that electronic communication should not drive care decisions without
closed-loop confirmation of receipt.

Two states per message, shown to the sender: delivered to the recipient's phone,
and seen by the recipient. The receipts travel through the same encrypted
channel as the messages.

**Built 2026-12-13 (tremulator_client), Grey's go the same day.** Formats
from the IETF, read in full before coding: every chat message is MIMI
content (draft-ietf-mimi-content-10, Nov 2026, working-group draft), whose
message id (section 3.3) names it; the ticks are MIMI message status reports
(draft-mahy-mimi-message-status-02, Nov 2026, an individual draft, not
adopted by the working group), delivered = 1 and seen = 2, batched per
conversation. Both drafts' printed examples are tests
(`test/content_test.dart`). Carrying a report as the body of a MIMI content
message is our choice; neither draft says how a report travels.

- A tick also carries the time the recipient's phone shows for the message,
  and the sender's phone shows that time (2027-01-01; our own extension, in
  the range the content draft leaves to private use). Otherwise a lost
  answer from the server left the two phones with different orders.
- The phone ticks delivered on its own when it collects a message; seen is
  the app's call (`Client.markSeen`), made when the message is shown. A
  report gets no tick back.
- A tick that meets an outage stays queued and goes when the link is back;
  a report whose answer was lost goes again as the same blob, unless the
  epoch moved meanwhile, when the same report (same bytes, same message
  id) is encrypted again. A member who reads both copies drops the second
  as a duplicate, so a rewrite is never taken for a status change. The
  draft has no resend rule: its section 9.1 lists a message id "which
  duplicate[s] another message ID already encountered" among values that
  "most likely represent malicious messages" and "should be logged and
  discarded". Ours logs it (`duplicate`) and discards it; another MIMI
  client would do the same, and might also count it as an attack. A phone that cannot
  encrypt to the conversation five times in a row (no other outcome
  between) drops its ticks there (logged `ticks-dropped`); a moment's
  failure, such as during a rejoin, is retried. Any other failure (a dead
  link, a server refusal, an answer that is not the server's) is retried
  every `collectRetry` for as long as it lasts, with no cap.
- A repeat of the status last handed on for a message is not handed on
  again; a change is, back as well as forward (status-02 section 3:
  "delivered, then read, then unread"). Ticks still waiting when the
  client closes are counted (`ticks-lost-at-close`). Delivered
  ticks from a collect wait for its catch-up of every conversation; how
  long that adds on a slow link is unmeasured. The lab client marks each
  message seen as it arrives, so its delivered ticks probably go with the
  seen ones from `markSeen`'s flush, before the catch-up (not measured),
  and the 24-hour run's `tick_delivered_median_ms` would not show that
  wait.
- Ticks are encrypted, but **the server can probably tell a tick from a
  message**: MLS padding is off (openmls default `padding_size` 0), a
  one-tick report is always the same length, and it goes just after the
  phone collects. Padding is not set; doing so is a separate change with a
  byte cost to measure.
- A resend reuses one blob and one server record (`Mailbox.send`
  `uploadKey`) while the first copy waits; text24a showed a resend after a
  lost answer arriving twice. A resend after the receiver has collected
  (the collect deletes the first copy) is stored again and reaches the
  receiver as a replay, which MLS refuses: shown once, logged
  `undecryptable`. The id check drops the other kind of copy, the same
  message encrypted twice.
- **Found 2026-12-13, fixed the same day for messages and ticks:** a
  message written by a phone that had not yet seen another member's key
  refresh was lost. Measured before the fix: Alice refreshes, Bob sends
  before collecting, Alice logs it `undecryptable` and never shows it
  (openmls `max_past_epochs` defaults to 0, so no member keeps the old
  epoch's keys). Now `Client.deliver`, which every message and tick report
  goes through, first asks the server for a commit beyond the phone's
  epoch; if there is one it walks forward, and if the epoch moved since
  the message was encrypted it encrypts the same MIMI content again under
  the same message id (logged `resealed`). A member who reads an old copy
  and a new one drops the second by its id. Catch-ups run one at a time
  per conversation: a send's and a collect's at once otherwise applied the
  same commit twice and the phone rejoined (measured: the test fails
  without it). Tests: `packages/tremulator_client/test/epoch_test.dart`,
  each seen to fail with the fix removed. Cost: one more read per message
  (a 1:1 message is now two requests, not one); its bytes on the main
  server are unmeasured.
- **Closed 2027-01-01** (left open here until then): a commit that
  reached the server after the check and before the message did still lost
  the message, the sender shown it as sent. Once the server has a message,
  tick report or call setup, the phone now asks again for a commit beyond
  the epoch it was encrypted in. If one was stored first, it is encrypted
  and sent again under the same message id (logged `crossed-key-change`).
  Only then is a message shown as sent. One stored before the commit is
  read, since a phone reads what waits before it moves on. Members still
  keep no past epoch's keys (`max_past_epochs` 0; Wire keeps three), so
  nothing is given up of what a key change protects. Cost: one more read
  per send (a 1:1 message is now three requests); its bytes unmeasured.
  Tests: X in `packages/tremulator_client/test/review46_test.dart`, each
  seen to fail with the check off.
- **Found 2026-12-13 by review, fixed the same day:** a phone whose own
  commit never reached the server (a refresh or a rejoin whose sending
  failed after the phone had moved to the new epoch) lost every later
  message, silently and for good. Reproduced before the fix: Alice's sends
  fail during `refreshKeys`; the link comes back; everything she sent
  after was `undecryptable` to Bob, and her log showed no `out-of-step`.
  Now a commit the phone applied is kept until the server answers (kept
  before the member lookup, which can fail on the link too), and the next
  catch-up offers the same bytes again (`commit-reoffered`); every send
  runs one while a commit is kept, and so does every key refresh, before
  it makes a new change (otherwise the server could hold the epochs either
  side of the lost one and not it, and no member could follow). The
  self-check after the re-offer tells whether the epoch is the phone's own
  (answer lost: nothing more to do) or a rival's (rejoin). The kept
  commit is in memory only, so after a restart the self-check finds the
  server holds no commit for the phone's epoch and rejoins from the newest
  one it does hold (`commit-missing`); each conversation's first send or
  refresh after start runs that check. Two group states can then share an
  epoch number, so a message is re-encrypted when the confirmation tag
  differs, not only the epoch. A send's check and re-encryption, a key
  refresh from its catch-up to its offer, and every catch-up hold the
  conversation's lock, one at a time; the sending itself does not. So a
  slow link can now hold a collect's catch-up behind a send's commit check
  or a refresh's offer, for up to one request timeout (30 s) each; the
  sending loop itself holds nothing. Without the lock on the send, a
  refresh that landed between its check and its encryption left the
  message in an epoch the server did not hold (found in review). A
  rejoin's commit is kept the same way as a refresh's. Tests in
  `packages/tremulator_client/test/epoch_test.dart`; 14 parts of the fix
  were each removed in turn, and every removal fails at least one test
  (`packages/tremulator_client/tool/epoch_mutations.py`, run 2026-12-13).
  Not covered: groups of three, where a joiner could see an adder's
  in-flight commit as missing and rejoin needlessly, are untested. A
  phone at epoch 1 has nothing to rejoin from; there the others joined by
  welcome at epoch 1, so they are in step anyway.
- **Found 2026-12-13 by the third review, older than these fixes; fixed
  the same day (held changes):** while a phone's own commit was held back
  (its offer failed, the link down), the others kept writing in the epoch
  the server holds, which this phone had already left; when its link
  returned it could not decrypt those messages, logged `undecryptable`
  and deleted them, and the sender was told nothing. Measured before the
  fix: both tests below fail on main 17f649f4 (Dana reads nothing of what
  Bob sent during her outage). The cause was ours, not the library's: we
  made changes with the wrapper calls that apply them at once
  (`self_update`, `add_members`), against RFC 9420 section 14, read
  verbatim 2026-12-13: "The generation of Commit messages MUST NOT modify
  a client's state, since the client doesn't know at that time whether
  the changes implied by the Commit message will conflict with another
  Commit or not. Similarly, the Welcome message corresponding to a Commit
  MUST NOT be delivered to a new joiner until it's clear that the Commit
  has been accepted." openmls_dart 3.3.0, the version we lock, already
  offers the held form (`flexibleCommit` with
  `FlexibleCommitOptions.keepPending`); this entry said earlier that only
  a library change or past-epoch keys could close it, which was wrong.
  Now every change (`Conversation.add`, `remove`, `refreshKeys`) is held:
  the phone stays in its epoch, reads and writes there, and applies the
  change (`Conversation.confirm`) only when the server takes it. Refused,
  the catch-up applies whichever commit the server holds: a rival's
  (which drops the held one, openmls `merge_staged_commit`), or its own
  whose answer was lost (the library will not process its own commit, so
  the client applies the held one and checks its tag against the
  GroupInfo beside the server's copy). No past-epoch keys are kept, so
  nothing changes for a stolen phone. Holding the change alone fixed only
  one order (review 2026-12-13): if the phone's first act after the link
  returned was a send or a refresh, its catch-up applied the change before
  any collect, and what the others wrote during the outage was again
  unreadable and deleted; the same happened with no outage when a phone
  refreshed before collecting a waiting message (both measured: lost on
  17f649f4 and on the first version of this fix). Now, before the phone
  leaves an epoch (its own change taken, or another's commit applied), it
  reads every message waiting for it in that epoch (`Client._drain`): one
  more read per epoch moved through, more if more than a page (200) waits;
  every page is read before any is handled, since what is skipped (other
  conversations, other epochs) stays on the server (second review: past
  100 waiting the rest were lost). Each page starts from the last one's
  stored time (`_lastUpdated=ge`), not from a position: read by
  position, an acknowledgement this phone made meanwhile (a collect,
  another conversation's drain, or one that timed out here and landed
  late) shifted the next page past an unread blob (third review: two
  lost; counting acknowledgements did not close it, fourth review: one
  that timed out is invisible to the count). The end is the server's last page
  (no `next` link), not a short page: fhirant returns at most 500 however
  many are asked for, and ending on a short page lost the rest (fifth
  review: 10 of 510). A full page with nothing new means more than a page
  share one millisecond; the next read asks for twice as many. Past what
  the server returns (more than 500 in one millisecond, which fhir_db
  makes when the server's clock is behind its last stamp: it stamps each
  write 1 µs after the last), that millisecond is read by position after
  the last page (a write while the clock is behind lands in it, not after
  the drain's place; sixth review), again until a read finds nothing new. Not caught: an acknowledgement landing during that
  last read, which needs both at once. Within one millisecond fhirant
  lists blobs by id, a random UUID, and a message more than 5 generations
  behind the newest read was refused (openmls
  `sender_ratchet_max_out_of_order`; 1000 since 2026-12-31), so the drain and every collect
  read every page first and handle them in stored-time order to the
  microsecond, which fhir_db stamps at least 1 µs apart (`versionStamps`,
  read, not measured: in the 510-blob test each write took its own
  millisecond; measured there, fhirant reports microseconds and the
  stamps rise in write order). Sixth review: 5 of 5 runs lost messages
  read in the server's order; seventh: a collect that sorted one page of
  100 at a time handed 100 of 120, and the next collect refused most of
  the rest as too old (20 in one run, 18 in another). A collect now
  hands nothing on until every page is read: one failed read of a large
  backlog (more than one page, 200) means the whole collect is tried
  again after `collectRetry`, nothing lost (eighth review: 0 handed, then
  120 of 120 on the retry); how often that costs time on a real link is
  unmeasured.
  A drain at epoch 0 (a start) reads nothing. If that read
  fails after the server took
  the phone's change, the change stays held and the next catch-up applies
  it (`apply-deferred`); the caller is not told it failed. Starting a conversation now offers
  the commit first and sends the welcome only after the server took it;
  if the offer fails the start fails and nothing is left. If only the
  welcome fails, the conversation stands and the welcome goes again at
  its next catch-up (`welcome-failed`, `welcome-sent`); in memory only, so
  a restart before then leaves a conversation the peer never joins. If the
  first copy did arrive (only its answer was lost) and the peer collected
  it, the second is stored again and the peer logs it `undecryptable` (its
  key package is spent), as for a resent message; the conversation is not
  affected.
  After a restart
  the held change is still in the key store (tried: closed and reopened,
  2026-12-13, and `packages/tremulator_keys/test/key_store_test.dart`)
  but its bytes are not, so the first catch-up drops it
  (`Conversation.discard`) unless the server holds it, in which case it
  is applied. A rejoin cannot be held (the wrapper's external join
  applies at once), so the rejoin keep, re-offer and `commit-missing`
  above stay for rejoins only; a rival commit no longer makes a phone
  rejoin. If reading a rival's commit fails for any other reason while a
  change is held, the phone applies its own, finds the tag differs, and
  rejoins: the same end as before, by a longer road. Tests:
  `packages/tremulator_client/test/epoch_test.dart` ("the other's
  messages sent while the change is held…" in each order, "…after their
  own change…", the restart tests, the start and welcome tests) and
  `packages/tremulator_keys/test/conversation_test.dart`. The removal
  script now has 34 parts (`packages/tremulator_client/tool/epoch_mutations.py`,
  one test file at a time); full run of 2026-12-14: 33 fail at least one test, none ran past the limit. A run past the
  script's 600 s limit counts as failing (once, on 2026-12-13, the drain's
  paging removed hung the suite; run alone it failed its test in the
  normal time). The one that does not fail: a refresh that holds the lock
  only for its catch-up, not from making the change to offering it. With
  held changes a send waits on the same offer anyway (it re-offers a
  change still unanswered), so what that lock still covers is the moment
  between making the change and recording it; kept, untested.
- Open: the tick queue and the ids already seen are in memory, so a phone
  restarted mid-outage forgets unsent ticks; the app's own store is Gate
  3's. Not tested yet: a group of three or more.

## D8, addendum: the purge destroys keys. 2026-09-21

Same summary: the American Psychiatric Association's telepsychiatry resource
document (Recupero and Fisher, 2014) warns that messaging systems keep copies
users believe are deleted, and that forensic recovery is often possible. So a
purge destroys the encryption keys for the purged messages, which makes any
leftover copy unreadable, rather than only deleting records. Gate 3 already
tests it by inspecting the phone's storage and the server afterwards.

Also from that summary, and deliberately **not** built into the software: the
Joint Commission's position against orders by text, and restricting chat to
non-critical coordination. Both are deployment policy, each group's to write.

## D10. Every platform Flutter builds for; installed app, not web. 2026-09-21

Grey, 2026-09-21: requiring consultants to install the app is reasonable, and
all FHIR-FLI software targets every platform, phone first, with a laptop usable
whenever one is to hand. Web is questionable.

- Android, iOS, Windows, macOS and Linux. `openmls` lists all five, plus web.
- Store distribution is required on phones: iPhones effectively install only
  through the App Store, and ringing a closed app needs Apple's and Google's
  push services.
- Web is not planned. A browser is a weaker place to hold private keys and a
  closed tab cannot ring.
- Known snag, unmeasured: some hospitals manage staff personal phones with a
  work profile that blocks unapproved apps. A consultant behind one could not
  install. A desktop install on their own laptop is the fallback.

## D11. Each group runs its own. 2026-09-21, amended 2026-12-08

**Amended 2026-12-08, Grey:** Tremulator does not run locally. *"we've said
the point is that it won't run locally. NOT the overall server, not fhirant,
not bumblebee, those will and should. But tremulator is to connect with
specialists."* So:

- Tremulator needs the internet. Its job is reaching specialists elsewhere;
  messaging between phones on the same site network is not a requirement.
- Each group still runs its own Tremulator server (FHIR-FLI runs none), on
  hosting reachable from the internet. That server is required for
  Tremulator. The ground fhirant, Bumblebee and Scarab still run locally,
  with or without the internet, as before.
- D4 stands as first written: the internet-facing server orders messages.
  The bullet below that moved ordering to the ground server is withdrawn.
- The no-internet ringing notes below (Local Push Connectivity, a foreground
  service to the ground server) are no longer needed for Tremulator.
- Where the law keeps health data in the country (D15: at least Kenya,
  Slovenia, the UAE and Zambia), the group hosts that server in-country.

The 2026-09-21 text follows as it was decided then.


Grey, 2026-09-21: *"no, fhir-fli should not run it. each group should run their
own. IMPORTANT, I want this to be able to run completely locally. So cloud is
nice, and will probably be generally used, but I don't want it to be required."*

- The ground fhirant is the only required server. The cloud fhirant is optional.
- **D4 changes accordingly:** the ground server orders messages by default. A
  deployment that runs a cloud peer may choose to have it order conversations
  that include outside consultants. Which, is measured in Gate 2.
- Ringing a closed app with **no internet**, looked up 2026-09-21:
  - iOS: Apple's Local Push Connectivity (iOS 14+, `NEAppPushProvider`) lets an
    app hold a connection to its own server on named Wi-Fi networks and receive
    pushes, VoIP calls included, without Apple's push service. Built for
    hospitals, ships and campuses. It needs a restricted entitlement requested
    from Apple. A Flutter package, `local_push_connectivity`, exists; not
    evaluated.
  - Android: a foreground service holding a connection to the ground server.
    No Google service involved.
- Ringing a closed app **over the internet** is unresolved. Apple's and Google's
  push services only accept messages signed with keys issued to whoever
  published the app. See QUESTIONS.md.

## D12. One app, one wake-up relay run by FHIR-FLI, and nothing else. 2026-09-21

Grey, 2026-09-21: one published app that each group points at its own servers,
not an app per group. And the relay is its own program: *"where this is all it
does, the only thing it ever does."*

Why a relay exists at all, from sources read 2026-09-21:

- **Apple, "Establishing a token-based connection to APNs"**: pushes are signed
  with a key from the publisher's developer account, tied to its team ID and
  the app. Only the publisher can wake the app on an iPhone. The key is
  team-scoped, so handing it to groups would also let them push to every other
  app in FHIR-FLI's account.
- **Matrix push gateway specification v1.17**: the published design for one app
  over many servers. Push is *"managed by a distinct entity called the Push
  Gateway,"* drawn as run by the app developer, between each homeserver and
  Apple or Google.
- **FHIR R5 Subscription, payload types**: *"systems SHOULD use the minimum level
  of detail consistent with the use case."* Its `empty` type carries nothing,
  and details are fetched separately.
- **Senator Wyden's letter, December 2023**: governments have requested push
  records from Apple and Google. Apple now requires a judge's order. On an
  iPhone, Apple sees every wake-up whatever we build.
- Epic's own design could not be found publicly. Epic publishes Haiku, so by
  Apple's rule it must run the equivalent. That is a deduction.
- No HHS guidance on push notifications was found. OWASP's mobile standard says
  keep sensitive data out of notifications.

The relay:

- Its own program, not part of fhirant. It holds the Apple key and nothing else.
- Takes "wake this device" from a group's server and passes it to Apple. No
  message content, no names, no patient.
- Stores nothing and logs nothing.
- Only for iPhones over the internet. Android rings through UnifiedPush, which a
  group can host itself (Dart package `unifiedpush` 6.2.0). On the local network,
  iPhones ring through Apple's Local Push Connectivity and never touch it.
- If it is down, iPhones stop ringing over the internet; messages and calls
  still arrive when the app is next opened.
- It is **the one exception to D11**: FHIR-FLI runs this and nothing else.
- A group that will not depend on FHIR-FLI can publish its own build of the MIT
  app under its own Apple account and run its own relay.
- Not Firebase: Grey does not want wake-ups passing through Google.

## D13. Wake-ups go to an address each device registers. 2026-09-21

The architecture choice that avoids regret: the group's server has one wake-up
behaviour for every device. At enrollment each device registers an address;
when that device must be woken, the server sends an empty wake-up to it. (On
iPhone the push carries the fixed alert text "New message", "New consult
request" or "Incoming call", never a name or patient. Apple's documentation:
"You can't modify silent notifications"; read in LOCK-SCREEN.md,
2026-12-16.) What
sits at the address is the device's business. This is the UnifiedPush model,
an endpoint the server posts to, so it follows a published design.

Methods behind the address, and which is the default:

| Device, network | Method | Default |
|---|---|---|
| iPhone, internet | FHIR-FLI's wake-up relay (D12) | yes |
| iPhone, local Wi-Fi | Apple Local Push Connectivity | yes |
| Android, anywhere | the app's own kept-open connection to the group's server | yes |
| Android, anywhere | UnifiedPush through a group-hosted ntfy | option |
| Android, anywhere | Google's push, if a group ever wants it | not built by us |

Why the kept-open connection is the Android default: no extra app for users,
no Google, and the same mechanism on the local network as over the internet.
Cost: Android shows a permanent notification while it runs, and battery use is
**unmeasured**. Gate 2 measures it; if it is poor, UnifiedPush becomes the
default with no change to the server.

Why not Google by default: Grey does not want wake-ups passing through Google.
Standard Android push runs through Google Play services. UnifiedPush's own FAQ
confirms that avoiding it means users install a separate push app.

## D14. The relay is written in Go. 2026-09-21

Its one job is signing requests to Apple with the key (ES256 JSON web tokens).
In Dart the standard package, `dart_jsonwebtoken` 3.4.1, signs through
pointycastle in pure Dart, which step 1 of DESIGN.md rules out. Go's standard
library signs in well-reviewed code, and Go is built for small network
services. Candidate library: `sideshow/apns2`, MIT, 3,189 stars, last pushed
2025-07-22. Grey has written some Go.

The exception to "everything we write is Dart" is this one program.

## D15. Defaults checked against all 195 countries. 2026-09-21

Grey, 2026-09-21: HIPAA plays no role, since patients are not treated in the
United States. *(Superseded 2026-12-08, Grey: the Miami group is required to
be HIPAA compliant, he thinks because it works in Puerto Rico, and wants it
for its international work too. HIPAA is a requirement for that group.)* Rather than wait for a first deployment, check every country and
set defaults by where most lean. Full table and method:
[research/countries/](../research/countries/README.md).

What the defaults are, and the count behind each:

- **Ground server required, cloud optional**, unchanged. *(2026-12-08: for
  fhirant, Bumblebee and Scarab. Tremulator needs the group's internet-facing
  server, kept in-country where the law below requires it; D11 amended.)*
  At least 10 of the 146
  countries DLA Piper covers require data to stay in the country (6 in general,
  4 for health data: Kenya, Slovenia, the UAE, Zambia). The ground server
  satisfies all of them; a group there keeps its cloud peer in-country or runs
  without one. The count is a floor: DLA's summary missed Kenya's health rule,
  found only by reading Kenya's regulations directly.
- **Clinical content is sensitive everywhere.** Health data is a sensitive
  category in 123 of 146.
- **Encryption is always on and cannot be switched off.** 13 countries have
  widespread encryption restrictions and 23 have licensing or registration
  rules; they are listed for checking before a deployment. For 106 countries
  the encryption map has no information.
- **Sending clinical content abroad is the use case**, and it is a regulated
  transfer in 131 of 146, allowed on conditions in nearly all. The legal basis
  is the deploying group's to establish; nothing in software turns it off.

Not covered by DLA at all: 49 countries, including Afghanistan, Iraq, Malawi,
Somalia, South Sudan, Sudan, Syria and Yemen. Before deploying anywhere, the
group reads that country's actual law.

## D16. Gate 2 is the first real version, not a throwaway. 2026-10-06

Grey: "I don't like to repeat work." The earlier plan called Gate 2 a
throwaway test build ("nothing merged"). That was convention, not need. The
design does not change if the libraries hold, so the code that talks to the
encryption library, stores messages on our server and sets up a call is the
same code the finished app needs, and it is the code the Gate 2 numbers are
measured on. Rebuilding it would leave the real app unmeasured.

- Gate 2 code is written in this repo, under the normal quality gates, and kept.
- It omits login, enrollment, user interface, purge and backups. Those are
  Gates 3 to 5.
- The one library at real risk of replacement is `openmls` (one maintainer,
  9 stars). Everything that touches it stays in one folder so a swap is
  contained.

## D17. Sound and video travel as separate streams. 2026-11-01

Chosen from the standards and our measurements (E7), not by preference.

What happens with one stream. The phone holds sound back so it lines up with
the picture (RFC 8830 Appendix A: one MediaStream imposes synchronization).
libwebrtc updates that hold once a second and skips the update whenever no new
video has arrived (`video/rtp_streams_synchronizer2.cc`, `UpdateDelay`, read
2026-11-01 at main). Removing the video stream does not reset it either
(`call/call.cc`, `ConfigureSync`, only re-checks video streams). So once video
stops, the last hold stays for the rest of the call. The app cannot lower it:
NetEq plays at the larger of the sync hold and the app's own setting
(`modules/audio_coding/neteq/delay_constraints.cc`,
`UpdateEffectiveMinimumDelay`). Measured on P1 after video stopped: sound held
558-1,154 ms (calls29) and 466-1,375 ms (calls31) where the network needed
40-100 ms. Closing the stopped video properly (calls31) did not end it: held
in 3 of 6 calls, against 4 of 6 without.

What the standards say.
- ITU-T G.114 (05/2003) §4: one-way delay should not exceed 400 ms; under
  150 ms most uses are unaffected.
- ITU-T G.1010 (11/2001) Table I.1, videophone: under 150 ms preferred,
  400 ms limit, and sound and picture within 80 ms. Note 4 calls these
  long-term targets that current technology may not meet.
- 3GPP TS 26.114 V19.3.0 §6.2.6: tight sync "is not necessary for all types of
  MTSI sessions"; its example is sharing a camera view during a voice call,
  where the sender may relax sync. The default is to sync. §8.3: the video
  buffer should "maintain synchronization with speech", i.e. video follows
  speech.
- ITU-R BT.1359-1 is for broadcast, not calls: sound ahead of picture is
  noticed from about 45 ms and unacceptable past about 90 ms.
- American Telemedicine Association (ATA): all 14 listed practice guidelines
  plus the core guidelines and the 2018 and 2022 APA/ATA telemental health
  papers read (the 7 member-only ones from copies Grey supplied, kept out of
  git). None gives a lip-sync or delay number. What they say:
  - Child and adolescent telemental health (2017): "Sufficient bandwidth is
    needed to minimize the time delay in verbal transmission so that the
    provider can readily assess any anomalies of the child's language use,
    speech and prosody."
  - Videoconferencing-based telemental health (2009): "High-quality audio is
    essential"; "The ITU standards that shall be used comprise the H (video),
    G (audio) and T (data) series". Teledermatology (2016): H.323, G.711.
  - Teleburn: "uninterrupted two-way audio during live video consultations";
    "Freeze-frame capture should be used when connection speed is low".
  - Primary and urgent care (2014): the backup plan may include "completing
    the encounter by voice only". TeleICU (2016) accepts "one-way visual
    surveillance with audio support via traditional phone access", i.e.
    sound and picture on separate, unsynchronized paths.
  - Telestroke (2017): "real time, two-way audiovisual solutions with minimal
    latency". Core, online mental health, urgent care, teleburn: 384-512 kbps
    and software that adapts to changing bandwidth.
  - Nothing on sync or delay: home telehealth, essentials guide (2023),
    ocular telehealth (2020), telepathology (2014), telerehabilitation (2026),
    telemental health best practices (2018, 2022).
- RACGP's video-consult guide suggests moving sound to a telephone on a poor
  link, which is sound and picture unsynchronized.

Why separate. With video stopped there is no picture to line up with, so the
hold breaks G.114's 400 ms limit for nothing. Separate streams ended it in
6 of 6 calls (calls29) and 12 of 12 (calls30), and cut voice delay while video
plays by 67-174 ms on P2/P3, same round and profile paired (calls30: 284-851 ms
against 385-1,012 ms).

What we give up. While video plays the picture trails the sound by 93-199 ms
on P2/P3 (calls30, 12 of 12 calls), past G.1010's 80 ms and BT.1359's 90 ms.
One stream kept it within -81 to +25 ms. This fits 3GPP's own example of when
to relax sync, and Gate 4: "Audio must survive when video cannot."

What would meet both while video plays and after: libwebrtc resetting the hold
when video stops. That is an upstream defect. Fixing it ourselves means
building our own WebRTC for every platform instead of flutter_webrtc's
prebuilt one; a separate work item, and even then sync would still add the
67-174 ms above while video plays.

Already reported upstream (searched 2026-11-02, `lab/tool/webrtc_issue_search.py`
and `webrtc_issue_read.py`: 28 queries on issues.webrtc.org, which also
returns Chromium and Android issues, 863 issues read by title; WebRTC Gerrit
by file and bug; discuss-webrtc; GitHub). Issue 489157997, "A/V sync delays
become permanently frozen when either audio or video stream stops receiving
packets", filed 2026-03-03 by a Zoom engineer (Chrome 145), names the same
early return in `UpdateDelay` and the same symptom, both directions; no
assignee shown, last change 2026-03-27. A fix, Gerrit change 460381 "Fix
frozen A/V sync delays on stream starvation" by Johannes Kron (WebRTC team),
2026-03-26: after 5 s with no packets on one stream it sets the other's sync
minimum to zero. It passed its dry run but has no reviewer, no vote and no
bug link, and has not moved in seven months. Change 499321 (merged
2026-10-30, sync moved to the network thread) keeps the early returns. Older
relatives, not the same defect: 42230254 (Chrome 46, no incoming video ->
no audio rendered), 42222014 (Chrome 84, audio pause -> sync drifts > 30 s),
42224217 (Chrome 100, local pause/play drift). Earlier public notes that one
stream costs latency and separate streams avoid it: discuss-webrtc
"Chromium audio/video sync leads to unexpected latency" (2022) and "How to
disable audio and video sync in chrome recive side" (2021-2025), neko #339.
Our measurements were posted on 489157997 on 2026-11-03, asking for 460381
to be reviewed (text in git at `58d3bf1`, `WEBRTC-COMMENT.md`).
`Calls.closeStoppedVideo` (734ccbe) failed its test and comes out.

Confirmed 2026-11-02, calls32 (12 calls, P1 and P1-blocked, the lab tapping
"try video again" 60 s after each stop; `results/calls32-off-hold.jsonl`):
sound held more than 100 ms above the network's need in the second half of
a video-off minute in 0 of 22 such minutes with separate streams, 15 of 23
with one stream. Voice delay median (clicks) on P1: 696-811 ms against
1,588-2,592. Tap to picture back: median 1.7 s (0.7-10.4) and 1.4 s
(0.7-27.4). Not settled by it: each video burst on a weak relayed link
leaves the network itself needing 1.0-1.6 s of buffer for 1-2 minutes
(calls31, no taps), in both arms, so a tap on such a link costs late voice.

Tap cost measured 2026-11-03, calls33 (6 calls, P1-blocked, field relay,
separate streams; three pairs, the lab tapping 60 s after each video stop
against nobody tapping; method and prediction fixed before the run in
`lab/gate2/e7_tap_cost.py`; `results/calls33-tap-cost.jsonl`). Bob's sound
playout target after the first stop, tap against no tap: 1,552 vs 1,220 ms,
1,020 vs 100, 1,502 vs 100. The prediction (tap arm over 300 ms higher in
every pair) held in all three. Share of intervals with the target over 1 s:
1.0/0.53/0.97 vs 0.56/0.27/0.0. Voice delay median (clicks, whole call):
6,160/1,869/2,776 ms vs 1,604/672/621. Clicks heard of 29: 16/20/22 vs
20/27/20. Taps per call 3-4. So on a weak relayed link each tap costs
seconds of late voice for the following minute or more; the first video
start (automatic, before any tap) already costs it in pair 1.

Suspending video below its lowest rate, 2026-11-09, calls34 (one pair,
P1-blocked, field relay, tap 60 s after each stop;
`Calls.suspendVideoBelowMinimum`, libwebrtc `googSuspendBelowMinBitrate`;
`results/calls34-suspend.jsonl`). With it / without: Bob's sound playout
target from the first video start 160 / 1,140 ms (over 1 s 0% / 73% of
the time); voice delay median 702 / 2,001 ms, max 1,039 / 19,458; clicks
heard 26 / 22 of 29. With it, Alice's phone encoded 0 video frames all call
(the link estimate sat at its 5 kbit/s floor), so Bob never saw a picture
and no stop or tap happened. The fixed prediction had two parts: target
over 300 ms lower held; "suspended share over 0.5" failed (0.01), because
that measure counted padding bytes as video. Not yet known: whether video
still comes on with the option over P2/P3, and what the screen should say
while video is held back.
Over the faster links, calls35 (2026-11-09, one call per cell, P2 and P3
direct, same settings), with / without the option: frames Alice encoded
P2 8,133 / 7,972, P3 7,892 / 7,513; Bob decoded P2 8,092 / 7,959, P3
7,839 / 7,487; voice median P2 321 / 324 ms, P3 516 / 552; voice max P2
379 / 358, P3 610 / 636; clicks heard 29/29 except P2 without (27). No
stops, no taps. The fixed prediction (with the option video is encoded and
decoded on both) held. On these links the option changed nothing measured.

The default build (suspend on, held notice) on the weak link, calls37
(2026-11-09, one pair, P1-blocked, same settings as calls34), default /
`--no-suspend-video`: Alice's phone reported her video held 4.0 s after
it started and Bob's phone was told; video stayed held all call (0
frames) and never came back on its own. Playout target 140 / 1,240 ms
(over 1 s 0% / 94% of the time); voice median 664 / 3,301 ms, max 1,218 /
20,218; clicks heard 27 / 25 of 29; without, 4 stops and 4 taps, Bob
decoded 512 frames. The fixed prediction (held reported within 10 s, Bob
told, target over 300 ms lower) held.
When the link gets better, calls39 (2026-11-19, P1-blocked improving to P2
120 s after connect, 300 s, same settings; `--improve-to`,
`calls_e7_improve.sh`, rule fixed first in `e7_improve_check.py`): held
video did NOT come back. Default build: Alice encoded 0 frames for the
180 s on P2; her link estimate stayed 5-10 kbit/s on a 300 kbit/s link
(round trip fell 0.92 to 0.41 s at the switch). A tap cannot help:
`retryVideo` acts only on video the guard stopped, and held video counts
as sent. So once held, video is gone for the call, even on a good link.
The cost rule ("video coming back by itself costs the voice") could not
be tested, since nothing came back. With `--no-suspend-video` one tap 35 s
after the switch brought video back (Bob decoded 3,950 frames); voice in
the window from 30 s after the switch: median 431 ms, max 1,209, target
100 ms, against the sound-only call's 312, 330 and 40. Default build in
the same window: 332, 380, 40. One call per arm.
With the sound's header fields kept, calls40 (2026-11-19, calls39's
default call with that one change; the shipped app keeps them, every lab
call since calls26 had dropped them): held video came back by itself
16.9 s after the switch, no tap; Bob decoded 4,271 frames. The prediction
fixed before the run held. Alice's link estimate (availableOutgoingBitrate)
in the 30 s before the switch: at most 24 kbit/s here against 5 in
calls39s1; 10-17 s after it: 72 against 11; 17-60 s after: up to 304
against 8. Why the dropped fields hold the estimate down is a hypothesis
(the sender then hears back only about video packets, and held video sends
none), not measured. Voice from the resume on: median 388 ms, max 455,
target 80 ms, against calls39nv's sound-only 311, 330, 40 (calls39nv
dropped the fields: a second difference, one call each). Within the rule
fixed first (100 ms median, 300 ms target), so video coming back by itself
when the engine's estimate allows does not cost the voice. Consequences:
the header drop (calls26: lower voice delay over the field relay) cannot
become the default, since with it held video stayed off for the call; lab
calls from now on keep the fields, as shipped. Video the guard stopped
still comes back only on a tap. A tap does nothing on held video
(`retryVideo`); with the fields kept, held video came back by itself.

## D18. Post-quantum key agreement: later, not now. 2026-11-21

Grey: build on what we have now, and plan the post-quantum switch for later.
Today every conversation uses cipher suite 0x0001 (X25519 key agreement,
`packages/tremulator_keys/lib/src/identity.dart:13`). A message recorded
now could be read later, once a quantum computer can break X25519.
Destroying keys (D8) does not prevent that, because the recording plus a
broken X25519 is enough. The library we ship (openmls_dart 3.3.0, openmls 0.9.2, built with
draft-ietf-mls-pq-ciphersuites; written as 3.2.1 until 2026-12-08) already
offers the hybrid X-Wing suite (0x004D, ML-KEM-768 plus X25519). It is
experimental and has a provisional, unregistered code point. Groups made on
it would need migrating once draft-ietf-mls-pq-ciphersuites is final.

The library will not switch us by itself. The suite is chosen in our code,
and we pass an explicit list of suites (GATE2-PLAN). So the switch is
ours to make. It is one setting, plus a migration for existing groups.

When to revisit: when draft-ietf-mls-pq-ciphersuites gets IANA code points,
or before the first deployment that keeps patient messages. Not yet
checked: whether Dart's HTTPS (BoringSSL) and the video-call encryption
(flutter_webrtc's DTLS) already use post-quantum key agreement.

## D19. LiveKit does not replace our call layer. 2026-12-08

Tested per docs/LIVEKIT-PLAN.md (results lab/livekit/RESULTS.md, tables
lab/e5/results/lko2nd.md and lkl2nd.md): 18 three-minute calls, three per
arm per profile, alternating call by call. LiveKit (livekit_client 2.15.0,
livekit-server 1.13.11, end-to-end encryption on, no setting tuned)
against our shipped defaults, frozen seconds per minute of Bob's picture
at Alice, medians: P2 54.1 against ours 4.78 and WhatsApp's same-length
7.5 (ours failed P2 in the first set the same day, median 44.1, one call
the known stuck-video defect; LiveKit was 54.9 there); P3 27.55 against 5.87 and 7.0. Voice delay P2 21,151 ms against
291; P3 1,720 against 535. Clicks heard P1 0/48 against 45/51 (LiveKit
gave up reconnecting in all three P1 calls). The plan's rule (at or
under ours and WhatsApp on P2/P3 frozen, voice no worse) fails on both.
LiveKit connected sooner on every profile (P2 1.8 s against 3.2, and
its figure is overstated by 0.5-2.2 s), though the two apps' "connected"
are not the same event.

Its encryption worked: an eavesdropper on the server without the key
heard 0 of 5 clicks (5 of 5 with the key or with encryption off).

Untested: whether LiveKit's own settings (simulcast, resolution, ping
timeouts) change the result. Revisit only with a reason to expect they
would.

**Amended 2026-12-10** (lab/livekit/RESULTS-fair.md). The first set's
view hold leaked (a defect in our lab app: livekit-server 1.13.11 clears
the hold when it binds Bob's track, and livekit_client 2.15.0 does not
resend it; the app now resends the hold),
so it was rerun with the hold fixed (lko/lkl18-20). LiveKit still fails:
P2 Alice frozen 54.78 s/min against ours 4.84 and WhatsApp 7.51-7.55; P3
59.03-59.47 against ours 6.01-6.53 and WhatsApp 6.96-7.03. Three settings
were then tried, on P3 only: asking for its lowest video quality (median
8.55, fails), its own bandwidth estimate (S) and allowing pause (P)
(57.53-59.53, fail; P never visibly acted). Simulcast and ping timeouts
remain untested on every profile; nothing was tuned on P1 or P2.

## D20. Calls are clinical and small. 2026-12-10

Grey, 2026-12-10: Tremulator calls are clinical calls inside the EHR, a
handful of people or fewer. Large teaching calls are a different use; with
no identifiable patient they can use Zoom or Teams. *"if we started doing
big group calls, that's a huge shift in dynamics and focus, and we could
probably consider a different architecture."*

Not built now. Kept open by three choices:
- A call is addressed to an MLS conversation (`Calls.start(Conversation)`),
  though its media is still one peer connection; RFC 9420 is built for groups "ranging
  from two to thousands".
- How sound and video travel stays one replaceable piece: phone to phone
  today, a forwarding server as a later option (LiveKit on the group's
  existing server is a candidate, only if it passes P1-P3).
- Media keys for a forwarding server come from the group's MLS key (RFC
  9420 section 8.5, exporters), so the server cannot see the media. Not yet
  exposed by tremulator_keys.

Derived, not measured: phone to phone, each phone sends one copy per other
person. Five people on P1 (50 kbit/s), sound only, with Opus asked for
12 kbit/s (the leanest lab setting, calls19c), would send at least 4 x 12
= 48 kbit/s each before packet overhead: nearly all of P1. A forwarding
server needs one copy. Measure before choosing.

## D21. Every call records how its link behaved. 2026-12-10

Grey, 2026-12-10 ("Sure"), after the network evidence in
docs/NETWORK-CONDITIONS.md left the question open: which links video must
pass (P1-P3, or only links like the camps') can only be settled from real
calls. So every connected call reports a `call-quality` event every 5 s
(`Calls.qualityEvery`; null turns it off): round trip, the phone's own
send estimate, kbit/s sent and received, sound loss each way, sound jitter,
video loss in, video frames sent and decoded, and whether the call is
relayed (tremulator_calls `QualityMeter`, W3C webrtc-stats names). No
names, numbers, message text or media: the call id is random. It goes
through the call's `Report`, so it stays on the phone. Getting it off
phones waits for the first field trial and its consent.

Instrument check: lab/gate2/run_quality_check.sh, one unshaped call and
one on P2 relayed, judged by lab/gate2/quality_check.py, whose rules were
written before the first run and which fails on a call recorded before the
event existed (lko18).

## D22. Each phone changes its own key after 50 messages or 7 days. 2026-12-15

Grey, 2026-12-15 ("yes"), to this recommendation: each phone changes its
own key in a conversation after it has sent 50 chat messages there or after
7 days, whichever comes first; keys also change when someone joins or
leaves, and a lost phone is removed at once (THREAT-MODEL A7).

What it protects. Each message key is deleted once used, so a stolen phone
cannot open older messages with or without key changes. A key change limits
one thing: someone who copies a phone's keys, say at a checkpoint, and hands
it back, reads new messages only until that phone's next change. That is
post-compromise security, which THREAT-MODEL A9 asks for. RFC 9420 section
16.6: "Post-compromise security is provided between epochs by members
regularly updating their leaf key in the ratchet tree."

No rule sets the interval for us. RFC 9420 section 3.2 (read in the RFC
text): "It's left to the application to determine an appropriate amount of
time between Updates. Since the purpose of sending an Update is to
proactively constrain a compromise window, the right frequency is usually on
the order of hours or days, not milliseconds." HIPAA and NHS guidance name
no interval.

What others do:
- Apple iMessage PQ3 (https://security.apple.com/blog/imessage-pq3/):
  "approximately every 50 messages", and "at least once every 7 days". This
  is our rule.
- GSMA RCC.16 v3.0, 19 February 2026, the RCS end-to-end encryption
  specification, section 9.5.2, Table 7, read in the PDF text: a regular key
  update has minimum 7 days, maximum 30 days, maximum 50 outgoing messages.
  "The key update must occur after either the maximum number of days or the
  maximum number of outgoing messages, whichever comes first. It shall not
  happen earlier than the minimum number of days." After a join with a last
  resort KeyPackage: 0, 1 and 30. "Clients receiving Key Updates outside of
  the intervals above shall accept the Key Updates."

Correction, 2026-12-16: the recommendation Grey said yes to called our rule
"the short end of what the RCS texting standard allows". It is not. RCS
forbids a change before 7 days, so under RCS 50 messages in the first week
do not trigger one; ours does. Ours is Apple's rule, which changes sooner
for a busy phone. RCC.16 gives no reason for its minimum. We are not an RCS
client, and RCS receivers must accept the earlier change anyway.

How it is built:
- Each phone keeps, per conversation, when its own leaf key last changed
  and how many chat messages it has sent since (tremulator_keys
  `Conversation.keyAge`). A change is noticed by comparing the leaf key, so
  a change by another member does not reset ours.
- A joiner's clock starts when its key package was made, not when it
  joined: the leaf key in a Welcome is the package's.
- What counts: chat messages only, each once. Tick reports, call setup and
  a message resealed or delivered twice do not count.
- The check runs after each counted send and on each collect, so a phone
  that only reads still changes after 7 days. The change goes through the
  same held-commit path as `refreshKeys` (D9), so one made during an outage
  is held and offered again.
- A change of this phone's own is not offered while a message it sealed
  is still on its way to the server: a member who read the commit first
  would be in the next epoch and unable to read the message (found in
  review 2026-12-16). Before this only a key change asked for by hand could
  hit it; the limits made it routine.
- A message that reached the server but could not be counted is reported
  (`count-failed`), not failed, so it is not sent twice.
- The ages are stored in a second small database beside the MLS one,
  encrypted by SQLite3MultipleCiphers (sqlite3 package, `source: sqlite3mc`)
  with the storage key as passphrase. The encryption runs in that C library,
  not in Dart (DESIGN.md step 1). openmls 3.3.0 has no place for our own
  data and no general encryption call. Grey approved the library
  2026-12-15 ("I think that's ok"). The same store is meant to hold the tick
  queue and history later. The store refuses to open on an SQLite without
  the cipher. In the browser build the ages are kept in memory only: Grey,
  "The browser version is just for demo purposes, we're never going to have
  anyone run this from a browser."
- Lab: `--key-change-messages` and `--key-change-s` on tremulator_client
  shorten the limits.

Found while building it: when a message from a newer epoch made a phone
catch up, the catch-up walked past that epoch and the first message of an
in-between epoch was skipped as already taken. With a change every 50
messages it lost 1 of 120 messages in a test. The catch-up now stops at the
message's own epoch. A test failed on main's code and passes now.

Proof: tremulator_keys test/key_age_test.dart and tremulator_client
test/key_change_test.dart, plus one test in epoch_test.dart and one in
lab_cli_test.dart. The age store's refusal is tested against the system's
plain SQLite, loaded by a separate small app. tool/key_age_mutations.py
(keys) and tool/epoch_mutations.py (client) remove the parts they list in
turn, and each removal must fail a test; parts not in those lists are not
proven this way. Run 2026-12-16 on a27bc14b: all 13 keys removals and 43 of
44 client removals failed at least one test. The one that failed none,
norefreshlock_lockedcatchup, is the known survivor explained under D9.

Not covered:
- A phone that neither sends nor collects never checks, and its old key
  stays in the group. That exposes new messages, not only its own: the
  others keep encrypting the group's new secrets to it, so a copy of its
  keys reads everything sent until it changes (RFC 9420 section 16.6:
  updating "prevents group secrets from continuing to be encrypted to
  public keys whose private keys had previously been compromised"). RFC
  9420 section 3.2: "members that don't update SHOULD eventually be
  removed from the group". RCC.16 section 9.5.4 has the other members
  replace a leaf not updated in over 30 days. We do neither yet.
- Call setup is sent outside the message path (`sendCall`), so a key
  change of this phone's own can still overtake a call offer on its way.
- Dart cannot wipe the passphrase string from memory.
- We make no last resort key packages, so RCC.16's 1-day first change after
  one does not arise.
- Lengthen toward 30 days only if a lab run shows key changes losing or
  delaying messages on the bad link. That run (24 h on P4 with short limits)
  needs its own go.
