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

## Design from sources: status answers and removal (proposed 2026-12-25)

Sources read verbatim this time: CA/Browser Forum Baseline Requirements (BR.md,
cabforum/servercert main) section 4.9.10; RFC 6960 4.2.2.1-4.2.2.2; RFC 6066
section 8; RFC 7633 4.2-4.3; RFC 9420 3.2 and 12.1.8.

### 1. How long a status answer lasts

- BR 4.9.10: "OCSP responses for Subscriber Certificates MUST have a validity
  interval greater than or equal to eight hours and less than or equal to ten
  days." For intervals under sixteen hours, a new answer comes "prior to one-half
  of the validity period before the `nextUpdate`".
- Proposal: **8 hours, renewed after 4** (the band's short end, and its rule for
  short answers). A removal held back by the server then ends within 8 hours.
  Cost: each phone asks every 4 hours, small for a group of clinicians
  (unmeasured). A phone offline longer simply asks again when it reconnects;
  Tremulator needs the internet anyway (D11).

### 2. Who carries the answer

- Each phone fetches its own answer and attaches it to what it sends: its key
  package, and its messages from time to time. Precedent: RFC 6066 section 8,
  where the certificate holder sends its status "in the TLS handshake, saving
  roundtrips". A phone that gets none from a sender asks the status service
  itself (RFC 7633: validity may be "established through other means (for
  example, by successfully obtaining the OCSP data from another source)").

### 3. What a phone does with no answer, or a "removed" answer

- RFC 7633 4.2.3.1: a client "SHOULD reject" a missing required status, but "MAY
  accept ... if the validity ... can be established through other means", and
  4.2: a client accepting anyway "MUST NOT distinguish that connection as
  secure". Wire: an expired or revoked credential is "A-OK" but the conversation
  turns `NotVerified`.
- Proposal: **"removed": no messages to or from that phone, and its removal is
  committed** (below). **No answer** (status service unreachable): messages still
  go, and that person shows "not checked since {time}" in the chat, never the
  verified mark. A 2 a.m. consult is never blocked by an unreachable status
  service; it is blocked only by a known removal.

### 4. How a removal reaches every chat

- RFC 9420 12.1.8: an outside party may propose a removal, "an automated service
  might propose removing a member", if it is "pre-provisioned" in the group's
  `external_senders` extension; "External proposals that are not authorized are
  considered invalid." Wire's server holds a key that "is used by the server to
  sign External Remove Proposals" (Wire MLS docs).
- RFC 9420 3.2: "Any member of the group can send a Remove proposal followed by
  a Commit message."
- Proposal: an enroller signs the removal; the status service answers "removed"
  from then on; the server, listed as an external sender, sends a Remove
  proposal to every chat the phone is in; the first member online commits it.
  Any member's phone that sees "removed" commits the removal itself, so a server
  that holds back its proposal does not stop it. Phones accept only Remove from
  the external sender, never Add (adds come only with enroller signatures).
