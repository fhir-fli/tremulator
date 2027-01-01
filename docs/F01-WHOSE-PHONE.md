# Whose phone is this? Finding a person's phones, and trusting the answer

Status: WITHDRAWN 2026-12-25 after a fresh review. Kept for the record.

**Why withdrawn.** It made the main server the judge of whose phone is
whose. D7 (2026-09-21) already settled that phones trust an enroller's
signature, not the server: "Phones trust the signature, not the server, so a
compromised server cannot invent a consultant" (DECISIONS.md; DESIGN.md
section 3, "A roster binding each clinician to their signing key, kept by
fhirant and signed by enrollers"). The review also found, in today's code:

1. Any clinician token was `user/*.*` on fhirant (smart_scopes.dart; narrowed
   since by fhirant #214, see REQUEST-FHIRANT-CLINICIAN-PHONES.md), and
   fhirant checks no Tremulator record, so a clinician can post a key package
   under another person's Device, change another Device's signing key, or
   register another person's device name first; the client adds whatever key
   package it takes (client.dart `open`, mailbox.dart `takeKeyPackage`;
   `signingKeyOf` is used only in a test). This hole is in the code now, not
   only in this proposal.
2. The server rule proposed here could be passed by updating an Endpoint
   another person's role already lists, by editing one's own Practitioner
   identifier, or by an Endpoint with no identifier; deletes were not covered.
3. Scarab saves a person's Practitioner and PractitionerRole as whoever added
   them and shares one record across phones, so the rule would refuse normal
   saves; the ground server's upload had no place in it.
4. `Endpoint.address` is a service base (R4B Endpoint.address comment), not a
   Device URL.
5. Marking an Endpoint off does not take a removed phone out of chats it is
   already in.

The replacement: a phone adds another phone to a chat only when an
enroller-signed roster entry binds that person to that phone's signing key,
and checks the key package's credential against it (F01-PLAN.md, revised).

---


F01 picks a person; the message must reach each of their phones (RFC 9420:
each phone is its own member). So a phone must be able to ask the main
server "which phones does this person have?", and the answer must be one an
attacker cannot forge: if clinician A could make the server list A's phone as
one of B's, A would be added to every chat with B and read it. The threat
model names the trust anchor: "The roster is the trust anchor, and it belongs
to the deploying organisation" (THREAT-MODEL.md). In fhirant the roster is
the administrator's approval of each person on each phone
(`askPersonOnPhone`, the Accounts tab; person_grant.dart).

## How FHIR records it

R4B Device has no element that points to a Practitioner: `Device.owner` is
Organization only, `Device.patient` Patient only, and DeviceUseStatement's
subject Patient or Group (hl7.fhir.r4b.core#4.3.0, read 2026-12-25). R5's
DeviceAssociation has the wrong status codes (implanted, attached) and its R4
cross-version extensions cannot be searched. No published guide models a
clinician's phones as messaging endpoints (searched: uv.extensions.r4 5.4.1,
xver-r5.r4, US Core 9.0.0, SMART App Launch 2.2.0, UDAP, Subscriptions
Backport, National Directory 1.0.0, IHE mCSD).

What core R4B does have is `PractitionerRole.endpoint`: "Technical endpoints
providing access to services operated for the practitioner with this role",
searchable (`PractitionerRole-endpoint`, `PractitionerRole-practitioner`,
`_include=PractitionerRole:endpoint`). The National Directory uses Endpoint
the same way for Direct addresses. Scarab already writes one Practitioner and
one PractitionerRole per person per phone, and syncs them up (scarab
session.dart, PractitionerRole written at account set-up).

## Proposal

1. Each phone, for its signed-in person, writes one **Endpoint**:
   `status` active; `connectionType` `hl7-fhir-rest` (the mailbox is FHIR
   REST); `payloadType` a Tremulator code for MLS; `payloadMimeType`
   `message/mls` (the media type RFC 9420 registers); `address` the phone's mailbox
   Device on the main server (`.../Device/<id>`); `identifier` the phone's
   fhirant client id (`urn:ietf:rfc:3986`, as fhirant's own `deviceIdSystem`).
2. That phone's own PractitionerRole for the person lists the Endpoint in
   `endpoint`. No other phone's records change.
3. The Device stays as it is (Communication sender and recipient may be a
   Device, not an Endpoint; R4B Communication), with the core
   `device-endpoint` extension pointing to the Endpoint.
4. To find B's phones: `Practitioner?identifier=urn:ietf:rfc:3986|<B's
   person id>`, then `PractitionerRole?practitioner=<those>&active=true&
   _include=PractitionerRole:endpoint`; each active Endpoint's address is a
   Device to add.
5. **fhirant enforces the roster** (new rule, as audit_feed.dart already
   refuses an AuditEvent naming a device other than the one signed in): a
   phone signed in as a person may write an Endpoint with a phone identifier,
   and a PractitionerRole listing one, only when that identifier is its own
   client id and the Practitioner is the person its token names. Anyone else's
   write is refused. Without this rule, steps 1 to 4 are forgeable.
6. A phone removed (F23) or a person refused on it: the main server marks its
   Endpoints `off`, so step 4 stops finding it.

Cost: one more resource per person per phone; one server rule in fhirant.

## Not settled here

- Whether a phone may see other people's PractitionerRole and Endpoint
  records (a clinician's search reach on the main server). Needed for step 4;
  to be read from fhirant's access rules before building.
