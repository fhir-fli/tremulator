# F01 step 3: messages and the client's state kept on the phone

Status: APPROVED (Grey 2026-12-27: "yes"), revision 19 after eighteen fresh
reviews. Building. Amended while building (2026-12-27): how a row is
sealed, below under "How the sealing is done".

Step 3 of F01-PLAN.md: "Keys and messages kept in a store the app hands in
(encrypted by Scarab), not memory. Proof: a client reopened from its store
reads old messages and keeps the conversation." F01-PLAN.md left open where
a message is kept: as a FHIR Communication in Scarab's own record store, or in
the client's own table. This file answers that and says what gets built.

## What survives a restart today

KeyStore (tremulator_keys lib/src/key_store.dart) keeps the openmls database
on disk under a 32-byte storage key, and the key ages in a second database
beside it, encrypted by SQLite3MultipleCiphers (D22). Everything else is in
memory in tremulator_client lib/src/client.dart:

| In memory today | What it is | Lost on restart means |
|---|---|---|
| messages | none are kept; each goes out on `incoming` once | no history |
| `_conversations` | the conversations this client works on | a conversation with no new traffic is never caught up and never changes its key after 7 days (breaks D22: "a phone that only reads still changes after 7 days"); KeyStore has no call that lists them |
| no outbox | `send` says "A failure leaves nothing to retry with" | a message that failed to send is gone, or would show in history as sent |
| `_handed` | ids of chat messages and tick reports already handed on | a resent copy is shown twice |
| `_lastTick` | last delivered/seen status passed on per message | a tick repeats |
| `_pendingTicks`, `_tickConversations` | ticks not yet taken by the server, and their conversations | a delivered or seen tick is never sent |
| `_readyReports` | sealed tick reports not yet taken | same |
| `_tickKeyFailures` | failed tries per report | the retry count starts again (harmless) |
| `_unwelcomed` | welcomes the server has not taken | the new member never joins |
| `_unoffered` | bytes of a held key change not yet answered | the change is dropped at the next catch-up (client.dart says so) |
| `_taken` | collected blobs already handled | a replay is refused by MLS and logged `undecryptable` (D9); harmless, kept so the log stays clean |

## Where messages go: the client's own encrypted database, not the record

1. **Not a Communication in Scarab's store.** R4B defines Communication as
   "An occurrence of information being transmitted" (read from the R4B
   package on disk), so it would fit; but fhirant's sync sends every saved
   version up except AuditEvent and Subscription (`syncSkippedTypes`) and,
   from a phone, SearchParameter (`deviceSkippedTypes`) (fhirant
   packages/fhirant_server/lib/src/sync/sync_job.dart, main). Communication
   is in Scarab's `clinicianWriteTypes` and `patientCompartmentTypes`
   (scarab lib/core/security/access.dart, main). The text would reach the
   main server unencrypted, breaking D2 (the server's four jobs, "none of
   which handle plaintext") and D8 (the server keeps nothing once a message
   is collected).
2. **It could not be deleted on time.** R4B http.html: "For servers that
   maintain a version history, the delete interaction does not remove a
   resource's version history". fhirant keeps every version. The 10-day
   limit (SPEC.md: "The same limit applies on phones"; RETENTION.md: "The
   same limit applies everywhere: on phones") needs
   the text gone.
3. **Messages are not the record.** D8: the channel is not part of the
   patient's record; the decision goes into a note. Photos are the planned
   exception (PHOTO-STATUS-STORAGE.md, decided, not built).
4. **Other end-to-end apps keep their own database.** Signal for Android:
   its own SQLCipher database (app/build.gradle.kts
   `libs.signal.android.database.sqlcipher`; gradle/libs.versions.toml pins
   net.zetetic:sqlcipher-android 4.22.0). The Matrix Rust SDK: its own
   SQLite event cache (crates/matrix-sdk-sqlite src/event_cache_store.rs),
   values encrypted when a passphrase is given. Read 2026-12-27 from their
   GitHub main branches.
5. D22 already names the place: "The same store is meant to hold the tick
   queue and history later."

So the age database becomes the client's state database, under the storage
key Scarab hands in; the encryption runs in SQLite3MultipleCiphers.

## Deleting: destroy the key, as the D8 addendum says

The D8 addendum: "a purge destroys the encryption keys for the purged
messages, which makes any leftover copy unreadable, rather than only
deleting records." Zeroing rows cannot meet it:

- Measured 2026-12-27: the SQLite3MultipleCiphers 2.8.0 (SQLite 3.54.1)
  that tremulator_keys builds reads `PRAGMA secure_delete` = 0 on an
  unkeyed database, in memory or on file, and 1 on a keyed file once the
  key is set, without any pragma of ours; no SECURE compile option is
  set. (Corrected the same day: the first measurement used an unkeyed
  in-memory database and read 0.) SQLCipher, which Signal and the openmls
  database use, likewise forces it on for every keyed database:
  sqlcipher src/sqlcipher.c, `sqlite3BtreeSecureDelete(pDb->pBt, 1)`.
  Even on, a rollback journal is unlinked, not overwritten, and a WAL
  keeps old pages until a checkpoint.
- NIST SP 800-88 Rev. 2 (September 2025), section 3.1.1: on flash with spare
  cells and wear levelling, overwriting makes it "infeasible for a user to
  sanitize all previous data".

Section 3.2 calls the alternative cryptographic erase: destroy the keys, not
the data, with two conditions: (3.2.2) no sensitive data ever stored in
plaintext,
and (3.2.3, citing ISO/IEC 27040) "all copies of the target cryptographic
keys must be able to be sanitized".

**What a phone app can and cannot get.** Android's key hardware (KeyMint,
Tag.aidl) has `ROLLBACK_RESISTANCE`: a key with it "is guaranteed to be
permanently deleted and unusable"; "keys without this tag could be deleted
and then restored from backup", and devices are "not required to support"
it. Apps cannot ask for it: KeyProtection.java on AOSP main has
`setRollbackResistant` marked `@hide`, "because implementations only support
a limited number of rollback-resistant keys; currently the available space
is reserved for critical system keys" (read 2026-12-27; KeyGenParameterSpec
has no such setting). No Android app can be sure a deleted key is gone. The
design does the most an app can:

- Every message is kept under the key for the hour (UTC) it is due in:
  hour H holds due times from H:00 up to H+1:00. Hour H's key and messages
  go once hour H has ended, so a message goes at most one hour after it is
  due.
- The ids the client looks up to drop repeats (`_handed`, `_lastTick`) are
  kept a further limit past their message's due hour, under that later
  hour's key. A lookup reads every live hour: up to twice the limit, 480
  hours for 10 days. A tick report's own entry is due at its arrival plus
  the limit.

**How the sealing is done** (amended while building). Revision 19 said each
field is sealed with AES-256-GCM but not by what code. The only Dart
library for it, package:cryptography, does the arithmetic in Dart, which
DESIGN.md step 1 rules out ("Never write the crypto ... Not in Dart
specifically, because Dart collects garbage, so a key in memory is copied
around and cannot be wiped"). So each hour that holds anything is its own
small SQLite file, `h<hour>.db`, encrypted by SQLite3MultipleCiphers (the C
library D22 already uses) under that hour's random 256-bit key, given raw
(no passphrase stretching, which adds nothing to a random key). The outbox
is a file of its own, `o<n>.db`, under the outbox key. The hour keys and
the outbox key are one list, sealed by the wrapping key in the vault: one
vault call opens them all at sign-in. Destroying an hour's key, and the
wrapping key that sealed any older copy of the list, leaves any copy of its
file unreadable, as before. The repeat entries are plain ids inside those
encrypted files, not keyed hashes, since the file is already under the
hour's key. Measured 2026-12-27 on the laptop: opening an hour's file takes
about 0.2 ms; a marker written into one was found in neither the file nor
its rollback journal mid-write. A stand-in vault for the lab and tests
(FileKeyVault) uses package:cryptography; it is not for phones.
- Messages not yet sent sit in the outbox under an outbox key, not an hour
  key: a purge does not touch them. They get their due hour when the server
  takes them (below). An unsent message older than the limit is no longer
  resent by itself, its age stamped and measured on confirmed time (below),
  never the phone clock. A message written while the time is unconfirmed
  is stamped with the time since boot and the boot count (or, when the
  boot count cannot be read, the run of the app); at the first reading of
  that same boot (or run) its write time becomes the reading's server time
  less the time since boot that passed between writing and reading. If
  that boot or run ends first, the stamp cannot be converted, and the
  write time is taken as the server time of the last reading kept on disk
  before it: the earliest it can have been. With no reading kept before
  it, the message is treated as older than the limit: shown as not sent, not
  resent by itself. Its age may be overstated, so it may stop resending
  early; it is never understated. Nothing in the outbox is resent while
  the time is unconfirmed. It
  shows as not sent, and sending it again makes a new message with a new
  id. Every automatic resend then falls inside the
  window its repeat entry covers.
- Hour keys and the outbox key are sealed by a wrapping key that is a
  hardware key of its own, named `tremulator-wrap-<account>-<n>`, made
  fresh for each purge and deleted at the next. It is a 256-bit AES key in
  the hardware, not a key pair. The account is in the name because each
  account has its own state database and two accounts on one phone must
  not delete each other's key. (Scarab has one store key per phone, made
  in `createFirstAccount` and reused by `addAccount`, session.dart: anyone
  signed in to any account on a phone holds the storage key for every
  account's database there. The vault's locks are phone unlocked, screen
  lock, or fingerprint or face, none tied to an account (KeyVault.kt), so
  any code running as Scarab can open any account's wrapping key by name.
  Accounts are kept apart by Scarab's code, not by encryption.) Scarab's KeyVault
  today reuses one hardware key per gate for every secret (KeyVault.kt
  `ALIAS`, `SIGN_IN_ALIAS`, `BIOMETRIC_ALIAS`); a secret replaced there
  leaves its old copy openable by the same key. A destroyable named key is
  new work for Scarab security (make, seal, open, delete, and list the
  names with a prefix). Sent to them before step 4.

Rotation, in this order, finished on open if a crash stops it:

1. One transaction: delete the messages and keys of every hour that has
   ended on the purge time; record "rotating to n+1".
2. Make `tremulator-wrap-<account>-<n+1>` in the vault. (At sign-in,
   history is shown once step 1 has committed; steps 2 to 4 finish after.
   The time to make a hardware AES key is measured on the Pixel during the
   build; Scarab records 2.0 s for a StrongBox key pair, key_vault.dart.)
3. One transaction: make a fresh outbox key and reseal the unsent messages
   under it; reseal the remaining hour keys and the new outbox key under
   n+1; record "current = n+1"; clear "rotating". Sync the file and its
   folder.
4. Delete every `tremulator-wrap-<account>-<k>` with k below n+1.

On open and before every step 1: if "rotating to n+1" is recorded, steps 2
to 4 run (step 2 skipped if the key exists); then step 4 runs from the
vault's list. A step 4 that failed earlier, by a crash or a vault error, is
made good there; the rotation tests below check it. The old outbox key
dies with its wrapping key, and with it any leftover copy of a sent
message's outbox row.

- Keys are kept as byte arrays, zeroed at lock. One exception: the
  SQLite3MultipleCiphers pragma takes a key as hex text, and Dart text
  cannot be wiped; that copy lives until the memory is reused. This holds
  for the storage key (age_store_io.dart) and, since the amendment below,
  for every hour key and the outbox key each time its file is opened
  (history_io.dart). The openmls side zeroes its copy
  (encrypted_db.rs).
- secure_delete is turned on as a second layer (the keyed databases
  have it on already; the pragma keeps it on whatever the build).
  history_test.dart prints the value on each of the history's own
  connections (1, 1, 1 on 2026-12-27) and fails if any reads 0; seen
  failing with the pragma set off.

What is left, said plainly:

- On Android, a deleted hardware key may be restored, as Tag.aidl says.
  Together with a leftover copy of the database, that would read purged
  messages. Nothing an app can ask for closes this today.
- The vault works only while the phone is unlocked and Scarab is signed in
  (Scarab locks in the background; `unlockedPhone` keys are refused while
  the phone is locked on Android 15 and up, KeyVault.kt). The purge runs at
  sign-in, before anything is shown, and on a timer while the app is open
  (after a phone restart, see "Confirmed and unconfirmed time" below: due
  messages are hidden, and deleted after the first server answer). A
  message that falls due while the phone is in a pocket goes at the next
  sign-in; until then it is under the PIN and the hardware key, which the
  vault refuses while the phone is locked.
- The openmls database is SQLCipher with journal_mode DELETE
  (openmls_dart encrypted_db.rs). Its leftover journal is encrypted under
  the storage key, which outlives the purge. Closing it needs a change in
  openmls_dart, a package we do not own.
- **The server keeps every collected message.** The mailbox deletes a blob
  once collected "so the server keeps nothing (D8)" (mailbox.dart), but
  fhir_db's delete moves the row into history (fhir_dao.dart, `deleteResource`:
  `into(resourcesHistory).insertOnConflictUpdate`). The ciphertext stays on
  the main server. And no server purge of uncollected messages exists yet
  (fhirant's hourly sweep purges AuditEvent only; REQUIREMENTS.md row 6:
  "not built"). Both need fhirant's one-resource purge, the work the
  FHIRant session took on 2026-12-26; this is added to that request.
- The keyboard: Flutter text fields let the keyboard learn what is typed
  unless `enableIMEPersonalizedLearning` is false (text_field.dart). Step 4
  sets it false on the message box.
- A leftover copy shows, for a further limit after a purge, that a message
  with a given id was seen: the repeat entries are plain ids kept in a
  later hour, whose key is still live. It does not show the text, sender or time.
- iOS is not covered yet. Scarab's iOS vault is not built or run on an
  iPhone (scarab main.dart); the same analysis is done for it when it is.
- A server clock wrong by days: messages it stamps carry its wrong time,
  and a receiver whose clock agrees with the corrected server drops them
  as past due. The main server's clock banner (fhirant #207) is the check.
- The browser build keeps everything in memory (Grey: "The browser version
  is just for demo purposes").

## When a message is due

SPEC.md: "deleted 10 days after sending ... The same limit applies on
phones, read or unread, and on the server for uncollected messages."

**Purge time follows the server's clock, not the phone's.** Every server
answer carries an HTTP Date header (shelf_io adds one; fhirant serves
through it). The server's time at the answer lies between the Date and the
Date plus the round trip plus one second (the Date is cut to whole
seconds).

- A reading is any server answer whose round trip, timed on the time since
  boot (which counts sleep), is 10 minutes or less. Longer, the request
  probably spanned sleep, and the answer is not used. Each reading sets
  the server time to the Date itself, the earliest the server's time can
  be: the purge then runs at most the round trip plus one second late
  and never early. mailbox.dart's own timeouts keep a normal call under
  about 2 minutes.
- Readings whose round trip is 10 seconds or less also decide the clock
  warning, by fhirant #207's rule (`clockReadingRoundTrip`, 10 s; off means
  more than 1 minute). Slower readings never raise or clear it.
- Each reading is kept on disk: the server time, the phone's time since
  boot at that moment, the phone's boot count (Android
  `Settings.Global.BOOT_COUNT`, "Boot count since the device starts running
  API level 24", Settings.java, AOSP main), and the offset between the
  phone's clock and the server's. The boot count, not the time since boot,
  tells a restarted phone: time since boot can be larger after a restart
  than it was at the reading.
- Time since boot must count sleep. Dart's Stopwatch does not (a fresh
  review traced it to CLOCK_MONOTONIC, which "does not count time that the
  system is suspended", man clock_gettime; measured on Linux, 7.8 hours
  behind the boot clock since boot). Android's
  `SystemClock.elapsedRealtime` counts it ("milliseconds since boot,
  including time spent in sleep", SystemClock.java, AOSP main). The app
  hands the client a call that reads it and one that reads the boot count;
  Scarab's step 4 wires both and reads the boot count on the Pixel.

**Confirmed and unconfirmed time.**

- Confirmed: a reading exists from this boot (same boot count). Purge time
  = that reading's server time plus the time since boot that has passed
  since it, whether or not the app restarted in between. If the boot count
  cannot be read, a reading taken in this run of the app confirms the time
  for this run only.
- Unconfirmed: after a phone restart (boot count changed or unreadable)
  and before the first reading. The phone's clock may have been changed
  while it was off. The time used is the phone's clock corrected by the
  stored offset, and only to hide: messages that look due on it are not
  shown. Nothing is deleted on unconfirmed time; deleting on a changed
  clock could destroy messages before they are due. The first reading of
  any speed ends it.
- A purge runs, on confirmed time only, whenever the earliest hour still
  kept has ended: checked at sign-in, at every reading, and on the timer.
  At most one purge per hour that holds anything, so at most 24 a day.
- A collected message's due time and its past-due check use the Date of
  that same collect answer.
- A phone more than 1 minute off shows a clock warning, but the purge goes
  on at the confirmed time: a wrong phone clock neither stops nor hastens
  it.
- No floor under the purge time. An earlier revision kept one ("never
  earlier than the last purge"); a review worked through it and found it
  changes nothing a person can see: a message already purged cannot come
  back (its key is gone), and after a clock set back the floor holds the
  purge time still for as long as the clock is behind, the same delay as
  without it.
- Left open, said plainly: a phone restarted and then kept away from the
  server keeps due messages on disk, hidden, until it reaches the server.
  Chosen over deleting on an unchecked clock, which could destroy messages
  a clinician still needs. A clock set back while the phone was off shows
  messages past due until the first reading (offline, it cannot be told
  from a correct clock).

- Received: due = the server's stored time plus the limit, with the stored
  time taken as no later than the collect answer's Date (a stored time in
  the future is a clock fault; that Date is used). "Later" means past the
  Date's own second: the Date is cut to whole seconds, so a blob stored
  earlier in the second the answer was sent looks up to a second ahead of
  it. Revised 2026-12-27: a test that compares the sender's time with the
  receiver's found the receiver taking the Date in place of the stored
  time whenever both fell in one second. A missing stored time
  (`meta.lastUpdated` can be null) is treated the same way. A message
  already past due when collected (a phone off
  longer than the limit) is processed, using up its key, and dropped
  without being shown or ticked delivered, as SPEC.md says: deleted 10 days
  after sending, read or unread (RETENTION.md: "A phone that stays off
  longer misses those messages"). Its `_taken` entry is written before the
  acknowledge, so a kill in between does not bring it back as
  undecryptable.
- Sent: due = the stored time the server gives the first recipient's copy,
  plus the limit, set when the server takes it. Each recipient's copy has
  its own stored time, and a copy resealed in a new epoch gets a new one;
  sender and receivers agree to within the time between those sends.
  `Mailbox.send` returns the stored time for this; if the server's answer
  has none, the answer's Date is used. It is written to the outbox row
  only once every recipient has the message, since a row with a due time
  is one being moved into history (a purge finishes the move); until
  then it is kept in the client's state, so a resend, after a restart
  too, keeps the first copy's time. Revised 2026-12-27 after two fresh
  reviews. Both rules read the
  server's clock, so the sender's phone clock plays no part.
- The limit: 10 days. The group's own number (SPEC.md) comes with groups
  (F19 on); nothing in the code holds it yet. What a changed number does to
  messages already kept is decided then.
- Shared history for new members (SPEC.md: "keeping their original deletion
  time") is a later feature; the due hour is stored per message so it can
  travel with it then.

## What the client gains

- `TremulatorClient` takes the state database path, the storage key, the
  account id, and a key-vault interface; Scarab's step 4 wires it to its
  KeyVault; the lab and tests use a file-backed stand-in.
- KeyStore lists its conversations, and the client reloads
  `_conversations` at open.
- `messages(conversation, {before, limit})` reads history, newest first:
  id, sender, time, text, and delivered/seen. It leaves out rows due by the
  time messages are hidden by (confirmed time, or the corrected phone clock
  before the first reading), so a row waiting for its hour's purge is not
  shown.
- An outbox: `send` writes the sealed message as not sent first, moves it to
  history when the server takes it, and resends unsent ones after a restart
  (within the limit, above).
- A crash loses no message. openmls 3.3.0 has `inspectMessage`: "decrypted
  without being consumed: its key stays in storage and the same bytes can
  be processed (or inspected) again" (rust/src/api/engine.rs); it drops its
  session unsaved, merging no commit and storing no proposal. A collected
  message is inspected, then handled in ordered steps, each safe to repeat
  after a crash: (1) its row is kept (a second keep of the same id in the
  same hour is refused); (2) it is marked handed; (3) the blob is marked
  taken; (4) it is processed, which uses up its key, and only then handed
  on; (5) the server copy is acknowledged. Revised 2026-12-27: an earlier
  revision said one transaction wrote all of it, but each hour is its own
  encrypted file, and the row, the marks and the outbox can sit in
  different files, which no single SQLite transaction spans. A crash after
  (1) finds the row on the next try and hands nothing on twice; after (2)
  the handed mark drops it; after (3) the taken mark sends the copy
  straight to (4) and (5) without showing it again. The delivered tick, the
  `_lastTick` entry and, for a tick report, the update to the rows it
  ticks are kept with the outbox work (the rows a tick names are the
  phone's own sent messages, which reach history through the outbox).
  Marks hold the plain server blob id (taken) or conversation and message
  id (handed). A handed mark for a message is kept a further limit past
  the message's due time, as "Deleting" says; a taken mark, and a handed
  mark for a tick report, the limit after collection; each in the hour
  that falls in (plain ids, as "Where messages go" says). Corrected
  2026-12-27: this sentence said the limit after collection for both,
  against "Deleting", and the code followed it (fourth fresh review). The blob itself is not kept on the phone: until the acknowledge, the
  server still has it. If that processing is refused (the app died after
  processing, or the epoch has moved), the row stays, the copy is
  acknowledged, and it is not reported as undecryptable. openmls processes
  a later message while an earlier inspected one waits, up to 1000 generations
  back (`sender_ratchet_max_out_of_order`, set in KeyStore), and not across epochs
  (`max_past_epochs` 0). The row is saved before processing in every case;
  the collect crash tests check that none of this loses a message.
- The rest of the state in the table is written as it changes and read at
  open.
- A failure of the phone's own store while a collected blob is handled (a
  vault refusal, a full disk, a damaged file) leaves the blob on the
  server for the next collect: not acknowledged, not reported
  undecryptable. A message is handled under its conversation's lock, from
  the epoch check to the processing, so a send's catch-up cannot move the
  epoch between keeping it and using up its key. Both found by a fresh
  review 2026-12-27; the second was seen failing in a test before the
  fix. A second review the same day found three more, each seen failing
  first: a store failure inside a catch-up's drain left the blob marked
  handled, so the next collect acknowledged it unread; statuses that came
  while a message was in the outbox were forgotten before they reached
  its row; and a discard waiting its turn in the store let a resend send
  the message. Saving the client's state now fails as a store failure
  too, never as a failure to encrypt. A third review found three more,
  each seen failing first: an early status kept after a store failure
  later overwrote a newer one (seen went back to delivered); two status
  writes to one row that overlapped lost one (now one at a time, each
  reading the row as the last left it); and a row that could not take
  an early status stopped every start (now reported and tried at the
  next start). A fourth review found five more, each seen failing first:
  the delivered tick went for a message the store refused to keep (now
  queued after the row); a copy sent again after the row was deleted
  showed twice, measured in a test, because the repeat mark lasted only
  the limit after collection (now a limit past the message's due time,
  as "Deleting" says); an app dying while opening a conversation left
  one the peer could never join, measured in a test (the welcome is now
  saved with the held change, and sent only once the commit is applied);
  a message every recipient had was sent again at the next start when
  filing it failed, even past the limit; and that same failure made the
  send report failure, measured, so the message showed unsent and could
  be discarded (now the send succeeds and the message is filed later).
  A fifth review found four more, each measured in a test: a filing
  write that waited its turn landed on a newer message that took the same
  row number, which was then never sent (every outbox change now names
  the message id as well as the row); a failure of the first filing write
  left a message Bob had shown unsent (now noted in the client's state);
  a send in flight at close showed unsent after a restart (close now
  waits for sends); and a message went ahead of a welcome that had failed
  (the welcome is now tried first, and the message waits if it cannot
  go).
  A sixth review found four more, each measured in a test: a message or
  status whose handed mark failed to write was taken for a repeat at the
  next collect and never handed on (the mark is now noted in memory only
  once written, and a copy this run already kept is handed on); a status
  was skipped for good after one failed state save (noted only once
  saved); a sent message whose filing failed was shown nowhere (now shown
  as sent until filed); and a welcome sent again after its answer was
  lost reached the peer a second time and was logged as undecryptable
  (it is now set aside as "welcome-unmatched": openmls's
  NoMatchingKeyPackage, pinned by a key store test). The welcome is now
  saved with no wait before the held add, and statuses waiting for rows
  a purge files are written after the purge.
  A seventh review found two more, each measured in a test: in a report
  carrying several statuses, a store failure part way through lost the
  ones already recorded (they are now gathered as each is written); and a
  move into history cut short by a crash left the message in both places,
  so messages() showed it twice (an outbox row already in history is now
  left out).
  An eighth review found five more, each measured in a test: a collect
  that reached a message while a send was catching up claimed it outside
  the conversation's lock, so the catch-up moved past it and it was read
  one key too late (messages are now claimed under the lock); the same
  gap let a collect acknowledge a message a catch-up was still keeping,
  so a store failure then lost it; a store failure saving the server
  clock, which runs inside a server request, made a send the server had
  taken look failed (now reported and held in memory); the purge timer
  was not set for the first message kept or filed; and paging by shown
  time skipped messages sharing a second (paging now goes by time, hour
  and row: `Place`, `olderThan`).
  A ninth review found two more, each measured in a test: a sent message
  moving from the outbox into history between two pages could change
  places and be skipped (ties within a second are now ordered by message
  id, which a move does not change); and the clock-reading handler read
  the outbox inside the server request, so a store failing reads made a
  stored send look failed (the read now runs in the purge chain).
  A tenth review found one more, a regression from the ninth round:
  the dating step skipped itself once close() had begun, dropping a
  dating a reading had queued before close (measured in a test; close
  already waits for the chain, so the check is gone). It also checked
  the place order against SQLite with ids of mixed lengths and high
  bytes, cursors in hours above, at and below, and found it consistent
  (review10_place_test.dart).
  An eleventh review read the plan against the code as a whole and found
  five more, each measured in a test: a collect that broke off on a store
  failure was not tried again, so a listening phone left the message on
  the server until the next wake-up (it now retries as a failed collect
  does); every sent message's time, and who answered early, sat in the
  client's state under the storage key, which outlives every purge (that
  state now lives in the outbox file, whose key each purge replaces:
  `History.setOutboxState`); `_lastTick` lived in memory only, against the
  table above (it is now a mark, kept twice the limit past the report);
  a seen tick queued just after a flush finished was left behind while
  markSeen answered true (the flush goes again); and the client could
  not start without the server, so none of the offline sign-in rules
  could happen (start now registers at the first collect when the server
  is out of reach; a refused sign-in still throws). Plan promises the
  review found with no client-level test yet: a received blob with no
  stored time; the phone clock moved 15 days either way then a first
  collect; hidden messages shown again after a 15-second answer; all
  answers slow at client level; "no extra purges"; an 8-hour sleep;
  two-message outbox stamping with the phone clock 12 days off; rotation
  killed after step 4.
  Those tests are now written (proof_test.dart; history_test "killed
  after step4", with a kill point added after step 4), each seen failing
  on the build it names: missing stored time read as 1970, a purge at
  every reading, a reading limit of 10 s, and wake() doing nothing. Two
  more defects came out of writing them, measured: a message written
  offline after a restart was lost before it reached the outbox, because
  sealing looked the recipients up first (the row is now queued before
  sealing, and a seal that cannot reach the server leaves it for the
  resend); and nothing purged after a long sleep, since no reading or
  timer comes at wake, so the client gains `wake()`, which the app calls
  when it comes back to the foreground. Left untested: "every reading
  counts" and "never early" at client level (the clock tests cover
  them), and the purge timer's behaviour across a real deep sleep, which
  needs the phone.
  A twelfth review found three more, each measured in a test: after a
  start without the server only a collect registered the phone, and
  listen, send, a tick and open each failed with "register() first" once
  the link was back (each now registers first, sharing one attempt); a
  collect the app itself started that broke off was not retried (the
  retry is now set wherever a collect breaks off); and a write to the
  outbox state during a purge's seal read back as the old value after
  the purge (the state is now copied after the seal, with no wait before
  the switch).
  A thirteenth review found two more, measured: a key change whose
  offer met a failed registration was lost, and every later change failed
  with "a commit is already pending" (the change is now kept before
  registering, and the catch-up's re-offer registers first); and a status
  that changed back to one seen before was dropped, because the restart
  mark held the value (read, unread, read gave read, unread). The last
  status per message is now a chain of marks: one per change handed on,
  plus its value, all written again at each change so the purge of an
  earlier hour leaves no gap. A key store failure while registering is
  reported as registration not finished, not as a failure to encrypt
  (which drops a tick report after five); traced, not reproduced.
  A fourteenth review found nothing in that change, and two older
  defects, measured: refreshKeys after an offline start failed with
  "register() first" when its catch-up had blobs to read (the drain, a
  call's send and a welcome now register first); and a seen tick saved
  for a message still in the outbox, whose status mark then failed, was
  never handed on once the message was filed (it is now handed on as
  soon as it is saved with the message). Measured cost, not a defect: on
  a loaded desktop with 480 hours each holding a mark, `marked()` took
  13.4 ms and `mark()` 50 ms; a no-row status change at index n probes
  n+2 marks (n+1 when n is 0) and writes n+2, so a status toggled many
  times grows as n squared. Not measured on a phone.
  A fifteenth review found two older defects, measured, and one traced:
  a copy of a message read after a crash queued delivered behind this
  phone's read, and the sender, handing on changes back as well as
  forward, went read, then delivered (markSeen now notes the read in the
  row, and a repeat copy queues delivered only if no read is noted or
  queued); a seen tick whose early save failed stayed in memory, was
  written to the row at filing, and the retry took it as handed on (a
  failed save now leaves nothing in memory); and one report naming a
  message twice as the same status lost the second (entries a cut-short
  attempt gathered are now known by position, not value).
  A sixteenth review found three, measured, all ending with the sender
  seeing read go back to delivered: the first copy of a message, read
  while it waited behind earlier row writes, queued delivered after the
  read; a read whose row note the store refused was undone by the next
  copy; and a retried report of [delivered, read] for a filed message
  applied delivered again. A read is now kept, with the outbox state,
  from markSeen until its row says so, and any copy (first or repeat)
  queues delivered only if no read is kept, noted or queued; the row
  branch of a retry skips entries already gathered.
  A seventeenth review found nothing in that change and three older
  defects, measured: a sign-in page (hotel, airport) answering 200 with
  HTML threw a FormatException out of an automatic resend, uncaught (the
  mailbox now reads every answer through one parser that turns an
  unreadable body into a MailboxError); a wake-up folded into a collect
  the app started was lost when that collect threw (a thrown collect now
  retries if a wake-up was folded in); and an app that died inside
  open() before its first save left a conversation of one that changed
  its key alone forever (open destroys it on any failure after creating
  it; the first catch-up drops a conversation at epoch 0 whose add the
  server does not hold).
  An eighteenth review, the first to read the mailbox as a whole, found
  six, measured, and a regression in the round before: start dropped an
  open whose add the server had taken, with the app dead before applying
  it, so the peer never joined (the drop moved from start to the first
  catch-up, which asks the server). The mailbox took any answer on its
  status alone: a sign-in page's Date moved the clock the purge runs on
  and deleted a message early, its 200 passed for a lost commit race
  (every later key change then failed) and for a taken key package. Only
  a FHIR server's answer is now read: application/fhir+json (or
  application/json), or a bodiless 204, which is all fhirant sends
  (measured, 1,149 answers); anything else in 2xx is a MailboxError and
  gives no clock reading. A closed wake-up socket stopped wake-ups with
  nothing said (the client now reports it, listens again every retry
  interval and collects); socket failures came back as other errors (now
  MailboxError, the socket closed and its Subscription removed); a second
  listen leaked the first; login and a bad signing key threw
  FormatException. Not covered: a sign-in page on HTTPS cannot answer at
  all, so this matters only on plain HTTP or behind something that ends
  TLS; and closing the client does not remove its Subscription (that needs
  the server, which close does not wait for) (since the fiftieth fresh review it does).
  A nineteenth review found five, measured. The key store writes two
  files one after the other (openmls's database, then the list of
  conversations), and a kill between them broke a conversation for good:
  after a join, openmls held it but nothing listed it, so it was never
  loaded, caught up or rekeyed, and its welcome could not be used again;
  after a destroy, the list held one openmls had deleted, and every
  catch-up failed on it. Start, join and rejoin now list the
  conversation before openmls writes it (join reads the id from the
  welcome first, which writes nothing), and open drops a listed one
  openmls does not hold; the list's own forget is one transaction. Two
  listens at once left a socket and its Subscription behind that pinged
  a closed client (listens now run one at a time, and a closed client
  does not collect); each dropped socket left its Subscription on the
  server (now removed); a sign-in refusal during a relisten stopped
  wake-ups for good, even after resume (it now stops like every other
  retry, and resume listens again). Not measured: with HTTP working and
  the websocket blocked, a Subscription is made and removed every retry
  interval, and fhir_db keeps each deleted one in its history.
  A twentieth review found a regression in that fix, measured: rejoin
  checked the snapshot's conversation only after openmls had joined it,
  so a snapshot of another conversation this phone holds (put in a
  commit by a member or the server) replaced that one, and the cleanup
  then deleted it. The snapshot's group id is now read from the GroupInfo
  (RFC 9420 sections 8.1, 12.4.3) and refused before openmls writes.
  Also: start with the id of a conversation already held replaced it
  silently (now refused; only tests pass an id), and open stopped
  entirely on one conversation's unreadable group (now only "no group"
  drops a listed one; any other failure is left for its catch-up).
  A twenty-first review found join had no such check: a welcome naming
  a conversation the phone holds replaced it (a group's creator picks
  its id, and the server sees every id). Measured in the client, the
  next catch-up found the conversation out of step and rejoined, so
  Bob's reply still reached Alice; the store alone was left broken. join
  now refuses it (WelcomeForHeld) and the client sets it aside, reported
  as welcome-refused.
  A twenty-second review, the first to run whole flows across restarts
  against the test server, found two, measured, and one traced. An open
  whose add the server took, with the answer lost, gave up and cleared
  its welcome; killed before destroying the conversation, the next
  catch-up applied the add with no welcome to send, and Alice wrote into
  a conversation Bob could never join. A failed offer now leaves the
  conversation, its held change and its welcome as a kill there does,
  for the catch-up to finish or drop. The welcome refusal of the round
  before let a forgery that arrived first win: Bob joined it, refused
  Alice's real welcome, and lost her first message. A joined welcome is
  now checked, as a catch-up checks a conversation, against the
  confirmation tag beside the server's commit into its epoch, and a
  forgery is destroyed (welcome-forged); unchecked for a failed link, it
  is kept and the catch-up makes the same check. A start refused at
  sign-in left the mailbox feeding the dead client its readings (now
  undone, with its timers).
  A twenty-third review found three, measured. The worst was older:
  anyone who can post to the server (the server, or any clinician, who
  under fhirant's clinician scopes may search and create Communications)
  could post a commit of their own group under a conversation's id; the
  members could not read it, took it for being out of step, and rejoined
  from its snapshot, into the poster's group, where the poster read the
  next message (THREAT-MODEL A1, A6; D7). A rejoin is now only from a
  snapshot signed by a member the stale state held, read from the
  GroupInfo's ratchet_tree before anything is written (RFC 9420 sections
  4.1.1, 7.1, 7.2, 12.4.3); refused, the conversation stays as it was,
  readable at its epoch, and whoever posted the commit can stop its key
  changes but not read it. The welcome check passed a forgery into an
  epoch the server held no commit for; every honest welcome is into
  epoch 1 (nothing adds members later yet), so one past it is refused
  (revisit with adding members). A retried open after a lost answer made
  a second conversation with the same peer; it now finishes the first.
  Not covered: a rejoin from a member Bob never saw (added while he was
  out of step) is refused too; F01 has two people.
  A twenty-fourth review found three, measured. A member's own old
  snapshot, posted again by anyone beside a junk commit in a later
  epoch, passed the signer check; every member rejoined into an epoch
  the server could not take, and messages stopped for good. The
  snapshot's epoch must now be the one its commit leads to. A commit
  posted with no snapshot threw a RangeError that stopped every send
  and collect; it is now refused like any unusable snapshot. An open
  retried after a background collect had finished the first made a
  second conversation; unfinished opens are now remembered, in the
  saved state, until the app has the conversation. The signer reader
  was checked against openmls 0.9.2's own (same wire order; openmls
  verifies the GroupInfo signature with the same leaf, rejects two
  ratchet_tree extensions, and checks every leaf's own signature).
  Not measured: an unfinished open whose peer's Device was deleted.
  A twenty-fifth review found four, measured. With a forged commit in a
  conversation's next epoch, any member's key change (D22 makes one
  every 50 messages or 7 days) lost its offer to it, and the catch-up
  merged the member's own held change before comparing it with the
  server's, leaving that member alone in the epoch for good. The held
  change is now merged only when the server's commit is the one this
  phone offered (kept per conversation, in the saved state), compared
  first; another's there drops it. A payload line-wrapped in base64,
  which FHIR base64Binary allows (R4B base64Binary.value regex) and
  fhirant stores, threw a FormatException past every catch: fhir_r4
  0.19.1's Attachment.data.object refuses the whitespace its own
  validator keeps. The mailbox now drops whitespace before decoding and
  turns anything unreadable into a MailboxError (the fhir_r4 getter is
  a work item there). A store failure in a retried open lost the
  unfinished-open entry; it is put back.
  A twenty-sixth review found three, measured. The commit search asked
  for one with no order, and anyone could post another under an epoch's
  identifier without the conditional create (fhirant answered 201): a
  phone behind was answered the forgery in 3 of 5 runs, and with no
  snapshot beside it the members split for good. The search now asks for
  the first the server took (RFC 9420 section 14: the application's rule
  for the canonical commit of an epoch; here the server's first, which
  sendCommit's conditional create keeps for honest phones). Call setup
  was encrypted in whatever epoch the caller held, with no catch-up and
  no welcome first, so after the other phone's key change, or a failed
  welcome, nothing rang; it now goes as a chat message does, under the
  lock, caught up, welcome first. A call offer collected late, even past
  the 10-day limit, still rang (the due-time check ran for chat only).
  A first fix dropped every call setup message past 90 s in the client;
  the twenty-seventh review found four, measured. That fix dropped a late
  hang-up too, so a phone already ringing kept ringing (a ringing call had
  no timer). A blob with no stored time counted as fresh. The age was
  taken at the server's answer, not when handed on. And, older than this
  step, a crash just after a call blob's taken mark loses it (nothing of
  a call is kept before the mark). Now the client hands every call setup
  message on with its age by the server's time (Incoming.age: stored time
  against ServerClock.latest at hand-on; null with no stored time, which
  FHIR R4B Meta.lastUpdated says the server always fills). The calls layer
  applies the lifetime to the offer only, as Matrix (m.call.invite
  lifetime; "The minimal recommended lifetime is 90 seconds") and Signal
  (ringrtc: offers older than MAX_MESSAGE_AGE, 60 s, refused; hang-ups
  never aged) do: an offer at or past Calls.offerLifetime (90 s, the
  caller's own setupDeadline), or with no age, never rings and goes to
  Calls.missed; a ringing call ends as missed when its offer reaches that
  age unanswered (Matrix: "no longer show the call as awaiting an answer";
  ringrtc's TIME_OUT_PERIOD on an incoming call). The crash loss stays
  open, now bounded: a lost hang-up stops ringing at the offer's lifetime,
  and a lost offer ends on the caller's phone at its setup deadline. The
  lab app had not been given a history store since this step began; it
  now opens one.
  The twenty-eighth review raised five, which I reproduced where they
  could fail. Ages were taken against ServerClock.latest, which adds the
  last round trip and a second: an answer taking 25 s made a fresh offer
  26.3 s old (measured), so an offer 60 to 89 s old would never ring
  while the caller still waited. Matrix counts "the event's age field in
  the sync response plus the time since it received the event", with no
  transit added; ages now use ServerClock.confirmed, the answer's Date
  carried forward. The test that held an answer 6 s had asserted the
  wrong rule and is replaced by the slow-answer test. Answering a call
  the ring timer had already ended opened a connection nothing closed;
  answer() now refuses an ended call. The unanswered-ring test had no
  lower bound (a timer firing at once passed); it now needs 4 to 7 s on
  a 6 s lifetime. The lab callee waited forever on an offer that would
  never ring; it now ends the run on Calls.missed (not run: the lab needs
  the Docker network).
  A twenty-ninth review found one, measured: a hang-up handled while
  answer() was making the connection ended the call before the
  connection existed, so nothing closed it (the connection still read
  "connecting" 2 s later). A connection made after the call ended is now
  closed at once and answer() throws. That review covered only call
  states; the client, keys and mailbox were not re-examined in it.
  A thirtieth review of the messaging core found two, measured. A sent
  message's stored time was taken as the server gave it: one "30 days
  ahead" was shown a month out and kept 40 days, while the receiver held
  the same fault to the answer's Date. Sent times are now held to the
  Date the same way. And a member the server had no Device for was
  skipped: with no recipient left the message was filed as sent and no
  copy existed anywhere. A message or call setup now fails while any
  member has no Device, and stays in the outbox shown not sent; it goes
  once the Device is found (a commit's wake-ups still skip such a member,
  since the commit is found by conversation). A collected blob with an
  unreadable stored time cannot reach the client's sort: the mailbox
  refuses the whole page as malformed FHIR (measured). Not reached in
  that review: ticks, catch-up and rejoin beyond a skim, open and the
  welcome, the mls_message parsers.
  A thirty-first review found one, measured, and it beat the twenty-third
  and twenty-fourth rules. The snapshot checks read its fields (group,
  epoch, signer) but not its signature: a member's real snapshot with its
  epoch changed passed them beside a junk commit, every phone destroyed
  the conversation, and only then did openmls refuse the snapshot ("The
  signature on the GroupInfo is not valid"), so anyone who can post a
  commit could delete a conversation on every phone. The client now asks
  KeyStore.verifySnapshot before destroying: the field checks, then an
  external join tried in a throwaway in-memory openmls engine, which
  verifies the signature and the tree as the real rejoin would (RFC 9420
  section 12.4.3) and writes nothing of the phone's. The parsers held up
  to every cut length of a real snapshot and 20,000 random byte changes
  (only KeysError). Ticks and open were read, not broken by test.
  Closed with the thirty-second review (below): a rejoin destroys the
  stale conversation before the key store rejoins, so a failure between
  the two left a conversation the history knew and the key store did
  not, never caught up again.
  Thirty-second fresh review (2026-12-28, against d8ba900f, the first run on
  Fable 5.2; the whole messaging core read, every test file run): it
  reproduced nothing. Followed up here, one of its three suspicions was
  real: two opens to the same peer at once each made a conversation (the
  twenty-third review's rule covered only an open that had already failed).
  `open` now runs one at a time for a peer, and a second call gets the
  first's answer (review32_test.dart O1, measured: two ids before, one
  after). The other two: `verifySnapshot` costs about 9 ms a call and holds
  no memory (measured: 2,000 calls, 188 MB at the start and 194 MB at the
  end); "attempt to write a readonly database", seen once by the reviewer
  on a loaded machine, was not reproduced. An early tick for a message
  still in the outbox is taken from a report in any conversation: read
  again, no harm found (only a phone that holds the message can name it),
  left as it is.
  The open item above is built: before the delete the client keeps the
  verified snapshot and the members' signature keys with its state
  (`rejoining`), and the next catch-up, after a restart too, finishes the
  join from them. The entry goes in the same save that keeps the rejoin's
  commit. If the conversation moved on meanwhile, the server refuses that
  commit and the catch-up rejoins again from the newest snapshot, as any
  rejoin that loses a race does (review32_test.dart R1, four cases:
  restart or not, moved on or not; measured: before, the key store held
  no conversation after the next collect; after, both phones read each
  other).
  Thirty-third fresh review (2026-12-28, against cbe68c8f, Fable 5.2,
  told to write new tests, not run old ones): 56 tests, 19 failing
  (review33_test.dart). Twelve are fixed:
  - A rejoin's delete that failed at its second step left the
    conversation in the key store's list and not in openmls; the next
    catch-up took the list's word, dropped the kept entry, and the
    conversation was lost at the next restart (K4, K6). The catch-up now
    asks openmls (`KeyStore.holds`).
  - While a rejoin waited to be finished, a send threw a key error at the
    app, a call setup did not go, and read ticks were dropped after five
    tries inside a second (W1 to W5; D9: "a moment's failure, such as
    during a rejoin, is retried"). Every send path now finishes a waiting
    rejoin first, and a key failure while one waits is not counted.
  - An app closed or killed during an open, started again, made a second
    conversation at the next open (P6): the unfinished-open mark was
    saved only once the offer had failed. It is now in the offer's first
    save.
  - Two spellings of a name that the server matches to one Device made
    two conversations (P7): opens are now held one at a time by the
    peer's Device, not the name.
  - The resend a collect starts on its own threw an uncaught key error
    when the outbox could not be read (N1): reported now
    (`resend-failed`).
  Seven failed then, each a design item of its own:
  - D1, D2, D3: anyone who can create a Device can post one under
    another phone's name, or take a phone's key packages: that phone is
    locked out at its next start (D1), a message to it is filed as sent
    and never arrives (D2, 6 runs in 8), no chat can be started with it
    (D3). This is the hole F01-PLAN.md's "identity first" revision names
    ("register another person's device name first", F01-WHOSE-PHONE.md)
    and the signed roster (F26) closes. Whether fhirant lets a signed-in
    clinician do it is not tested: the test server has sign-in off.
  - P3, P4: both phones opening to each other at once, or one opening
    before it has collected the other's welcome, make two conversations
    on each phone; messages flow in both. No rule here says which one
    stands.
  Five still fail, left failing (D1 to D3, P3, P4 above). W8 and W9 are
  closed by the row below.
  Unreadable row (2026-12-28; Grey, asked "Should the receiving phone
  show a row saying 'A message could not be read. Ask the sender to send
  it again'?": "Yes"). A message sent to a phone that then rejoins cannot
  be read there, with or without any failure: a phone that rejoins holds
  no keys for the epoch it left. RFC 9750 section 6.6 (rfc-editor.org
  text, read 2026-12-28): rejoining "does not provide the member with
  access to group messages exchanged during the state loss window" and
  "Applications may choose various configurations for providing lost
  messages". It was deleted unread (`undecryptable`) and nobody was told.
  What others do, read twice (2026-12-28, the second reader not told the
  first's findings; files named are the readers' copies of the sources):
  - Signal: the sender marks each message with a content hint the
    receiver can read without the session. Signal-Android
    MessageDecryptor.kt: DEFAULT, "we need to insert an error right
    away"; RESENDABLE, the receiver asks again (`DecryptionErrorMessage`,
    SendRetryReceiptJob) and the row waits an hour
    (PendingRetryReceiptManager `RETRY_RECEIPT_LIFESPAN`, 1 hour);
    IMPLICIT, "no error message is needed". The sender keeps what it
    sent 14 days (MessageSendLogTables, RemoteConfig), at most 10
    requests in 3 hours (RemoteConfig), and checks group membership and
    identity before sending again (ResendMessageJob).
  - WhatsApp: shows "Waiting for this message. This may take a while."
    and tells the person "ask the sender to resend the message"
    (faq.whatsapp.com/3398056720476987). No request for it in its
    public papers.
  - Matrix: Element shows "Unable to decrypt message"; the phone asks
    for the key, not the message (`m.room_key_request`), answered only
    for "the verified devices of the same user".
  - Wire (MLS): rejoins by external commit and asks for nothing again;
    it keeps a row for some failures (`persistMLSDecryptionFailure`) and
    after a rejoin a notice (`insertLostCommitSystemMessage`); many
    failures show nothing (MLSMessageFailureHandler, `Ignore`). It keeps
    three past epochs' keys.
  - RFC 9420, RFC 9750, openmls, the MIMI drafts: no request to send
    again is defined.
  Corrections to the first reading: not all show something every time
  (Wire does not); the first reader's "WhatsApp strings" file was
  Wire's. What is built, the part common to Signal and WhatsApp:
  - A row in the message's place: `ChatMessage.unreadable` above zero,
    with no sender, type or text; `Client.unreadable` tells the app. One
    row for each conversation and epoch number, counted once for each
    different blob (`MarkKind.blob`, the SHA-256 of the bytes, also
    marked for every message read, so a second copy of a read message
    met in a later epoch is not counted). Due as a message stored then
    would be. The words are the screen's (step 4).
  - Only for a blob labelled a message, an MLS application message by
    its header, for a conversation the phone is in or is rejoining.
    Call setup makes no row. A delivered or read report makes none: it
    now goes under a label of its own, `status`, as Signal's IMPLICIT
    hint does. Signal's hint is hidden from its server; this label is
    not (THREAT-MODEL.md, A1). A report is still handled by what it
    holds, whatever its label.
  - The row names nobody: nothing readable without the keys proves who
    wrote the blob. Anyone who can put a blob on the server for the
    phone can make a row appear or raise its count (review33_test.dart
    L6): at most one row for each conversation and epoch number.
  - Marking the row read tells nobody.
  - Not built: asking the sender to send again by machine (Signal's
    loop). The sender keeps its sent messages for the limit, so it can
    be added.
  Tests: review33_test.dart W8, W9 (rewritten: they asserted the message
  is shown, which cannot be) and L1 to L7. Each rule was broken in turn
  and a named test failed (7 rules, 7 caught).
  Thirty-fourth fresh review (2026-12-28, against 6f6db71d, Fable 5.2,
  told to write new tests): 39 tests, 14 failing, each 3 runs in 3 by
  the reviewer and once more in the main tree (review34_test.dart: 21
  pass, 14 fail; review34_keys_test.dart: 4 pass by the reviewer, not
  run again). 13 of the 14 fixed 2026-12-28 (see "Fixes" under this
  list); U11 is left failing, with a proposal.
  A readable message lost:
  - N5 (at epoch, inspect, members): one failure of the key store's own
    storage while a readable message is handled is taken for "cannot
    decrypt": the message is deleted from the server unread, and now a
    row is kept too. `_collectOne` treats every KeysError alike. Older
    than the row.
  - S3, S3b: the server answering one commit read as if it held none
    makes the phone report `commit-missing` and rejoin; a readable
    message waiting in its epoch is lost (`_rejoin` does not drain
    first). Whether fhirant ever answers so is not tested.
  - S1: a member's commit posted under the message label, never offered
    to the server, is applied by `_handleMessage` with no drain; the
    message behind it is lost, then a rejoin. Only a member can do it.
  Stuck:
  - S2: a kept rejoin snapshot that can never be joined (its saved
    bytes damaged on disk; no real openmls refusal reproduced): the
    conversation never comes back, even once the server holds a newer
    snapshot.
  The row shown wrongly:
  - U2, U2b: the store refusing the blob mark with the app alive counts
    one lost message again at every collect (2 after one refusal, 6
    after five). The doc said only a death could.
  - U17: two messages lost in one epoch, stored 9 days 23 hours apart:
    the row is due with the first, and is deleted while the second is
    2 hours old.
  - U11: a message lost to a rejoin, then sent again from the sender's
    outbox and read: the row still says a message could not be read.
  - N5 at receive: the message is kept and reported delivered, and not
    handed on `incoming` in that run.
  - U12: a second loss in an old epoch raises the count of a row that
    sits above a newer message.
  - U15b: a message sent under the status label is read with no blob
    mark; the same bytes under the message label then make a row. Needs
    a sender that labels wrongly.
  Held: 25 tests (store failures and kills at the row, the mark and the
  acknowledgement; three collects at once; a drain and a collect on one
  blob; paging; purge; ticks under the new label through restarts and
  resends; about 80,000 damaged inputs to the content readers; four on
  history_io). Not reached: a message shown twice (suspected path: a
  kill between keep and the handed mark, then a resealed copy due in
  another hour); peek.dart and mls_message.dart directly; proposals
  posted as messages; sent-message due times; a collect answer with no
  Date.
  Fixes (2026-12-28, one commit each, each test seen failing first):
  - N5, all four: the key store's errors are sorted in tremulator_keys.
    `BytesRefused`: the bytes given are at fault (malformed, or refused
    by MLS in this phone's state). `NotHeld`: the store holds no such
    conversation. Any other `KeysError` is the store failing. Sorted by
    the start of the library's error text, the only thing it gives
    (openmls_dart 3.3.0 `rust/src/api/engine.rs`, `process_inspected`
    and its helpers, the welcome and external-join functions, read
    whole); a text not on the lists counts as the store failing, so an
    unknown error keeps a blob and never deletes one.
    bytes_refused_test.dart pins it against the real library. In the
    client only a refusal or `NotHeld` counts a blob lost; a store
    failure leaves it on the server (`key-store-failed`), and is no
    longer a reason to rejoin or to call a welcome forged. A message
    kept before a key store failure at the last step is handed on by
    the collect that finishes it. Not sorted: a storage failure inside
    openmls while it processes a message would arrive as "Failed to
    process message" and count as a refusal; the engine works on a copy
    in memory there, so none is expected, and none was produced.
  - S3, S3b: an empty answer for the commit into the phone's own epoch
    starts a rejoin only when the saved state still holds the rejoin
    entry and the key store holds the conversation (the app died after
    joining and before its commit was kept): the one way a phone is in
    an epoch whose commit the server never held. Then what waits in the
    epoch is read first. Otherwise `commit-unanswered` and the catch-up
    fails, to be tried again. Limit: a server that has really lost the
    commit leaves that conversation's catch-up failing. epoch_test.dart's
    test of the unkept commit wiped the whole client state, which no
    death leaves; it now builds the state a death leaves.
  - S1: a blob that is not an application message, by its header or once
    opened, is refused. Changes come only with the commits.
  - S2: a kept snapshot that is refused is replaced by the one beside
    the newest commit the server holds, after `verifySnapshot` against
    the members' keys kept with the old one; if none passes, the next
    catch-up looks again (`kept-snapshot-refused`, `rejoin-refused`).
    The review's S2 expected the conversation to stay gone until the
    peer's next key change; it comes back at once from the server's own
    copy, and the test says so. S2b (new) covers the wait.
  - U2, U2b: the row lists the SHA-256 of each blob it counts
    (`ChatMessage.lost`), in the write that raises the count: 1 after
    one refusal of the mark, 1 after five, and 1 after a death between
    the row and the mark (was "1 or 2"). The app is told when the row is
    written. Cost: 64 bytes in the row's record for each lost blob.
  - U17, U12: the row takes the time and the due time of its newest
    loss. `History.move` writes the row in its new hour, then deletes it
    from the old; a death between leaves two copies, never none.
    `Client.messages` hides the older and still fills its page; the next
    move deletes it (U21, U22, history_test.dart).
  - N5 at receive: see N5.
  - U15b: every blob read is marked, whatever its label. One more mark
    for each report read.
  Seen while fixing, not changed: a tick report that cannot be encrypted
  is retried five times and then dropped; a key store failure there
  counts like a refusal to encrypt, so five store failures in a row
  would drop ticks. Not tested.
  U11, PROPOSED, not built. A message lost to a rejoin and then sent
  again from the sender's outbox is shown, and the row still says a
  message could not be read. The receiving phone cannot tell that the
  new blob is the lost one sent again: a blob it cannot open names no
  message, and the copy sent again is a different blob. Looked for a
  standard way to say so (2026-12-28): draft-ietf-mimi-content-10, full
  text, 0 lines with retransmi, resend, re-send, sent again, replay,
  lost or retry; its "duplicate" lines are about message ids ("which
  duplicate another message ID already encountered" is a reason to
  reject) and map keys. draft-mahy-mimi-message-status-02, full text, 0
  lines for all ten words. Neither defines one.
  Signal, source read 2026-12-30 (Signal-Android main, MessageDecryptor.kt,
  PendingRetryReceiptCache.kt, MessageContentProcessor.kt; libsignal
  protocol.rs): the message that could not be read is named by the sent
  timestamp on its envelope, which the receiver reads without opening the
  message ("data class RemoteMessageId(val author: RecipientId, val
  sentTimestamp: Long)"). The sender finds its copy by that timestamp and
  sends it again with the first copy's sent time (ResendMessageJob is
  given "messageLogEntry.dateSent"; the job itself was not read). The
  receiver matches the new copy to what it was waiting for by author and
  timestamp ("Incoming message matches a pending retry we were
  expecting.") and deletes the pending entry. How long it waits before
  showing an error was not read (PendingRetryReceiptManager.kt, 404).
  So Signal ties the two copies by a name both carry outside the sealed
  bytes. Here a blob carries no such name, and one added to the
  Communication would show the server which blobs are the same message.
  The note below ties them by the hash of the first blob, which the
  receiver already holds, and the server learns nothing from it.
  DECIDED 2026-12-30. Grey was asked and answered "I have no idea"; the
  choice is Claude's. Not the note first proposed (a phone that seals a
  message again also sends an encrypted note listing the SHA-256 of its
  earlier blobs): the MIMI protocol draft already gives each message a
  name both copies carry, so nothing new is defined.
  BUILT 2026-12-30 (branch u11-frank). Sources read that day, full
  sections: draft-ietf-mimi-protocol-05 section 5.4.1.1, "the client
  calculates the franking_tag, as the HMAC SHA256 of the
  application_data ... using the salt in the MIMI content format",
  "franking_tag = HMAC_SHA256( salt, application_data)", "The client
  includes the franking_tag in the Additional Authenticated Data of the
  MLS PrivateMessage using the frank_aad Safe AAD component";
  draft-ietf-mls-extensions-08 section 4.9 (SafeAAD, SafeAADItem, items
  "sorted in increasing numerical order of the component_id") and
  section 7.5 ("0x8000 0000 to 0xFFFF FFFF are for private use"); RFC
  9420 section 6.3 (PrivateMessage carries authenticated_data outside
  the encrypted parts) and 6.3.1 (it is in PrivateContentAAD, the AAD of
  the content's encryption; "It is up to the application to decide what
  authenticated_data to provide").
  - Every message this client seals (chat or report) carries its
    franking tag in the authenticated data, as one Safe AAD item. The
    same content sealed again gives the same tag.
  - A blob that cannot be read and is counted in a row has its tag kept
    in the row beside its hash, and the tag is marked (a new mark kind,
    frank).
  - A message that is read has its tag worked out from its content and
    salt and kept in its record. If that tag is marked, every blob in
    the conversation's rows that carried it is taken out of its row. A
    row left counting none is kept with a count of zero, hidden from
    the message list, and told to the app once with the count zero.
  - A blob that cannot be read whose tag is that of a message already
    read (an older copy that reached the server late) makes no row.
  Departures, each for a stated reason:
  - The component id is 0x80000001, private use: the draft's frank_aad
    is not assigned ("Value: TBD1", section 10.1).
  - The GroupContext does not announce Safe AAD (the safe_aad component
    of section 4.9): openmls_dart 3.3.0 has no app_data_dictionary
    extension.
  - No server franks anything and no room has a franking_agent: only
    the tag is used.
  What the server can now see: that two blobs are the same message (the
  tags match). Signal's server sees the same from the sent timestamp.
  Without the salt, which is inside the message, the tag says nothing of
  the content.
  What a third party can do: a blob put on the server with a tag copied
  from a real message makes a row, as any unreadable blob does, and the
  row goes when that real message is read. It cannot take down a row
  for a blob that carried another tag.
  Not built: a history has no way to delete one row, so an emptied row
  stays, hidden, until its hour is purged.
  Tests: U11 passes. New in review34_test.dart: U11b (the app is told 1
  then 0), U11c (two lost, one sent again: the row counts 1; told 1, 2,
  1), U11d (the app closed and started between), U11e (an older copy
  arriving after the message was read makes no row). U11c and U11e seen
  failing with their rule switched off. New in the keys package,
  authenticated_data_test.dart, 7 tests: the SafeAAD framing against
  bytes built by hand from the draft, the authenticated data read from a
  real blob without its keys, a message sent without any carries none,
  and a blob whose authenticated data was changed does not open.
  Measured after the fixes (2026-12-29, 24c977a0): keys 96 pass, mailbox
  28, calls unit 28, call integration 31, client 380 pass and 5 fail: U11
  and review33_test.dart D1, D3, P3, P4. D2 passed in that run and
  failed 3 times in 3 run alone straight after: its failure message
  names which of two Devices the server's search gave, so it still
  fails on purpose, and can pass by chance.
  One chat for two phones (P3, P4). Proposed 2026-12-28; Grey "yes"
  2026-12-29; BUILT 2026-12-29 (see "As built" after the plan).
  The fault: each phone that starts a chat makes a conversation under a
  random id, so two people who each tap Start chat have two chats, and
  so does one who taps it before the other's invitation has arrived.
  What others do, one source read (2026-12-28): Wire, on MLS like this
  client. Its server names the one conversation for two users, the
  first phone to set it up wins, the other joins it (kalium
  MLSOneOnOneConversationResolver.kt: if an established group is held,
  "skipping"; else fetchMLSOneToOneConversation, then
  joinExistingMLSConversationUseCase). WhatsApp, Signal and Matrix were
  not read for this: unknown here.
  The plan, Wire's shape with this server's rule "one commit for an
  epoch, the first kept" as the judge:
  - The conversation's id is worked out from the two phones' Device ids
    and a slot number, starting at 0, so both phones reach the same id.
    (Changed 2026-12-30 to the two phones' signing keys: see the
    thirty-ninth fresh review.)
  - The phone whose first commit the server keeps has made the chat. The
    other drops its own copy, collects, and joins by the invitation.
    Opening a chat that exists returns it.
  - An id anyone can work out can be taken first by a third phone (today
    nobody can guess the id, and `_differsFromServer` leans on that). So
    a slot counts only if the first commit kept by the server is signed
    by one of the two phones (the key the server lists for the Device
    today, the signed roster's after F26). A slot taken by anyone else
    is skipped and the next number tried, by both phones alike.
  - An invitation that arrives for the id while this phone's own copy is
    still unsettled is left on the server until it is settled (today it
    would be refused and deleted).
  Changes: client.dart (open, the first-commit walk, the welcome
  handler); tests P3, P4 and new ones for the third phone, the kill
  between steps and the lost answer. `open` called twice for one peer
  returns one conversation, which is a change for its callers.
  Limits: the other member's name is still whatever their phone claims
  until F26; a third phone can waste slots, one request each to skip.
  As built (2026-12-29):
  - `oneToOneId(a, b, slot)`: the first 16 bytes of the SHA-256 of a
    label, the two Device ids in order, each after its length, and the
    slot number.
  - `Client.open` walks the slots (`_pairSlot`). A first commit counts if
    the snapshot beside it passes `verifySnapshot` against the two
    phones' signing keys (this phone's own and the one the server lists
    for the peer's Device) at epoch 1; if not, `slot-skipped` and the
    next. No first commit: the phone makes the conversation there and
    offers it. Refused (`open-lost`): its copy goes and the walk runs
    again. A first commit that counts: the conversation is returned if
    held; if not, the phone collects, again every `collectRetry` for
    `inviteWait` (10 s, a choice, unmeasured), then throws, and the next
    open looks again.
  - A phone whose offer got no answer keeps its copy at epoch 0. Its
    catch-up, finding another's commit first under the id, drops the
    copy (`open-lost`) and no longer tries to rejoin, which was refused
    for good. At epoch 0 nothing is read from the mailbox before the
    commit is applied: what waits under the id was written in the
    conversation that was kept.
  - A welcome into an id this phone holds an epoch-0 copy under settles
    the copy first (a catch-up) and is then joined; if the catch-up
    fails the welcome stays on the server.
  - Every welcome is now checked as the one chat of this phone and its
    sender: its id is the pair's slot as the server shows it, and its
    members are exactly the two signing keys. The sender's key and the
    slot are read before the welcome is joined, so a failed link leaves
    the welcome on the server with its key package unspent, and nothing
    is asked of the server after the join. Without this check a third
    phone holding a key package could put its group on a phone under
    two other people's id, with no commit on the server at all.
  - Cost, counted in requests: an open asks for the peer's Device and
    one commit for each slot looked at; a welcome the same.
  - Tests: one_chat_test.dart (7; each of the welcome check, the epoch-0
    drop and the slot skip switched off fails one or more of them), and
    P3, P4. Measured 2026-12-29: keys 96 pass, calls unit 28, call
    integration 31, client 386 pass and 6 fail: U11, D1, D2, D3 on
    purpose, and two that passed 3 of 3 alone straight after (W10 a
    30 s timeout, lab_cli a send 170 ms late; load average 23 in that
    run). R4 (review12_order_test.dart) failed on the first build, "register()
    first" on a phone started offline: open now registers before it
    works out the id.
  - Not built: joining a chat whose invitation is lost for good (the
    phone would have to join from the server's snapshot); `open` throws
    there each time. (Built 2026-12-30: see the thirty-ninth fresh
    review.)
- **Thirty-fifth fresh review (2026-12-29)**, on 7a69ad51 (before the
  one-chat change): 34 new tests (review35_test.dart 31,
  review35_keys_test.dart 3), 12 failing, 6 faults and one smaller; 10
  of the 12 failed 3 runs in 3. All fixed 2026-12-29:
  - K6, K7, K8 (and sweep K4): a key store failure reading the snapshot
    or epoch just after a rejoin left the phone joined with its commit
    neither kept nor offered and the rejoin entry gone; every catch-up
    then failed (`commit-unanswered`) until the peer changed its key.
    The entry now stays until the commit is ready to offer.
  - C1, C5: one conversation whose catch-up fails every time (a commit
    the server no longer gives; two commits posted under one epoch,
    which the server answers 412) stopped every conversation's
    messages. A collect now leaves what waits for the failing
    conversation, in order, and reads the others. Limit: that one
    conversation stays stuck; the test server takes a stranger's commit
    unauthenticated (F26).
  - A5 (and sweep K9): the app was not told of a row when a read back
    from the store failed. It is told from what was written.
  - A1: a purge racing a second loss left no row. `History.move` now
    says whether it wrote; if not, the loss starts a row.
  - G1, G2: a chat message under the call label threw a FormatException
    out of the collect, and its bytes under the message label later made
    a row. Reported (`call-unreadable`) and dropped; every blob read is
    marked.
  - K15: a key store failure sealing a message already in the outbox is
    thrown as "not sent yet".
  - G1's assertion compared a record holding a list, which is never
    equal; corrected.
  What held: 22 tests, among them kills and store failures at every
  call in turn during a read, a send, a rejoin and a key change.
  Not reached by the review: `_rejoinFromServer` with a non-member's or
  an older snapshot; the web History in a browser; a state save failing
  at the rejoin step; the one-chat code.
  Suites at b7d46c85 (2026-12-30): client 419 pass, 4 fail (U11, D1,
  D2, D3, all on purpose); keys 99; calls unit 28; call integration 31.
  Mailbox not rerun (not changed since 28 passed at 24c977a0). K9 was
  fixed after the first try: the read of the earliest hour for the
  purge timer sat between the row's write and telling the app. After a
  blob fails, that conversation's catch-up is left to the retry; with
  that, sweeps A6, K12, C1 and C5 passed twice with no 429 from the
  test server (A6 and K12 had each met one before). Requests per round
  before and after were not counted.
- **Thirty-sixth fresh review (2026-12-30)**, on b7d46c85: 44 new tests
  (`review36_test.dart`), 17 failing, each 3 runs in 3. Fixed:
  - F1, F2, F3 (a forged invitation kept): a third phone's welcome under
    two other people's id was joined before it was checked, and a key
    store failure or a death just after the join left its group on the
    phone (3 of 5 key store calls, 5 of 15 deaths). Now the welcome's id
    is read first (openmls inspectWelcome, which writes nothing) and one
    that is not the id of this phone's chat with its sender is never
    joined. One that passes is written down before the join (the
    client's state, `unsettled`) and is not a conversation until checked;
    left unchecked, it is checked or dropped before the next collect or
    open, after a restart too.
  - O17, O18, O20, O6 (a copy nothing listed): the same list names a
    conversation being made until its add is kept, and a copy being
    dropped until it is gone. A key store that failed after making the
    conversation, or at the destroy, left a copy that made every later
    open throw and had the peer's invitation refused and deleted.
    `KeyStore.drop` can be repeated.
  - O7: a held copy at epoch 0 is caught up and the walk made again; it
    was sent to wait 10 s for an invitation nobody sent.
  - O8, O9: `open` first gives the chat the phone already holds with the
    peer's signing key and nobody else, under whatever id (one made
    before ids were worked out; one under a later id whose earlier id
    has since come free).
  - O11: with the link down, `open` gives the chat held with the key the
    server listed for that name at an earlier open (kept in the state).
    Not by the name in a member's credential, which nothing checks yet.
  - O12: `open` to the phone itself is refused before anything is made.
  - L1, L2, R3: a row written by a history that then failed is told to
    the app at the retry, once.
  Tests changed: F3 expected the failure after the join to be reached
  once; with the id read first it is not reached (now 0), and F4, new,
  reaches it with a welcome under the right id that holds a third
  member, with a failure and with a death.
  What held: 27 tests (failure at every step of an open on one phone in
  three scenarios, 15 sweeps; third phone taking ids; collect past a
  broken conversation; kills in a rejoin).
  Not reached by the review: a peer whose listed signing key changes or
  is missing; a welcome with a forged sender posted raw; a welcome at
  epoch 2; faults on both phones in one round; both phones rejoining;
  an open during wake-up collects; the web History.
  Run at 453482a8: review 36's file with the one-chat tests, 53 pass
  (every sweep 0 bad; O6 alone 38 steps, O6 at once 76, F1 2, F2 12, R3
  45). F4 fails 2 of 2 with the write-down before a join switched off.
  Keys 101 (two new tests for `drop` and `inspect`); calls unit 28;
  call integration 31. `drop` for an id listed with no group behind it
  (a destroy cut between its two steps) is not tested: nothing in the
  tests can cut a destroy there.
  Whole client suite at 2109a368: 462 pass, 7 fail. Four on purpose
  (U11, D1, D2, D3). Three new, each 3 of 3 alone: review 22's O1 and
  review 5's F4 and F4b. Their harnesses kill the app at the first save
  of an open; the note now written ahead of making the conversation is
  a new first save, so the kill came before any conversation existed
  and the tests found none to look at. Tests changed, the code not: the
  four harnesses that kill, fail or picture the app at a save
  (`CrashingHistory` 'state', `DyingHistory`, `DieAfterEmptySave`,
  `SnapshotHistory`) pass over that note (`writtenAhead`,
  kept_test.dart), which puts each back at the save it was written
  for. Review 4's R4, review 17's S3 and S3b and review 18's R1 had
  kept passing at the moved point; they are back at theirs too. A
  failure or kill at the note's own save is what review 36's sweeps do.
  The eight files using these harnesses after the change: 84 pass, 0
  fail. The whole suite was not run again on it.

- **Thirty-seventh fresh review (2026-12-30)**, on 2109a368: 36 new tests
  (review37_test.dart 34, review37_keys_test.dart 2), 12 failing, each 3
  of 3 alone. Three faults, all fixed (10acd794).
  1. Settling dropped a copy an open was still making (W2 alone 7 bad of
     38 steps, at once 5 of 76; X1 open 9 or 10 of 38; W4 at three
     calls; W6; K1 in the key store, 20 rounds of 20). A wake-up collect
     or a Start chat with someone else took the entry written ahead of
     making the conversation for a leftover. Fix: a step has its copy in
     hand (`_inHand`, in memory); `_settle` leaves such a copy to its
     step, and an open into an id in hand waits and looks again. In the
     key store, `start`, `join` and `drop` run one at a time.
  2. An invitation refused and deleted while this phone's own offer was
     unanswered (W1). Fix: the welcome waits for the open that has the
     id in hand; a message into such an id is left on the server.
  3. A welcome whose sender's Device the server does not hold stopped
     every collect, and after an unchecked join every open (D1, D2, D3).
     Fix: `signingKeyOf` gives null for the server's own 404 or 410
     (FHIR R4B http.html, read), so the welcome is refused and the copy
     dropped; a 404 that is not the server's (a portal page) is still a
     failed link.
  Test changed: D2's harness check that the Device is gone expected
  `signingKeyOf` to throw, which was the fault; it now expects null.
  What held (24 tests): the history writing then failing or the app
  killed at every history call of an open (S1, S2: 29, 53, 43 steps);
  the same store call failing or killing on both phones (B1, B2: 76
  each; B3 13); collects run as each request leaves (W3, X2, Y2); an
  open beside a join (X1 join 51, Y1 51); both phones rejoining (R5,
  R6 54, R7 8); two old random-id chats (H1); `drop` beside `join`
  (K2).
  Not reached by the review: a peer whose listed signing key changes,
  or a reinstall under the same name; a welcome at epoch 2, a second
  welcome into a healthy chat, a welcome into a chat mid-rejoin, a raw
  welcome under the right id with a forged sender; an entry settled
  after the server lost the first commit; two Devices under one name
  for `_peers`; faults at different steps on the two phones; the web
  History. Not checked: whether fhirant lets anyone delete a Device,
  as the test server does (D2: DELETE answered 204).
  Run at 10acd794: review 37's, review 36's and the one-chat tests
  together, 86 pass, 1 fail (D2, its harness check; with the check
  corrected D1, D2, D3 pass 3 of 3). Every sweep 0 bad: W2 38, 76, 67
  steps; X1 open 38; O5 and O6 as before. Keys 103, mailbox 28.
  Whole client suite at d526b1a7: 499 pass, 4 fail (U11, D1, D2, D3,
  all on purpose). Calls unit 28, call integration 31, app analyze
  clean.

- **Thirty-eighth fresh review (2026-12-30)**, on d526b1a7: 32 new tests
  (review38_test.dart 29, review38_keys_test.dart 3), 8 failing, each 3
  of 3 alone. Review 37's copy-in-hand fix held under every sweep aimed
  at it (W7 to W11: 91, 91, 14, 14, 77 steps, 0 bad).
  1. A welcome under the id of a conversation waiting to be rejoined
     was joined and then destroyed (M1); a key store failure at that
     destroy, or a death just after the join, left the third phone's
     group as the chat, and what the phone then wrote went to the third
     phone (M2, two cases). Fixed: a conversation this client lists and
     the key store does not hold comes back by its rejoin only; such a
     welcome is refused, not joined, its key package unspent.
  2. A welcome from a Device whose listed signing key is not base64url
     stopped every collect, and after an unchecked join every open (N1,
     N2). Fixed: `signingKeyOf` throws it as its own kind
     (`KeyUnreadable`), and the client refuses what such a Device sent,
     as for a missing Device. (Returned as null at first, which broke
     review 18's M4, "is a MailboxError"; it still is one.)
  3. A phone replaced under the same name can never chat (S1 a
     reinstall before any chat, S2 a new key listed after one). NOT
     fixed, on purpose: which key is a phone's is the signed roster's
     to say (F26; F01-PLAN.md, "Revision 2026-12-25: identity first",
     withdrew trusting the server's list). S1 and S2 stay failing, with
     review 33's D1, D2, D3.
  Smaller, fixed: Start chat with a 3 s invitation wait ended after 16
  s while wake-ups kept coming (L1); `_awaitInvited` now waits for a
  collect no longer than its limit. And the welcome handler looks again
  after each wait before it takes an id in hand (a gap the review read
  and could not reach).
  What held (24 tests): close while a collect waits on an open (C1); a
  second invitation into a healthy chat (E1, E2: 40 steps each); seven
  kinds of unreadable snapshot beside a third phone's commit (G1);
  three phones opening to each other at once (T1, T2); faults at
  different steps on the two phones, a sample of 462 pairs each of
  about 3,300 (B4, B5, B6); a refused key store step not blocking the
  next, and destroy beside start or join (K1 to K3).
  Not reached: the full two-phone fault table; a welcome at epoch 2; a
  raw welcome under the right id with a forged sender; an entry settled
  after the server lost the first commit; two Devices under one name
  for `_peers`; a sender registered again under a new Device id; the
  web History. Not checked: whether fhirant lets a phone give its own
  Device an unreadable key.
  Run on the fixes (79a39d44, in the review's worktree): M0, M1, M2
  (two cases), N1, N2, L1, C1, E1, E2 pass (E1 and E2 41 steps, 0
  bad); S1 and S2 fail as said.
  Keys 106, mailbox 28, calls unit 28, app analyze clean. The keys
  suite failed 2 runs of 4 first, at "an open that fails leaves no file
  of it open": its listing of the process's open files followed links
  and threw when a file of another test closed meanwhile. Links are no
  longer followed there: 5 runs of 5 pass.
- **Thirty-ninth fresh review (2026-12-30)**, on c852a1bc: 30 new tests
  (review39_test.dart), 9 failing, each 3 of 3 alone; two faults.
  Before it, the whole client suite on c852a1bc (stopped at 259 tests)
  showed that review 38's fix of L1 cut an open off at the wait while
  its own collect was fetching the invitation (review 37 W2 at step 64,
  one_chat_test's lost-invitation test). First fix, withdrawn the next
  day: the open waited for one pass of a collect to its end. Review 39's
  L2 to L5 showed a read the link holds then holds the open (no answer
  in 30 s), against the plan ("then throws, and the next open looks
  again"). As it stands (2026-12-31): the open waits for one pass of a
  collect (`_collectOnePass`, so not for the rounds wake-ups add) and
  no longer than the wait, and an open that gives up at the wait while
  its collect is still reading throws, as the plan says. Under heavy
  load a sweep with a 3 s wait can therefore show a step where the open
  threw (W2 at step 64 was one, at load 20). L2 in review38_test.dart
  was rewritten to the plan: within three taps on a link of 1 s a
  request she has the chat, by the invitation, with Bob's earlier
  message read. L1 ends at 4.1 s against its 9 s.
  1. A real invitation was deleted and the chat could never be opened
     (U1, U3, U5, U6, W12). Both tap Start chat, the loser's answer is
     lost, and she taps again while her phone collects the invitation.
     The second open's catch-up dropped her copy while the welcome's
     handler waited its turn for the same lock; the handler's catch-up
     then ran on the handle of the copy that had gone, the key store
     answered that it holds no such group, and that was taken for a
     welcome that cannot be read. Fixed: a catch-up asked for by a
     caller that looks afterwards at whether the conversation is still
     held does nothing if it went meanwhile (`ifHeld`, three callers),
     and the handler leaves the welcome on the server when the copy it
     met has gone or is going. On the fix: U1 0 bad of 12 steps, U3 0
     of 12, U5 0 of 12 rounds, U6 0 of 5, W12 0 of 5. U4, which passed
     in the review, then gave 1 bad round of 10: the list of
     conversations is cleared before the key store's delete, and a
     welcome joined between the two was refused as into a held
     conversation. Fixed the same way (left on the server).
  2. A phone whose Device the server no longer held registered again,
     with the same keys, under a new Device id (V1 to V4). Its peer went
     on sending to the old id (V1); the two worked out different chat
     ids and held different chats (V2); an invitation from the old id
     was refused and deleted, or the joined copy dropped at the settle,
     because the sender's Device was gone (V3, V4). Read in fhirant's
     source (smart_scopes.dart, defaultScopesForRole): a clinician
     account held `user/*.*`, so any clinician account could delete any
     Device (not since fhirant #214; see the fifty-eighth fresh review).
     Fixed, three parts:
     - The chat id is worked out from the two signing keys
       (`pairChatId`), not the Device ids. The key is the phone's own
       (DECISIONS.md D7); the Device id is the server's. Tests that
       worked the id out from Device ids now use the keys (one_chat,
       review 36, 38, 39).
     - A member's Device id is asked for at each use, never remembered.
       One more request for each member at each send.
     - An invitation that has not come when the wait ends, when a
       collect begun since the open began has read all that waits for
       the phone and found none, is replaced by a join from the snapshot
       beside the newest commit the server holds (`_joinFromSnapshot`;
       RFC 9420 section 12.4.3.2, as a rejoin is). Only after such a
       collect: a phone that joins from the snapshot cannot read what
       the peer wrote before it joined, which an invitation still
       waiting on the server would let it read. Review 39's L6 expected
       that open to throw; it now expects the chat (reason in the
       file). The snapshot must be signed by one of the two, and
       the conversation joined must hold the two and nobody else, or it
       is dropped. Written down as a rejoin first, so a failure or a
       death part way is finished by the next catch-up. This closes the
       limit recorded with the one-chat build.
     V1 (both cases), V2, V3, V4 pass.
     One older test changed, with the reason in the file: one_chat_test
     expected an open to fail when no invitation comes; it now expects
     the join from the snapshot, a message each way, and the late
     invitation to change nothing. New beside it: a newest snapshot
     signed by neither of the two is not joined from, and the open
     fails as before.
     Limits: a third phone that posts a commit under the id stops the
     join from the snapshot (the newest snapshot is then not signed by
     either), as it already stops key changes. A death between the note
     and the join is finished by the next catch-up without the check
     that the members are the two. (Closed 2026-12-31: see the
     fortieth fresh review.)
  U11's code, in the whole suite on 8afa8b31 (stopped at 171 tests):
  review 35's K2 failed. The take-down of a row ran before the note
  that this run kept the message, so a store failure there left the
  retry to take the message for a copy and hand nothing on (handed on
  [b7], expected [a7, b7]). Moved after the note: K2 passes.
  What held in review 39 (21 tests): a destroy cut half way (A1, A2);
  the collect an open leaves running (L2 to L6); the wait on a copy in
  hand (W13 65 steps, W14 14 steps, 0 bad); a forged sender (F5, three
  cases); a first commit lost after an unchecked join (S3); an old
  invitation (E3); 1,155 pairs of faults on two phones (B7 to B9), 0
  bad.
  Not reached by it: the rest of the two-phone table; a Device deleted
  with no re-registration; a forged welcome at epoch 2 from the peer
  itself; the web History; a true mid-call cut of a destroy.
- **Fortieth fresh review (2026-12-31)**, on e2532631: 58 new tests
  (review40_test.dart), 20 failing, each 3 of 3 alone; ten faults, all
  fixed the same day on branch r40-fixes.
  1. A welcome whose sender is no Device id ("Device/", "Patient/1",
     "Device/a/b", another server's address) stopped every collect for
     good (E1): the server's answer to the lookup was no word on a
     Device. A sender that is no FHIR id (R4B datatypes.html, id) now
     lists no key, and the welcome is refused.
  2. One failed Device lookup while a message was encrypted again left
     the new blob under the old upload key; the server answered with the
     old copy and the message was filed as sent (C1). Sealing changes all
     of a message or nothing; the recipients are looked up apart.
  3. A message or read tick tried again went to the Device it was first
     prepared for (C2). The recipients are now asked for at each
     delivery.
     First done under the conversation's lock, where a lookup the link
     held also held every collect (kept_test, "ticks being sealed stay
     in the kept state", in the whole suite the same day); now done
     beside it, with the sending.
  4. One conversation stuck for good stopped every new chat whose
     invitation was lost (B1): the join from the snapshot waited for a
     collect with nothing left for the retry. It now asks that every
     welcome was handled.
  5. A join from the snapshot cut short by one failed request was
     finished without the checks, in a chat with a third phone (J1) or
     from an old snapshot (J2). The note says it is a first join; whoever
     finishes it takes the newest snapshot, and the members are checked
     before anything is offered. This closes the limit recorded in the
     thirty-ninth review.
  6. A message the peer wrote before this phone joined from the snapshot
     went with no trace (J3). It now leaves a row, if the conversation is
     the one chat of this phone and the message's sender.
  7. A message was sealed after a rejoin the server had refused, in an
     epoch nobody else was in (C3). The phone rejoins again first, up to
     five times, then says the message is not sent. The same for a call.
  8. The join from the snapshot ran although the invitation had come
     after an earlier collect (B2). It now follows the last collect of
     the wait, and none may be under way. The last falls three times its
     own length, at least 0.5 s, before the end of the wait.
  9. The mark of a lost blob's tag came after its row, and a take-down
     whose write then failed was not told (F1, F2). The mark comes first;
     a take-down not told is told at the retry.
  10. A message kept by a history that then failed was never handed to
      the app (F8). Noted before the write.
  Tests changed, each with its reason in the file: client_test's request
  count (10 to 15 for 5 messages: a Device lookup for each peer at each
  send, since the thirty-ninth review); C3's and F1's own harness checks,
  which named the old order of steps (F1 now fails at both places).

- **Forty-first fresh review (2026-12-31)**, on 7b8d5e57: 55 new tests
  (review41_test.dart), 15 failing, each 3 of 3 alone; nine faults, all
  fixed the same day on branch r41-fixes.
  1. The join from the snapshot ran with the invitation waiting on the
     server (M1, brought in by the fortieth's fix 8): a collect also
     catches up every other chat, so on a slow link the last one had read
     what waits long before. The server is now asked just before the join
     whether an invitation into that chat waits; no answer within the
     wait means no join. This takes the place of fixes 4 and 8 of the
     fortieth review, whose conditions on the last collect are gone.
  2. A message from a Device since deleted, its phone registered again,
     for a chat not joined yet, went with no row (K1). The chat's maker is
     then read from the snapshot beside its first commit.
  3. What was sent to a Device id its phone had left was never collected
     (R3). The phone keeps every id it has had and collects, and is woken,
     for all of them.
  4. An invitation that came while a first join from the snapshot was cut
     short was refused and deleted (N3). It is now joined, and the
     unfinished join given up.
  5. A first join refused by the server, or found out of step after a
     death, was finished as a plain rejoin, without the check of the
     members (N2): a third phone in the chat read what was written. The
     note now stays until the server takes the join.
  6. An invitation kept over a dead link went to the Device its peer had
     when the chat was made (W1). Looked up when it goes.
  7. A store failure during a send was thrown as the store's own error
     with the message in the outbox, or already sent (O2, O4). The app is
     told "not sent yet", or nothing if it went.
  8. A message the link held while more than five later ones went was
     refused by the peer (O1; openmls `sender_ratchet_max_out_of_order`,
     5 by default). Now 1000, as far as openmls skips forward. RFC 9750
     section 7 leaves the number to the application; libsignal keeps 2000
     (consts.rs, MAX_MESSAGE_KEYS). The cost: the key of a message that
     has not come is kept until the epoch ends.
  9. A collect stopped after a rejoin the server refused, and with no
     wake-up the peer's next message was unreadable (R1). It rejoins
     again, up to five times, then on the retry timer.
  And one the review reported by reading: a first join that fails every
  time stopped Start chat with anyone else (N5, added and seen failing).
  Tests changed: in review40_test and review41_test "her invitation is
  lost" took place by the phone getting a new Device id, which by fix 3 no
  longer loses it; the harness now takes the invitation off the server.
  Not covered: a peer's commit landing during the recipient lookup (D9),
  faults on both phones at once in this code, the web history.

- **Forty-second fresh review (2026-12-31)**, on e581a733: 57 new tests
  (review42_test.dart), 18 failing, each 3 of 3; nine faults, all fixed
  the same day on branch r42-fixes. The first, second and ninth came with
  the forty-first's fixes.
  1. With a third phone in a chat whose invitation had not gone, every
     collect threw (B1). The invitation goes to the name the chat was
     opened to.
  2. A late invitation threw away a join the server had taken (A4). The
     server is asked whether it holds the join's commit, and the note of
     the join goes in a save.
  3. An unfinished first join was finished with the invitation waiting
     (A1, A2). Asked before every try, not the first alone.
  4. An invitation met a join that had never left the phone, which was
     then offered and taken (A3). Given up instead.
  5. A request that failed just after a refused rejoin ended the tries
     (C1). The retry timer runs for as long as a rejoin stands refused.
  6. A history that wrote and then failed at the taken mark, or at a
     tick's row, left the app untold; a call was lost (K2). Each is noted
     before its write, and a call not read yet is read at the retry. Not
     closed: a key store that reads a call and then fails has used its key
     up, and the call is lost.
  7. A failed read of the outbox at the start of `deliver` left the
     message unsent until the app was restarted (D1).
  8. `discard` answered "removed" for a message already sent (L3).
  9. Anyone naming a Device that is not there made a row in a chat not
     joined yet (G1). The sender must be the Device that posted the chat's
     first commit. The server does not prove who a sender is, so the limit
     written at `Client._lost` stands until the signed roster (F26).

- **Forty-third fresh review (2026-12-31)**, on 2969b2d6: 59 new tests
  (review43_test.dart), 16 failing, each 3 of 3; eight faults, all fixed
  the same day on branch r43-fixes. The fourth came with the
  forty-second's fixes; the others fail on e581a733 too.
  1. A device name went into the server's search as it was (H1, H2). One
     with a comma was given another phone's Device and took its messages
     off the server; one with an accent could not register. Escaped as
     FHIR R4B search.html says, and percent-encoded in If-None-Exist.
  2. A message given up on was sent when the app called `deliver` on it
     twice more (J1, J2).
  3. A send that failed once waited for the next collect (K1). Ruled here:
     the phone sends what waits again on its own, as it does a tick, each
     wait twice the last up to 32 times `collectRetry` (Signal doubles its
     waits too; the cap is ours). Found beside it: the first message that
     could not go ended the round for every other person's (K2).
  4. A message sent under a Device id since removed, by a phone that
     registered twice more, went with no row (I1). The sender's key is
     read from the removed Device's history.
  5. `refreshKeys` after a refused rejoin made its change where nobody
     else was (B1). As a send, it now rejoins first or fails.
  6. `close()` threw a key store's error and left the rest open (F1).
  7. A Device removed while the app ran was not noticed (L1). Every
     collect asks for it, one read more beside the collect, and registers
     again.
  8. A call or a key change into a chat given up for its invitation gave
     the app a key store error (E1). It gets "not joined yet".

  A chat that can never be rejoined cost 77 requests every 15 s (B2);
  those tries are now spaced as the sends are. Not reached by the review:
  the web history, three or more people opening chats at once, a purge or
  a new registration in the random runs.

- **Forty-fourth fresh review (2026-12-31)**, on e97c016c: 89 new tests
  (review44_test.dart), 32 failing, each 3 of 3; fifteen faults and one
  thing to rule on, all closed the same day on branch r44-fixes. Three
  and a half came with the forty-third's fixes (3 in part, 9, 10, 11).
  1. Key packages were made at registration only, five of them, so the
     sixth person could not start a chat (H1). Topped up after a chat is
     joined. Five people at the same moment can still use them up.
  2. After the phone itself restarted with no link, a message written was
     not sent when the link came back (A1). What waits asks the server for
     the time first.
  3. A name with a dollar or a backslash was never found (D1, D3): fhir_db
     0.16.8 leaves the escape on a token's code (`fhir_dao.dart`, line
     4119; line 4088 reads the same way). Such a name now goes as
     base64url, with the name as written in Device.deviceName. fhir_db is
     still to be mended.
  4. "Grace " was given the Device of "Grace" (D2, D4). As 3.
  5. `discard` answered "removed" for a message whose answer was lost and
     which its reader had (G2). It looks for the reader's tick and for a
     copy on the server first, 5 s at most. With no answer it removes the
     message, and nobody can know.
  6. A send stopped by the phone's own store was not tried again (A2).
  7. Nor was anything after one failed read of the outbox (A3).
  8. One chat's long waits held another's message (A4). Each has its own.
  9. A chat that cannot be rejoined slowed every other chat's retry (B2).
  10. A hung read of this phone's Device held new messages (C3). Nothing
      waits for it now.
  11. A server that denies a Device it finds by name was asked without a
      pause (C2). Spaced, and key packages are not made again for it.
  12. A wake-up folded into a collect was lost if its round failed (B1).
  13. A second call or key change into a chat given up got a key store
      error (E1).
  14. A failed read after a key change left it standing for good (F1, F2).
  15. `close()` left the history open if the key store threw (G1).
  16. Ruled: a listening phone asks for its own Device every hour too
      (C6), since nothing can wake one whose Device is gone.

  The whole run on the forty-third's fixes found two more: a resend asked
  for while one ran was dropped (review14 E1, review15 S1), and
  `refreshKeys` no longer looked behind its own epoch (review34 S3).
  Tests changed: kept_test's discard with a failing state save expected
  "removed" for a message its reader had ticked, which is fault 5; D3 asked
  the server for the escaped name; C6 sets the hour to 2 s. Not settled: a
  new message can overtake an older unsent one in the same chat.

- **Forty-fifth fresh review (2026-12-31)**, on b1202729: 32 new tests
  (review45_test.dart), 17 failing, each 3 of 3; fourteen faults, all
  closed the same day on branch r45-fixes. Eleven fail on e97c016c too.
  1. A wake-up connection that died silently was never noticed (W1). It is
     pinged every 30 s and closed if no pong comes in as long again; the
     client then connects anew. The interval is ours; its battery cost is
     unmeasured.
  2. Key packages past their lifetime were handed out first (S3). The
     newest goes first.
  3. Every start added five (S4). The stock is counted, and those with
     less than a third of their lifetime left, or not of this key store,
     are replaced.
  4. Those taken by an open that never ended were not replaced (S1).
     Counted at the hourly look too.
  5. A look that failed was not tried again (S2). Tried again, each wait
     twice the last.
  6. A message its reader had could be neither sent nor given up on, when
     it was too old or the reader's Device gone (G2, G3). One that was
     ticked is filed as sent; a copy still on the server is taken back.
  7. Ruled (G8): with the answer lost, no copy on the server and no tick,
     nobody can know whether a message arrived. Giving up on it removes it.
     Its record is kept aside, encrypted, until the message's limit, and if
     a tick for it comes it is filed as sent.
  8. A store failure in the collect `discard` makes was taken as no tick
     (G1). The collect is made again.
  9. Copies under a former Device id were not looked for (G4).
  10. Nor those a page moved past (G5).
  11. A failed removal left the message untried (G1).
  12. The server's clock jumping ahead for 3 s ended the tries (C1). A
      message written in this run is aged by the time since boot as well.
  13. The hourly look did not act on a sign-in refusal (R1).
  14. A message over the server's size limit held the later ones in its
      chat (O1). It stays, shown not sent, and they go.

  Tests changed: G8 expected "not removed", and now has the ruling (7);
  review36's kill sweep looked whether the app was dead before the look at
  its own Device had ended (found by the whole run on the forty-fourth's
  fixes, O4).

- **Forty-sixth fresh review (2027-01-01)**, on 7bf40d4e: 44 new tests
  (review46_test.dart), 8 failing, each 3 of 3; seven faults, all closed
  the same day on branch r46-fixes. 1, 2 (its second direction) and 6 fail
  on b1202729 too.
  1. Key packages taken while the stock was being topped up were not
     replaced until the hourly look (K1, K1b). The mark that one was taken
     is cleared before the count, and a look asked for while one runs is
     made after it.
  2. Key packages made while the phone's clock was ahead counted as good
     once it was right (K2). One made later than now is replaced.
  3. `discard` went on past its 5 s and deleted the message's new copy,
     which was shown as sent (G5). It takes nothing back after that, and a
     deletion already begun ends before the message is sent again.
  4. A message refused for its size was kept aside when given up on, and
     17 MB slowed every save (G7). It never arrived, so it is not kept.
  5. A tick read while the given-up message's removal waited was lost with
     it (G3b). It waits for the removal.
  6. A message written while the server's clock was ahead could go after
     its limit (Q1). One written in this run is aged by the time since
     boot alone.
  7. A message that came back could stand before one sent up to a second
     earlier (G1b). Our reading of the server's time is cut to the second,
     so that second is added.

  8. Found as the fixes were run: the review's random test (E3), which had
     passed for the reviewer, lost one message of Dana's in 1 of 2 runs
     with the fixes and 2 of 2 without them. A key change that got in
     between a send's check and its arrival lost the message, left open in
     DECISIONS.md since 2026-12-13. The check is made again once the server
     has it, and it is sent again if need be; ticks and call setup too (X,
     three tests added). Until the second copy comes its reader sees a row
     for a message that could not be read, so E3, which expected that none
     was ever made, now expects that none is left.

  The whole suite on 7bf40d4e (2027-01-01): S1, D1 and D3, as expected
  until the roster; and two of its twelve parts could not load
  review7_order_test.dart, whose 3 tests pass when run alone. The parts
  now run in copies of their own (tool/client_suite.sh).

- **Forty-seventh fresh review (2027-01-01)**, on 96c784e0: 38 new tests
  (review47_test.dart), 12 failing, each 3 of 3; nine faults, all closed
  the same day on branch r47-fixes. 1 to 3 came with the forty-sixth's
  fix 8; the rest fail on 7bf40d4e too.
  1. A call's offer sent again after a key change could come after its own
     hang-up (X2). Call setup is not sent again once something later has
     been.
  2. A message given up on that had arrived came back at the time it was
     written, not stored (X8). The stored time is kept with it.
  3. Ruled (X3, X4): both phones show one order. A copy a key change got in
     front of is one nobody can read, so its stored time is forgotten and
     the next copy's is used. The epoch of the first copy is kept beside
     its time, so that this holds after a failed link or a restart.
  4. On a slow link a backlog, or one long message, never arrived (S1, S2):
     a request had 30 s in all. It now has 30 s in which nothing comes, and
     a large body longer to go. S3 (sending) and S4 (a link that goes
     silent) added.
  5. A second `listen()` that failed ended wake-ups for good (L1). It is
     tried again.
  6. `resume()` did nothing after `listen()` was refused for sign-in (L2).
  7. A key made while the phone's clock was ahead was not changed at seven
     days (K1). One made more than a day later than now is changed.
  8. A message refused for its size was still kept when given up on before
     its second try or after a restart (D1).
  9. Ticks to a phone the server no longer knows were tried for ever at one
     pace (U2). Each wait is twice the last, up to 32 times the first.
  10. Found after: one message of which two copies could not be read, its
     first answer lost, was counted as two (N3b, added to review34_test). A
     copy whose franking tag a row counts already is not counted again.
     The random test X6 once left one row too many, in about 30 runs of 120
     rounds; the cause of that one is not shown, and may be this.

  The whole suite on 96c784e0's code (2027-01-01) showed what fix 8 of the forty-sixth had broken: after a junk commit, which
  anyone can post and nobody can follow, every send found a change in front
  of it, sent five times and failed (review23 W5, review24 R1 and R2,
  review25 W2 and K1). A change the phone looked at before it encrypted,
  and did not follow, no longer counts; each send keeps its own note of
  that, since one already on its way has not looked (X2, X3 and X6 failed
  when they shared one).

  Tests changed: review40's F6 expected each copy of one message to be
  counted, and now expects one (10); client_test's count of requests (15
  to 20 for five sends: the second check); review34's N3, which held the loss fix 8 closed, now
  expects the message; review47's slow link gives an answer in pieces, as a
  real one does, not the whole after a wait.

- **Forty-eighth fresh review (2027-01-01)**, on 7f7c827b: 38 new tests
  (review48_test.dart), 16 failing, each 3 of 3; twelve faults and a retry
  with no spacing, all closed the same day on branch r48-fixes. 1 to 7 came
  with the forty-seventh's fixes.
  1. After a drop, a message that came meanwhile was not fetched if the app
     called `listen` before the phone's own retry (W2, W4). Whoever asked
     for the new connection, what came meanwhile is collected.
  2. One call's offer or hang-up was dropped because of another's (C1, C2).
     Every call setup is sent again after a key change; the call code keeps
     the ids of calls that are over, in memory, and an offer for one does
     not ring. If it never rang here it is reported missed. This replaces
     1 of the forty-seventh. Left: the app killed between the hang-up and a
     late offer would ring for it.
  3. One long message on a link that lets only small ones through held
     everybody else's (P1). Each conversation's outbox goes by itself.
  4. `close` waited out a slow answer, 91 s (P2). Once it is called every
     request has the request limit in all (`Mailbox.hurry`).
  5. One dead Device slowed everybody's ticks (U1). Each conversation has
     its own wait.
  6. to 9. The two phones showed different orders when the first copy was
     read after all (O1), a junk commit stood (O2), only the server's
     answer was lost (O3), or the app delivered again (O4). Only the phone
     that read a message knows which copy it read and when the server
     stored that one. **Ruled: its tick says so, and the sender shows that
     time.** The message status draft (version 02, section 4) gives an entry
     an id and a status only, so the times travel in a private extension of
     the MIMI content around the report (content draft version 10, section
     4.3 leaves text string keys to private use): `tremulator.times`, one
     for each entry, in microseconds, or null. Taken only for this phone's
     own message in that conversation, if not later than the report and
     within the limit. When the message is deleted here stays as it was.
     Until the tick comes the two can differ. The other member can so move
     this phone's message in its own list, within those bounds. With more
     than two members the last tick would win: to be settled with groups.
     Also: the first copy's time is forgotten only if this phone has
     followed a change since, and the ticks for what is read just before a
     key change go at once, not at the next collect.
  10. With a junk commit standing, everything was sent twice after a start
      (J1). The change is noted before the first catch-up too: one more
      read, once for each conversation after a start.
  11. An offer could come after its own hang-up with no key change (C3):
      closed by 2.
  12. A death at one moment had a message that came back sent again and
      shown in the wrong place (G1). Noted in the saved state first.
  13. On a network that lets no websocket through, 92 requests in 10 s (W1,
      listed as not measured since the nineteenth). Each wait is twice the
      last, up to 32 times the first. Nothing is collected there unless the
      app asks: open.

  Tests changed: review47's X2 and review48's C3 wanted an offer first or
  not at all; they now want both in either order, since the call code knows
  a call that is over (tested in calls_test.dart). Added: O5 (the bounds of
  a reported time, and a restart), one in content_test.dart.

- **Forty-ninth fresh review (2027-01-01)**, on fc02e864: 24 new tests
  (review49_test.dart), 10 failing, each 3 of 3; seven faults, closed the
  same day on branch r49-fixes. 3, 5 (the order), 6 and 7 came with the
  forty-eighth's fixes.
  1. The app killed as the person gave up on a message that had arrived,
     and a key change by the other: after the start no collect ended (G1).
     The start now finishes the removal; the tick brings it back as ruled
     (forty-fifth, 7).
  2. A key change due while a long message was on its way held that chat's
     lock, and every collect with it (P1). The change waits for the message
     without the lock. An offer made inside a collect waits at most 5 s: a
     message it then gets in front of is sent again (forty-sixth, 8).
  3. A time reported within the second of the server's Date was refused, and
     the order stayed wrong (T1, R1). Held to the Date as stored times are.
  4. On a silent link `close` took a limit for every chat, 12 s for twelve
     at 1 s (P2, P3). One limit for all that is left (`Mailbox.hurry`).
  5. A store that failed as a message was filed left its tick and its place
     for the next start (T2). Tried again with the outbox.
  6. A message that moved between two pages came twice (T3). **Ruled: a list
     that changes cannot be paged without this; `Client.moved` tells the app,
     which goes by the message id and reads anew.** The test now does so.
  7. `hurry` left a timer for each request (P4). One, ended by `close`.
  By reading: an offer too old to ring, come twice, was reported missed
  twice (calls.dart); its call is now kept as over. Not tested.

  In the whole suite on fc02e864 one round of review44's I2 (seed 24) ended
  with Bob in one chat of two. 240 rounds on the new code and as many on
  7f7c827b did not repeat it. Its log fits Bob tapping Start chat before
  Carol's phone, its Device removed, had registered again: that tap fails
  and the next one works (I1, added). Not shown to be the cause; the test
  now prints why a last Start chat failed.

- **Fiftieth fresh review (2027-01-01)**, on 5ab233f0: 35 new tests
  (review50_test.dart), 13 failing, each 3 of 3: nine faults and two limits
  named here before. None came with the forty-eighth's or forty-ninth's
  fixes (12 of the 13 also fail on fc02e864; N1 was not run there). All
  closed the same day on branch r50-fixes.
  1. A store that could not read a message stopped the start (S2).
  2. The same made `send` fail for a message that had gone (S3), and
  3. dropped read ticks for good after five tries (S1). Each such read is
     now a failure of the store, as a write was.
  4. An invitation or key change the server found too large marked the
     message behind it too large, and it waited for a restart (L2). Only
     the message's own refusal counts.
  5. A key change always too large stopped the chat (L3). It is dropped and
     the chat goes on in its epoch; one that is due is tried again after
     `deviceCheck`. Not dropped: a chat's first change, or a rejoin's.
  6. A tick report too large was sent whole again each time (L1: 51 of 402
     ticks came). Now in halves until it is taken.
  7. One blob the server would not delete stopped every other chat (A1),
  8. and one such key package every send and collect after a start (A2).
     An answer other than 401 is reported and the blob left until it is
     next read (`AnswerError`); a failed link still ends the collect.
  9. The app was not told when the client itself sent a message again (M1).
     `Client.moved` now says so.
  10. (limit, thirty-fourth) A server restored from a backup older than a
     key change left the chat dead after a start (B1, B1b). Each phone keeps
     its last 16 commits (ours) and puts back those the server has lost, the
     same bytes, each a conditional create; a server whose answer was wrong
     keeps its own. Not mended: a backup older than 16 key changes, and a
     message written in the old epoch by a phone that was behind, before the
     other phone is back. Messages the backup lacks are gone.
  11. (limit) Each start left a Subscription on the server (N1). Their ids
     are kept and removed at the next `listen`; `close` removes its own (N2).
     One made just before the app is killed, its id not yet saved, stays. A
     send grew slower over N1 even with one Subscription left (15 to 25 ms):
     not looked into.

- **Fifty-first fresh review (2027-01-01)**, on 92fbf9b1: 47 new tests
  (review51_test.dart), 13 failing, each 3 of 3: nine faults, closed the
  same day on branch r51-fixes. Number 8 came with the fiftieth's fixes; the
  rest are older (all 13 also fail on 5ab233f0, H1 and M1 there for another
  reason).
  1. A link lost as the wake-up connection was made left its Subscription
     on the server (W1). Its id is kept before it is bound. Limit: one whose
     answer was lost has no id to keep, and the server lets a person who may
     not read Subscriptions reach only one by its id (fhirant
     stored_resource.dart, read 2027-01-01).
  2. A server put back from a backup while an app ran: what it then wrote
     could not be read by a phone that had been away (P2, P4). Before each
     send the phone asks whether the server still holds the change it came
     to its epoch by, in the one request it made already
     (`Mailbox.commitIds`, ids only), and after each new epoch it runs the
     self-check once.
  3. One wrong empty answer and a message was deleted unread (E4). A message
     of an epoch not reached is left for one more collect (three until the
     fifty-second), then counted as unreadable: anyone can write an epoch on
     a blob.
  4. A message once refused as too large, which then arrived, did not come
     back after being given up (G1). The change is saved before it goes.
  5. A chat whose first change the server never takes stopped every chat
     (O1). Whatever the server answers, the phone asks whether it holds
     another for that epoch, and goes by it. A later key change refused for
     good (4xx but 401, 408, 429) is dropped, as one too large is.
  6. An invitation that could not be handled ended the collect (E2). What is
     for its chat, or for one this phone does not hold, waits with it; the
     other chats are read.
  7. An invitation the server never takes stopped the chat both ways (O2).
     The walk goes on, and the invitation is dropped once the other has
     changed the chat from inside.
  8. A report split in halves could turn read back to delivered for a
     moment (H1). Each message's last status only.
  9. A tick written late was not told to the app (M1): `Client.moved`.

  The whole suite on 92fbf9b1 found two more. review46 W1: closing on a
  dead link waited 30 s to remove the Subscription (the fiftieth's, 11); now
  2 s at most (ours). kept_test "a row that cannot take an early status":
  it counted two reports, and since the forty-ninth each resend tries
  again; the count is now at least two.

- **Fifty-second fresh review (2027-01-01)**, on 08c3c5c9: 54 new tests
  (review52_test.dart), 12 failing, each 3 of 3: six faults, closed the
  same day on branch r52-fixes. 1 and 2 came with the fifty-first's fixes;
  3 to 6 also fail on 92fbf9b1.
  1. Blobs naming far-off epochs, which anyone can post, held a chat up one
     after the other (A1: 31 collects for ten; A2: for good if the app was
     restarted meanwhile). Each is now left once, and what comes after it is
     read meanwhile.
  2. A restored server that will not take the lost key change back stopped
     the chat though both phones were in step (B1). The phone goes on in its
     epoch; after a start it offers the change again.
  3. A catch-up that failed was not tried again, and the next message was
     lost (R1). It is, each wait twice the last.
  4. A rejoin whose answer was lost was not kept for putting back (R4). Kept
     at the self-check, as is the change an invitation led to.
  5. Ticks on their way to a phone that joined again were lost for good
     (T1). A phone keeps the last status it sent for each message since the
     other last changed its own key (at most 500, ours), and sends those
     again when the other joins again: an external commit, RFC 9420 section
     12.4.3.2 (`isExternalCommit`).
  6. What could never be handled was tried again at one pace (I1: 48
     collects in 10 s at 200 ms; now 5), each wait now twice the last.
  By reading: an invitation is dropped as no longer needed only while two
  are in the chat. Not tested.

  Limit (B3): a server put back to before a key change, and a junk commit
  posted in the gap before the phone that made the change is back: each
  loses what the other writes, with a row, while it shows as sent. A start
  and a key change by each mends it.

  The whole suite on 08c3c5c9 found two more, both closed here: review35 C2
  (1, above) and ticks_test "a link failure between key failures" (a phone
  the server gave no commit for its epoch no longer wrote; one found in
  step earlier in the run now goes on).

- **Fifty-third fresh review (2027-01-01)**, on 73133967: 34 new tests
  (review53_test.dart), 14 failing, each 3 of 3: nine faults, closed the
  same day on branch r53-fixes. 1 to 5 concern the fifty-second's own
  fixes; 6 and 9 also fail on 08c3c5c9.
  1. After a rejoin a read message went back to delivered (T1, T5: 34
     wrong ticks in 60 random runs). A status is not sent again while a
     later one for the same message waits.
  2. Ticks were lost if the app died while following a rejoin (T2), or if
     the answer to this phone's own rejoin was lost (T3). The epoch the
     rejoin leads to is saved first, and the ticks are queued on disk before
     they are forgotten. A report encrypted before the rejoin and sent after
     it is queued again too.
  3. The app was told again of a message deleted on both phones (T4). Only
     messages still in the history are sent again.
  4. One stuck invitation or chat held up the others (W1, W2: about 5 s at
     a 200 ms retry; W3: a message lost). Tries are counted for each one,
     and the next collect comes when the one tried least is due. A wake-up
     during a collect has its round at once.
  5. A restored server, and her last key change not given back: refused
     with a 403, or not kept because her store failed (P1). What she wrote
     showed as sent and could not be read. A phone now goes on in such an
     epoch only if the other was heard from in it; if not, the message
     stays, shown as not sent. A change the store would not keep is held in
     memory and written with the next.
  6. A server put back to before a key change and a rejoin: both lost
     messages (H1). The commits up to the one rejoined from are kept too.
  7. A key package another phone had posted with the peer's Device as
     sender was added as the peer's, and that phone read what was written
     (K1). It must be signed with the key the peer's Device lists
     (RFC 9420 sections 5.3.1, 7.2 and 10.1); others are looked past, up to
     1,000. Searching the server's code (fhirant_server lib, 2027-01-01)
     found no check of a Communication's sender. Somebody who can change
     the Device itself is D1 to D3's matter, the signed roster (F26).

  Tests changed: K1 read messages with no chat joined (a null check in the
  test); ticks_test "a link failure between key failures" put the phone back
  by a rejoin whose commit the server never had, so nobody else was in its
  epoch: the test now posts that commit.

- **Fifty-fourth fresh review (2027-01-01)**, on 3551fb13: 30 new tests
  (review54_test.dart), 11 failing, each 3 of 3: six faults, closed the
  same day on branch r54-fixes. 3 came with the fifty-third's fixes; 1, 2
  (H1), 4, 5 and 6 also fail on 73133967.
  1. A tick was lost for good when the chat was opened just as the phone
     followed the other's rejoin (T1: 6 of 63 store calls; T4: 11 to 17 of
     50 random rounds). A report took its entries out of the queue by
     number, and the ones to be sent again had been put in front meanwhile.
     It takes out the ones it holds.
  2. A phone that changed its key and then rejoined gave a restored server
     only the last commits, and the other stayed behind (H1, H3). It keeps
     all up to the one it rejoins from, and drops those past it.
  3. Both phones in step and neither could write, the server refusing the
     lost commit (P1). Whoever made the commit into an epoch is in it: a
     phone that rejoined, and the one that sent the invitation, count as
     heard from. Each commit's maker is read from the snapshot beside it.
  4. Each damaged copy of a good key package cost a failed tap on Start chat
     (K1). A package is checked by the library before it is taken
     (`KeyStore.packageStands`; RFC 9420 section 10.1).
  5. Three in a chat: a third's key change made a phone forget ticks the
     second had lost (G1). Forgotten on a change only with two in the chat.
  6. Three in a chat: having heard from one, a phone wrote in an epoch the
     other was not in, and it showed as sent (G3). All must have been heard
     from. Chats are for two until adding is built (F26).
  By reading, not tested: a package can be passed over when others are
  taken between two pages; the next tap finds it.

- **Fifty-fifth fresh review (2027-01-01)**, on c82336e1: 42 new tests
  (review55_test.dart), 10 failing, each 3 of 3: three faults, closed the
  same day on branch r55-fixes. All three also fail on 3551fb13.
  1. An honest invitation, and the snapshot beside a commit, were refused
     when a member's key was outside its lifetime by this phone's clock: a
     clock two hours wrong, or a phone back after 90 days (C1, C2, L1, L2,
     L3). The invitation was deleted as forged, with nothing shown. Joining
     no longer looks at lifetimes: RFC 9420 section 7.3 has whoever adds a
     key check it, and only recommends the check for the tree of a group
     being joined. Starting a chat still checks, as it must, and says the
     clock may be wrong when none of the other's packages is good.
  2. A server put back to before a chat got the chat's first commit back and
     not the invitation (K5). The invitation is kept until the other is
     heard from, and sent again with the commit.
  3. Two chats failing by turns were tried at full pace for good (W1: 56
     collects in 12 s). A count is forgotten only after as many good collects
     in a row as there are chats counted.
  The clock tests need the library's clock moved: tool/client_suite.sh
  builds tool/clock.c and runs them after the parts.

  Limit: a server put back to the moment between a chat's first commit and
  its invitation shows neither phone that the invitation is lost; the other
  tapping Start chat mends it.

  The whole suite on c82336e1 had one failure besides the known four:
  review49 W1 threw "StreamSink is closed". Only a plain dart:io socket says
  that, and only the test's own go-between uses one (run 2027-01-01; the
  client's sockets say "Cannot add event after closing"). What it writes to
  a closed side now goes nowhere.

- **Fifty-sixth fresh review (2027-01-01)**, on 3bbd42f7: 77 new tests
  (review56_test.dart), 13 failing each time: four faults, closed the same
  day on branch r56-fixes. All are older than the fifty-fifth's fixes.
  1. A server that went down as a phone rejoined, and came back from a backup
     without the change before, was given the rejoin alone: a gap neither
     phone could cross (D1, D2). What the server lost is given back first.
     The suite on the fifty-fifth's fixes met the same gap another way
     (review55 M1, seed 43): the server put back just as the change went to
     it. After each change of its own, before it next writes, and at its
     first catch-up after a start, a phone looks for the commit under it (D4,
     ours: fails with that look off).
  2. A key package used since the backup was handed out again, and the one
     who took it was not read (S1, S2). A phone that gives commits back
     counts its key packages after that collect. If someone took one before,
     the invitation matches no key held: the phone then joins the sender's
     chat from the snapshot, as by a tap on Start chat, unless a good
     invitation waits. What was written before that cannot be read, its key
     being gone (RFC 9420 section 16.8), and a row counts it: S1's second
     case asked for it to be read, and now asks for the row.
  3. Start chat timed its wait by the phone's clock (T1: set back two
     minutes, no answer). It uses the time since the app started.
  4. Start chat on a chat held failed when the link went between its first
     two requests (O1). The chat is given.
  T1 needs the clock moved: tool/client_suite.sh runs it with the
  fifty-fifth's.

- **Fifty-seventh fresh review (2027-01-01)**, on be407adc: 43 new tests
  (review57_test.dart), 8 failing each time: four faults, closed the same day
  on branch r57-fixes. All four also fail on 3f70c75d.
  1. After a restore, a used key package was still handed out when the other
     phone reached the server first and gave the commits back: the one who
     had used it found nothing missing and did not count (K1, K2, R1). A
     phone now counts its key packages when the commit it is in by stands on
     the server under another id than before, or not at all.
  2. An invitation whose sender's Device had gone was refused and deleted,
     and nothing else brought this phone into the chat (V1). Its key is now
     looked for as it is for a message that cannot be read (review49's I1,
     which set its scene by that refusal, now expects the join): in the Device's
     history, then under the chat's first commit if that Device sent it (V1's
     third case, ours: fails without this last step).
  3. A listening phone whose Subscription was removed with the socket left
     open heard nothing more (R3). It asks for it each `deviceCheck` (an
     hour), and listens again if it is gone. Until then it stays deaf,
     unless something else makes it collect.
  4. Start chat on a chat held failed when the link went while the phone
     registered, its app having started offline (O1). The chat is given.
  A limit, by the review's T1: a phone that registered with its clock a day
  fast or 200 days slow, the clock then put right while the app runs, can
  have no chat started with it until it next counts its key packages, up to
  an hour. The one who tries is told that a clock may be wrong.

- **Fifty-eighth fresh review (2027-01-01)**, on 16948521: 45 new tests
  (review58_test.dart), 5 failing each time: three faults.
  1. OPEN, and fhirant's to change: a person whose role is clinician cannot
     use Tremulator (A1, both cases). fhirant's `clinicianScopes`
     (role_scopes.dart, #214, in the pinned db333da and in main 0320ebe)
     give no write on Device, so the phone is refused at registration (403);
     and with that allowed, no Subscription but the person's own live-update
     one, so nothing wakes the phone. Every other test signs in as an
     administrator or with sign-in off. What is needed:
     docs/REQUEST-FHIRANT-CLINICIAN-PHONES.md. Both tests fail until then.
  2. A server that refused the read of the Subscription, new in the
     fifty-seventh's fixes, stopped the key package count after it, and in
     time nobody new could start a chat with this phone (S1). The count goes
     on, and the refusal is reported and tried again. Closed on r58-fixes.
  3. A Subscription turned `off` with the socket open woke nobody and was
     taken as good (S2). The phone listens again. Closed on r58-fixes.

- **Fifty-ninth fresh review (2027-01-01)**, on 2e4dab47: 37 new tests
  (review59_test.dart), 13 failing each time: seven faults, all also on
  16948521, closed the same day on branch r59-fixes.
  1. Wake-ups stayed off when a sign-in refusal came as the phone was about
     to listen again in place of a connection that heard nothing (A1, A2).
     `resume` listens again then too.
  2. A phone registered anew while it began to listen, and listened for the
     Device that was gone (A3). It listens again.
  3. Read ticks whose save failed stayed queued with nothing to send them
     (M1). The app is told, and they go if the phone runs on.
  4. Start chat said "no key packages left" when the server had refused to
     give one (F2). It gives the server's reason.
  5. A second Device with this phone's name and key stopped it registering
     for good (J3). It takes the oldest with its own key, and reads what is
     sent to the others. `findDevice` takes the oldest of a name too. With
     that, review33's D1 passes, and D2 passes where the false Device is the
     later one, as it is in that test. One posted first still takes a new
     phone's name: that waits for the signed roster (F26), as D3 does.
  6. An empty first page with a `next` link crashed the collect (P1). The
     link is followed, on this server only, up to 50 in a row.
  7. Reading back this phone's own uncollected messages never ended with
     more than 200 stored in one millisecond (P3). It goes by the
     millisecond, as the server pages.
  Ours, from what the review named and did not reach: a server that takes no
  key package from a phone kept it from registering, and it collected
  nothing (K1: fails without the change). Only a new chat with it is lost.

- **Sixtieth fresh review (2027-01-01)**, on c1e947c5: 42 new tests
  (review60_test.dart), 8 failing each time: six faults, closed the same day
  on branch r60-fixes. All but the fourth also fail on 2e4dab47.
  1. The first `listen` of a run did not collect what came before it (W1,
     W2). Each new connection collects now.
  2. What was sent to a copy of this phone's Device was never read, with
     nothing said, once the copy was removed and the app started again (J3).
     The copies' ids are saved with the phone's own.
  3. A record saved again is the newest, so others found the phone by its
     copy while it kept its own (J1, J2). It asks which is the oldest each
     `deviceCheck` (an hour), at each look while it knows of copies, and
     registers again if it is not its own. So up to an hour may pass first.
  4. New in the fifty-ninth's fixes: a server that refused key packages had
     new ones made for each try, 170 in 20 s (K2). Those refused outright
     are offered again. After a fault of the server's own (5xx), one is made
     for each try, since it may have been stored.
  5. A first page holding only the server's remarks and a `next` link
     crashed the collect (P1). It counts as empty.
  6. Two copies of one invitation on the server had every try answered 412,
     and nothing written after went out until the other collected (U1). The
     server has it, so it is taken as sent.

- **The whole suite on the fifty-eighth's fixes (2027-01-01)**: review56's M1
  failed in one round of 60 (seed 43), a chat dead both ways after a
  restore, past Start chat; 270 more rounds did not fail. By its log, and
  then by D5 (ours, the same steps and the same events): a phone that joined
  from the server's snapshot kept only its own commit. The server lost the
  one before, and its maker had nothing left to offer. Two changes, each
  seen to matter with the other on:
  1. Joining from the snapshot keeps the commits it walked past, as a rejoin
     does (D5).
  2. This was the third way into that dead chat (review56 D1, D4). So a phone
     that cannot reach a message's epoch, tried again, and finds the server
     holding the commit into it and none after its own, joins again from
     that (`gap-crossed`, D6: nobody has the missing one). What was written
     over the gap before is not read, and a row counts it. Its snapshot must
     be signed by a member, as for any rejoin. A junk commit in the gap
     still stops it (B3, a written limit).

## Sixty-first fresh review (2027-01-01)

43 tests (review61_test.dart), 7 red, four faults; none came from the
sixtieth's fixes (the same tests fail on c1e947c5). Fixed:

1. A copy of a phone's Device found by the regular look was not written down
   with the phone's own ids. Removed before the phone next registered, a
   message sent to it was never read and nothing said so. Every look now
   keeps the ids it finds (A1).
2. The commit into a phone's own epoch gone from the server, neither phone
   having it, and a later one there: every collect and send of that phone
   failed, for good. It now walks on to the later one: applied, it was in
   step; not, it joins again from there, and a row counts what was lost (R2).
3. Wake-up connections made and cut at once were made again without a pause
   that grew. One that lasts less than the wait before it now doubles the
   next, up to 32 times the first (W1: 33, 7, 7, 7 requests each 3 s, before
   120 to 130).
4. The first entry of a search answer was taken for the Device or the commit
   even when it was the server's remark (O1).

And a server address typed with a slash at its end now works (P1, two cases
ours).

Three older tests changed, because a phone collects as it starts to listen
since the sixtieth's fixes: review58 S4 takes the Subscription away before
it counts requests (it failed in the harness: closing the app, or listening
again, had taken it away first; seen to fail still with the look at the
Subscription switched off), and review17_order S2 and S2c make that first
collect fail so that the app's own is the one tested.

## Sixty-second fresh review (2027-01-01)

32 tests (review62_test.dart), 11 red, seven faults. Faults 1 to 3 were new
in the sixty-first's fixes: their tests pass on d5e002ce. Fixed:

1. The wait after a wake-up connection that was cut started again from the
   shortest only if the connection had lasted as long as the wait before it.
   After one bad spell that wait was the longest, and a link whose
   connections last less than that never got back (W1: 27 to 29 of 60
   messages late, now 0). One that lasts four times the retry, 8 s in the
   app, counts as held. The four is ours.
2. The commit into a phone's own epoch gone, and a stranger's junk as the
   next: the walk past the gap could not follow it, and the send went on. It
   now stays unsent, unless the others have been heard from in that epoch
   (G2).
3. Ids of copies were kept without limit, each in the address of every
   collect. At most 32, the oldest copies first, beside those the phone has
   registered under (A3). The 32 is ours.
4. A change only seen on the server, which one wrong empty answer kept from
   the catch-up, was taken for one it could not follow. What was written then
   stood as sent and could not be read, and a call rang nowhere. Now only a
   change a catch-up did refuse is looked past (G3, G5).
5. A phone that finds a copy of its Device collects at once and listens for
   both (A1).
6. A message for a chat the server shows no start of is left for one more
   collect before it is taken for nobody's (G6).
7. A short page is no longer taken for the last: the server's `next` link
   says so (T1, T2; also where a key package is taken, which has no test of
   its own). And a relative `next` link keeps the base's own path (no test).

review61 A4 changed: it looked whether the app had died before the collect
of 5 had ended, and went on with a dead one (measured: three such rounds of
36; waiting for it, none bad).

## Sixty-third fresh review (2027-01-01)

44 tests (review63_test.dart), 10 red, seven faults. D2 was new in the
sixty-second's fixes; the others also fail on f8c5c8c6. Fixed:

1. The look at the changes around a phone's epoch judged by the page's
   length, and on a server that gives short pages missed the next change. A
   send found it after, sealed again in the same epoch, and then looked past
   it: a message or a call stood as sent and could not be read. The `next`
   link is looked at, and a change a send was sent again for is no longer
   looked past: missed five times, the message stays unsent (N5).
2. The wait after a cut wake-up connection now goes by how long that
   connection lasted, 8 retries divided by its length in retries, and never
   more than the doubling gives (`_afterDrop`). No length is left at which one
   bad spell is remembered for good (W1: 43 to 45 of 60 late, now 0; one cut
   at once still waits longer: 14 requests each 3 s, before the sixty-first
   120 to 130). The eight is ours.
3. A copy of the Device found while wake-ups are being bound is listened for
   too (D1).
4. Ids of copies are kept apart from the phone's own (`device-copies`), at
   most 32: those on the server now, oldest first, then those found last. The
   places were kept for good (D2).
5. All searches that page go through one reader (`Mailbox._page`): an empty
   page with a `next` link is followed, in every one of them (N2), and every
   page of the Devices of a name is read (D3). A link to another address, as
   a server behind a proxy may give, is not followed.
6. A server that says there is more on every page ends a collect after 50
   empty ones (N1). The 50 is ours.
7. A message of an epoch not reached, in a chat whose last change the server
   lost, is left once like any other, and does not stop what is behind it
   (J2).

The whole suite on the sixty-second's fixes, stopped part way, showed two
slips of those fixes, both fixed:

- A list ended at a full page with no `next` link (review59 P3, measured: 100
  of 150). It is read on now.
- A message for a chat not known was asked about twice in one collect, and
  dropped with no row if the first answer alone was wrong (review62 G6,
  measured). It is left for the next collect whatever that answer was.

And two tests were corrected: review61 C1 asked that no part of a call come
twice, which one sent again can (calls.dart, `_over`), and review62's restore
failed when a phone had just collected a blob it was about to remove.

## Sixty-fourth fresh review (2027-01-02)

43 tests (review64_test.dart), 7 red, five faults, all unlikely; each also
fails on 2dd1f7df. Fixed:

1. The look for the copy of an upload answered 412 goes through
   `Mailbox._page` like every other search: an empty first page kept an
   invitation, and all behind it, unsent (P2).
2. A `next` link that is no web address is treated as one to another server.
   It threw a StateError, and the message was not tried again (P3).
3. Looking for a key package, the pages are read from the start again until
   nothing new is there: one taken between two pages hid another (P5).
4. At the first look after a start too, a phone whose last change the server
   lost goes on if the other was heard from in that epoch. Both started
   again, neither could write, for good (U1).
5. A message for a chat not known waits for the next collect whosever it
   seems, and both answers count: dated before its invitation, it was lost
   with a row though the phone joined in the same collect (B2; G6 of
   review62 asks the other half).

And ours, seen as review64 D1 failed here (it had passed for the reviewer): a
phone whose Device is taken away again and again keeps the last 32 ids it
registered under, not all; 156 had gone in every address. Measured after: 63
ids with the copies, no address too long.

## Sixty-fifth fresh review (2027-01-02)

33 tests (review65_test.dart), 11 red, seven faults; each also fails on
cd323303. Fixed:

1. A failure of the key store while `_lost` works out whose chat a message is
   for is a store failure like any other: the blob stays on the server. It was
   deleted at the next collect, with no row (L4).
2. That the server lost the change into this phone's epoch is judged in
   `_catchUpNow`, not by each caller: with the other heard from in the epoch,
   the phone goes on there. Judged by a send alone (sixty-fourth, 4), no key
   change was made in the chat again (K1, K2; DECISIONS.md D22).
3. A collect in which an invitation failed is not the one look that a message
   for an unknown chat waits for (L2).
4. A call for a chat not known waits once too. It shows no row when lost (L1).
5. `takeKeyPackage` gives the server's refusal only when no page has one it
   can take (T2).
6. `Client.open` gives the chat held when the server lists no Device of that
   name, or none with a key (O1).
7. `login` and `register` take a server address with a slash at its end (O2).

Two older tests had their set-up corrected, not what they check: review61 C1
waits for a look at the Device already out, and review64 S2 counts what he is
told from the late refusal on. Each failed once in a whole run and not in six
runs alone (C1) or on its own condition (S2).

## Sixty-sixth fresh review (2027-01-02)

63 tests (review66_test.dart), 8 red, four faults, all in how a message waits
for an invitation dated after it. Three also fail on 48412d7d; the third came
with the sixty-fifth's fixes. Fixed:

1. and 2. A collect handles what is for a chat this phone does not hold after
   the last invitation it was given; all else keeps its order
   (`_invitationsFirst`). Such a message was given up just before the phone
   joined (N6), or after a collect that a failed delete had ended before the
   invitation (N5, N1).
3. Whether a message was left for its one more look is said by the throw that
   left it (`_LeftOnce`), not by the mark of an earlier look. A store failure
   at the second look had the next message handed on first (N4).
4. An invitation that fails holds up its own chat, whose id it gives without
   being joined (openmls `inspectWelcome`), and no other. One that gives no
   id holds up what its sender wrote; only a key store that failed holds up
   every chat not held. While one person's invitation failed for good, a
   message whose own invitation was gone gave no row (N3).
5. Ours, from review65 G1, one round of which failed now and then, before
   these fixes too: a phone gave back the newest change the server had lost
   and stopped at the first it held, or did not look past a newest that was
   there. The other crossed the gap further down without what was written
   till then, a row for it. All that are kept are now looked for in one
   request (`Mailbox.commitsHeld`), at the first catch-up after a start and
   after a change of this phone's own (Z1, Z2, red before).

review61 C1 failed again in the whole run on the sixty-fifth's fixes, so its
set-up of then was wrong. Measured: with the look at the Device waited for, 2
of 2 failed, since nothing asked for another. The test now asks for the look
that finds the copy. What it checks is unchanged.

## Sixty-seventh fresh review (2027-01-02)

43 tests (review67_test.dart), 17 red, six faults. The third and fourth came
with the sixty-sixth's fixes. Fixed:

1. A join cut short that cannot be checked waits, and the other chats go on
   (`_settleAll`). One Device the server would not show stopped every collect
   and every new chat (H1). The same for one the key store cannot read
   (from reading, no test).
2. A chat whose first join is not finished does not count as held when a
   collect is put in order, so its invitation is handled before what was
   written in it (A1).
3. A phone that gives lost changes back goes on past an older one the server
   refuses for good, and gives the newest. The other crosses the gap, a row
   for what was written over it. Stopped there, nothing it wrote was sent
   again (P1).
4. What is for a chat not held goes behind that chat's own invitation, which
   says which chat it is for, and not behind the last of them all: what is
   written in several chats is told in order (T1).
5. Whether a key change got in front of a message is asked twice if the first
   answer is none (W1). That is one more short read for each send. client_test's
   count of requests for a send went from 4 to 5 for it.
6. Start chat passes over a chat the key store cannot read, unless its id is
   one of those for this phone and that person (G1).

## Sixty-eighth fresh review (2027-01-02)

118 tests (review68_test.dart), 5 red, four faults, none from the
sixty-seventh's fixes. Fixed:

1. Start chat gives the chat held when the link goes while a join cut short
   is being settled, as it did at every other request (S1).
2. Before a first join is thrown away because the server does not show its
   commit, the server is asked once more (A2).
3. A message that waited for its chat still has the one more look of a
   message ahead of its chat's epoch (M2). Forged ones gain nothing: that
   look needs a chat this phone is in.
4. Start chat gives the chat held when the key the server lists for that
   person cannot be read, as when it lists none (K1). Ours: no earlier line
   of this plan names that case.

Four tests had their set-up corrected, not what they check. review43 F1 took
a collect that throws as its sign that the key store failed; that is now
reported and the collect goes on (sixty-seventh, 1). review66 R2 deletes a
blob that the other phone may have deleted already. review66 C1 restarted a
phone while a close begun late was still running. review68 A2 taps again if
the first tap ended before he joined; why one did, once, is not known.

## Sixty-ninth fresh review (2027-01-02)

33 tests (review69_test.dart), 3 red, one fault, older than these reviews:
a message whose send kept failing while reads worked (a server with its disk
full, a colleague's Device missing) was encrypted anew at each try. Past 1000
tries, 18 hours or more, it and what followed it until the next key change
could not be read, though it stood as sent (G1, G2). Two changes:

1. A message tried again goes as the same bytes while the chat has not moved
   on (`Client._tried`). After a start of the app it is encrypted once more.
2. A phone reads a message up to 25,000 keys ahead of the last one it read,
   libsignal's figure, not 1000 (`KeyStore._config`). Working out 20,001 keys
   took 40 ms on the laptop; not measured on a phone.

Two things the review saw in passing. A blob whose stored time cannot be read
as a time no longer breaks the ordering of a collect (from reading, no test).
And history holds one file open for each hour kept, some 240 for a chat with a
message every hour: Android allows an app 32,768 (init.rc, read 2027-01-02).
There is no iOS app yet: its limit is to be looked up before one is built.

## Seventieth fresh review (2027-01-02)

49 tests (review70_test.dart), 5 red, and a fourth fault measured in the call
code. None came with the sixty-ninth's fixes.

1. An app started while the server took no writes (its disk full) read nothing:
   registering is a conditional create, refused though the Device was there
   (F5). The Device is now looked up when the create is refused
   (`Mailbox.register`), but for a 401 or a 429.
2. A link that carried a message (1,080 bytes) and not a key change (2,114)
   stopped the chat once a change was due (S2). If the server answers and does
   not hold the change, it stays held and the chat goes on in its epoch. It is
   offered again, from the third failure on further and further apart
   (`Client._offerAgain`), and no
   second change is made meanwhile.
3. A backlog of 800 messages never came over a link that carried 1,125 kB at a
   time: all of it was read before any was handled, and again at each key
   change (K1: 49 read after 77 MB). Now 150 or so are read and handled at a
   time (`Client._inBatches`), and a drain stops once past the time the change
   was stored (`_drain`). All 800 came in 8 windows and 7.5 MB. What is for a
   chat not held, with no invitation before it, has the rest read first.
4. Hanging up with no link kept the call connected for up to 90 s, and closing
   took that for each call. Now it is disconnected within a second or so, and
   the other phone is told beside that (hang_up_test.dart). The 90 s no longer
   go by the phone's clock.

Limit, seen once in a random test: a phone's Device is removed, the answer to
registering again is lost, and the new Device is removed too before the phone
learns its id. What was sent to that one is not read; the sender sees it as
sent, with no tick.

## Proof

- Restart test (F01-PLAN.md): two clients exchange messages, both close and
  reopen from disk, history reads back, and the conversation goes on both
  ways.
- One test per row of the table: set the state, restart, and the outcome in
  the right-hand column does not happen. Each seen failing on today's code.
- Erase test, the attacker's view: copy the database file, journal and WAL
  before a purge; purge; then, holding the storage key and every vault key
  that still exists, try to read anything of the purged message from the
  old copy its text, sender and time. Two copies: one taken while the
  message is still in the outbox, one taken just before the purge, after it
  was sent (fake clock, short limit, all within one rotation). From both,
  nothing may be read. The attacker holds the old copies, the live
  database, the storage key and every vault key that still exists. Two
  runs prove each part can fail: with step 4 turned off the row reads from
  the second copy; with the outbox key not renewed in step 3, the old
  outbox key, still in the live database, opens the outbox row in the
  first.
- Rotation tests: kill after each of steps 1 to 4, and twice in a row;
  make the vault refuse step 2 and step 4; reopen or purge again. Every
  message not yet due still reads, no wrapping key below current is left in
  the vault, and the erase test then passes on the copy taken before.
- Collect crash tests: kill after inspect, after our write, after process,
  after acknowledge; reopen; the message is in history exactly once, its
  delivered tick reaches the sender, a re-encrypted resend of it is
  dropped, and no "undecryptable" is reported. Seen failing with
  `process_message` in place of inspect-then-process, and with the tick
  queued outside the transaction.
- Due-time tests. A clock test can only fail if the clocks differ or
  something restarts between the reading and the check; without that every
  path gives the same time. Each test below says what differs and which
  wrong build it is seen failing on. A test hook reports the time the
  client used and whether it was confirmed. "Shown" means visible, not
  hidden; "kept" means the row exists.
  - Received, stored 3 days before collection: due 7 days after arrival.
    Fails a build that counts from arrival.
  - Stored time 2 days in the future: due is the answer's Date plus the
    limit. Fails a build that uses the stored time (2 days late). Missing
    stored time (`meta.lastUpdated` can be null, mailbox.dart): the
    answer's Date is used and the message is shown. Fails a build that
    treats it as past due.
  - Past due: a message stored 11 days before collection is processed (its
    key used up), not shown, not ticked delivered, and its `_taken` entry
    written before the acknowledge. Fails a build with no past-due rule.
  - Sent, phone clock 2 hours ahead of the server: due is the server's
    stored time plus the limit. Fails a build that uses the phone's time.
  - Sent, the server's answer has no stored time, phone clock 2 hours
    ahead: due is the answer's Date plus the limit. Fails a build that
    falls back to the phone clock.
  - Clock moved ahead, phone restarted: the phone clock is moved 15 days
    ahead and the phone restarted; the first collect answer (15 seconds)
    brings a message stored a day ago, and it is shown. Fails a build that
    judges on the offset clock (15 days fast, it drops the message).
  - Clock set back, phone restarted: the phone clock is set back 15 days
    and the phone restarted; the first collect answer (15 seconds) brings a
    message stored a day ago: due is that stored time plus the limit, 9
    days left. Fails a build that clamps on the offset clock (it takes the
    stored time as 14 days in the future and gets a due time already
    past).
  - Phone clock 3 days fast at a reading, then set right while offline
    for a day: purge time stays on server time throughout; the warning was
    raised while it was off. Fails a build on the raw phone clock (3 days
    early) and one always on the offset (3 days late after the fix).
  - App left running while the phone sleeps 8 hours with no server, the
    time-since-boot call standing in for the real one: messages due
    overnight deleted at wake. Fails a stopwatch build.
  - Reading, then phone clock set back 2 days, then the app restarted with
    the phone not restarted, no server: confirmed time used, and a message
    due during those 2 days is deleted. Fails a build keeping the reading
    in memory only, and one using the offset after an app restart.
  - Reading at 10:40, 30 minutes after boot, with a message due at 11:40;
    no server for 5 days; phone restarted; check at 2 hours up:
    unconfirmed; the message is hidden and kept. Fails a build detecting a restart by time
    since boot going down (it takes the time as confirmed, at server time
    plus 1.5 hours, and deletes the message).
  - Boot count unreadable: a reading, a message falls due, and it is
    deleted in that run; then the app restarts, another message falls due
    by the offset clock, and it is hidden and kept until a reading. Fails
    a build that treats an unreadable count as no restart (it deletes the
    second message without a reading).
  - Phone restarted with the clock moved 15 days ahead, no server: sign-in
    deletes nothing, and messages due in the next 15 days by the offset
    clock are hidden. The server is then reached by a 15-second answer:
    messages not really due are shown again, and one really due by server
    time is deleted at the purge that follows (the vault sees a rotation).
    Fails a build that deletes on the offset clock, one that never
    deletes after a restart, and one that ends unconfirmed time only on a
    reading of 10 seconds or less.
  - All answers slow, phone restarted with its clock right, every answer
    15 seconds: the first answer confirms the time; a message really due
    is deleted at the next purge; a message not due is shown at the timer
    check. Fails a build that confirms only on fast readings (nothing
    deleted) and one that ignores slow answers (same). (The build that
    keeps readings in memory only is caught by the app-restart test
    above.)
  - Every reading counts: two readings in one boot; between them the
    server's clock is corrected an hour back (its Date is an hour earlier
    than the first reading predicts); a message whose hour ends in that
    hour is kept. Fails a build that keeps only the first reading of a
    boot (it deletes the message an hour early).
  - Unconfirmed time uses the stored offset: a reading while the phone
    clock is 3 days fast; phone restarted, clock still 3 days fast, no
    server; a message due a day later by server time is shown. Fails a
    build that hides on the raw phone clock (it hides the message).
  - Outbox written while unconfirmed: phone restarted with its clock set
    back 15 days; a message written, the server not reachable; an hour
    later the first reading: the message's age is one hour and it is
    resent. Fails a build that stamps on the offset clock (it dates the
    message 15 days back and never resends it).
  - Never early: the fake server holds its answer 8 minutes and stamps the
    Date just before sending it; a message is due at H:57; a purge check
    runs at true H:56:30. The message is kept, and goes at the first check
    more than one second after true H+1:00 (the Date is cut to whole
    seconds). Fails a build that adds half the round trip (at
    true H:56:30 it believes H+1:00:30 and deletes the message before it
    is due).
  - Outbox stamp from a boot with no reading: phone restarted offline, a
    message written at 200 hours of uptime, the battery dies, the first
    reading comes 1 hour into the next boot: the write time is the last
    kept reading's server time, the message's age is at least the real
    one, and it is not resent past the limit. Fails a build that reads the
    old stamp against the new boot's uptime (it dates the message 199
    hours in the future and keeps resending it).
  - The same, new boot's uptime past the stamp: a message written at 1 hour
    of uptime, the phone restarted after 3 days, the first reading at 2
    hours of uptime: the write time is the last kept reading's server time.
    Fails a build that spots a restart by time since boot going down (it
    converts the stamp, dates the message about 3 days late, and
    understates its age).
  - Boot count unreadable: a message written at 1 hour of uptime, the phone
    restarted, the first reading at 2 hours: the fallback is used. And with
    an app restart only: the write time is exactly the last kept reading's
    server time. Fails a build that converts stamps across runs when the
    boot count cannot be read.
  - No reading ever kept: a message written while unconfirmed and its boot
    ending before any reading: shown as not sent, not resent. Fails a
    build that resends it.
  - A reading purges at once: sign in, a reading, the timer stopped; a
    kept message's hour ends; a second reading arrives and the message is
    gone. Fails a build that purges only on the timer, at sign-in, or at
    the first reading of a session.
  - No extra purges: hour 10 holds a message and hour 11 holds one due at
    11:30; a reading at 11:05 purges hour 10; a second reading at 11:40
    makes no second rotation (the vault sees one key made) and the 11:30
    message still reads. Fails a build that takes the start of an hour as
    the trigger (it rotates at 11:40 and deletes hour 11 early).
  - Warning from fast readings only: phone clock 1 hour off, answers of 15
    seconds raise no warning; a 2-second answer then raises it; the phone
    clock is set right and answers of 15 seconds leave the warning up; a
    2-second answer then clears it. Fails a build that lets slow answers
    raise the warning, and one that lets them clear it.
  - An answer that took 11 minutes, purge time 2 hours off: not used, the
    purge time is unchanged. Fails a build with no upper limit.
  - Outbox, measuring: two messages are written with the phone clock
    right, one 5 days and one 11 days ago by server time; then the phone
    clock is moved 12 days ahead. The first is still resent; the second is
    not resent and not destroyed. Fails a build that measures age on the
    phone clock (it reads the first as 17 days old).
  - Outbox, stamping: the same two messages written while the phone clock
    is 12 days fast (purge time right), then the clock set right. Same
    outcome. Fails a build that stamps on the phone clock (it reads the
    second as never older than the limit and resends it).
- Repeat tests: a resend arriving after the original's due hour is dropped;
  a tick report's repeat is dropped.
- Purge at sign-in removes messages that fell due while locked; the timer
  purges an open, idle client (fake clock).
- The secure_delete probe is committed as a test that prints the value, and
  the measurement can be rerun.
- The mutation lists (tool/key_age_mutations.py, tool/epoch_mutations.py)
  gain the new parts.
- Whole-package format, analyze and test for tremulator_keys,
  tremulator_client and tremulator_mailbox; fresh reviewer before the PR.

## Files

tremulator_keys: age_store.dart, age_store_io.dart, age_store_web.dart,
key_store.dart, conversation.dart (`receive` calls
`processMessageWithInspect` today; inspect comes first), a new sealing file,
tests. tremulator_mailbox: mailbox.dart (`send` returns the stored time; the
HTTP Date read for the clock check), tests. tremulator_client: client.dart,
lab.dart (a file stands in for the vault), tests. docs: this file,
F01-PLAN.md (the open item closed), DECISIONS.md D22 (the store's wider job)
and the D8 addendum (how the key is destroyed). Scarab security is sent the
key-vault interface before step 4. The FHIRant session is sent the two
server gaps (collected blobs kept in history; no purge of uncollected
ones).
