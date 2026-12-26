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
**Status 2026-12-25: points 2 to 7 of this design are withdrawn.** Four rounds
of hand-made removal rules each failed fresh review. The fourth let one enroller,
or a thief with one enroller's phone, remove every other enroller's phones and
take over for good; it also misread Keybase (an admin there removes users, not
other people's devices), overturned Grey's 2026-12-16 30-day rule without saying
so, and gave Grey a one-sided question about new phones. Kept from this section:
point 1 (adds need enroller signatures, checked by phones) and the delivery limit
of RFC 9750 5.2.

Next: copy a published design built for exactly this, threshold-signed keys with
rollback, freeze and compromise recovery, instead of composing rules: The Update
Framework (TUF) specification, used by Sigstore, is the candidate to read first.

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

## The published design to copy: The Update Framework (TUF), read 2026-12-25

Source: TUF specification, https://raw.githubusercontent.com/theupdateframework/specification/master/tuf-spec.md
(fetched with curl, read in full for the sections cited). TUF signs lists of
trusted files; the same machinery fits a list of trusted people and phones.
Mapping it to us is ours and is marked "for us".

What TUF protects against (Goals): "Rollback attacks", "Indefinite freeze
attacks" ("An attacker cannot respond to client requests with the same, outdated
metadata without the client being aware of the problem"), "Mix-and-match
attacks", and "Vulnerability to key compromises" ("An attacker, who is able to
compromise a single key or less than a given threshold of keys, cannot compromise
clients"). It says plainly what it cannot stop: "an attacker positioned to
intercept and modify a client's communication can always perform a denial of
service. Nevertheless, the framework must detect when a client is unable to
update." Same limit as RFC 9750 5.2.

Roles: "All roles can use one or more keys and require a threshold of signatures
of the role's keys in order to trust a given metadata file."
- **Root** "delegates trust to specific keys trusted for all other top-level
  roles". For us: the enrollers' keys and the D7 setting.
- **Changing root**: version N+1 "MUST have been signed by: (1) a THRESHOLD of
  keys specified in the trusted root metadata file (version N), and (2) a
  THRESHOLD of keys specified in the new root metadata file". For us: this is
  D7's "changing the threshold requires the higher threshold, and so does
  removing an enroller", in a tested form. A phone that missed several changes
  walks them one by one ("incrementally downloading all intermediate root
  metadata files").
- **Targets** says which files are trusted, and "can delegate full or partial
  trust to other roles"; "Any delegation can be revoked at any time: the
  delegating role needs only to sign new metadata that no longer contains that
  delegation." For us: the list of people and phones, signed by enrollers. A
  removal is a new signed version without that phone; no separate removal
  message, no replay (each version has a number). Partial delegation ("paths")
  could let a person's own key sign their own phones, as Keybase does, inside
  limits the enrollers set.
- **Timestamp**: "an automated process periodically signs a timestamped statement
  containing the hash of the snapshot file. Even though this timestamp key must
  be kept online, the risk posed to clients by the compromise of this key is
  minimal." Every file has an expiry; "Clients MUST NOT trust an expired file."
  For us: the server holds only the timestamp key. It can delay a removal only
  until the timestamp expires, then phones know they are stale. It cannot add
  anyone.
- **Rollback**: version numbers checked against the last trusted version.

Losing keys, from TUF: "If less than a threshold of Root keys are compromised,
the repository should revoke trust on the compromised keys" by a normal root
rotation; "If a threshold of root keys is compromised, the Root keys should be
updated out-of-band, however, the threshold should be chosen so that this is
extremely unlikely." And on a single key: "it is possible to use the framework
with a single key ... This is considered to be insecure".
For us, derived:
- A stolen enroller phone is one root key; the others rotate it out with a new
  root version, provided enough keys remain to meet the threshold. So the number
  of enroller keys must exceed the threshold: with two signatures set, three or
  more enroller keys (enrollers, or an enroller's several phones). With two keys
  and two signatures, one lost phone freezes the list, the dead end the last
  revision hit.
- With one signature set (D7 allows it), one stolen enroller phone can sign a new
  root on its own: TUF calls a single key "insecure". That is the cost of setting
  one, and the set-up screen should say so.

What TUF leaves to us: expiry lengths (its examples use a fixed far date, not a
recommendation), and where root keys live (it says offline; ours are enroller
phones, which are online).

Next: rewrite the design on TUF's roles, then a fresh review, then the screens.

## No outside security review (Grey, 2026-12-25)

Grey: "nope. we dont' have money for that." Checks stay with fresh reviewers
and published designs. Settled.

## Design on TUF (proposed 2026-12-25)

Everything a phone trusts about people comes from signed, numbered, expiring
files, checked the way TUF's client workflow checks them. Where this departs
from TUF or adds to it, it says "ours".

1. **Root file: the enrollers.** Lists each enroller's phone keys and the D7
   setting t (one or two). A new version must carry t signatures from the old
   version's keys and t from the new version's (TUF "Update the root role", step
   4). Adding or removing an enroller, or changing t, is a new root version. A
   phone's first root comes from an enroller's QR in person (ENROLLER-SCREENS);
   TUF: "The client-side of the framework MUST ship with trusted root keys".
   - With t = 2 the root must list at least three enroller keys, so one lost
     phone can always be rotated out (derived from TUF's rotation rule). The
     set-up screen refuses fewer.
   - With t = 1, TUF calls a single key "insecure"; the set-up screen says what
     one stolen enroller phone can do. D7 allows it; Grey's call, already made.
2. **People file: people and their phones.** Signed by t enroller keys (the
   root names the keys and threshold, as TUF's root does for targets). Adding a
   person or phone, or removing one, is a new version. A removal is a version
   without the entry; old versions cannot come back (version numbers, TUF
   "rollback").
3. **Fast removals file (ours).** Research found one administrator may remove
   (NIST AC-2 approval is for creating accounts; Slack, Entra, Bitwarden,
   Keybase). TUF has one threshold per file, so fast removals go in their own
   file: signed by any one enroller, or by any of the person's own phones for
   that person's phones only (MIMI room policy's "canRemoveOwnClient";
   SPEC.md "marked lost by its owner from another device"). A phone is trusted
   only if it is in the people file and not in the removals file. The next people
   file drops it for good. Entries here can only take trust away.
4. **Timestamp file: freshness, on the server.** The server holds only a
   timestamp key (TUF: "the risk posed to clients by the compromise of this key
   is minimal"), signing the current versions of the other files. It expires in
   one day (PEP 458, PyPI's TUF: timestamp and snapshot "SHOULD each expire in
   one day"); root and people files in one year (PEP 458: "one year, because
   these metadata files are expected to change very rarely"), re-signed by
   enrollers before then.
5. **What phones do.** Fetch root versions in order, then timestamp, then the
   other files, checking signatures, thresholds, versions and expiry (TUF
   "Detailed client workflow"). With a current timestamp: trust exactly what the
   files say. With an expired one (server down or withholding): keep the last
   good files, show "list not checked since {time}" on every person, keep
   messaging (TUF: the framework "must detect when a client is unable to update",
   not stop it). A broken server can delay a removal by at most a day before
   every phone shows that.
6. **Into chats.** When the files drop a phone, any member's phone commits an MLS
   Remove (RFC 9420 3.2); the server orders commits (D4, RFC 9750 5.2.1). Phones
   reject outside proposals other than Remove, and accept an outside Remove only
   for a phone the files no longer trust (ours).
7. **Quiet for 30 days** (SPEC.md, Grey 2026-12-16): the server flags it to
   enrollers, who remove it through the fast removals file. The server cannot
   remove it alone.
8. **New phone of a known person:** an enroller signs it into the people file,
   as the approved F01 plan says. Unchanged.

Limits, stated: TUF and MLS both say a server can always refuse delivery (TUF
Goals note; RFC 9750 5.2). A threshold of stolen enroller keys is unrecoverable
in-band (TUF: "safely recovering from it is nearly impossible").

## Design on TUF: fresh review and revision 2 (2026-12-25)

Review findings, all accepted:
- **A broken server can hold back a removal until the people file expires, not
  one day.** Dropping TUF's separate roles left the online timestamp key free to
  keep pointing at an old people file. PEP 458 Table 4: with timestamp and
  snapshot keys compromised, a freeze is "limited by earliest root, targets, or
  bins metadata expiry time". With one-year files, that was a year. (The reply to
  Grey that said "a day at most" was wrong.)
- Fast removals let one enroller strip other enrollers' phones (D7) and remove
  every phone with no undo.
- The threshold counted keys, so one enroller with two phones met t = 2 alone.
- Point 7 rewrote Grey's 30-day rule (SPEC.md line 164) without saying so.
- No snapshot: the people and removals files could be mixed.
- Expired root or people files, phone clocks, a far-away newcomer, two enrollers
  signing at once: not covered.
- Misreadings: MIMI's canRemoveOwnClient is a client removing itself; PEP 458's
  one-year reason ("expected to change very rarely") does not fit a people file;
  TUF's "insecure" is about a single key in the whole system.
- Not checked: whether PyPI runs TUF today (PEP 458 is "Accepted").

Revision 2:
1. **Threshold counts enrollers, not keys** (D7: "one or two people";
   ENROLLER-SCREENS: "the two must be different enrollers"). Ours on top of TUF,
   which counts unique key IDs. Each enroller may hold several phone keys; at
   t = 2 the root lists at least three enrollers.
2. **Short expiry without extra work: enroller phones re-sign automatically.**
   Root and people files expire after 2 days; any t enroller phones that are
   online re-sign the current versions daily in the background, with no tap.
   That makes the freeze bound 2 days. The number is ours: PEP 458 uses one day
   for files signed by online keys; our signers are enroller phones, often but not
   always online, so one day of slack. If no t enroller phones come online for 2
   days, every phone shows "list not checked since {time}" and keeps messaging
   (TUF: detect, not stop). A forgotten re-sign then cannot freeze anything.
3. **Snapshot restored.** The server's online key signs a snapshot naming the
   current versions of the people and removals files, and the timestamp names the
   snapshot, as in TUF. Mix-and-match then fails the version checks.
4. **Fast removals, narrowed.** One enroller may fast-remove an ordinary person
   or phone (NIST AC-2; Slack, Entra, Bitwarden, Keybase). Not an enroller's
   phone: that is a root change at threshold t (D7), and at t = 2 with three
   enrollers the other two do it at once. A phone may remove itself (MIMI
   canRemoveOwnClient). A person's other phone may remove it (SPEC.md "marked lost
   by its owner from another device"; ours; a thief can do the same, and the owner
   then needs an enroller). Undo: the next t-signed people file may list the
   phone again with a note; entries never vanish otherwise.
5. **30-day rule as Grey set it** (SPEC.md: "gets a fresh key from its stock on
   the server, or is removed if none is valid"). A member re-adds the phone from
   its own signed key package. If the server says none is valid, the phone is
   removed from chats; because it is still on the people file, it can rejoin by
   itself when it comes back (RFC 9420 external commit), so a server lying about
   the stock cannot shut a listed phone out for good.
6. **Two enrollers signing at once:** the server orders (D4); the second signer's
   version is refused and rebuilt on top of the first, as RFC 9750 5.2.1 does for
   commits.
7. **Clocks:** expiry is checked on the phone's clock. Scarab already warns when a
   phone's clock is off (fhirant #207); a phone with a warning shows "list not
   checked" instead of trusting freshness.
8. **Still open, stated:** a newcomer who never meets an enroller in person (the
   IETF key transparency draft: without a third party or peer contact, forks go
   undetected); a threshold of stolen enroller keys (TUF: "safely recovering from
   it is nearly impossible"); a server refusing delivery (TUF Goals note; RFC
   9750 5.2).

## Design on TUF: revision 3, by taking things out (2026-12-25)

Revision 2's review (accepted in full): automatic re-signing let a server feed an
enroller phone an old list and have it re-signed, so a removed person came back
for good; the removals file had no expiry; an expired root would stop removals
from applying; at t = 1 one enroller could remove another; three enrollers fell
to two on first use; the self-rejoin let any listed phone join any chat and let a
copied key back in (RFC 9420 12.4.3.2, 16); the phone clock warning does not
exist (fhirant #207 warns on the main server only); the removals file could be
shrunk by any phone. The review also corrected the earlier one: MIMI roles
belong to users, so canRemoveOwnClient does support a person's other phone
removing it.

Root cause, from every round: each fix tried to bound how long a broken server
can delay a removal. That cannot be bounded. The removal has to reach chats as
an MLS commit through that same server, and "a DS can simply refuse to relay
messages" (RFC 9750 5.2); TUF says the same ("an attacker positioned to intercept
and modify a client's communication can always perform a denial of service").
A tighter list expiry buys nothing against a server that can withhold the commit.
What can be guaranteed is D7's promise: the server cannot add anyone, and cannot
bring back anyone removed.

So revision 3 removes the additions and copies TUF as written:
1. **Root file (enrollers), people file, removals file, snapshot, timestamp**, as
   TUF roles. Expiry as PEP 458: timestamp and snapshot one day, root and people
   one year, re-signed by enrollers by hand before then (the app reminds them a
   month ahead). No automatic re-signing.
2. **Signing rules phones check:** a threshold counts distinct enrollers (ours,
   from D7 and ENROLLER-SCREENS); an enroller phone never signs a version lower
   than the highest it has seen, and co-signs only the exact bytes it shows its
   enroller (ours, closing the replay and unseen-content attacks).
3. **Enrollers:** at least three. Removing an enroller needs two signatures from
   enrollers other than the one removed, whatever t is (D7: "the higher
   threshold"; ENROLLER-SCREENS line 56). After a removal leaves two, the app asks
   for a replacement before another enroller can be removed.
4. **Removals file:** signed by one enroller (ordinary people and phones only) or
   by one of the person's own phones for their phones (MIMI canRemoveOwnClient,
   read correctly). Append-only: each version must contain every earlier entry,
   and phones refuse one that does not (ours). An undo is a later t-signed people
   file that re-lists the key as a new entry; a removal names the entry it
   removes, so it does not touch the new one.
5. **30-day rule exactly as SPEC.md says**: a fresh key from the phone's stock, or
   removed from chats if none is valid. The phone stays on the people file, so a
   member adds it back when it has fresh keys. No self-rejoin, no external
   commits.
6. **Limits, stated:** a broken server can delay any removal, or keep a phone out,
   for as long as it controls delivery (RFC 9750 5.2; TUF Goals note). A newcomer
   who never meets an enroller in person, and a threshold of stolen enroller
   keys, stay open (IETF key transparency draft 3.4; TUF Root role).

## Revision 3 review, and where this stands (2026-12-25)

Revision 3's review found five serious holes, among them:
- A phone that knows of a removal can refuse to send to a chat still holding the
  removed phone (RFC 9750 8; ENROLLER-SCREENS "revocation stops others encrypting
  to them"), so list freshness does matter. This contradicts the argument revision
  3 rested on, and an earlier review that said the opposite.
- "Never sign below the highest version seen" does not stop a second enroller,
  kept from version N, signing a different version N that still lists a removed
  person.
- A server can stop serving newer roots to a newcomer, who then trusts a removed
  enroller for up to the root's expiry.
- At t = 1 a stolen enroller phone adds two dummy enrollers and then removes the
  real ones. The three-enroller minimum falls back to the two-enroller dead end.
- PEP 458's one year is for rarely changing files; frequently changing content
  sits in a one-day file signed by an online key.

Nine rounds of fresh review, each finding holes in the last fix, two reviews
contradicting each other on the central point. Not converging by this method.
The holes cluster where D7's flexibility meets an untrusted server: one-signature
groups, a changing set of enrollers, and newcomers who never meet an enroller.

## Asked the TUF maintainers (2026-12-26)

Grey approved ("Yes, do it"). Posted as Dokotela:
https://github.com/theupdateframework/specification/issues/336 . It asks four
questions: freshness of removals (the bins/bin-n pattern), threshold 1 and root
key changes, two enrollers writing at once, and a newcomer held at an old root.
Their open question issues from 2020-2022 (#139-#200) are still open, so a reply
may be slow or may not come. The design waits on it; nothing is built on it.
