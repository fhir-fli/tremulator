# F01 step 3: messages and the client's state kept on the phone

Status: PROPOSED 2026-12-27, revision 4 (after three fresh reviews), waiting
for Grey.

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
   limit (SPEC.md; RETENTION.md: "The same limit applies on phones") needs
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

- Measured 2026-12-27: the SQLite3MultipleCiphers 2.8.0 that
  tremulator_keys builds reads `PRAGMA secure_delete` = 0. (SQLCipher, which
  Signal and the openmls database use, forces it on for every keyed
  database: sqlcipher src/sqlcipher.c, `sqlite3BtreeSecureDelete(pDb->pBt,
  1)`.) Even on, a rollback journal is unlinked, not overwritten, and a WAL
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

- Every field of a message row (text, sender, id, reply links, ticks) is
  sealed with AES-256-GCM under the key for the day it is due. Only the due
  day and a random row number are open.
- The ids the client looks up to drop repeats (`_handed`, `_lastTick`) are
  stored as keyed hashes. A lookup tries every live day key (at most the
  limit plus one). Each entry is kept a further limit past its message's
  due day, under that later day's key; the repeat tests below check that a
  late resend of a purged message is dropped. A tick report's own entry is
  due at its arrival plus the limit.
- Messages not yet sent sit in the outbox under an outbox key, not a day
  key: a purge does not touch them. They get their due day when the server
  takes them (below).
- Day keys and the outbox key are sealed by a wrapping key that is a
  hardware key of its own, named `tremulator-wrap-<n>`, made fresh for each
  purge and deleted at the next. Scarab's KeyVault today reuses one hardware
  key per gate for every secret (KeyVault.kt `ALIAS`, `SIGN_IN_ALIAS`,
  `BIOMETRIC_ALIAS`); a secret replaced there leaves its old copy openable
  by the same key. A destroyable named key is new work for Scarab security
  (make, seal, open, delete, and "is there a key named this"). Sent to them
  before step 4.

Rotation, in this order, finished on open if a crash stops it:

1. One transaction: delete the due messages and day keys; record
   "rotating to n+1".
2. Make `tremulator-wrap-<n+1>` in the vault.
3. One transaction: reseal the remaining keys under n+1; record
   "current = n+1"; clear "rotating". Sync the file and its folder.
4. Delete `tremulator-wrap-<n>`.

On open: "rotating to n+1" recorded means step 1 is done, and steps 2 to 4
run (step 2 skipped if the key already exists). "current = n" with a
`tremulator-wrap-<n-1>` still in the vault means step 4 did not run; it runs
now. An interrupted purge is always finished and the old key deleted; the
rotation crash tests below check it.

- Keys are kept as byte arrays, zeroed at lock. One exception: the
  SQLite3MultipleCiphers pragma takes the storage key as hex text
  (age_store_io.dart lines 36 to 41), and Dart text cannot be wiped; that
  copy lives until the memory is reused. The openmls side zeroes its copy
  (encrypted_db.rs).
- secure_delete is turned on as a second layer.

What is left, said plainly:

- On Android, a deleted hardware key may be restored, as Tag.aidl says.
  Together with a leftover copy of the database, that would read purged
  messages. Nothing an app can ask for closes this today.
- The vault works only while the phone is unlocked and Scarab is signed in
  (Scarab locks in the background; `unlockedPhone` keys are refused while
  the phone is locked on Android 15 and up, KeyVault.kt). The purge runs at
  sign-in, before anything is shown, and on a timer while the app is open.
  A message that falls due while the phone is in a pocket goes at the next
  sign-in; until then it is under the PIN and hardware key, as all stored
  history is (threat model A3).
- The openmls database is SQLCipher with journal_mode DELETE
  (openmls_dart encrypted_db.rs). Its leftover journal is encrypted under
  the storage key, which outlives the purge. Closing it needs a change in
  openmls_dart, a package we do not own.
- The keyboard: Flutter text fields let the keyboard learn what is typed
  unless `enableIMEPersonalizedLearning` is false (text_field.dart). Step 4
  sets it false on the message box.
- The browser build keeps everything in memory (Grey: "The browser version
  is just for demo purposes").

## When a message is due

SPEC.md: "deleted 10 days after sending ... The same limit applies on
phones, read or unread, and on the server for uncollected messages." The
clock that counts is the server's, the one both sides share.

- Received: due = the server's stored time plus the limit. A stored time
  earlier than arrival minus the limit cannot be honest (the server would
  have purged the message by then); it is treated as a clock fault and
  arrival is used. Missing: arrival. A server clock behind by less than the
  limit makes a message due that much early; the phone cannot tell that
  from a message that really waited, and the server's clock warning
  (fhirant #207) is the check on it.
- Sent: due = the server's stored time for it plus the limit, set when the
  server takes it; sender and receivers then agree. Until then it is in the
  outbox and shown as not sent; it stays until it goes or the person
  deletes it.
- Now, for the purge, is the later of the phone's clock and the newest
  server time the client has seen. A phone clock set back still purges, and
  no due day comes from the phone's clock.
- The limit: 10 days. The group's own number (SPEC.md) comes with groups
  (F19 on); nothing in the code holds it yet. What a changed number does to
  messages already kept is decided then.
- Shared history for new members (SPEC.md: "keeping their original deletion
  time") is a later feature; the due day is stored per message so it can
  travel with it then.

## What the client gains

- `TremulatorClient` takes the state database path, the storage key, and a
  key-vault interface; Scarab's step 4 wires it to its KeyVault; the lab and
  tests use a file-backed stand-in.
- KeyStore lists its conversations, and the client reloads
  `_conversations` at open.
- `messages(conversation, {before, limit})` reads history, newest first:
  id, sender, time, text, and delivered/seen.
- An outbox: `send` writes the sealed message as not sent first, moves it to
  history when the server takes it, and resends unsent ones after a restart.
- A crash loses no message. openmls 3.3.0 has `inspectMessage`: "decrypted
  without being consumed: its key stays in storage and the same bytes can
  be processed (or inspected) again" (rust/src/api/engine.rs). A collected
  blob is inspected; its row, its `_taken` entry and the blob itself are
  written in one transaction; then it is processed (which uses up the key),
  the kept blob is dropped, and the server copy acknowledged. On open, any
  kept blob not yet processed is processed. `process_message` alone saves
  the used key before our write (engine.rs), and a crash between the two
  would lose the message.
- The rest of the state in the table is written as it changes and read at
  open.

## Proof

- Restart test (F01-PLAN.md): two clients exchange messages, both close and
  reopen from disk, history reads back, and the conversation goes on both
  ways.
- One test per row of the table: set the state, restart, and the outcome in
  the right-hand column does not happen. Each seen failing on today's code.
- Erase test, the attacker's view: copy the database file, journal and WAL
  before a purge; purge; then, holding the storage key and every vault key
  that still exists, try to read the purged message from the old copy. It
  must fail. Run once with step 4 turned off: the text must be readable,
  proving the test can fail.
- Rotation crash tests: kill after each of steps 1 to 4; reopen; every
  message not yet due still reads, and the erase test then passes on the
  copy taken before the purge. A rotation left unfinished fails it.
- Collect crash tests: kill after inspect, after our write, after process,
  after acknowledge; reopen; the message is in history exactly once. Seen
  failing with `process_message` in place of inspect-then-process.
- Due-time tests: stored time normal, earlier than arrival minus the limit
  (arrival used), missing; a sent message gets the server's time; phone
  clock set back still purges; an outbox message older than the limit is
  not destroyed.
- Repeat tests: a resend arriving after the original's due day is dropped;
  a tick report's repeat is dropped.
- Purge at sign-in removes messages that fell due while locked; the timer
  purges an open, idle client (fake clock).
- The secure_delete probe is committed as a test that prints the value, so
  the measurement can be rerun.
- The mutation lists (tool/key_age_mutations.py, tool/epoch_mutations.py)
  gain the new parts.
- Whole-package format, analyze and test for tremulator_keys and
  tremulator_client; fresh reviewer before the PR.

## Files

tremulator_keys: age_store.dart, age_store_io.dart, age_store_web.dart,
key_store.dart, a new sealing file, tests. tremulator_client: client.dart,
lab.dart (a file stands in for the vault), tests. docs: this file,
F01-PLAN.md (the open item closed), DECISIONS.md D22 (the store's wider job)
and the D8 addendum (how the key is destroyed). Scarab security is sent the
key-vault interface before step 4.
