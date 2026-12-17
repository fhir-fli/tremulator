# What messaging opens to

Evidence for SPEC.md open item 3, gathered 2026-12-16. Grey, 2026-12-16:
chats "dont' have to mirror epic exactly. Id' honestly rather them mirror
more popular chat apps that more people are familiar with and put more
time and thought into ui and user experience".

## Recommendation

Messaging, opened from the EHR, shows a list of conversations, as Google
Messages and Apple Messages do. Most recent first is assumed, not read:
none of the pages read says how the list is ordered.

- Each row: who it is with (or the group name), the patient if the
  conversation is tied to one, with name and a second identifier and
  similar names marked (the patient rule, PATIENT-LINK.md), the last
  message, its time, and an unread count. Unread conversations stand out
  (Epic shows them bold with a count; Google and Apple let you mark a
  conversation unread).
- A "Start chat" button opens the staff list to pick a person or several
  people. Asking a kind of specialist is a consult, which is an order
  placed from the patient's chart (SPEC.md), not a plain chat. People are
  found from here, not on the first screen.
- Conversations can be pinned to the top and archived. Google Messages
  brings an archived conversation back when you send to it. We also bring
  it back when a message arrives, so nothing waits unseen in the archive:
  a design rule, not sourced.
- Consult requests addressed to you or your team and not yet accepted sit
  at the top of the list until someone accepts them. A design rule, not
  sourced: a consult is an order (SPEC.md) and should not drop below
  newer chatter.

Layout, sizes and wording are decided later, screen by screen, starting
from tested phone patterns, per the build method in SPEC.md.

## Sources (read 2026-12-16)

- Google Messages Help, "Send & read text & voice messages"
  (https://support.google.com/messages/answer/6080324): "Tap Start Chat or
  the Chat icon." "Mark a message as unread: In the conversation history,
  touch and hold the conversation".
- Google Messages Help, "Star messages & pin conversations"
  (https://support.google.com/messages/answer/10930955): "Pin
  conversations to the top of your message history to make them easier to
  find." "Important: You can pin up to 20 conversations."
- Google Messages Help, "Archive, delete & read conversations"
  (https://support.google.com/messages/answer/7028817): "Archived
  conversations disappear from the Home screen, but you can still read
  them." "If you send a message to an archived conversation, the
  conversation automatically returns to your Home screen."
- Apple, "Use Messages on your iPhone or iPad"
  (https://support.apple.com/en-us/104982): "Tap the Compose button to
  start a new message." "You can also touch and hold a conversation to pin
  it." "In iOS 14 and iPadOS 14 and later, you can pin up to nine
  conversations."
- Epic Secure Chat, Houston Methodist FAQs (2020, see RETENTION.md): a
  Secure Chat tab; "Unread messages are bold, with the number of unread
  messages in a green circle"; settings via "the gear icon above the list
  of conversations".
- WhatsApp Help Center, archiving
  (https://faq.whatsapp.com/1426887324388733/): the page's text did not
  load without JavaScript; a search summary quotes it: "Archived chats can
  be found at the top of the Chats tab". Not read first-hand.
- Signal support returned HTTP 403 with a "Just a moment..." challenge page; Material Design 3's list guidance needs
  JavaScript and returned no text. Neither read.
