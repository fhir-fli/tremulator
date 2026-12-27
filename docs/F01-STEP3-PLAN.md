# F01 step 3: messages and the client's state kept on the phone

Status: PROPOSED 2026-12-27, waiting for Grey.

Step 3 of F01-PLAN.md: "Keys and messages kept in a store the app hands in
(encrypted by Scarab), not memory. Proof: a client reopened from its store
reads old messages and keeps the conversation." F01-PLAN.md left open where
a message is kept: as a FHIR Communication in Scarab's own record store, or in
the client's own table. This file answers that and says what gets built.

## Keys are already on disk

KeyStore (tremulator_keys lib/src/key_store.dart) opens the openmls database
at a path with a 32-byte storage key, and the key ages in a second database
beside it, encrypted by SQLite3MultipleCiphers (D22). A restarted client
already keeps its conversations and keys. What is still in memory is in
tremulator_client lib/src/client.dart: no message is kept at all (they go
out on the `incoming` stream and are gone), and seven pieces of working state
are lost on restart:

| In memory today | What it is | Lost on restart means |
|---|---|---|
| `_handed` | ids of chat messages already handed on | a resent copy is shown twice |
| `_lastTick` | last delivered/seen status passed on per message | a tick repeats |
| `_pendingTicks` | ticks not yet taken by the server | a delivered or seen tick is never sent |
| `_readyReports` | sealed tick reports not yet taken | same |
| `_unwelcomed` | welcomes the server has not taken | the new member never joins |
| `_unoffered` | bytes of a held key change not yet answered | the change is dropped at the next catch-up (client.dart says so) |
| `_taken` | collected blobs already handled | a blob is handled twice |

## Where messages go: the client's own encrypted database, not the record

1. **Not a Communication in Scarab's store.** fhirant's sync sends every
   saved version up except AuditEvent and Subscription (`syncSkippedTypes`)
   and, from a phone, SearchParameter (`deviceSkippedTypes`), in fhirant
   packages/fhirant_server/lib/src/sync/sync_job.dart, main. Communication
   is in Scarab's `clinicianWriteTypes` and `patientCompartmentTypes`
   (scarab lib/core/security/access.dart, main). The message text would reach
   the main server unencrypted. That breaks D2 (the server's four jobs
   "none of which handle plaintext") and D8 (the server keeps nothing once a
   message is collected).
2. **It could not be deleted on time.** R4B http.html: "the delete
   interaction does not remove a resource's version history". The 10-day
   limit (SPEC.md, RETENTION.md: "The same limit applies on phones") needs
   the text gone.
3. **Messages are not the record.** D8: the channel is not part of the
   patient's record; the decision goes into a note. Photos are the exception
   and already go to the chart (PHOTO-STATUS-STORAGE.md).
4. **Other end-to-end apps do the same.** Signal for Android keeps messages
   in its own SQLCipher database (app/build.gradle.kts:
   `libs.signal.android.database.sqlcipher`, which gradle/libs.versions.toml
   pins to net.zetetic:sqlcipher-android 4.22.0). The Matrix Rust SDK keeps
   room history in its own SQLite event cache (crates/matrix-sdk-sqlite
   src/event_cache_store.rs), each value encrypted by
   matrix-sdk-store-encryption. Both read 2026-12-27 from their GitHub
   main branches.
5. D22 already names the place: "The same store is meant to hold the tick
   queue and history later."

So the age database becomes the client's state database: messages, plus the
seven pieces above, under the storage key Scarab hands in. "Encrypted by
Scarab" in F01-PLAN.md means Scarab supplies the key; the encryption runs in
SQLite3MultipleCiphers, as D22 records.

## Deleting means the bytes go

Measured 2026-12-27: the SQLite3MultipleCiphers 2.8.0 that tremulator_keys
builds has `PRAGMA secure_delete` = 0 (probe run inside the package; output
kept in the session scratchpad, script not committed). GATE1.md found the
same for package:sqlite3's plain build and said Gate 3 must check the real
build. So:

- The state database opens with `secure_delete = ON`, and the opener refuses
  if the pragma does not read back as 1, as it already refuses a build
  without the cipher.
- The 10-day sweep (or the group's own number) deletes messages sent before
  the limit, read or unread, and runs at open and after each collect.
- A deleted message's id stays in `_handed` until its own limit passes, so a
  late resend is still dropped; then it goes too.
- The openmls database is a separate SQLite inside the Rust library. Its
  delete behaviour is not measured yet; step 3 measures it the same way and,
  if it leaves bytes, that is a work item for the openmls_dart package.

## What the client gains

- `TremulatorClient` takes the state database (path and key) beside the key
  store; Scarab's step 4 hands both in.
- `messages(conversation, {before, limit})` reads history, newest first, for
  the conversation screen; each row has id, sender, sent time, text, and the
  delivered/seen state from the ticks.
- Each received and sent message is written before it goes out on
  `incoming` or the send returns.
- The seven pieces are written as they change and read back at open.

## Proof

- Restart test (F01-PLAN.md): two clients exchange messages, both are closed
  and reopened from disk, history reads back, and the conversation goes on
  in both directions.
- One test per row of the table: the state is set, the client restarts, and
  the outcome in the right column does not happen. Each is seen failing on
  today's code first.
- Purge test: a message past the limit is gone from `messages`, and its text
  is not in the database file's bytes, read raw; seen failing with
  secure_delete off.
- The opener refuses a database where secure_delete does not stick (tested
  with the system SQLite as the cipher refusal is).
- The existing mutation lists (tool/key_age_mutations.py,
  tool/epoch_mutations.py) gain the new parts.
- Whole-package format, analyze and test for tremulator_keys and
  tremulator_client; fresh reviewer before the PR.

## Files

tremulator_keys: age_store.dart, age_store_io.dart, age_store_web.dart (the
browser build keeps it in memory, as the ages are now), key_store.dart, new
tests. tremulator_client: client.dart, lab.dart, new tests. docs: this file,
F01-PLAN.md (the open item closed), DECISIONS.md D22 (the store's wider job).
