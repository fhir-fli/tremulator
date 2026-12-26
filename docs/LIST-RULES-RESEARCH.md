# The signed list's rules: what published designs do

Read 2026-12-25, for the four open holes in ENROLLER-SCREENS.md. Quotes are from the
pages named; section names are the pages' own.

Sources read:
- A. RFC 9750, MLS Architecture: https://www.rfc-editor.org/rfc/rfc9750.html
- B. IETF Key Transparency architecture, draft-ietf-keytrans-architecture-13
  (2026-12-03): https://datatracker.ietf.org/doc/draft-ietf-keytrans-architecture/
- C. WhatsApp key transparency:
  https://engineering.fb.com/2023/04/13/security/whatsapp-key-transparency/
  (whitepaper not read: its link moves to another host)
- D. Keybase: https://book.keybase.io/docs/server ,
  https://book.keybase.io/docs/teams/sigchain , .../teams/design , .../teams/details
- E. Matrix cross-signing, spec source:
  https://raw.githubusercontent.com/matrix-org/matrix-spec/main/content/client-server-api/modules/end_to_end_encryption.md
- F. Apple Contact Key Verification:
  https://security.apple.com/blog/imessage-contact-key-verification/

Not verbatim (tool summary only, check before quoting further): RFC 9750 sections
8.3.3, 8.4.2, 8.4.3, 8.4.3.1. They are not relied on below.

## What all of them agree on

- **Never the server's word alone.** RFC 9750 5.2: "a malicious DS could also
  reorder messages or provide an inconsistent view to different users." Matrix:
  "clients must not rely on the server being well-behaved." Keybase lists the
  attacks: "Show different versions of the site state to different users";
  "Selectively rollback a user's signature chain and/or suppress updates".
- **An ordered, append-only history.** Keybase: each link "includes a sequence
  number and the hash of the previous link"; team seqno "must be an exactly
  sequential sequence". KT: a log entry "for each batch of changes". WhatsApp:
  "Changes are append-only."
- **Forks are kept, never merged, and they expose the server.** Keybase: forks
  "must maintain these forks permanently and can never merge"; the client "checks
  new data against cached data and complains if the server has 'rolled back'".
  KT 1: a "'forked view' that is permanent and detectable"; 3.4: "users always
  require subsequent queries to prove consistency with previous queries."
- **Catching a server that shows different lists needs comparison between
  users.** KT 3.4: "two users gossip with each other to establish that they both
  have the same view", over "any out-of-band channel". Apple: "Messages also
  gossips log hashes ... by including them in the encrypted part of a small
  percentage of messages." Keybase: "Users 'comparing notes' out-of-band
  immediately expose server duplicity." RFC 9750 5.2: a partition "can be detected
  only by out-of-band comparison".
- **Staleness has a limit.** KT 7.1: "an upper bound on how stale a query response
  can be without being rejected." Apple: changes are merged "within a 48-hour
  Maximum Merge Delay", which devices verify. That is the only number found.
- **One order, chosen by the server, is safe when changes are signed.** RFC 9750
  5.2.1: "The Delivery Service is trusted to break ties when two members send a
  Commit message at the same time", so clients "only apply the first valid Commit
  for an epoch". WhatsApp: "only a single update occurs at a time". The server
  can choose the order, not forge an entry.

## Losing a top-level key

- Keybase has no single master: an account has "any number of sibling keys
  (called sibkeys) which can all sign links", and a revoke link means "they can no
  longer sign new links" while earlier links stay valid; "other users should no
  longer encrypt for them after seeing the revoke link". A team has several
  admins: "An admin can add or remove admins". An account reset starts a new
  chain ("eldest" link "after an account reset").
- Matrix: a master key signs replaceable keys; the self-signing and user-signing
  keys "are intended to be easily replaceable if they are compromised by re-issuing
  a new key signed by" the master. When a user's master key changes, the client
  "must notify the user about the change before allowing communication between
  the users to continue". No master-key recovery procedure is given.
- RFC 9750 6.6: after losing state, a member recovers "by rejoining the group as a
  new member and removing the member representing their earlier state".

## A newcomer far away

No design gives a far-away newcomer certainty on day one. They rely on comparison
later (gossip, out-of-band codes) or on third-party auditors (KT 4; WhatsApp's
public audit records; Apple's auditing was internal at launch). KT 2: the log's
configuration "is pre-distributed to users through a trustworthy channel".

## Using it before anyone vouches (Grey's 2 a.m. question)

- Consumer designs serve keys on request and let people message unverified
  (WhatsApp, Apple; Matrix: "Alice may choose to skip the device verification
  process").
- Matrix on devices its owner has not signed: they "don't provide any assurance
  that the device belongs to the user", and messages from them "SHOULD NOT be
  displayed to the user".
- Work tools in ROSTER-SURVEY.md make a new person wait for an admin: Bitwarden
  ("awaiting confirmation by an administrator"), 1Password, Keybase teams, Slack,
  TigerConnect. Keybase's own email invites are called a "server-trusted TOFU
  system", where "the admin has to take Keybase's word".

## Fresh review, 2026-12-25: recommendations withdrawn

All 37 quotes were found in the sources (fetched with plain curl, all 200). But the
first recommendations used them for things they do not say:
- Restarting the list "on a click" is trust on first use; Keybase makes a reset
  user be re-invited, and Matrix's rule is for one user's changed key.
- Apple's 48 hours is a promise signed by Apple's server; the IETF draft's
  staleness limit rests on heads "signed by the transparency log". Our server
  signs nothing, so a list-age rule either does nothing or blocks every quiet
  48 hours.
- Gossip only catches a split between people who talk to each other (draft 3.4:
  "gossiping users are reasonably expected to form a connected graph"). A
  newcomer given a whole fake list never meets the real one.
- Checks are for consistency, not equality, and a fork needs a way to be reported.
- "Two enrollers from the start" does not survive one lost enroller; three are
  needed under two signatures, and nobody was named to sign an enroller's own
  second phone.
- Matrix's "SHOULD NOT be displayed" is about devices their owner has not signed.
  So "wait" is supported for a new person (work tools), not for a known
  clinician's new phone, where eight products let the person approve it. Waiting
  there stays our choice, from D7 and the F01 plan.

The draft's own verdict (3.4): "Applications that do not provide their users with
a trusted third party, anonymous communication, or peer-to-peer communication are
not secure."

## The standard route MLS itself names: an organisation's certificates

- RFC 9420 3: "MLS assumes a trusted AS but a largely untrusted DS." Credential
  types are `basic` and `x509` (5.3, read as a summary, to be read verbatim).
- RFC 9750 2.2: in a PKI, "the AS would comprise the certificate issuance and
  validation processes"; 4: "the compromise of the AS could allow an adversary to,
  among other things, impersonate group members".
- RFC 9608 (Standards Track): short-lived certificates make revocation
  unnecessary, because "the certificate validity period is shorter than the time
  needed to detect, report, and distribute revocation information."
- (RFC 9420 3.2, about members who stop sending key updates, not certificates:) "members that don't update SHOULD eventually be removed from the
  group."
- Wire's ID Shield runs MLS with certificates from the organisation's identity
  provider (pasted help page, ROSTER-SURVEY.md). Wire's docs read did not say
  who issues, how long a certificate lives, or what others see; its core-crypto
  library "provides end-to-end identity (E2EI) support via X509 credentials".
- Threshold signing for an issuer: FROST (RFC 9591) is Informational, not a
  standard; NIST's threshold call takes submissions until 2027-03-15. No standard
  two-signature issuer exists yet.

What this would mean for us (to be checked, not decided): enrollers issue
short-lived certificates to each person's phone; phones pin the group's issuer
at join; a removed or lost phone simply stops being renewed, so a held-back
removal ends when the certificate runs out, with no list freshness rule. Still
open in every design read: a stolen issuer key, and a newcomer who never meets
anyone in person.

## Wire's certificate route, read from its source and server docs (2026-12-25, corrected after fresh review)

Sources: wireapp/core-crypto at a15c793 (2026-12-23), cloned and read;
wireapp/wire-server `docs/src/understand/team-feature-settings.md` and
`docs/src/developer/reference/config-options.md` (read via the GitHub API).

- Each device gets an X.509 certificate through ACME (RFC 8555): "The client
  enrolls using the Automatic Certificate Management Environment (ACME)
  protocol". The docs give the address form "https://acme.{backendDomain}/..."
  and say the ACME server must know the Wire server's token-signing key. Who
  runs it is not stated. Wire's tests use step-ca.
- The client completes two challenges: `wire-dpop-01` (the Wire server vouches
  for the device) and `wire-oidc-01` (the person signs in to the organisation's
  identity provider) (dpop_challenge.rs). Whether the ACME server refuses with
  only one is in step-ca's Wire code, not read.
- Lifetime: the app asks for it, `validity_period_secs`, "Certificate validity
  period in seconds" (crypto-ffi/src/e2ei/mod.rs); tests use 3,600 s. What
  Wire's shipped apps ask for, and any cap the issuer applies: unknown.
- The 1-day setting is a grace period to "snooze" the identity-provider login,
  "enforced separately by each client", after which the app locks until the
  person signs in again. Not a certificate lifetime.
- Revocation is checked: a revocation-list store with a 24-hour maximum age
  (e2e-identity/src/validation/mod.rs), and revoked certificates show as Revoked.
  A stale comment on the status says "revocation is not yet implemented".
- **An expired or revoked certificate does not remove anyone.** core-crypto:
  "Revoked and expired credentials are A-OK. They still degrade conversations
  though." (crypto/src/mls_provider/mod.rs). The conversation turns from
  `Verified` to `NotVerified`. This follows RFC 9420 5.3.2: members "SHOULD accept
  signatures from members with expired credentials", and "If a member finds that
  another member's credential has expired, they may issue a Remove."
- Roots: the app adds trust anchors (`add_trust_anchor`) and can remove them
  (`remove_trust_anchor`); several are allowed. The library does not pin one
  root. Where apps get the root from: not in core-crypto, unknown.

## Correction: no decision on D7 is needed

The previous version of this section said no design read meets D7 and put a
question to Grey. A fresh review showed that was wrong:
- The IETF draft's "are not secure" sentence is about undetected forks in a key
  transparency log ("as the transparency log can present forked views to
  different users without detection"), not a verdict on our design.
- D7's two signatures need no threshold cryptography: a phone can check two
  ordinary signatures. "No standard two-signature issuer" is not a reason D7
  cannot be met.
- Short-lived certificates do not remove anyone by themselves (RFC 9420 5.3.2;
  Wire, above). A removal is an MLS Remove, committed by a member or the server.

A split keeps D7 whole, on a standard precedent:
- Enrollers sign each person's phone credential on their own phones; phones
  check the enroller signatures (one or two), so a compromised server cannot
  invent a consultant. RFC 9420 5.3 credentials may carry certificate chains.
- A separate always-on service says only whether a credential is still good,
  signed with a key delegated for that job alone. Precedent: RFC 6960 (OCSP)
  4.2.2.2, "The key that signs a certificate's status information need not be
  the same key that signed the certificate", delegated by a certificate marked
  id-kp-OCSPSigning. A broken status service can then only delay or falsely
  report a removal, never add a person.
- Not yet worked out: how long a status answer is good for (RFC 6960 has
  thisUpdate and nextUpdate), what a phone does when it has none, and how a
  removal reaches chats as an MLS Remove. These go in the design, each with its
  source, before any prototype.

## Design from sources: status answers and removal (withdrawn 2026-12-25)

A fresh review showed the status-service design did not do what it claimed:
- The removal commit travels through the same server, so a server that holds
  back the removal can hold back the commit too. RFC 9750 5.2: "a DS can simply
  refuse to relay messages to and from a given client ... other clients cannot
  generally detect this form of Denial-of-Service."
- Inside one MLS epoch every member holds the keys, so "no messages to or from"
  a removed phone cannot be enforced until the Remove is committed.
- A stolen phone that only listens never triggers a status check; with the
  status service down, the 8-hour bound is gone.
- Phones acted on "removed" from the status service or the server, neither of
  which carried an enroller's signature: a broken server could remove anyone,
  enrollers included, bypassing D7.
- Wrong section numbers: the BR quotes are from 4.9.9, not 4.9.10; the RFC 7633
  "MUST NOT distinguish" sentence is 4.2.3.1. BR applies to public web server
  certificates; its 8 hours is an operations floor, not a safety bound. RFC 7633
  4.3.3 is stricter than quoted: where policy mandates a valid certificate "the
  client MUST refuse the connection". The RFC 9420 "not authorized ... invalid"
  sentence belongs to the new-member paragraph.

## Revised design (proposed 2026-12-25, second revision after fresh review)

What MLS itself says a server can always do: refuse or delay delivery, and show
different members different views, detectable "only by out-of-band comparison"
(RFC 9750 5.2); refusing to relay to and from one client, "other clients
cannot generally detect". No design read prevents that. D7 promises something narrower and
achievable: "a compromised server cannot invent a consultant."

1. **Adds need enroller signatures, checked by phones** (D7). A server cannot
   add anyone. Phones reject every outside Add.
2. **Removals: who may sign** (third revision after fresh review). Each is
   checked by phones. All of these rules are ours unless a source is named; D7
   covers adds and removing an enroller, and RFC 9420 3.2 leaves who may remove to
   the application.
   - **A person's first phone on the list is their main phone, and only it removes
     their other phones**, with no enroller, so a lost second phone goes at once
     (D22). Precedent: Signal, where linked devices are managed only from the
     primary device (ROSTER-SURVEY.md). If the main phone is lost, an enroller
     removes it. A thief holding the main phone can remove the owner's other
     phones, as in Signal; the owner then asks an enroller, and every removal is
     on the visible list.
   - **An enroller removes an ordinary person or phone.** How many signatures is
     Grey's question (below).
   - **Removing an enroller, or any phone of an enroller, needs the higher
     setting** (D7), except the enroller's own main phone removing their other
     phone. Otherwise one enroller could remove the others' phones one by one and
     take over, which D7 exists to stop ("Otherwise one enroller sets it to one and
     adds themselves").
   - **A phone quiet for 30 days.** SPEC.md: it "gets a fresh key from its stock
     on the server, or is removed if none is valid". MLS records no time for a key
     change, so phones cannot check quietness themselves, and checking against
     their own arrival times would make phones disagree and split the chat. So
     phones accept this removal on the server's word, as an outside Remove (RFC
     9420 12.1.8: "an automated service might propose removing a member of a group
     who has been inactive for a long time"). The fresh key is the same phone's own
     signed key package, added back by a member in the same commit. What a broken
     server gains: it can force anyone to be re-added, which is less than it can
     already do by refusing delivery (RFC 9750 5.2). It still cannot add anyone.
   - **No replay.** Each signed removal names the list entry it removes. A key
     signed back in later gets a new entry, so an old removal no longer matches it.

3. **What a removal names, and where its signature travels.** An MLS Remove
   names only a seat number, which differs from chat to chat (RFC 9420: `uint32
   removed`). So the signed removal names the phone's signing key, and travels in
   the message's `authenticated_data` ("It is up to the application to decide
   what authenticated_data to..."). Phones check it there.
4. **Outside proposals.** RFC 9420 12.1.8 lets an outside sender propose "add",
   "remove", "psk", "reinit" and "group_context_extensions". Phones accept only
   Remove, and only as in point 2; the other four are rejected (ours).
5. **One order, chosen by the server.** D4 already makes the internet-facing
   server the one that orders messages. RFC 9750 5.2.1: "The Delivery Service is
   trusted to break ties when two members send a Commit message at the same
   time", and clients "only apply the first valid Commit for an epoch".
6. **A server that withholds a removal from everyone** cannot be caught by
   comparing views, since everyone then agrees. A main phone removing its owner's
   other phone is in the same chats and can see whether the removal was committed,
   and says so if not (ours). An enroller is not in every chat and cannot; that
   case rests on delivery, a limit of MLS (RFC 9750 5.2). A lost phone plus a server withholding its removal is
   outside what MLS can promise; THREAT-MODEL.md A7 ("anything sent after
   revocation") should say so.
7. **A new person waits for an enroller** (the survey's work tools). **A known
   clinician's new phone also waits** for an enroller: that is our choice, from
   D7 and the F01 plan, against the survey's majority, where people approve their
   own new phones.

Still open: a deployment whose only enroller loses their only phone (start a new
list, everyone re-invited, as Keybase re-invites a reset user); and a stolen
key signing onto an old copy of the list (ENROLLER-SCREENS hole 3).

## Removal signatures: answered by research, not by Grey (2026-12-25)

Removing an ordinary clinician or phone takes **one enroller**, whatever the
setting for adding. Every source read lets one authorised administrator remove
access, and puts a second approver only on creating accounts or as an optional
add-on:
- NIST SP 800-53 Rev. 5 AC-2 asks for approvals only "for requests to create
  accounts"; removal is a procedure with no approver count. PS-4: "Disable
  system access within [Assignment: organization-defined time period]".
- NIST AC-3(2) dual authorization is "Not part of any baseline" and does not name
  account removal.
- HIPAA 45 CFR 164.308(a)(3)(ii)(C): "Implement procedures for terminating access
  to electronic protected health information"; no approver count, no deadline.
- One admin removes: Slack ("Owners and admins can deactivate members' accounts"),
  Microsoft Entra (User Administrator), Bitwarden (one confirmation), Keybase
  teams (one admin-signed link).
- Optional second approver: Intune multi admin approval (device wipe, retire,
  delete; not user removal), Google Workspace multi-party approval (settings, not
  suspending or deleting users).
- TigerConnect: not readable (its help centre needs a login).
Read via csf.tools (a mirror of NIST SP 800-53 Rev. 5.2.0), law.cornell.edu, and
each vendor's help pages, 2026-12-25.

The one exception stays: removing an enroller, or an enroller's phone, needs the
higher setting (D7), so one enroller cannot strip the others.
