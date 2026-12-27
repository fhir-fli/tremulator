# What fhirant needs to erase one photo

Status: REQUIREMENT for fhirant, from the decided photo plan (PHOTO-STATUS-STORAGE.md item
19, Grey 2026-12-26 "yes"). fhirant is the FHIRant session's; this file says what Tremulator
needs and why, not how fhirant builds it.

## When it happens

Only after a review upholds a court order, or a written decision upholds a patient's
request (decline ruling 2: deletion only for "an upheld legal request or court order";
decline ruling 5: formal legal review in Uganda). The permanent record is a signed erasure
Task (focus the Media; inputs the order or request and decision, and the image's SHA-256;
outputs the deletion AuditEvents). Sketches: docs/photo-status-examples/Task-erasure-a.json,
Task-erasure-b.json.

## What has to go

1. **The Media and its Binary, every version, with their search index rows**, on the main
   server, the cloud server and every phone's store. An ordinary delete is not enough: R4B
   says "the delete interaction does not remove a resource's version history", and also
   "servers are free to completely delete the resource and it's history if policy or
   business rules make this the appropriate action to take" (hl7.org/fhir/R4B/http.html).
   R4B has no operation for it; R6 ballot 3's draft Patient $purge removes a whole patient
   compartment, not one resource.
2. **The bytes on disk.** fhirant opens stores with secure_delete=0 (measured, fhirant
   tool/review_2026-09-17/store_probe.log, F4c). SQLite: "When secure_delete is on, SQLite
   overwrites deleted content with zeros ... Applications that wish to avoid leaving
   forensic traces after content is deleted or updated should enable the secure_delete
   pragma prior to performing the delete or update, or else run VACUUM after the delete or
   update" (sqlite.org/pragma.html#pragma_secure_delete). The "fast" setting leaves "forensic
   traces on freelist pages", so it is not enough.
3. **Every copy reached by sync.** Phones and the cloud server already hold the versions.
   The erasure has to reach them, so that each store erases its own copy and logs it, and
   no sync sends the photo back up.
4. **Backups.** A backup file cannot be edited, so it keeps the photo until the backup
   schedule replaces it; a restore must never bring it back. UK ICO, right to erasure ("Do
   we have to erase personal data from backup systems?", ico.org.uk guide to the UK GDPR):
   "you will have to take steps to ensure erasure from backup systems as well as live
   systems"; "The key issue is to put the backup data 'beyond use', even if it cannot be
   immediately overwritten. You must ensure that you do not use the data within the backup
   for any other purpose, ie that the backup is simply held on your systems until it is
   replaced in line with an established schedule"; and "You must be absolutely clear with
   individuals as to what will happen to their data ... including in respect of backup
   systems". fhirant's restore re-inserts every resource in the backup today
   (fhirant_db.dart restoreEncrypted); it already takes a per-row check (BackupRowCheck,
   `admit`) that could refuse erased resources.

5. **Bulk export files.** fhirant writes export output to encrypted NDJSON files that expire
   (export_handler.dart _writeNdjsonFile). A file written before the erasure may hold the
   Media or Binary; it has to be removed or kept from being downloaded once the photo is
   erased, not left until it expires.

## What has to stay

- The erasure Task and its signing Provenance, the review findings and their signatures.
- One BALP 1.1.4 IHE.BasicAudit.PatientDelete AuditEvent per deleted resource per store.
  These follow the deployment's audit retention; the Task is the permanent record.
- Nothing else that names the photo is deleted (Tasks, Consents, findings keep their
  references; the reference then points at nothing).

## Seen in the code (origin/main, 2026-12-26)

- fhir_db 0.16.8 FhirDao.purgeResourcesLastUpdatedBefore(type, cutoff) already removes a
  resource's current row, history rows and search index rows, for every id of one type
  older than a cutoff (fhir_db lib/src/fhir_dao.dart). fhirant calls it only for the
  AuditEvent retention sweep (fhirant_server.dart line 1521, fhirant 4129c6e). Nothing
  removes one resource.
- Binary is stored as a resource row. The only file writes in fhirant_db and
  fhirant_server lib are the backup upload, export output and the JWT secret (searched for
  writeAsBytes, writeAsString, openWrite).

## For the patient

The privacy notice must say that an erased photo stays in backups, unusable, until the
backup schedule replaces them (ICO, above). That wording goes in the photo policy page
(PHOTO-STATUS-STORAGE.md: policy.uri).
