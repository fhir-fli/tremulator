# What a notification shows

Evidence for SPEC.md open item 7, gathered 2026-12-16, checked by a fresh
reviewer the same day.

## Recommendation

Every notification, locked phone or not, shows only that something
arrived: "New message", "New consult request" or "Incoming call". No
sender, no patient, no message text. Opening the EHR shows the rest. Calls
still ring (D12, D13). On Android the always-on connection's permanent
notification (D13) says only that the app is connected.

This follows the softer of two NHS England lines. The stricter line is no
lock-screen notification at all; that would leave calls and urgent consult
requests unnoticed on a locked phone, so we hide the content instead.

Cost: a clinician cannot tell who is calling or how urgent a message is
without unlocking. Unmeasured. A PubMed search on 2026-12-16 found 0
papers for notifications with "lock screen", and none of the 21 on secure
messaging with notifications or alerts measured the effect of hiding
content. For scale: 97 hospitalists at one Epic site received 1,114,657
push notifications in a year, a median of 11 an hour, mostly secure
messages (Wilson 2026, Appl Clin Inform, PMID 41638245).

## Guidance

- NHS England, "Tips for using mobile messaging safely", reproduced in
  Sherwood Forest Hospitals NHS Foundation Trust, Instant Messaging
  Guidance v2, issued January 2026
  (https://www.sfh-tr.nhs.uk/media/qu0lptlk/ig-13-instant-messaging-guidance-version-2.pdf),
  read verbatim. NHS England's own page could not be read: the
  transform.england.nhs.uk site no longer resolves, and digital.nhs.uk
  returned 403 to both curl and the fetch tool on 2026-12-16.
  - NHS England: "Disable message notifications on your device's
    lock-screen."
  - NHS England: "Unlink the app from your photo library." (supports
    PHOTOS-AND-DATA.md)
  - The trust's own summary box: "Disable lock-screen message previews."
- OWASP Mobile Application Security Testing Guide, MASTG-TEST-0315,
  "Sensitive Data Exposed via Notifications", read from the OWASP/mastg
  repository. Not limited to the lock screen: notifications must not expose
  "personally identifiable information (PII), one-time passwords (OTPs), or
  other sensitive data, like health or financial details", and "should not
  expose sensitive information that could be disclosed accidentally, e.g.,
  through shoulder surfing or when sharing the device with another person."
- By analogy only, FHIR R5 Subscription payload types (cited in D12), about
  what a server sends, not what a screen shows: "systems SHOULD use the
  minimum level of detail consistent with the use case."

## What the phone allows (read 2026-12-16)

- Android, "Create a notification"
  (https://developer.android.com/develop/ui/views/notifications/build-notification):
  "VISIBILITY_PRIVATE: only basic information, such as the notification's
  icon and the content title, shows on the lock screen", and "the user
  always has ultimate control over whether their notifications are visible
  on the lock screen". Because the notification's main text is already the
  generic text, the phone's own settings cannot reveal more.
- iPhone, Apple's notification service extension documentation
  (developer.apple.com, UNNotificationServiceExtension and "Modifying
  content in newly delivered notifications"): an extension can "decrypt an
  encrypted data block" before display, but only for notifications
  "configured in the system to display an alert"; "You can't modify silent
  notifications". So on iPhone the push Apple carries must itself say
  "New message". That fits D12 (no content, names or patient); D12/D13's
  "empty wake-up" needs this generic alert text on iPhone.
- iPhone calls, CallKit CXCallUpdate.localizedCallerName: "By default, the
  system automatically provides a localized caller name using information
  like the user's contacts based on the supplied caller identifier. You can
  set this property to override the system-provided value." The app sets
  it to "Incoming call".

## Gap this answers

THREAT-MODEL.md has an attacker for a powered-off phone (A3) and an
unlocked one (A4), but none for a phone that is on and locked: someone
glancing at it, or a family member who shares it. If this is approved, add
that attacker to the threat model.

Not yet tested on a phone: the app has no notifications today.
