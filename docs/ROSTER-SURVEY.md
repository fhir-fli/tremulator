# Survey: vouching for a new person or device (for the enroller screen)

Evidence for the enroller screen (signed roster, D7; F01-PLAN.md revision 2026-12-25). Gathered 2026-12-25 from official help pages and app source; Signal help pages pasted by Grey.

Started 2026-12-25. Each section from the official page, opened; quoted words exact.

## WhatsApp: linked devices
Source: https://faq.whatsapp.com/1317564962315842 (read by the survey helper 2026-12-25)
- The primary phone links: "Open WhatsApp on your Android primary device" > More > "Linked devices" > "Link a device"; may ask for biometrics or the phone PIN first.
- "Point your primary phone at the screen of the device you want to link to, and scan the QR code."
- Unrecognised device: confirm with "Don't link" / "Link device".
- "using your primary device to link up to four devices".
- Page does not say whether contacts are told of a new linked device.

## WhatsApp: security code change
Source: https://faq.whatsapp.com/820124435853543
- Contacts may see the code changed when a contact "has recently reinstalled WhatsApp, changed phones, or added or removed a paired device".
- Notice: "Learn more" > "Verify". Verify by scanning each other's QR code ("a confirmation will appear on your screen") or comparing the 60-digit number through another channel.

## Signal: safety numbers
Source: https://support.signal.org/hc/en-us/articles/360007060632 (pasted by Grey 2026-12-25; the page refuses automated readers)
- "Each Signal one-to-one chat has a unique safety number ... This does not verify anyone's identity."
- "If a safety number has been marked as verified, any change must be manually approved before sending a new message."
- "Signal advises you whenever a safety number has changed ... helps protect against any attempted man-in-the-middle attacks." Most common causes: a new phone or reinstall; "if a safety number changes frequently or unexpectedly it may be a sign that something is wrong."
- "Undelivered messages will not be resent after a safety number has changed."
- View: chat header or overflow > chat settings > "View Safety Number".
- Verify: "scan your contact's QR code (ideally in person)", or compare the number visually, aloud, or by another channel; "Mark as verified" applies on your side only; "Clear Verification".
- "A checkmark will appear in the chat header by your contact's name when the safety number is marked as verified. It will remain verified unless the safety number changes".

## Signal: linked devices
Source: https://support.signal.org/hc/en-us/articles/360007320551 (pasted by Grey 2026-12-25)
- Link to the primary device: Desktop, iPad, iPhone or Android; "A device can only be linked during the registration flow".
- New device shows a QR code; on the phone: Settings > Linked devices > "Link a new device"; "Entering your biometrics or the same code used to unlock your device (not your Signal PIN) will open the in-app camera"; scan; "Transfer Message History" or "Don't Transfer"; then "Send a message from the linked device."
- Sync: all chats and the last 45 days of media.
- Open Signal on the phone at least every 30 days or linked devices warn; "Linked devices will also become unlinked after 45 days of inactivity"; relink only from the primary device; "a limit of 5 linked devices per account".
- Review: Settings > Linked devices on the primary device.

## Matrix / Element: cross-signing, verify a new session, verify another user
Sources (all opened 2026-12-25):
- Model: https://matrix.org/docs/older/e2ee-cross-signing/ — "each user has three keys: A master key, a self-signing key and a user-signing key"; "The master key will sign both the self-signing and the user-signing key"; "The self-signing key will then sign your own device keys"; "the user-signing key will sign other people's master keys"; "To see if a user is verified, simply check if their master key is verified!"; "If a user is verified but all of their devices are not, it is a good idea to display a warning"; "Never trust invalid signatures. Just treat them as if there was no signature at all."
- Steps: https://docs.element.io/ess-classic-lts-24.10/element-support/cross-signing/verify-new-login/
- Help: https://element.io/help (anchors #encryption-device-verification, #identity-pinning, #contact-identity-reset)
- In-app words: Element Web source, https://github.com/element-hq/element-web/blob/develop/apps/web/src/i18n/strings/en_EN.json (fetched raw 2026-12-25)
- Product page: https://element.io/features/device-verification

Who approves, from where: the same person, from an already-verified device of their own (or by typing their recovery key on the new device). Help: "Device verification is required when Alice (or Bob) adds another device ... by entering her recovery key ... or by carrying out an interactive verification from an existing verified device." "each login requires a separate verification, even if it is on the same physical device."

Trusted device sees (source strings): toast "New login. Was this you?" with "Yes, it was me"; or "You have unverified devices" / "Review to ensure your account is safe" / "Later". Request toast detail "%(deviceId)s from %(ip)s" (device ID and IP address shown). Dialog: "Verify this device to mark it as trusted. Trusting this device gives you and other users extra peace of mind when using end-to-end encrypted messages." and "Verifying this device will mark it as trusted, and users who have verified with you will trust this device." Method choice: "Scan this unique code" (QR) or "Compare unique emoji"; "To be secure, do this in person or use a trusted way to communicate." Emoji/number check: "Verify this device by confirming the following number appears on its screen."; buttons "They match" / "They don't match". QR return check: "Yes, I see a green shield" / "No, I don't see a green shield". Done: "Device verified".

New device (waiting screen) sees: "Verify this device"; "Use another device" / "Use recovery key"; "Waiting for you to verify on your other device, %(deviceName)s (%(deviceId)s)…"; warning on skip: "Without verifying, you won't have access to all your messages and may appear as untrusted to others."; "I'll verify later". Success: "Your new device is now verified. It has access to your encrypted messages, and other users will see it as trusted." Docs step list: new session "Use another login" > "Start" > compare emojis > "They match" > green shield > "Got it"; existing session "Accept" > compare emojis > "They match" > "Got it". QR route on Android: "Verify this login" > "Scan with this device" > confirm green shield "Yes" > "Done".

Verify another user: compare emoji or scan QR. Strings: "Verify this user by confirming the following emoji appear on their screen."; "Ask %(displayName)s to scan your code:"; "Waiting for %(displayName)s to accept…"; "You've successfully verified %(displayName)s!". Product page: "When one user verifies another, that trust is extended across all the devices the users have linked"; "Users simply compare on-screen emojis, or scan a QR code."

What everyone else sees: devices not signed by their owner are marked. Message shield reason: "Encrypted by a device not verified by its owner." Device list: "Unverified devices have been signed in with your credentials but not confirmed with your digital identity." Optional setting "Exclude insecure devices when sending/receiving messages": "encrypted messages will not be shared with unverified devices, and messages from unverified devices will be shown as an error." Toast: "Soon, unverified devices will not be able to send and receive messages."

Key change (identity reset): timeline banner "%(displayName)s's (%(userId)s) digital identity was reset. Learn more"; if previously verified, "Sender's verified digital identity was reset" and button "Withdraw verification". Help: "Identity pinning: the identity of Alice is automatically saved when Bob first starts a conversation with her." "Bob and Alice are notified when the identity of the other party has been reset but messaging is not blocked." For a verified contact: "messaging with the contact is also blocked" until re-verified or "withdraw the verification". A new device signed by the owner is NOT announced to contacts as a change; only an identity (master key) reset is.

Two-person approval: none. Self-vouching only; trust in other people is per viewer.

## Wire: team members, MLS end-to-end identity (E2EI, "ID Shield"), device verification
Sources (opened 2026-12-25):
- https://wire.com/en/id-shield
- In-app words: Wire Android source, https://github.com/wireapp/wire-android/blob/develop/app/src/main/res/values/strings.xml (fetched raw 2026-12-25)
- support.wire.com refused (403): see Pages to paste. No official text read on how a team admin adds a member.

Who vouches: nobody taps approve. With E2EI on, the device gets an X.509 certificate from the organisation's backend after the person signs in to the organisation's identity provider. ID Shield page: "Enroll and renew your team members' devices through your Wire backend."; verification "takes place automatically using a certificate"; uses "a special certificate process and your organizations Identity Provider". Admin revokes: "All other devices won't trust the specific device or account." Availability: "ID Shield is only available on on-premises deployments and Wire private cloud."

New device sees (source strings): "End-to-end identity certificate" / "As of today, your team uses end-to-end identity ... Enter your identity provider's credentials in the next step to automatically get a verification certificate for this device." Button "Get certificate". Snooze: "You can get the certificate in your Wire Settings during the next %1$s." Device detail: "End-to-end Identity Certificate", "Status" (Valid / Expired / Revoked / Not activated), "Serial Number", "Show Certificate Details". Renewal: "The end-to-end identity certificate for this device expires soon ... update your certificate now." Revoked: "End-to-end certificate revoked" / "Log out to reduce security risks ... If you keep using this device, your conversations are no longer verified." Buttons "Log out" / "Continue Using This Device".

Account owner's other devices see: "Your account was used on" + device and "From:" + "If you didn't do this, remove the device and reset your password." Button "Manage Devices".

Everyone else sees: conversation-level status, not per-device approval. Verified: "All devices are verified (end-to-end identity)"; details "Verified (End-to-end Identity)". When anyone adds a device or a certificate is bad: system message "This conversation is no longer verified, as at least one participant started using a new device or has an invalid certificate." Sending then asks "Conversation no longer verified" / "At least one participant started using a new device or has an invalid certificate. Do you still want to send the message?"; call: "Call Anyway"; live call: "The call was disconnected because at least one participant is no longer a verified contact." ID Shield page: "If all user devices are verified, then this person will be shown as verified and also visible to other participants."

Manual (older Proteus) verification: per-device fingerprint. "Wire gives every device a unique fingerprint. Compare them with %1$s and verify your conversation."; "Verify that this device fingerprint matches the fingerprint shown on %s's device."; own device: "To verify your own device, compare this key fingerprint with the same key fingerprint on another device."; status "Verified" / "Not Verified"; "DEVICE KEY FINGERPRINT".

Legal hold: the person under hold is asked to accept it and shown the recording device's fingerprint ("All future messages will be recorded by the device with fingerprint:", with "Enter your password to confirm.", "Accept" / "Not Now"); everyone else sees "Legal hold activated for %1$s." and "At least one person in this conversation is subject to legal hold." with "Send Anyway", with no fingerprint (corrected after fresh review: the fingerprint string belongs to the held person's dialog, strings.xml line 1753).

Two-person approval: none found.

## Keybase: provisioning a new device from an existing one; teams; what followers see
Sources (opened 2026-12-25):
- Protocol: https://book.keybase.io/docs/crypto/key-exchange
- Sigchain: https://book.keybase.io/docs/server
- Teams: https://book.keybase.io/docs/teams/design , https://book.keybase.io/docs/teams/details
- In-app words, Keybase client source (raw, master): shared/provision/code-page/container.tsx, shared/provision/select-other-device.tsx, shared/provision/set-public-name.tsx, go/client/provision_ui.go, go/client/cmd_device_add.go, shared/teams/team/rows/common.tsx, shared/tracker/model.tsx, go/client/teams_ui.go at https://github.com/keybase/client

Who approves, from where: the same person, from one of their existing devices (or a paper key). The existing device counter-signs the new device's key. Protocol page: Y (new) fills in "its fields of `sibkeySig`"; "If the signature checks out, X counter-signs the whole JSON blob"; secret moved "either by QR code or by manual text entry"; "the user should not have to enter her passphrase on the new device." Sigchain page: "Add a new sibkey to the account. `reverse_sig` is a signature of the link by the new sibkey itself"; "Every sigchain link is signed by one of the user's keys and includes a sequence number and the hash of the previous link."

New device (waiting screen): pick the existing device ("Which one of your existing devices would you like to use"); "On [device], go to Devices ... and authorize a new phone/computer."; QR, or "Type the 9-word secret code" (8 on desktop); toggles "Type secret instead" / "Scan QR instead"; yellow banner "Are you on that phone now? Resolve". Name: "Pick a device name" / "Enter a public name for this device". Reused name refused: "You can't reuse device names, even ones you've revoked, for security reasons. Otherwise, someone who stole one of your devices could cause a lot of confusion." Lost everything: "I lost all my devices/paper keys" / "Reset your account".
Existing device (approver): "Ready to authorize using [this device]."; CLI: "Authorize a new device"; "Verification code received". Shown: device name and type, the secret words or QR. No photo or fingerprint shown.

What others see: device additions are public sigchain links anyone's client checks; device names are public. Revocation: "other users should no longer encrypt for them after seeing the `revoke` link"; "Revoking a key doesn't affect your identity proofs, other keys, or followers." Account reset (key change) is announced to followers: "%s reset their account since you last followed them." Team member list after reset: "Has reset their account" (admin view) / "Has reset their account; admins can re-invite" (others). Joining by old invite: "WARNING: %v deleted or reset their account since this invite was created."

Teams: "An admin can add or remove admins, readers, and writers to the team"; each team has "its own signature chain". On removal "the admin performing the change should also rotate the team's keys". A reset member is not silently kept: an admin re-invites.

Two-person approval: none found.

## Apple: approve a new device from a trusted device; iMessage Contact Key Verification
Sources (opened 2026-12-25):
- Sign-in on a new device: https://support.apple.com/en-us/102606 and https://support.apple.com/en-us/102660
- Contact Key Verification, user page: https://support.apple.com/en-us/118246
- Contact Key Verification, design: https://security.apple.com/blog/imessage-contact-key-verification/

Who approves, from where: the same person, from a trusted device already signed in. 102606: "Look for a sign-in notification on any of your trusted devices."; "The notification might include a map of the approximate location of the sign-in attempt."; "Choose Allow to receive your verification code."; then "you'll confirm your identity with your password and a six-digit verification code." 102660: the code is "automatically displayed on your trusted devices or sent to your trusted phone number"; with end-to-end encrypted iCloud data the new device may also ask for the passcode of one of your devices. The refuse-button wording is not on either page (unknown).
Shown to the approver: a map of approximate location, then a six-digit code to type on the new device. No photo or key fingerprint.

How keys are vouched: an account key signs each device key. Blog: "an account-level ECDSA signing key that is generated on the user's device and stored in iCloud Keychain."; "Each device uses the synchronized account key to sign its iMessage public keys." The user's devices check the public log of their own account and "notify Alice of any inconsistencies"; a failed self-check gives "a notification, a badged Settings app icon, and an explanation of the error". Verification "remains consistent across all of the user's devices, including when they sign in on a new device."

Verify another person (118246): turn on "Contact Key Verification"; in Conversation Details "Verify Contact..."; "When the other person also taps Verify Contact, a code appears."; "Verify the code in person, via FaceTime, or through another secure call."; "If the codes match, then tap Mark as Verified to add the verification code to that person's Contact Card."; "If the codes don't match, you might not be messaging the person you intend." Public code: "Copy Verification Code"; on match "a checkmark shows in their Contact Card and next to their name in iMessage conversations."

What others see: a new device signed by the account key is not announced to contacts (the blog does not say it is; the account key does not change). Key change is announced: the service "notifies you if the verification code changes"; "If there's a validation error, you see an alert by the contact's name."; blog: an error appears in the conversation if the account key changes. Exact alert wording not on the pages (unknown).

Two-person approval: none.

## Google: sign-in prompt on an existing phone
Sources (opened 2026-12-25): https://support.google.com/accounts/answer/7026266 ; https://support.google.com/accounts/answer/6361026 (passkey on phone; no prompt wording there)
- Who approves, from where: the same person, on a phone already signed in.
- Shown: "Google prompts give you info about the device, location, and time of the sign-in attempt." Prompt title "Trying to sign in?"; refuse button "No, don't allow"; if you did not try, tap "No" to secure your account. The allow-button wording is not on the page (unknown).
- Extra check when something differs: "you might need to match a number shown on your computer screen with one on your phone screen."
- Waiting screen on the new device: "Resend it" if no prompt arrives.
- Keys: this is an account sign-in, not an encryption-key vouch. Nothing is shown to other people. No key-change notice.
- Two-person approval: none for sign-in (see Google Workspace multi-party approval below).

## Bitwarden: admin "Confirm member" with fingerprint phrase; device approvals
Sources (opened 2026-12-25):
- https://bitwarden.com/help/managing-users/
- https://bitwarden.com/help/fingerprint-phrase/
- https://bitwarden.com/help/approve-a-trusted-device/
- https://bitwarden.com/help/about-trusted-devices/
- https://bitwarden.com/help/log-in-with-device/
- In-app words: Bitwarden web client source, https://github.com/bitwarden/clients/blob/main/apps/web/src/locales/en/messages.json (fetched raw 2026-12-25)

New member (person vouching): lifecycle Invited > Accepted > Confirmed. "Accepted": "User has accepted the invitation to join the organization and is awaiting confirmation by an administrator." Admin: Members > select Accepted > "Confirm selected" (source: "Confirm user" / "Confirm members"). Dialog shows the member's fingerprint phrase: "To ensure the integrity of your encryption keys, please verify the user's fingerprint phrase before continuing."; compare with what the member sees in Settings > My account; "If they match, select Submit." How: "coordinate with the Bitwarden user with a secondary form of communication, like phone or messaging." Opt-out: "Never prompt to verify fingerprint phrases for invited users (not recommended)". Invite links: "Require admin confirmation" (hint: "An admin must manually approve new members before they're added to the organization vault."); off means "(an automatic-confirm policy exists; see below; the words "Members are confirmed automatically" were not found in the source and are withdrawn)". Why: the phrase is "used to confirm a Bitwarden user's identity during encryption-related processes". Confirming is the step where the organisation key is encrypted to the member's public key.

New device, approved by the same person from a trusted device: new device shows "Device approval required" and "Approve from your other device"; approving device sees "You have a pending login request from another device." / "Review login request"; "Make sure the Fingerprint phrase matches the one below before approving."; buttons "Confirm access" (help page) and "Deny login"/"Deny access" (source). Requests "expire after 15 minutes". Requesting device: "You will be notified once the request is approved".

New device, approved by an admin ("Request admin approval"): who: "Organization admins and owners, or a custom user with the Manage account recovery permission". Page "Device approvals": "Approve login requests below to allow the requesting member to finish logging in. Unapproved requests expire after 1 week. Verify the member's information before approving." Fingerprint shown on the member's device and in the admin's member column; comparison optional. Buttons "Approve request", "Deny request", "Approve all requests", "Deny all requests". After approval: "The user must take action by logging in to the new device within 12 hours, or the approval will expire." Mechanism: approving client encrypts "the user's account encryption key using the auth-request public key". Policy text: "New devices will need to be approved by an existing trusted device or by an administrator."

What other members see: nothing per addition (no member-facing notice found). Key change: no notice to others found. The organisation's event log keeps a record: "Confirmed user $ID$.", "Approved device for $ID$.", "Requested device approval." (messages.json). A policy can confirm new members automatically: "New users invited to the organization vault will be automatically confirmed when an admin's device is unlocked." (messages.json).
Two-person approval: none. Bulk approve exists ("Approve all requests").

## 1Password: confirm a new member; link a new device (Unlock with SSO); Device Trust approvals
Sources (opened 2026-12-25):
- https://www.1password.dev/cli/provision-users/ (redirected from developer.1password.com/docs/cli/provision-users/)
- https://support.1password.com/1password-glossary/
- https://support.1password.com/sso-linked-apps-browsers/
- https://support.1password.com/device-trust-device-registration/

New member: after the invite is accepted the member waits. Glossary "Pending Confirmation": "The invite has been accepted and the new account needs to be approved by a family organizer or administrator." (CLI page calls it "Pending Provision status".) Who: "Anyone who belongs to the Provision Managers group can confirm new team members." Steps: People > select the member > "Confirm" or "Reject". No fingerprint or photo shown on these pages. What confirming does cryptographically is not stated on the page (unknown).

New device, approved by the same person (Unlock with SSO): "each new app or browser needs a verification code from one that's already linked." New device shows "Transfer your encryption key" and waits for a code. Linked device pop-up "New app or browser found" > "Transfer key"; or 1Password.com > Manage Account > "Pending Sign-ins" > "View" > "Transfer key". "The request only appears when 1Password is unlocked." QR sign-in: pick the number on the other device that matches the one on the new device. Same computer: "Connect account to this app?" > "Connect account". No linked device left: "Your team administrator must recover your account."

Device Trust (separate product, device registration): user on new device: "Register using an existing trusted device" > on a registered device "Pending Registration Request" > confirm in browser. Or admin approval: user enters a reason > "Submit"; admins get an email > "Requests"; "Simply click Approve and the end-user will be notified."; "click Reject and supply an internal and an end-user visible reason for the rejection." Warning: "Manually approving a device registration is an inherently dangerous action."; "Admins should always verify the intent of the requester through secure channels."; "Verifying a user's registration attempt by messaging them on Slack is not good enough!"

What other members see: nothing found. Key change notice to others: none found.
Two-person approval: none found.

## Microsoft Teams and Slack: admin approval of devices or members
Sources (opened 2026-12-25):
- https://learn.microsoft.com/en-us/microsoftteams/teams-end-to-end-encryption
- https://slack.com/help/articles/115004854783 (invitation requests)
- Teams: no admin approval of a device's encryption key found. End-to-end encryption covers calls and meetings only, set by admin policy. Call check: "During an end-to-end encrypted call, Teams shows a 20-digit security code to both participants. Teams derives the code from the SHA-256 thumbprints of the caller's and callee's endpoint call certificates. The caller and callee can validate the code by reading it aloud to each other and confirm the two match. If the codes don't match, the connection has been intercepted, and they should end the call." Unsupported platforms are blocked from encrypted meetings.
- Slack: admins approve requests to invite new people, not devices or keys. Requests go "to all admins via Slack notification or to a specific channel"; on Enterprise plans with a custom app, "invitation requests will be sent to Org Owners and Admins"; a request is "approved or denied" and "the member who requested it will be notified". Approver's screen contents and button words are not on the page (unknown). Others are not told, per the page.
- Two-person approval: none in either.

## GitHub: environment required reviewers; protected-branch approvals (two-person patterns)
Sources (opened 2026-12-25):
- https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/review-deployments
- https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments
- https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches

Environments: "You can list up to six users or teams as reviewers."; "Only one of the required reviewers needs to approve the job for it to proceed." Self-approval can be blocked: "users who initiate a deployment cannot approve the deployment job, even if they are a required reviewer." Reviewer sees "a notification for the review request" > "Review deployments" > picks environment(s) > "Optionally, leave a comment." > "Approve and deploy" or "Reject". If rejected "the workflow will fail." Optional wait timer "between 1 and 43,200 (30 days)" minutes.
Protected branches (true N-of-M): "can require that all pull requests receive a specific number of approving reviews"; "Optionally, you can choose to require reviews from code owners."; "dismiss stale pull request approvals when commits are pushed that affect the diff in the pull request"; "require that the most recent reviewable push must be approved by someone other than the person who pushed it".
What others see: the approval record (who, when, comment) stays on the run or pull request; page wording on others' view not given.
Pattern for us: the requester cannot be an approver; a change after approval voids the approval; the count is a setting.

## Two-person approval: Google Workspace, AWS, bank dual authorisation
Sources (opened 2026-12-25):
- Google Workspace: https://knowledge.workspace.google.com/admin/security/multi-party-approval-for-sensitive-actions (redirected from support.google.com/a/answer/13790448)
- AWS: https://docs.aws.amazon.com/mpa/latest/userguide/mpa-concepts.html ; https://docs.aws.amazon.com/mpa/latest/userguide/create-team.html
- Citi: https://www.citibank.com/tts/sa/cybersecurity-toolkit/assets/docs/best-practices/Dual_Approval_Fraud_Article.pdf (PDF, text extracted) ; https://www.citigroup.com/global/insights/why-dual-approval-matters
- Barclays: https://barclays.co.uk/help/business/services/approve-dual-auth

Google Workspace multi-party approval: a second admin approves sensitive admin changes (security settings such as 2-Step Verification, account recovery, SSO; role assignment and role privilege updates; Vault "Create export"; others). Approver: "A super administrator must approve the request." or for some settings "A super administrator, or an administrator with one of the following privileges". Approver opens the request > "Approve request" / "Deny request". Requester: "Requests submitted" > "Cancel request". "pending requests remain active until they are approved, denied, canceled, or expire" (time limit not given). Approver's screen detail and notifications not on the page (unknown).

AWS multi-party approval: M of N. "To grant approval, teams require a specified number of approvals (M) out of the total approvers (N)."; "You must have at least three approvers per team."; "You must have an approval threshold of at least two."; "It is recommended to set an approval threshold below the total number of approvers." Team "becomes active if every invited approver accepts the team invitation" (within 24 hours); then teams are "self-protecting. This means changes to the team require team approval to take effect." Approvers get email and use a portal to "view request details and respond". Session shows "Requested operation, requester comments, and AWS Region", times, "Approver responses and response time", status. "Sessions expire 24 hours after the initial request. Expired sessions and non-responses from approvers count as rejections." Approved operations run automatically "using the requester's permissions". "An inactive approver is an approver who has not responded in two or more sessions".

Citi (bank, maker-checker): "Dual Approval is a control that requires two separate people to authorize a transaction. The first person is responsible for creating the request (known as the maker), while the second person, with the same level of authentication, checks and approves the activity (known as the checker)." "For changes related to user profiles or entitlements, Dual Approval is already mandatory on CitiDirect BE." "up to 9 levels of approval". "it is necessary that two separate individuals with distinct login credentials are involved. The sharing of login credentials is against Citi policy". Checker "verifies the request on an independent device (desktop, tablet or phone) and releases the transaction." Requests go to "a pre-selected pool of checkers".

Barclays (bank): the authoriser "must log on securely to Online Banking to check on any pending transactions to be approved"; then an alert and a screen "Payment authorisation". Buttons and expiry not on the page.

Shared pattern: maker cannot be checker; checker uses own credentials and own device; pool of eligible checkers; pending requests expire; changes to who may approve are themselves under dual control (AWS, Citi user entitlements).

## Healthcare messenger: TigerConnect
Sources (opened 2026-12-25): Web Messenger Administrator's Guide, https://tigerconnect.com/wp-content/uploads/2020/12/Admin-Guide-TigerConnect.pdf (PDF, text extracted; document title metadata says "STAGING - Web Messenger Admin Guide", 2020). Support site articles (support.tigerconnect.com) seen in search results but not opened.
- Who adds people: an organisation admin. "Click the red Add User button." then required fields (First Name ...).
- Devices: "Admin and Help Desk users have the ability to view a user's devices, specifically mobile devices or computers, logged in to TigerConnect." "Admin and Help Desk Roles do not have the ability to force logout or clear resources for a user." The user can "Force logout of all devices" > "Logout of All Devices"; otherwise contact the vendor to wipe.
- New device check is the phone number by text message, which admins can turn off: "your organization has the ability to skip the SMS Verification step during login by enabling Skip SMS Verification in Mobile."
- No per-device key vouching, fingerprint, or approve step found. No notice to other members of a new user or device found.
- Two-person approval: none found.

## Healthcare messenger: Microsoft Teams for healthcare
- Not covered: Teams chat is not end-to-end encrypted per user device; no device-key approval found (see the Teams section above for calls only).

## Signal: in-app wording from source (adds to the help-page sections above)
Source: Signal Android, https://github.com/signalapp/Signal-Android/blob/main/app/src/main/res/values/strings.xml (fetched raw 2026-12-25)
- Own account, after linking: notification "You linked a new device" / "A new device was linked to your account %1$s. Tap to view."; banner "A new device was linked to your account %1$s."; after unlink "The device that was linked %1$s is no longer linked."; limit "Sorry, you have too many devices linked already, try removing some"; QR warning "Make sure you only scan QR codes that come directly from Signal."
- Contacts, on key change: chat line "Your safety number with %s has changed."; list preview "Safety number changed"; "Your safety number with %s changed, likely because they reinstalled Signal or changed devices. Tap Verify to confirm the new safety number. This is optional."
- If previously verified: banner "Your safety number with %s has changed and is no longer verified"; dialog "... This could either mean that someone is trying to intercept your communication, or that %1$s simply reinstalled Signal."; group: "No longer verified"; send gate "Send message?" / "Send"; batch: "Your safety numbers with %1$s and %2$s just changed."
- Verification record in chat: "You marked your safety number with %s verified" (and "... from another device"; "... unverified").
- Contacts are NOT told when someone links a device (linked devices share the account identity key; no contact-facing string found).

## Wire: comparing key fingerprints (help page)
Source: https://support.wire.com/hc/en-us/articles/207692235 (pasted by Grey 2026-12-25; the page refuses automated readers)
- "You can verify your conversations by comparing your contact's key fingerprints as shown on your device with those shown on their device."
- Steps: contact's profile > "Devices" > pick "the device name and ID" > "Verify with your contact that the key fingerprint listed on your device matches the key fingerprint shown on theirs" > "Verified".
- "If your contact uses Wire on more than one device, each key fingerprint should be compared and verified. If you use Wire on additional devices, you will need to verify them as well to have a verified conversation."
- "Once all your and your contact's devices are verified, the conversation is marked verified".

## Wire: ID Shield (help page)
Source: https://support.wire.com/hc/en-us/articles/9211300150685-ID-Shield (pasted by Grey 2026-12-25)
- "ID Shield uses end-to-end identity ... The device verification takes place automatically using a certificate and replaces the previous manual process by comparing key fingerprints."
- "ID Shield is based on the usage of Messaging Layer Security (MLS)".
- "When your team uses ID Shield automatic device authentication ensures that you know you are communicating with people using authenticated devices. You will get a certificate on all your devices."
- What the person does: "Enter your identity provider's credentials to automatically get a verification certificate for this device." No human approver.

## Bank dual authorisation: Lloyds Bank and Bank of Scotland (help pages)
Sources: https://www.lloydsbank.com/business/banking-online/online-payment-control-service.html and https://business.bankofscotland.co.uk/help/online-banking/online-payment-control.html (both pasted by Grey 2026-12-25; same wording)
- "Online payment controls allow you to manage who can make and approve payments ... You need to be a Full Access User to set up or amend online payment controls."
- "Set payment limits for each user, above which they will require a second user to approve; or Require all payments to have 2 or 3 users approve the payment."
- "View Only Users cannot create or approve payments. The ability to approve a payment created by another user can only be done in the web version ... and not in the app."
- The expandable sections (individual limits, two and three authorised users) did not come through in the paste.

## Two-person approval: Microsoft Intune multi admin approval
Source: https://learn.microsoft.com/en-us/mem/intune/fundamentals/multi-admin-approval (read by a second reader 2026-12-25)
- "use Microsoft Intune multi admin approval *access policies* to require that a second administrative account approves a change before the change is applied."
- Covers: app deployments, compliance and configuration policies, device actions (wipe, retire, delete), role-based access control (role, permission, group changes), Windows scripts, device categories.
- One other admin approves; an admin cannot approve their own request. Approvers are direct members of a security group assigned to an Intune role.
- Approver: "Received requests" > "Business justification" > review pane with "Approver notes"; buttons "Approve request" / "Reject request". The requester then selects "Complete". Unprocessed requests expire after 3 days. Intune sends no notification of new requests.

## Summary: where most agree, where they split

| Question | Most agree | Split / exceptions |
|---|---|---|
| Who vouches for a NEW DEVICE | The same person, from a device of theirs already trusted (WhatsApp, Signal, Element, Keybase, Apple, Google, Bitwarden, 1Password) | Org-issued: Wire E2EI (identity-provider sign-in, backend certificate, no human tap); Bitwarden and 1Password Device Trust also allow an admin to approve |
| Who vouches for a NEW PERSON | An org admin role (Bitwarden "Confirm user", or automatically by policy when an admin's device is unlocked; 1Password Provision Managers, Keybase team admins, Slack invite approvals, TigerConnect Add User) | Consumer messengers: nobody; each person checks each contact themselves (Signal, WhatsApp, Element, Apple) |
| How the two devices are tied together | QR scan from the trusted device, or a short code typed/compared (WhatsApp, Signal, Element, Keybase, 1Password, Apple six-digit code) | Google: tap + optional number match; Wire E2EI: none; Bitwarden admin path: none (fingerprint optional) |
| What the approver is shown | Device name/type plus a check value (emoji, number, words, fingerprint phrase, QR); some add place: IP (Element), map (Apple), location and time (Google) | A photo of the person is not mentioned on the Keybase, Apple and 1Password pages read; the other apps were read from string files, which cannot show a photo, so for them the photo question is untested; Bitwarden shows the member's fingerprint phrase; Keybase shows device name and type, the secret words or QR |
| Approver's buttons | Two-way: confirm vs refuse ("They match"/"They don't match"; "Yes, it was me"; "Link device"/"Don't link"; "Approve request"/"Deny request"; "Confirm"/"Reject"; "Approve and deploy"/"Reject") | 1Password and Keybase approve by action ("Transfer key", "authorize") with no named refuse button on the pages read |
| Advice on how to compare | In person or another trusted channel (Signal, Element "do this in person or use a trusted way to communicate", Apple "in person, via FaceTime", Bitwarden "phone or messaging", 1Password "secure channels ... Slack is not good enough") | Wire E2EI: no comparison; Google: an optional number match only |
| Waiting screen for the newcomer | Shows which trusted device to go to and a code/QR; can retry or use a recovery key; Bitwarden: "You will be notified once the request is approved" | Expiry differs: Bitwarden 15 min (own device) / 1 week (admin) then 12 h to use; AWS 24 h; GitHub none stated |
| Owner told of own new device | Yes (Signal "You linked a new device", Element "New login. Was this you?", Wire "Your account was used on", Apple sign-in notice) | |
| Other members told of a new device | Mostly NO when the owner signed it (Signal, Element, Apple; Keybase: no new-device message among its chat system messages, from a look at the source tree, not a full search) | Wire: whole conversation drops to "no longer verified ... started using a new device"; Keybase: public sigchain anyone can audit; Wire legal hold: everyone told a person is under legal hold, without a fingerprint |
| Key change (reinstall, reset) | Announced in the chat to every contact (Signal, WhatsApp, Element, Keybase; Apple only to users who turned on Contact Key Verification; "reset their account since you last followed them") | Blocks sending only if the viewer had verified (Signal, Element); Wire asks "Do you still want to send the message?"; Keybase teams: admin must re-invite |
| Removal / revocation | Owner or admin removes; others stop encrypting (Keybase "revoke" link; Wire revoked certificate "All other devices won't trust") | Signal: relink only from the primary device, and linked devices unlink after 45 days idle; WhatsApp: unlinking not covered by the pages read |
| Two-person approval | Not in any messenger or password manager read | Exists in admin/finance tools: Microsoft Intune (a second admin approves role changes and device wipes; no self-approval; expires in 3 days); Lloyds and Bank of Scotland (limits per user above which a second approves, or 2 or 3 approvers for all; set only by a Full Access User; approve on the web, not in the app); GitHub (N reviews, no self-approval, stale approval voided), Google Workspace multi-party approval, AWS M-of-N (min 2 of 3, 24 h, non-response = reject, team changes need team approval), Citi maker-checker (mandatory for user/entitlement changes, separate logins, independent device) |

## Could not find
- Wire: official text on a team admin adding a member. E2EI needs no human approval beyond identity-provider sign-in (ID Shield page, pasted).
- Apple: wording of the refuse button on the sign-in notice; exact alert text when a contact's verification code changes.
- Google: wording of the allow button on "Trying to sign in?".
- 1Password: what confirming a member does to keys (not stated on the pages read).
- Matrix spec: the cross-signing and SAS sections of https://spec.matrix.org/latest/client-server-api/ were not reached (page is about 490,000 characters; chunks 0-480,000 read held no cross-signing text); the older matrix.org cross-signing page was used instead.
- Slack: approver's screen contents and button words for invitation requests.
- Any messenger or password manager with two-person approval of a new member or device. Searched products: Signal, WhatsApp, Element, Wire, Keybase, Apple, Google, Bitwarden, 1Password, TigerConnect, Teams, Slack. None found.
- Healthcare: TigerConnect has no device-key vouching in its admin guide; Teams for healthcare chat has no per-device end-to-end keys. No other healthcare messenger checked.
- Bank dual authorisation help from Lloyds and Bank of Scotland (error pages, see below); Barclays page gives no buttons or expiry.

## Pages to paste

None left. Grey tried the last two on 2026-12-25: the Chase dual-control article (cashflow360.bill.com) needs a Chase login and sent him to chase.com; the Lloyds "payment control examples" address showed the same page as the Lloyds payment-control page already recorded, with its expandable sections empty. So Chase dual control is not covered.

## Fresh review, 2026-12-25

Quotes from downloaded source (Element, Wire, Signal, Bitwarden, Keybase, Citi, TigerConnect) all found, but for one, withdrawn above. Corrected: Wire legal hold, Signal and WhatsApp removal, Apple key-change scope, Keybase approver view, Google comparison, Bitwarden automatic confirm and event log. Added from Grey's pastes: Wire fingerprints, Wire ID Shield, Lloyds and Bank of Scotland. Still open: the other help-page quotes have not had a second reader; the photo question is untested for apps read from string files; Teams for healthcare and TigerConnect "none found" rest on thin reads (TigerConnect: a 2020 staging PDF); Microsoft Intune multi admin approval since added. 18 sections of products now.

## Second reader, live pages, 2026-12-25

Found as quoted: Apple "in person, via FaceTime" (118246); Google prompt shows "device, location, and time" (7026266), with "No, don't allow" (no allow-button wording on the page); Bitwarden "Confirm selected" and the fingerprint phrase, admin buttons "Approve request" / "Deny request", approval used "within 12 hours", unapproved requests expire "after 1 week"; AWS "Sessions expire 24 hours after the initial request" and "Expired sessions and non-responses from approvers count as rejections"; Google Workspace "a second administrator must approve changes to sensitive settings" (2-Step Verification, account recovery, role assignment and more).
Wording from app source, not help pages: Element "To be secure, do this in person or use a trusted way to communicate." (en_EN.json); Bitwarden "You will be notified once the request is approved" and "15 minutes" (messages.json).
Not checked: 1Password confirm-member page (the cited address is gone, 404), so its wording, "Slack is not good enough" included, has no second reader; Apple's code-changed alert text (on 118247, not read); TigerConnect's community portal (support.tigerconnect.com/s/, not read); its public support pages show no approval of users or devices.
