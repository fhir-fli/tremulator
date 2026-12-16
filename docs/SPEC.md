# Tremulator product spec

What a clinician does and sees. Not how the code works; that is
DECISIONS.md. Written by interview with Grey, started 2026-12-16, following
the spec-first method in https://github.com/github/spec-kit/blob/main/spec-driven.md
and https://code.claude.com/docs/en/best-practices.md. Anything not yet
answered is marked [NEEDS CLARIFICATION]. When this is approved it becomes a
feature list, each feature failing until it passes a test run through the
app itself.

## Already settled (each line points to its decision)

- Who: clinicians in one group's deployment, plus specialists outside it
  whom the group adds. Patients do not use it (QUESTIONS.md Q4).
- Why: reaching specialists elsewhere, so it needs the internet (D11).
- One published app; each group points it at its own server (D12).
- Installed app on every platform Flutter builds for; not a web page (D10).
- People are known by the group's roster with roles, not phone numbers.
  Enrollers add people; the group sets one or two signatures (D7).
- Text messages show delivered and seen (D9).
- Messages are thrown away on a schedule; anything that matters goes into
  the chart as a note (D8).
- Calls: voice and video, a handful of people at most (D20).
- It can be opened from the chart in Scarab and Bumblebee (REQUIREMENTS.md
  row 11).

## Open

1. [NEEDS CLARIFICATION] The first real use: who are the first two people,
   and what is the first thing one does with the other?
2. [NEEDS CLARIFICATION] Signing in: the same account as Scarab, or its own?
3. [NEEDS CLARIFICATION] The first screen: conversations, or people?
4. [NEEDS CLARIFICATION] Photos and files in the first version?
5. [NEEDS CLARIFICATION] Group conversations in the first version, or two
   people only?
6. [NEEDS CLARIFICATION] Is a conversation tied to a patient?
7. [NEEDS CLARIFICATION] What a notification shows on a locked phone.
8. [NEEDS CLARIFICATION] How long messages live before they are thrown away.
9. [NEEDS CLARIFICATION] How an outside specialist gets the app and joins.
