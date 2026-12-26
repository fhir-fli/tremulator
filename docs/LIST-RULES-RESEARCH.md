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
- RFC 9420 3.2: "members that don't update SHOULD eventually be removed from the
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

## Wire's certificate route, read from its source and server docs (2026-12-25)

Sources: wireapp/core-crypto at a15c793 (2026-12-23), cloned and read;
wireapp/wire-server `docs/src/understand/team-feature-settings.md` and
`docs/src/developer/reference/config-options.md` (read via the GitHub API).

- Each device gets an X.509 certificate from an ACME server (RFC 8555) that the
  organisation runs; Wire's test setup uses step-ca. Server docs: "The client
  enrolls using the Automatic Certificate Management Environment (ACME) protocol".
- Two proofs before a certificate is issued: `wire-dpop-01` (the Wire server
  vouches for the device) and `wire-oidc-01` (the person signs in to the
  organisation's identity provider). e2e-identity/README.md.
- Renewal: "After the grace period has expired, the client will not allow the
  user to use the application until they have logged to refresh the
  certificate. The default value is 1 day (86400s)." (`verificationExpiration`).
- Certificate lifetime: not stated in the docs read; the test walkthrough's
  `notAfter` is 10 years ahead, a test value. Unknown.
- Revocation: certificate revocation lists through a "CRL proxy" (`crlProxy`).
  But core-crypto's device status says "Note: revocation is not yet implemented."
  (crypto-ffi/src/identity/wire.rs).
- What others see: a conversation is `Verified` ("All clients have a valid E2EI
  certificate"), `NotVerified` ("Some clients are either still Basic or their
  certificate is expired") or `NotEnabled` (conversation_state.rs). A device is
  Valid, Expired or Revoked.
- Trust anchor: the app adds the organisation's root with `add_trust_anchor`
  ("A trust anchor can only be added once", pki_env/mod.rs). Where the app gets
  that root from is not in core-crypto. Unknown.
- One issuer, no two-signature rule: nothing in what was read resembles D7's
  "one or two signatures".

What maps to us: the enroller's in-person check takes the place of Wire's
identity-provider sign-in; the group's issuer would be run by the enrollers, not
by the server. What does not map: D7's two signatures (no standard two-signature
issuer: FROST is Informational, NIST's call is open), and Wire's own
revocation, which is not built.

## The question this leaves (for Grey, resting on D7, 2026-09-21)

D7 says: "Phones trust the signature, not the server, so a compromised server
cannot invent a consultant." Read as "no always-on party is trusted at all",
no design read meets it and still handles removal and stale lists:
- The IETF draft: without "a trusted third party, anonymous communication, or
  peer-to-peer communication", such systems "are not secure" (3.4).
- Short-lived certificates (RFC 9608) need an issuer that is always on, to renew
  them; enrollers' phones are not always on.
- Wire splits the trust: a certificate needs both its server's proof
  (`wire-dpop-01`) and the person's identity-provider sign-in (`wire-oidc-01`),
  and the issuer (step-ca) is a separate service. Breaking the messaging server
  alone does not issue a certificate.

The nearest standard-backed reading of D7: an always-on issuer on the group's
internet-facing server, separate from fhirant, that issues short-lived
certificates only to a phone an enroller has signed for (the enroller's check
standing where Wire has the identity-provider sign-in). Phones pin that issuer
at join. A removed or lost phone is simply not renewed. What it costs: whoever
breaks the issuer itself can issue certificates, as with any certificate
authority (RFC 9750 4: AS compromise lets an adversary "impersonate group
members"). Two signatures would be checked by the issuer, not by phones.
