# What a notification shows on a locked phone

Evidence for SPEC.md open item 7, gathered 2026-12-16.

## Recommendation

On a locked phone the app shows only that something arrived: "New
message", "New consult request" or "Incoming call". No sender, no patient,
no message text. The app sets this text itself rather than relying on each
phone's settings. Calls still ring (D10). Unlocking the phone and opening
the EHR shows the rest.

Cost: a clinician cannot tell who is calling or how urgent a message is
without unlocking. Unmeasured; nothing found that measures it.

## Guidance

- NHS England, "Tips for using mobile messaging safely", reproduced in
  Sherwood Forest Hospitals NHS Foundation Trust, Instant Messaging
  Guidance v2, issued January 2026
  (https://www.sfh-tr.nhs.uk/media/qu0lptlk/ig-13-instant-messaging-guidance-version-2.pdf),
  read verbatim. NHS England's own page could not be read: its old site is
  retired and its new home refuses automated requests.
  - "Disable message notifications on your device's lock-screen."
  - Summary: "Disable lock-screen message previews."
  - Also: "Unlink the app from your photo library." (supports
    PHOTOS-AND-DATA.md)
- OWASP Mobile Application Security Testing Guide, MASTG-TEST-0315,
  "Sensitive Data Exposed via Notifications", read from the OWASP/mastg
  repository: notifications must not expose "personally identifiable
  information (PII), one-time passwords (OTPs), or other sensitive data,
  like health or financial details" and "should not expose sensitive
  information that could be disclosed accidentally, e.g., through shoulder
  surfing or when sharing the device with another person."
- American Telemedicine Association, Practice Guidelines for
  Teledermatology (2016), read verbatim (see PHOTOS-AND-DATA.md): "When
  using a mobile device, special attention shall be placed on the privacy
  of information being communicated or stored."
- FHIR R5 Subscription payload types, already cited in D12: "systems SHOULD
  use the minimum level of detail consistent with the use case."

## What the phone allows (read 2026-12-16)

- Android, "Create a notification"
  (https://developer.android.com/develop/ui/views/notifications/build-notification):
  "VISIBILITY_PRIVATE: only basic information, such as the notification's
  icon and the content title, shows on the lock screen", and "you can also
  provide an alternate version of the notification content that hides
  certain details." Also: "the user always has ultimate control over
  whether their notifications are visible on the lock screen". A user can
  hide even the generic text.
- Wake-ups carry no message content, no names and no patient (D12, D13).
  The app writes the notification text after it fetches and decrypts. Not
  yet tested on a phone: the app has no notifications today.

Not found: any study measuring missed or delayed clinical messages caused
by hidden notification content.
