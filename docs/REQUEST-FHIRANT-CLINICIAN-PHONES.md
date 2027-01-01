# Request to fhirant: let a clinician's phone use Tremulator

Status: OPEN, 2027-01-01. Nothing in fhirant has been changed for it.

Measured with fhirant db333da, sign-in on, two accounts whose role is
clinician (packages/tremulator_client/test/review58_test.dart, A1). The same
steps pass with administrator accounts.

| The phone asks | Answer |
|---|---|
| `POST Device` (its mailbox address and signing key) | 403, no `c` on Device |
| `POST Subscription`, websocket, `Communication?recipient=Device/<its own>&status=in-progress` | 403, only the live-update one |

Read in `role_scopes.dart` and `request_authorization.dart` at main 0320ebe:
still so.

## What Tremulator needs, and no more

1. A clinician creates a Device that carries Tremulator's signing key
   identifier, and updates or deletes only one they created. The server
   keeps who created it, as it does for a live-update Subscription
   (`liveOwnerOf`), since R4B's Device names no owner.
2. A clinician creates, reads, binds and deletes their own websocket
   Subscription with exactly the criteria in the table, for a Device of
   their own. Never rest-hook.
3. A read-only account stays as it is.

This does not make the server the judge of whose phone is whose: phones
trust an enroller's signature for that (DECISIONS.md D7).

Proof: both A1 tests pass with the pin moved to a fhirant that has this.
