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

## What this means for each hole (recommendation)

1. **Lost or stolen enroller phone.** An enroller's authority belongs to the
   person, with a key on each of their phones, as Keybase sibkeys. Any of their
   phones can revoke another of theirs at once; earlier signatures stay valid
   (Keybase). Removing the person as an enroller still needs two others (D7). A
   group whose only enroller loses every phone starts a new list; every phone is
   told and must acknowledge before messaging on (Matrix's rule for a changed
   master key; Keybase's reset). So a group should have two enrollers on two
   phones from the start, and the set-up screen says why.
2. **Newcomer far away.** Their phone learns the list's start from the join step
   and checks it against every real member it talks to: each message carries the
   sender's list head, encrypted (Apple's gossip, KT 3.4). A mismatch stops
   messaging and says so. The enroller's call check stays for the newcomer's key.
3. **Held back and forked.** Each entry carries a sequence number and the hash of
   the one before (Keybase). Phones keep the newest they have seen, refuse an older
   or forked list, and keep proof of it (Keybase, KT). The server orders entries; an
   entry built on an old head is refused and signed again on the new one (RFC 9750
   5.2.1). A phone whose list is more than 48 hours old cannot start a new chat
   until it updates (Apple's 48 hours; KT 7.1's bound). Each message's list head
   (point 2) catches a server holding back a removal from some phones.
4. **Where it lives:** the internet-facing Tremulator server (D2, D4, D11).

2 a.m.: wait for an enroller, as Grey leans and D7 says. Every work tool surveyed
makes a newcomer wait for an admin, and Matrix hides messages from unsigned
devices. Only consumer messengers let strangers message unchecked.
