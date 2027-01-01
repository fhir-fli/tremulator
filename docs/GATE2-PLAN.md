# Gate 2 plan: the first working version

Written 2026-10-06. This is the first version of the real app, kept (D16).
Every term of art gets a plain sentence the first time it appears.

## What we are building

One Flutter app and three Dart packages, all in this repo:

| Folder | What it does | Touches |
|---|---|---|
| `packages/tremulator_keys` | Holds each phone's keys and does all encryption and decryption. **The only folder that imports `openmls`.** If that library has to go, this folder is rewritten and nothing else changes. | `openmls` 3.2.1 (MIT) |
| `packages/tremulator_mailbox` | Talks to the group's fhirant server: registers the phone, posts and collects encrypted messages, holds the kept-open connection that tells the phone something arrived. | `fhir_r4`, `fhir_r4_at_rest` |
| `packages/tremulator_calls` | Sets up a voice or video call between two phones. | `flutter_webrtc` 1.6.2 (MIT) |
| `app/` | The phone app. In Gate 2: sign in to a server, pick a colleague, send text, start a call. No enrollment, no purge, no backups, no polish. | the three above |

### Keys (`tremulator_keys`)

`openmls` is a Dart wrapper around OpenMLS, a Rust library that implements
MLS. MLS (RFC 9420) is the published standard for agreeing encryption keys
among the members of a conversation, so that a server carrying the messages
cannot read them. Read from the package's README (pub.dev, version 3.2.1,
published 2026-09-29; repository djx-y-z/openmls_dart, 9 stars, one human
contributor, last push 2026-10-05):

- all key state lives in a Rust-owned SQLCipher database opened with a 32-byte
  key the app keeps in the phone's secure storage;
- a phone makes "key packages" (`createKeyPackageWithOptions`): a signed public
  bundle another phone uses to add it to a conversation without it being online;
- a conversation is created with `createGroup`, a colleague is added with
  `addMembers`, which returns a commit (the change) and a welcome (what the
  new member needs to join, `joinGroupFromWelcome`);
- text is encrypted with `createMessage` and decrypted with `processMessage`.

We use only the three standard cipher suites and pass an explicit list, because
the library otherwise advertises ten experimental post-quantum suites
(README, "What your peers see").

Ordering rule, from RFC 9750 (MLS architecture) section 5.2: the group must
agree on a single commit that ends each epoch. So the server that carries a
conversation keeps its changes in one order, and a phone that sends a change
for an epoch already closed has it rejected by the library and starts again
from the newer state. That is the whole of what "ordering" means in D4.

### Mailbox (`tremulator_mailbox`)

Everything on the server is an ordinary FHIR resource, so fhirant needs no new
code paths, and its existing login, scopes, audit and search apply:

- each phone is a `Device`; its public signing key rides on the Device;
- every encrypted blob is a `Communication` with `sender` and `recipient`
  pointing at Devices (both allowed by the R4B definition, read from
  `StructureDefinition-Communication.json`), `payload.contentAttachment` of
  type `message/mls` (the media type RFC 9420 section 17.10 registers) holding
  the bytes, and a `category` saying what it is: key package, welcome, commit,
  message, call setup;
- a phone collects with `Communication?recipient=Device/<me>&status=in-progress
  &_sort=_lastUpdated` and deletes each one after it is safely stored, so the
  server keeps nothing once collected (D8);
- key packages are Communications with a sender and no recipient; the phone
  adding a colleague takes one and deletes it, so each is used once;
- the kept-open connection (D13, Android default) is fhirant's existing
  Subscription websocket: the phone creates a `Subscription` on
  `Communication?recipient=Device/<me>` and gets `ping` when anything matching
  is written (fhirant `websocket_subscriptions.dart`, R4 subscription.html).

Who modelled it this way before: HL7 Austria's messaging guide carries
directed messages as a Communication with a base64 attachment
(`at-messaging-communication-attachment`). Nobody has put MLS on FHIR that I
could find: searched the web for FHIR with "Messaging Layer Security" (0
relevant results) and for FHIR Communication encrypted delivery guides (the
Austrian and Ontario eReferral guides, neither encrypted end to end).

### Calls (`tremulator_calls`)

WebRTC is the standard the browser and phone call stacks use. The two phones
exchange a description of how to connect ("offer" and "answer"). We send that
description as an ordinary encrypted message through the mailbox, so the
server never sees it. The description carries the fingerprint of the
certificate each phone will present when the media connection starts, and
WebRTC itself refuses a connection whose certificate does not match (RFC 8122
section 6.2: "MUST terminate the media connection with a bad_certificate
error"). That is what "fingerprints carried over MLS" meant.

When the phones cannot reach each other directly, a relay server (coturn, in
the lab on the laptop) sits between them and sees only encrypted media.

## What gets measured, against the WhatsApp numbers in GATE1.md

Per network profile P1–P5, same phone and hotspot setup as Gate 1:

| Measure | Target |
|---|---|
| texts delivered, and median time | WhatsApp: 10/10 everywhere with internet, P1 median 5.3 s |
| call connect time | from the capture, as in Gate 1 |
| calls that stay phone-to-phone vs through the relay | count per profile |
| one-way voice delay | clap test, 10 s silence each side around each clap |
| frozen video seconds per minute | ffmpeg freezedetect, Android side |
| texts over a 24-hour replay of the dropping network (P4) | delivery rate and median time |
| battery over 24 hours with the kept-open connection, idle and in use, vs app closed | D13 |
| ~~messages that fail to send when the ordering server is on the ground vs behind the dropping link~~ | closed 2026-12-12: D11 amendment, one internet-facing server |

The "cloud" server for the D4 test is a second fhirant on the far side of the
shaped link in the Docker lab. No money.

## Order of work, each step with its proof

1. **Keys package, laptop only.** Tests: two parties make a conversation,
   exchange ten messages, add a third, remove one, and the removed one reads
   nothing after; a commit sent for a closed epoch is rejected and recovered.
2. **Mailbox package against a local fhirant.** Two command-line clients in the
   Docker lab exchange text across P1–P5. Proof: the delivery numbers, plus the
   Gate 1 canary scan over the fhirant database dump and the packet capture
   showing no readable text. This gives text numbers before any phone.
3. **App on the OnePlus and a second Android** (Grey's partner's phone if it is
   Android; otherwise the Linux desktop build as the second client, D10). Text
   on the shaped hotspot, as in Gate 1.
4. **Calls** with coturn in the lab. Connect time, direct vs relay, voice
   delay, video freeze per profile.
5. **24-hour runs**: P4 text replay, and battery on the OnePlus.
6. **D4 experiment.** *(Closed 2026-12-12, no experiment: D11's 2026-12-08 amendment leaves one Tremulator server, internet-facing, which orders messages. There is no ground Tremulator server to compare it with.)*
7. **iPhone**, when a TestFlight build exists. iPhone-side freeze and the
   "ring a closed app" check.

Exit, from SUCCESS.md: the numbers above beside the WhatsApp table, and either
"openmls does what we need" or a written reason it does not.

## Unknown until tried

- whether fhirant lets a phone signed in as a clinician create a Subscription
  and bind its websocket, or needs a scope change (a work item, not a blocker). *(Answered 2027-01-01:
  refused, and its Device too. REQUEST-FHIRANT-CLINICIAN-PHONES.md)*;
- whether Grey's partner's phone is Android;
- how a Device carries the public key: an identifier or an extension; decided
  at step 2 from the R4B Device definition.

Every step writes its results to `lab/gate2/results/` on every iteration.
Network lab runs wait for Grey's go each time (GATE1.md).

## Step 1 result, 2026-10-06: keys package built, 9 tests green

`packages/tremulator_keys`, pure Dart, `openmls` 3.2.1. `dart test` downloads
the prebuilt native library on first run (Linux x64 worked first time) and
passes 9 of 9: ten messages each way; a third phone added mid-conversation
reads only what follows; a removed phone reads nothing after and cannot send;
a stranger reads nothing; a key package is single use; state survives close
and reopen with the same key and the wrong key opens nothing; blobs can be
routed by conversation id, epoch and kind without decrypting.

**Finding that changed the design.** The wrapper applies every change to the
phone's own state before returning (`rust/src/api/engine.rs`: `add_members`,
`remove_members`, `self_update`, `flexible_commit` each call
`merge_pending_commit`). So a phone cannot hold a change until the server
accepts it. When two phones change the same epoch, the server keeps the first
and the other phone is out of step. Recovery is the RFC's own: the phone
destroys its stale state and rejoins by external commit from the snapshot
(GroupInfo plus key tree) the winner publishes beside every commit (RFC 9420
section 12.4.3.2). Tested: both phones rotate keys at once, the loser's commit
is refused, it rejoins, the old leaf is gone, messages flow both ways. Cost:
every commit also carries a snapshot to the server. Possible upstream ask,
not filed: a "do not merge yet" option on the wrapper's commit calls.
*Superseded 2026-12-13:* openmls_dart 3.3.0 has that option
(`FlexibleCommitOptions.keepPending`), and every change is now held until
the server takes it; see `docs/DECISIONS.md` D9.

A welcome cannot be classified from its header (the library parses protocol
messages only), so the mailbox labels welcomes by Communication category.
The wrong-key test prints one `sqlcipher ... hmac check failed` line on
stderr; that is the library refusing the key, as intended.

## Step 2, first half, 2026-10-06: mailbox package built, 6 tests green

`packages/tremulator_mailbox`, pure Dart over `fhir_r4` + `fhir_r4_at_rest`
+ `http` + `web_socket_channel`. Its tests start a real fhirant in the same
process (path dependency on `fhirant_server`, in-memory database, free port)
and pass 6 of 6: a phone registers once and is found by name with its key;
key packages are taken one at a time until the stock is empty; a message is
collected once and the server then holds nothing; **the server keeps the
first commit for an epoch and refuses the second**; the wake-up websocket
pings when something is addressed to the phone; with authentication on, a
signed-in phone works and a stranger is refused.

How ordering works on the server, as built: a commit is one Communication
addressed to every member, with `identifier` = commit system | `<conversation
hex>:<epoch it produces>`, sent with `If-None-Exist` on that identifier. The
first phone's create answers 201; a second phone's answers 200 with the first
one's resource, and the package reports "rejected". The test also posts the
same identifier without the header and gets 201, so the header is what
refuses. A phone catches up by asking for the commit after its own epoch
(`commitAfter`) until none exists; the last one carries the GroupInfo and key
tree it would rejoin from. Commits are not deleted by recipients (the purge
sweep's job); messages and welcomes are, after collection (D8).

What fhirant needed changing: nothing. Open: the websocket route in secure
mode takes no token yet (tests ran it with authentication off); and fhirant
prints its log to stdout.

## Step 2, second half, 2026-10-06: the client, 3 end-to-end tests green

`packages/tremulator_client` joins the two packages: `Client.start` registers
and publishes five key packages; `open(peer)` takes a key package, adds the
peer, sends the welcome and offers the commit; `send`; `collect` (welcomes
join, messages decrypt, each acknowledged, then every conversation walks
forward through newer commits); `listen` collects on each wake-up ping;
`refreshKeys`. `bin/tremulator_client.dart` is the lab's phone with no
screen: it logs one JSON line per event, flushed, with the sender's clock in
each message so the receiver's line carries the one-way time.

Tests, against a real fhirant in the same process: two phones exchange ten
messages each way and the server then holds nothing collectable; a wake-up
ping makes the listener collect on its own; **a phone whose commit lost the
race rejoins and talks again**, end to end through the server.

Two more findings while building it:
- A phone can be out of step without knowing: it applied its own commit
  locally and never learned the server refused it (a crash between the two).
  So every commit now also publishes the epoch's **confirmation tag** (RFC
  9420 section 6.1: "confirms that the members of the group have arrived at
  the same state"), and on every collect a phone compares its own tag with
  the server's commit for its epoch. A mismatch means rejoin.
  (2026-11-02: the tag and the key tree are no longer separate payloads.
  Both are inside the GroupInfo beside each commit, under the committer's
  signature: RFC 9420 section 12.4.3 `confirmation_tag`, and the
  ratchet_tree extension, 12.4.3.3, which openmls writes. fhirant since #92
  refuses `application/octet-stream`, and every payload is now an
  MLSMessage under `message/mls`, key packages included; fhirant #105.)
- The rejoin walk first read the commit's header epoch as "the epoch it
  produces" and looped on the same commit until fhirant's rate limit (600
  requests a minute) answered 429. Fixed by counting epochs; the 429 was the
  instrument catching it.

## Step 2, lab ready, 2026-10-06: dry run on the laptop 10/10, store clean

`lab/gate2/run.py` is the Docker run (one fhirant, two clients, P1–P5 and
P0, the Gate 1 shaping and duty loop, a packet capture, the server's own dump
of every stored blob, and the canary scan over dump, store file and capture).
`lab/gate2/dry_run.sh` is the same pipeline on the laptop with no Docker and
no shaping. Its result, `results/dry-2026-10-06`:

| sent | received | one-way median | one-way max | store after the run | canary scan |
|---|---|---|---|---|---|
| 10 | 10 | 126 ms | 696 ms | 1 commit, 9 key packages, 0 messages, 0 welcomes | clean (exit 0); positive control with a planted canary: 2 hits, exit 1 |

The one-way time on the laptop is the wake-up round trip (ping, then
collect, then decrypt), not the network. The 696 ms maximum is the first
message, which also carried the welcome and the join.

Not run: the Docker profiles. A run creates two Docker networks; it waits for
Grey's go (GATE1.md).

## Step 2 measured, 2026-10-07: text across the six profiles (run5)

One fhirant and two clients in the Docker lab, twenty messages at one a
second, the fixed client. Raw files in `lab/gate2/results/run5/`; the table
is `python3 lab/gate2/table.py run5`.

| Profile | tremulator texts | one-way median | one-way max | failed sends | store readable? | WhatsApp (Gate 1) |
|---|---|---|---|---|---|---|
| P1 rural 2G | 20/20 | 13.6 s | 25.6 s | 0 | no (scan clean) | 10/10, median 5.3 s |
| P2 congested 3G | 20/20 | 2.8 s | 3.5 s | 0 | no | 10/10 |
| P3 satellite | 20/20 | 10.3 s | 15.3 s | 0 | no | 10/10, median 5.7 s, max 8.3 s |
| P4 dropping link | 20/20 | 4.2 s | 67.2 s | 1 retried | no | 10/10, 53–75 s into an outage |
| P5 local, no internet | 20/20 | 0.1 s | 0.2 s | 0 | no | 0 delivered |
| P0 dead link | 0/0 | — | — | — | no | 0 delivered |

Read with care:
- **P1 and P3 are backlogs, not per-message times.** The first message on
  P1 took 6.8 s one way (run3); each later one waited longer because a send
  takes 2.5–5 s on a 50 kbit/s link and the sender offers one a second. The
  server saw about four requests per message. WhatsApp was measured one text
  at a time at human pace. run6 (one message every 10 s) measures that.
- **P4's 67 s** is a message sent into the 60 s outage: it arrived when the
  link came back. WhatsApp's 53–75 s is the same shape.
- **P5** works because the server is on the local network (D11); WhatsApp
  needs Meta's servers and delivered nothing.
- "Store readable?" is the canary scan over the server's own dump of every
  stored blob, the store file and the packet capture: zero hits on every
  profile, with the scanner's positive control passing.

Defects the lab found, all fixed and each with the run that found it
(`lab/gate2/results/INVALID-RUNS.md` has runs 1–3):
1. client image: native library not found, then GLIBC 2.38 on bookworm (run1);
2. scanner handed its own canary list (run1);
3. Bob's wait exited early, summary cut 13 s short (run2);
4. the server stop missed, P1's server lived into P2 (run3);
5. a wake-up ping landing mid-collect was dropped: two P2 messages waited
   74 s for the final sweep (run4) — client fix with a test that fails
   without it;
6. a request timeout escaped as a bare exception through the wake-up handler
   and killed Bob on P4 (run4);
7. the client's async log sink threw when a line landed mid-flush and killed
   Alice on P4 (run4).

Design finding for the next change, after run6: about four server requests
per message (find the peer's Device, create; then on the receiver a search,
a commit check and a delete). Cache the peer lookup and check commits once
per collect, then re-measure P1.

## Text at human pace, 2026-10-07 (run6: ten messages, one every 10 s)

This is the pace Gate 1 measured WhatsApp at: one text, wait, the next.

| Profile | tremulator texts | one-way median | one-way max | WhatsApp (Gate 1) |
|---|---|---|---|---|
| P1 rural 2G | 10/10 | 4.9 s | 6.2 s | 10/10, median 5.3 s |
| P2 congested 3G | 10/10 | 1.5 s | 2.4 s | 10/10 |
| P3 satellite | 10/10 | 3.7 s | 5.4 s | 10/10, median 5.7 s, max 8.3 s |
| P4 dropping link | 10/10 (run7) | 3.1 s | 73.0 s | 10/10, 53–75 s into an outage |
| P5 local, no internet | 10/10 | 0.13 s | 0.16 s | 0 delivered |
| P0 dead link | 0/0 | — | — | 0 delivered |

Run6's P4 is instrument-limited: all ten were sent (each outage cost one
60 s timeout, then the retry went through) but Bob's fixed listening window
ended 93 s before Alice finished, and four messages sat uncollected on the
server. Bob now listens until the script's stop sign (`f1883e6`); run7 is
P4 alone with that fix.

So at the pace WhatsApp was measured, the first version delivers every text
on every profile with a route to the server, and the one-way times sit at or
under WhatsApp's. Caveats: our clock is one laptop, so one-way times are
exact; Gate 1's WhatsApp times were read off a screen poll with 2.5 s
resolution. Our server is on the local network in the lab; WhatsApp's is on
the internet behind the same shaped link in Gate 1, which is a fair match
for P1–P4 and the whole point of P5.

Run7 (P4 alone, same pace, Bob on the stop sign): 10/10, median 3.1 s, the
worst 73.0 s for a message sent into the 60 s outage: one 60 s request
timeout, then the retry went through. Three sends needed a retry; one
collect failed during an outage and the next wake-up recovered it. Both
clients ran to the end. The scan was clean.

**Step 2 text result, closed 2026-10-07 00:34:** at WhatsApp's pace the
first version delivers 10/10 on every profile with a route to the server,
one-way medians 4.9 / 1.5 / 3.7 / 3.1 / 0.13 s on P1–P5, worst-case 73 s on
the dropping link, 0 on the dead link, and nothing readable on the server or
the wire. Remaining for Gate 2: calls (step 4), the 24-hour runs, battery,
and D4 (steps 5–6), and the iPhone (step 7).

## Fewer requests per message, 2026-10-07 (run8, `c189195`)

Change: the client caches each peer's server id, and the receiver checks for
commits only when a message is from a newer epoch. Sending is now one server
request per message per peer, was two (test: 5 messages, 5 requests; the
old code made 10). Re-measured at one message a second, 20 messages:

| Profile | run5 median / max (before) | run8 median / max (after) | WhatsApp (one at a time) |
|---|---|---|---|
| P1 rural 2G | 13.6 s / 25.6 s | 4.7 s / 8.0 s | median 5.3 s |
| P3 satellite | 10.3 s / 15.3 s | 3.4 s / 4.7 s | median 5.7 s, max 8.3 s |

20/20 delivered on both, scan clean. The backlog at one message a second is
gone. Not re-run: P2, P4, P5 (unaffected by the request count in run5).
