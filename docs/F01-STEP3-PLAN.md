# F01 step 3: messages and the client's state kept on the phone

Status: PROPOSED 2026-12-27, revision 2 (after a fresh review), waiting for
Grey.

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
  tremulator_keys builds reads `PRAGMA secure_delete` = 0. Committed as a
  test so it is rerun (below).
- Even with it on, a rollback journal is unlinked, not overwritten; a WAL
  keeps old pages until a checkpoint.
- NIST SP 800-88 Rev. 2 (September 2025), section 3.1.1: on flash with spare
  cells and wear levelling, overwriting makes it "infeasible for a user to
  sanitize all previous data".
- Signal keeps secure_delete off ("Secure delete is slow, so we keep it off
  by default", core/database SQLiteDatabaseExtensions.kt) and turns it on
  only for its search tables, so it does not meet our addendum either.

NIST SP 800-88 Rev. 2 section 3.2 calls the alternative cryptographic erase:
sanitise the keys, not the data. Its conditions, and how the design meets
each:

| NIST SP 800-88 Rev. 2, section 3.2 | Design |
|---|---|
| "no sensitive data has previously been stored on the ISM in plaintext form" | message text is encrypted before it is written; nothing else in the database holds text |
| at least 128-bit strength; no ECB | AES-256-GCM, random 96-bit nonce per message |
| "The key being sanitized might not be ... the data-encryption key but a key used to wrap ... it" | per-day keys, wrapped by one wrapping key |
| "all copies of the target cryptographic keys must be able to be sanitized" (citing ISO/IEC 27040) | the wrapping key is replaced at every purge and only its newest copy exists in the app |

How it works:

- Each message is sealed with the key for the day it is due to be
  deleted. Day keys are random 256-bit keys.
- The day keys live in the state database, sealed by a wrapping key. The
  wrapping key is not in the database: Scarab keeps it in its KeyVault
  (scarab lib/core/security/key_vault.dart: "small secrets, sealed by keys
  in the phone's security hardware that never leave it").
- A purge deletes the due day keys and the messages, then makes a new
  wrapping key, reseals the remaining day keys under it, stores it in the
  vault under the same name, and only then forgets the old one. Any old
  copy of the database (journal, WAL, freed pages, flash cells) holds day
  keys sealed by a wrapping key that no longer exists.
- secure_delete is turned on as well, as a second layer only.

What it does not cover, said plainly:

- An old copy of the vault's sealed blob could survive in flash cells. It
  opens only with this phone's hardware key, on this phone, by someone who
  can read raw flash. Closing that needs a hardware key Scarab can destroy
  per purge; that is a Scarab security work item, offered, not built here.
- The openmls database is a separate SQLite inside the Rust library. Step 3
  measures how it deletes; anything left is a work item for openmls_dart.
- The browser build keeps everything in memory (Grey: "The browser version
  is just for demo purposes").

## When a message is due

- Due = the earlier of the envelope's sent time and the time this phone got
  it, plus the conversation's limit (10 days by default, the group's own
  number otherwise). Sent messages use the time sent.
- The envelope's time is set by the sender outside the encryption and can be
  missing (mailbox.dart); the MIMI content has no time (content.dart). Taking
  the earlier of the two means neither a wrong sender clock nor the server
  can keep a message past arrival plus the limit. Missing: arrival time.
- The purge runs at open, after each collect, and on a timer at the next
  due time, so an idle open phone purges on time.
- With the message go its `_handed`, `_lastTick` and tick rows. `_taken`
  entries go after the same limit from collection.
- Shared history for new members (SPEC.md: "keeping their original deletion
  time") is a later feature; the due time is stored per message so it can
  travel with it then.

## What the client gains

- `TremulatorClient` takes the state database path, the storage key, and two
  calls for the wrapping key (read, replace); Scarab's step 4 wires them to
  KeyVault.
- KeyStore lists its conversations, so the client reloads `_conversations`
  at open.
- `messages(conversation, {before, limit})` reads history, newest first:
  id, sender, time, text, and delivered/seen.
- An outbox: `send` writes the sealed message as "not sent yet" first,
  marks it sent when the server takes it, and resends unsent ones after a
  restart. Its sealed copy holds the text, so it is sealed under the day key
  like the rest.
- Each received message is written before it goes out on `incoming`.
- The remaining state in the table is written as it changes and read at
  open.

## Proof

- Restart test (F01-PLAN.md): two clients exchange messages, both close and
  reopen from disk, history reads back, and the conversation goes on both
  ways.
- One test per row of the table: set the state, restart, and the outcome in
  the right-hand column does not happen. Each seen failing on today's code.
- Erase test, the attacker's view: copy the database file, journal and WAL
  before a purge; purge; then, holding the storage key and the vault's
  current wrapping key, try to read the purged message from the old copy.
  It must fail. Seen passing (the text readable) with key replacement turned
  off, so the test can fail.
- Due-time tests: future sender clock, past sender clock, missing time.
- Idle purge: an open client with no traffic purges at the due time (fake
  clock).
- Crash test: the process is killed between decrypting a message and writing
  it; on restart the message is either in history or still on the server,
  never lost. If openmls records the key as used before our write, this
  test fails and the order changes.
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
two wrapping-key calls before step 4.
