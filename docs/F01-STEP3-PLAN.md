# F01 step 3: messages and the client's state kept on the phone

Status: PROPOSED 2026-12-27, revision 3 (after two fresh reviews), waiting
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
the data, with two conditions: no sensitive data ever stored in plaintext,
and (3.2.3, citing ISO/IEC 27040) "all copies of the target cryptographic
keys must be able to be sanitized".

**What a phone app can and cannot get.** Android's key hardware (KeyMint,
Tag.aidl) has `ROLLBACK_RESISTANCE`: a key with it "is guaranteed to be
permanently deleted and unusable"; "keys without this tag could be deleted
and then restored from backup", and devices are "not required to support"
it. The public app API cannot ask for it: KeyGenParameterSpec.java,
AndroidKeyStoreKeyGeneratorSpi.java and KeyStore2ParameterUtils.java on
AOSP main have no mention of it (read 2026-12-27). So no Android app can be
sure a deleted key is gone. The design below does the most an app can:

- Every field of a message row (text, sender, id, reply links, ticks) is
  sealed with AES-256-GCM under the key for the day it is due. Only the due
  day and a random row number are open. The ids the client looks up
  (`_handed`, `_lastTick`) are stored as keyed hashes under the live day
  keys, so they too become meaningless when their day key goes.
- Day keys are sealed by a wrapping key that is a hardware key of its own,
  made fresh for each purge and deleted at the next. Scarab's KeyVault
  today reuses one hardware key per gate for every secret (KeyVault.kt
  `ALIAS`, `SIGN_IN_ALIAS`, `BIOMETRIC_ALIAS`), so replacing a secret there
  leaves the old one openable. A destroyable per-purge key is new work for
  Scarab security: make a named key, seal and open with it, delete it.
  Sent to them before step 4.
- Rotation never loses data: make key n+1; in one database transaction
  reseal the remaining day keys under it and record "current = n+1"; sync
  the file and its folder; only then delete key n. On open, if both keys
  exist, the recorded one wins and the other is deleted. A crash at any
  point leaves one working key.
- Unwrapped keys are kept in memory only while signed in and zeroed at lock
  (KeyStore already wipes the storage key at close).
- secure_delete is turned on as a second layer.

What is left, said plainly:

- On Android, a deleted hardware key may be restorable by someone with the
  phone, root-level access and forensic tools, as Tag.aidl says. Together
  with a leftover copy of the database, that would read purged messages.
  Nothing an app can ask for closes this today.
- The vault works only while the phone is unlocked and Scarab is signed in
  (Scarab locks in the background; `unlockedPhone` keys are refused while
  the phone is locked on Android 15 and up, KeyVault.kt). So the purge runs
  at sign-in, before anything is shown, and on a timer while the app is
  open. A message that falls due while the phone is in a pocket goes at the
  next sign-in; until then it is under the PIN and hardware key, as all
  stored history is (threat model A3).
- The openmls database is SQLCipher with journal_mode DELETE
  (openmls_dart encrypted_db.rs). Its leftover journal is encrypted under
  the storage key, which outlives the purge. Closing it needs a change in
  openmls_dart, a package we do not own.
- The browser build keeps everything in memory (Grey: "The browser version
  is just for demo purposes").

## When a message is due

- Received: due = the server's stored time plus the conversation's limit
  (10 days by default, the group's own number otherwise). The stored time is
  clamped between arrival minus the limit and arrival, so a wrong server
  clock can neither keep a message past arrival plus the limit nor delete
  it more than a limit early. Missing stored time: arrival. The sender's
  clock is not used: it is set outside the encryption, is missing at times,
  and a dead clock battery would make a message due before it is shown
  (mailbox.dart line 476 stamps it; content.dart carries no time).
- Sent: due = the time the message was written plus the limit, fixed when it
  enters the outbox, so a resend days later does not move it.
- A resend of a message already kept is dropped by its id while that id's
  day key lives; after that the message is past due anyway.
- With the message go its `_handed`, `_lastTick` and tick rows (same day
  key). `_taken` entries go a limit after collection.
- Shared history for new members (SPEC.md: "keeping their original deletion
  time") is a later feature; the due day is stored per message so it can
  travel with it then.

## What the client gains

- `TremulatorClient` takes the state database path, the storage key, and a
  key-vault interface (make, seal, open, delete a named key); Scarab's step 4
  wires it to its KeyVault; the lab and tests use a file-backed stand-in.
- KeyStore lists its conversations, so the client reloads `_conversations`
  at open.
- `messages(conversation, {before, limit})` reads history, newest first:
  id, sender, time, text, and delivered/seen.
- An outbox: `send` writes the sealed message as "not sent yet" first,
  marks it sent when the server takes it, and resends unsent ones after a
  restart.
- A collected blob is handled, its message row and its `_taken` entry are
  written in one transaction, and only then is it acknowledged. `_taken` is
  never written before the message is safe.
- The rest of the state in the table is written as it changes and read at
  open.

**One loss window stays, in openmls_dart.** `process_message` saves the
used message key before Dart sees the text (openmls 3.3.0
rust/src/api/engine.rs). A crash between that save and our write loses that
one message: MLS refuses a replay. The sender never gets a delivered tick
for it, so it shows as not delivered. Closing it needs openmls_dart to let
the caller save after reading (its engine already separates the two inside,
`OpSession` and `commit`). That is a request to the package's maintainer,
djx-y-z; posting it is outward-facing, so it waits for Grey.

## Proof

- Restart test (F01-PLAN.md): two clients exchange messages, both close and
  reopen from disk, history reads back, and the conversation goes on both
  ways.
- One test per row of the table: set the state, restart, and the outcome in
  the right-hand column does not happen. Each seen failing on today's code.
- Erase test, the attacker's view: copy the database file, journal and WAL
  before a purge; purge; then, holding the storage key and every vault key
  that still exists, try to read the purged message from the old copy. It
  must fail. Run once with the old key's deletion turned off: the text must
  be readable, so the test can fail.
- Rotation crash tests: kill at each step of the rotation; reopen; every
  message not yet due still reads.
- Collect crash test: kill after the MLS read and before our write. Expected
  outcome today: that one message is lost and never ticked delivered. The
  test asserts exactly that, so a change in openmls_dart shows up.
- Collect crash test after our write and before acknowledge: the message is
  kept once, not shown twice.
- Due-time tests: server time ahead, behind (clamped), missing; outbox
  resend keeps its due day.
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
