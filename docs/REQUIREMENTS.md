# What Tremulator has to do, and how Signal and WhatsApp compare

Written 2026-12-08, after Grey asked whether the Signal app plus a written
policy would do. Each row says where the requirement comes from, then how
each option meets it. "Unverified" means I have not read a source for that
cell; it is not a finding.

Sources read for this page:

- **HHS FAQs**: "If a CSP stores only encrypted ePHI and does not have a
  decryption key, is it a HIPAA business associate?" (yes) and "Can a CSP be
  considered to be a conduit…?" (only transmission with incidental storage).
  hhs.gov, read 2026-12-08.
- **45 CFR 164.312**, read verbatim 2026-09-20 (THREAT-MODEL.md).
- **ICRC and Privacy International**, *The humanitarian metadata problem:
  "Doing no harm" in the digital era*, October 2018: metadata from messaging
  apps can endanger the people humanitarians serve.
- **NHS England, "Using mobile messaging"** (Transformation Directorate):
  approved apps per organisation policy, a data protection impact assessment,
  passcodes, lock-screen notifications off, minimise patient detail, the
  conversation does not replace the record. Read through search summaries
  only; the page itself would not load here.
- **Signal's subpoena disclosures**, signal.org/bigbrother (2016, 2021, 2026):
  the only data handed over was account creation time and last connection.
- **Signal's code on GitHub**: Signal-Desktop README ("links with Signal on
  Android or iOS"); Signal-Server `AccountsManager.MAX_DEVICES = 6`. Licences
  AGPL-3.0 (libsignal, Signal-Server, Signal-Android).
- **BAA reports**: HIPAA Journal and others say Signal will not sign one; no
  statement from Signal found. fly.io offers a pre-signed BAA in its paid
  compliance package; Google Cloud's BAA covers listed services, Cloud Run
  not confirmed on the list.
- **Our measurements**: lab/ (WhatsApp reference calls, E1-E5).

| # | Requirement | Where it comes from | Signal app | WhatsApp | Tremulator |
|---|---|---|---|---|---|
| 1 | Nobody running the server or the network can read messages or calls | 164.312(e)(1); threat model A1, A2 | Yes | Yes (unverified here) | Yes by design (MLS, vectors pass, E2); no outside review yet |
| 2 | Little or nothing kept about who talked to whom | ICRC/PI 2018; threat model A1 | Two timestamps per account, per its subpoena disclosures | Unverified | The clinic's server sees it; the clinic controls it |
| 3 | A US clinic has a business associate agreement with whoever holds its messages | HHS FAQs | None reported; whether Signal counts as a "conduit" is unsettled | None reported (secondary sources only) | The clinic runs the server; needs a BAA only from its host (fly.io offers one) |
| 4 | You know the person is the on-call surgeon, not just a phone number | 164.312(a)(2)(i), (d); threat model | Phone number (whether a number is still required is unknown) | Phone number | Clinic's staff roster with roles (planned, D2/D7) |
| 5 | The organisation can cut off staff who leave and lost phones | 164.312(a)(1); threat model A6, A7 | No organisation control (unverified) | No (unverified) | Revocation planned for Gate 3, not built |
| 6 | The organisation sets how long messages live; the note is the record | NHS guidance; D8 | Each chat sets its own timer (unverified) | Same (unverified) | Purge by destroying keys, planned (D8), not built |
| 7 | Passcode, no message text on the lock screen | NHS guidance | Phone and app settings, each user's choice | Same | Could be enforced by the app; not built |
| 8 | Calls hold up on bad links as well as WhatsApp does | Governing number (README) | Unmeasured | The reference | Defaults pass P2 and P3 at same length; P1 still fails; Pixel start freezes worse |
| 9 | Has had an independent security review | THREAT-MODEL; Q11 | Not checked here | Not checked here | None; no money for one (Q11) |
| 10 | Works on a computer on its own | D10 | No: Desktop must link to a phone | Unverified | Planned on every Flutter platform |
| 11 | Opens from the chart (Scarab, Bumblebee) | Grey 2026-12-08: "bolted onto scarab" | No public way for another app to start a call (unverified) | Unverified | Yes by design |
| 12 | Legal to carry and use in the host country | THREAT-MODEL; D15 | Per country | Per country | Per country |

## What this says

Whether HIPAA binds at all depends on the group. D15 records Grey,
2026-09-21: "HIPAA plays no role, since patients are not treated in the
United States." Superseded 2026-12-08: the Miami group is required to be
HIPAA compliant (Grey: likely its Puerto Rico work) and wants it abroad too.
For a US clinic bound by HIPAA, or a group that chooses to meet it, row 3 rules out the Signal app for patient
information unless the conduit question goes its way, and nobody has ruled
on that. Rows 4 to 6 and 11 are what Tremulator adds; none of them is built
yet. Row 1 is where Signal is strongest and we are weakest: our design uses
a published standard, but nobody outside has reviewed our use of it.

For a group not bound by HIPAA that does not need rows 4 to 6 or 11, the
Signal app plus a written policy is the honest answer (README, "Why not
just use Signal").
